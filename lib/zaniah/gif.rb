# frozen_string_literal: true

module Zaniah
  # Small, dependency-free GIF87a/GIF89a decoder. Frames are returned as RGBA
  # snapshots so callers can choose whether to animate or keep the first frame.
  module GIF
    Frame = Data.define(:pixels, :delay, :disposal)
    # Every frame is a full snapshot, so tiny files could otherwise expand without bound.
    MAX_ANIMATION_FACTOR = 16
    private_constant :MAX_ANIMATION_FACTOR
    module_function

    def decode(bytes, max_pixels: 16_777_216)
      bytes = bytes.b
      raise ArgumentError, "not a GIF" unless bytes.start_with?("GIF87a", "GIF89a")
      reader = Reader.new(bytes)
      reader.skip(6)
      width, height, packed = reader.bytes(7).unpack("vvC")
      raise ArgumentError, "GIF too large" unless width.positive? && height.positive? && width * height <= max_pixels
      global_palette = palette(reader, packed)
      canvas = Array.new(width * height, 0)
      frames, gce = [], {delay: 0, disposal: 0, transparent: nil}

      until reader.eof?
        marker = reader.byte
        case marker
        when 0x3b then break
        when 0x21
          label = reader.byte
          if label == 0xf9
            reader.byte # block size
            flags, delay, transparent = reader.bytes(4).unpack("CvC")
            reader.byte
            gce = {delay: delay * 0.01, disposal: (flags >> 2) & 7, transparent: flags.anybits?(1) ? transparent : nil}
          else
            skip_subblocks(reader)
          end
        when 0x2c
          raise ArgumentError, "GIF animation too large" if (frames.length + 1) * width * height > MAX_ANIMATION_FACTOR * max_pixels
          frame, canvas = read_frame(reader, global_palette, width, height, canvas, gce, max_pixels)
          frames << frame
          gce = {delay: 0, disposal: 0, transparent: nil}
        else
          raise ArgumentError, "invalid GIF block"
        end
      end
      raise ArgumentError, "GIF has no frames" if frames.empty?

      [width, height, frames.freeze]
    rescue IndexError => error
      raise ArgumentError, "truncated GIF: #{error.message}"
    end

    # Colors and canvas pixels are 0xRRGGBBAA integers.
    def palette(reader, packed)
      return [] unless packed.anybits?(0x80)
      size = 2**((packed & 7) + 1)
      reader.bytes(size * 3).bytes.each_slice(3).map { |r, g, b| r << 24 | g << 16 | b << 8 | 255 }
    end
    private_class_method :palette

    def read_frame(reader, global_palette, width, height, previous, gce, max_pixels)
      left, top, frame_width, frame_height, packed = reader.bytes(9).unpack("vvvvC")
      raise ArgumentError, "GIF frame too large" if frame_width * frame_height > max_pixels
      local_palette = palette(reader, packed)
      palette = local_palette.empty? ? global_palette : local_palette
      raise ArgumentError, "GIF frame has no palette" if palette.empty?
      interlaced = packed.anybits?(0x40)
      min_code_size = reader.byte
      compressed = subblocks(reader)
      indices = lzw_decode(compressed, min_code_size, frame_width * frame_height)
      indices = deinterlace(indices, frame_width, frame_height) if interlaced
      canvas, transparent = previous.dup, gce[:transparent]
      columns, rows = (width - left).clamp(0, frame_width), (height - top).clamp(0, frame_height)
      rows.times do |row|
        offset = (top + row) * width + left
        indices.byteslice(row * frame_width, columns).each_byte do |index|
          canvas[offset] = palette[index] || 0 unless index == transparent
          offset += 1
        end
      end
      frame = Frame.new(canvas.pack("N*"), gce[:delay], gce[:disposal])
      case gce[:disposal]
      when 2 then rows.times { |row| canvas.fill(0, (top + row) * width + left, columns) }
      when 3 then canvas = previous
      end
      [frame, canvas]
    end
    private_class_method :read_frame

    def skip_subblocks(reader)
      loop do
        length = reader.byte
        break if length.zero?
        reader.skip(length)
      end
    end
    private_class_method :skip_subblocks

    def subblocks(reader)
      result = +"".b
      loop do
        length = reader.byte
        break if length.zero?
        result << reader.bytes(length)
      end
      result
    end
    private_class_method :subblocks

    def deinterlace(indices, width, height)
      rows = [0, 4, 2, 1].zip([8, 8, 4, 2]).flat_map { |start, step| (start...height).step(step).to_a }
      output = Array.new(height)
      rows.each_with_index { |row, index| output[row] = indices.byteslice(index * width, width) }
      output.join
    end
    private_class_method :deinterlace

    def lzw_decode(bytes, minimum, expected)
      raise ArgumentError, "invalid GIF LZW size" unless minimum.between?(2, 8)
      clear, stop = 1 << minimum, (1 << minimum) + 1
      initial = Array.new(clear) { |value| value.chr } << nil << nil
      table, code_size = initial.dup, minimum + 1
      position = buffer = available = 0
      previous, output = nil, String.new(encoding: Encoding::BINARY)
      while output.bytesize < expected
        while available < code_size
          byte = bytes.getbyte(position) or raise ArgumentError, "truncated GIF image data"
          buffer |= byte << available
          available += 8
          position += 1
        end
        code = buffer & ((1 << code_size) - 1)
        buffer >>= code_size
        available -= code_size
        break if code == stop
        if code == clear
          table, code_size, previous = initial.dup, minimum + 1, nil
          next
        end
        entry = table[code] || (previous ? previous + previous[0] : raise(ArgumentError, "invalid GIF LZW code"))
        output << entry
        if previous && table.length < 4096
          table << previous + entry[0]
          code_size += 1 if table.length == (1 << code_size) && code_size < 12
        end
        previous = entry
      end
      raise ArgumentError, "truncated GIF image data" if output.bytesize < expected
      output.byteslice(0, expected)
    end
    private_class_method :lzw_decode

    class Reader
      def initialize(bytes)
        @bytes, @offset = bytes, 0
      end

      def eof? = @offset >= @bytes.bytesize
      def byte = bytes(1).getbyte(0)
      def bytes(length)
        value = @bytes.byteslice(@offset, length)
        raise IndexError, "unexpected end of input" unless value && value.bytesize == length
        @offset += length
        value
      end
      def skip(length)
        bytes(length)
      end
    end
  end
end
