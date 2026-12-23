# frozen_string_literal: true

require "zlib"

module Zaniah
  # Runtime headless output uses only the Ruby standard distribution.
  module PNG
    SIGNATURE = "\x89PNG\r\n\x1a\n".b.freeze
    CHANNELS = {0 => 1, 2 => 3, 3 => 1, 4 => 2, 6 => 4}.freeze
    DEPTHS = {0 => [1, 2, 4, 8, 16], 2 => [8, 16], 3 => [1, 2, 4, 8], 4 => [8, 16], 6 => [8, 16]}.freeze
    # Column offset, row offset, column step, row step for each interlace pass.
    ADAM7 = [[0, 0, 8, 8], [4, 0, 8, 8], [0, 4, 4, 8], [2, 0, 4, 4], [0, 2, 2, 4], [1, 0, 2, 2], [0, 1, 1, 2]].freeze
    OPAQUE = "\xff".b.freeze
    module_function

    def encode(width, height, rgba)
      raise ArgumentError, "invalid image dimensions" unless width.positive? && height.positive? && rgba.bytesize == width * height * 4
      scanlines = String.new(encoding: Encoding::BINARY)
      height.times { |row| scanlines << "\0" << rgba.byteslice(row * width * 4, width * 4) }
      SIGNATURE + chunk("IHDR", [width, height, 8, 6, 0, 0, 0].pack("NNC5")) +
        chunk("IDAT", Zlib::Deflate.deflate(scanlines)) + chunk("IEND", "".b)
    end

    def write(path, width, height, rgba) = File.binwrite(path, encode(width, height, rgba))

    def decode(bytes, max_pixels: 16_777_216)
      bytes = bytes.b
      raise ArgumentError, "not a PNG" unless bytes.start_with?(SIGNATURE)

      header, compressed, palette, transparency = parse_chunks(bytes)
      width, height, depth, type, interlace = decode_header(header, max_pixels)
      bits = depth * CHANNELS.fetch(type)
      passes = (interlace == 1 ? ADAM7 : [[0, 0, 1, 1]]).filter_map do |x, y, dx, dy|
        columns, rows = (width - x + dx - 1) / dx, (height - y + dy - 1) / dy
        [x, y, dx, dy, columns, rows, (columns * bits + 7) / 8] if columns.positive? && rows.positive?
      end
      raw = inflate(compressed, passes.sum { |*, rows, stride| (stride + 1) * rows })
      convert = row_converter(type, depth, palette, transparency)
      rgba = interlace == 1 ? "\0".b * (width * height * 4) : String.new(capacity: width * height * 4, encoding: Encoding::BINARY)
      offset = 0
      passes.each do |x, y, dx, dy, columns, rows, stride|
        each_scanline(raw, offset, rows, stride, [bits / 8, 1].max) do |line, row|
          pixels = convert.call(line, columns)
          if interlace == 0
            rgba << pixels
          else
            start = ((y + row * dy) * width + x) * 4
            columns.times { |column| rgba[start + column * dx * 4, 4] = pixels.byteslice(column * 4, 4) }
          end
        end
        offset += (stride + 1) * rows
      end
      [width, height, rgba]
    end

    def parse_chunks(bytes)
      offset, compressed, header, ended = 8, String.new(encoding: Encoding::BINARY), nil, false
      palette = transparency = nil
      while offset + 12 <= bytes.bytesize
        size = bytes.byteslice(offset, 4).unpack1("N")
        raise ArgumentError, "truncated PNG" if offset + 12 + size > bytes.bytesize
        kind = bytes.byteslice(offset + 4, 4)
        data = bytes.byteslice(offset + 8, size)
        crc = bytes.byteslice(offset + 8 + size, 4).unpack1("N")
        raise ArgumentError, "PNG checksum mismatch" unless Zlib.crc32(kind + data) == crc
        case kind
        when "IHDR" then header = data.unpack("NNC5")
        when "PLTE" then palette = data
        when "tRNS" then transparency = data
        when "IDAT" then compressed << data
        when "IEND" then ended = true; break
        end
        offset += size + 12
      end
      raise ArgumentError, "missing PNG header or end" unless header && ended

      [header, compressed, palette, transparency]
    end

    def decode_header(header, max_pixels)
      width, height, depth, type, compression, filter, interlace = header
      raise ArgumentError, "unsupported PNG encoding" unless DEPTHS.fetch(type, []).include?(depth) && compression == 0 && filter == 0 && [0, 1].include?(interlace)
      raise ArgumentError, "PNG too large" unless width.positive? && height.positive? && width * height <= max_pixels

      [width, height, depth, type, interlace]
    end

    def inflate(compressed, expected)
      raw = String.new(encoding: Encoding::BINARY)
      inflater = Zlib::Inflate.new
      begin
        inflater.inflate(compressed) do |part|
          raise ArgumentError, "excess PNG data" if raw.bytesize + part.bytesize > expected
          raw << part
        end
      rescue Zlib::Error => error
        raise ArgumentError, "invalid PNG data: #{error.message}"
      ensure
        inflater.close
      end
      raise ArgumentError, "incorrect PNG data length" unless raw.bytesize == expected

      raw
    end

    # Yields each unfiltered scanline; bpp is the byte distance to the left pixel.
    def each_scanline(raw, offset, rows, stride, bpp)
      previous = Array.new(stride, 0)
      rows.times do |row|
        method = raw.getbyte(offset)
        line = raw.byteslice(offset + 1, stride)
        offset += stride + 1
        current = line.bytes
        case method
        when 0
        when 1
          i = bpp
          while i < stride
            current[i] = (current[i] + current[i - bpp]) & 255
            i += 1
          end
        when 2
          i = 0
          while i < stride
            current[i] = (current[i] + previous[i]) & 255
            i += 1
          end
        when 3
          i = 0
          while i < stride
            left = i < bpp ? 0 : current[i - bpp]
            current[i] = (current[i] + ((left + previous[i]) >> 1)) & 255
            i += 1
          end
        when 4
          i = 0
          while i < stride
            up = previous[i]
            if i < bpp
              prediction = up
            else
              left, upper_left = current[i - bpp], previous[i - bpp]
              from_left, from_up = up - upper_left, left - upper_left
              from_upper_left = (from_left + from_up).abs
              from_left, from_up = from_left.abs, from_up.abs
              prediction = if from_left <= from_up && from_left <= from_upper_left then left
              elsif from_up <= from_upper_left then up
              else upper_left
              end
            end
            current[i] = (current[i] + prediction) & 255
            i += 1
          end
        else raise ArgumentError, "invalid PNG filter"
        end
        yield method.zero? ? line : current.pack("C*"), row
        previous = current
      end
    end

    # Returns a callable turning one packed scanline into RGBA bytes.
    def row_converter(type, depth, palette, transparency)
      samples = ->(line, count) { unpack_samples(line, depth, count) }
      case type
      when 0
        key = transparency.unpack1("n") if transparency && transparency.bytesize >= 2
        maximum = (1 << depth) - 1
        table = Array.new(depth == 16 ? 256 : maximum + 1) { |value| (depth == 16 ? value : value * 255 / maximum) * 0x01010100 | 255 }
        lambda do |line, columns|
          samples.call(line, columns).map { |value| table[depth == 16 ? scale_16(value) : value] & (value == key ? 0xffffff00 : 0xffffffff) }.pack("N*")
        end
      when 2
        key = transparency.unpack("n3") if transparency && transparency.bytesize >= 6
        return ->(line, columns) { line.unpack("a3" * columns).join(OPAQUE) << OPAQUE } if depth == 8 && !key
        lambda do |line, columns|
          samples.call(line, columns * 3).each_slice(3).flat_map do |rgb|
            alpha = rgb == key ? 0 : 255
            rgb = rgb.map { |value| scale_16(value) } if depth == 16
            rgb << alpha
          end.pack("C*")
        end
      when 3
        raise ArgumentError, "invalid PNG palette" unless palette && palette.bytesize.positive? && (palette.bytesize % 3).zero? && palette.bytesize <= 768
        alphas = transparency.to_s.bytes
        colors = palette.bytes.each_slice(3).with_index.map { |(r, g, b), index| r << 24 | g << 16 | b << 8 | alphas.fetch(index, 255) }
        lambda do |line, columns|
          samples.call(line, columns).map { |index| colors[index] || raise(ArgumentError, "PNG palette index out of range") }.pack("N*")
        end
      when 4
        lambda do |line, columns|
          values = samples.call(line, columns * 2)
          values = values.map { |value| scale_16(value) } if depth == 16
          values.each_slice(2).map { |gray, alpha| gray * 0x01010100 | alpha }.pack("N*")
        end
      when 6
        return ->(line, _columns) { line } if depth == 8
        ->(line, columns) { samples.call(line, columns * 4).map { |value| scale_16(value) }.pack("C*") }
      end
    end

    def unpack_samples(line, depth, count)
      return line.bytes if depth == 8
      return line.unpack("n*") if depth == 16
      mask = (1 << depth) - 1
      Array.new(count) { |index| line.getbyte(index * depth / 8) >> (8 - depth - index * depth % 8) & mask }
    end

    def scale_16(value) = (value * 255 + 32_895) >> 16

    def chunk(kind, data)
      [data.bytesize].pack("N") + kind + data + [Zlib.crc32(kind + data)].pack("N")
    end

    private_constant :CHANNELS, :DEPTHS, :ADAM7, :OPAQUE
    private_class_method :parse_chunks, :decode_header, :inflate, :each_scanline, :row_converter, :unpack_samples, :scale_16
  end
end
