# frozen_string_literal: true

module Zaniah
  module JPEG
    class Error < ArgumentError; end

    ZIGZAG = [
      0, 1, 8, 16, 9, 2, 3, 10, 17, 24, 32, 25, 18, 11, 4, 5,
      12, 19, 26, 33, 40, 48, 41, 34, 27, 20, 13, 6, 7, 14, 21, 28,
      35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15, 23, 30, 37, 44, 51,
      58, 59, 52, 45, 38, 31, 39, 46, 53, 60, 61, 54, 47, 55, 62, 63
    ].freeze
    # Cosine of k * pi / 16 for the 8-point inverse transform.
    C1, C2, C3, C5, C6, C7 = [1, 2, 3, 5, 6, 7].map { |k| Math.cos(k * Math::PI / 16) }
    C4 = 1 / Math.sqrt(2)
    MAX_SCANS = 100
    private_constant :C1, :C2, :C3, :C4, :C5, :C6, :C7, :MAX_SCANS

    module_function

    def decode(bytes, max_pixels: 16_777_216)
      raise Error, "not a JPEG" unless bytes.is_a?(String) && bytes.b.start_with?("\xFF\xD8".b)
      raise ArgumentError, "max_pixels must be a positive integer" unless max_pixels.is_a?(Integer) && max_pixels.positive?
      Decoder.new(bytes, max_pixels).decode
    end

    # Maps every 16-bit window to its code length and value, packed as length << 8 | value.
    class Huffman
      attr_reader :table

      def initialize(counts, values)
        @table = Array.new(1 << 16)
        code = index = 0
        counts.each_with_index do |count, length|
          raise Error, "oversubscribed JPEG Huffman table" if code + count > (1 << (length + 1))
          count.times do
            value = values[index]
            raise Error, "invalid JPEG Huffman table" unless value
            span = 1 << (15 - length)
            @table.fill((length + 1) << 8 | value, code * span, span)
            code += 1
            index += 1
          end
          code <<= 1
        end
        raise Error, "invalid JPEG Huffman table" unless index == values.length
      end
    end

    # Reads one entropy-coded segment, already free of markers and stuffed bytes.
    class BitReader
      # More than a block can consume, so overruns only need checking per block.
      PADDING = ("\0" * 512).b.freeze

      def initialize(segment)
        @bytes, @position, @limit = segment + PADDING, 0, segment.bytesize * 8
      end

      def symbol(table)
        entry = table[window]
        raise Error, "invalid JPEG Huffman code" unless entry
        @position += entry >> 8
        entry & 255
      end

      def bits(count)
        value = window >> (16 - count)
        @position += count
        value
      end

      def signed(count)
        return 0 if count.zero?
        value = bits(count)
        value < (1 << (count - 1)) ? value - ((1 << count) - 1) : value
      end

      def verify!
        raise Error, "truncated JPEG scan" if @position > @limit
      end

      private

      def window
        byte = @position >> 3
        ((@bytes.getbyte(byte) << 16 | @bytes.getbyte(byte + 1) << 8 | @bytes.getbyte(byte + 2)) >> (8 - (@position & 7))) & 0xffff
      end
    end

    Component = Struct.new(:id, :h, :v, :quant_id, :quantization, :dc, :dc_table, :ac_table,
      :width, :height, :columns, :rows, :plane, :coefficients, keyword_init: true)
    private_constant :Component

    class Decoder
      def initialize(bytes, max_pixels)
        @bytes, @max_pixels, @offset = bytes.b, max_pixels, 2
        @quantization, @huffman, @components = {}, {}, []
        @orientation, @restart_interval = 1, 0
        @adobe_transform = nil
        @block, @work = Array.new(64, 0), Array.new(64, 0.0)
        @scans = 0
      end

      def decode
        read_segments
        raise Error, "JPEG scan is missing" if @components.empty? || !@components.all?(&:quantization)
        @components.each { |component| reconstruct(component) } if @progressive
        orient(@width, @height, render_pixels)
      end

      private

      def read_segments
        loop do
          marker = next_marker
          break if marker == 0xd9
          next if marker.between?(0xd0, 0xd7)
          length = read_u16
          raise Error, "invalid JPEG segment length" if length < 2 || @offset + length - 2 > @bytes.bytesize
          data = @bytes.byteslice(@offset, length - 2)
          @offset += length - 2
          case marker
          when 0xdb then read_quantization(data)
          when 0xc4 then read_huffman(data)
          when 0xc0, 0xc1, 0xc2 then read_frame(data, progressive: marker == 0xc2)
          when 0xdd
            raise Error, "invalid JPEG restart interval" unless data.bytesize == 2
            @restart_interval = data.unpack1("n")
          when 0xe1 then @orientation = exif_orientation(data) if data.start_with?("Exif\0\0".b)
          when 0xee then @adobe_transform = data.getbyte(11) if data.start_with?("Adobe".b)
          when 0xda then decode_scan(read_scan_header(data))
          when 0xc3, 0xc5..0xcf
            raise Error, "unsupported JPEG coding process"
          end
        end
      end

      def next_marker
        @offset += 1 while @offset < @bytes.bytesize && @bytes.getbyte(@offset) != 0xff
        raise Error, "truncated JPEG marker" if @offset + 1 >= @bytes.bytesize
        @offset += 1 while @bytes.getbyte(@offset) == 0xff
        marker = @bytes.getbyte(@offset)
        raise Error, "invalid JPEG marker" unless marker && marker != 0
        @offset += 1
        marker
      end

      def read_u16
        raise Error, "truncated JPEG segment" if @offset + 2 > @bytes.bytesize
        value = @bytes.unpack1("@#{@offset}n")
        @offset += 2
        value
      end

      def read_quantization(data)
        offset = 0
        while offset < data.bytesize
          info = data.getbyte(offset)
          offset += 1
          precision, id = info >> 4, info & 15
          raise Error, "invalid JPEG quantization table" unless precision <= 1 && id < 4
          bytes = precision.zero? ? 1 : 2
          raise Error, "truncated JPEG quantization table" if offset + 64 * bytes > data.bytesize
          values = 64.times.map do
            value = bytes == 1 ? data.getbyte(offset) : data.unpack1("@#{offset}n")
            offset += bytes
            value
          end
          raise Error, "zero JPEG quantization value" if values.any?(&:zero?)
          @quantization[id] = values.freeze
        end
      end

      def read_huffman(data)
        offset = 0
        while offset < data.bytesize
          info = data.getbyte(offset)
          offset += 1
          kind, id = info >> 4, info & 15
          raise Error, "invalid JPEG Huffman table" unless kind <= 1 && id < 4 && offset + 16 <= data.bytesize
          counts = data.byteslice(offset, 16).bytes
          offset += 16
          length = counts.sum
          raise Error, "truncated JPEG Huffman values" if offset + length > data.bytesize
          @huffman[[kind, id]] = Huffman.new(counts, data.byteslice(offset, length).bytes).table
          offset += length
        end
      end

      def read_frame(data, progressive:)
        raise Error, "duplicate JPEG frame" unless @components.empty?
        raise Error, "invalid JPEG frame" if data.bytesize < 6
        precision, @height, @width, count = data.unpack("CnnC")
        raise Error, "only 8-bit JPEG is supported" unless precision == 8
        raise Error, "invalid JPEG dimensions" unless @width.positive? && @height.positive? && @width * @height <= @max_pixels
        raise Error, "only grayscale and YCbCr/RGB JPEG are supported" unless [1, 3].include?(count) && data.bytesize == 6 + count * 3
        offset = 6
        count.times do
          id, sampling, quant = data.byteslice(offset, 3).bytes
          h, v = sampling >> 4, sampling & 15
          raise Error, "invalid JPEG sampling factors" unless h.between?(1, 4) && v.between?(1, 4) && quant < 4
          raise Error, "duplicate JPEG component" if @components.any? { |component| component.id == id }
          @components << Component.new(id: id, h: h, v: v, quant_id: quant)
          offset += 3
        end
        @max_h, @max_v = @components.map(&:h).max, @components.map(&:v).max
        mcu_w, mcu_h = @max_h * 8, @max_v * 8
        @mcu_columns, @mcu_rows = (@width + mcu_w - 1) / mcu_w, (@height + mcu_h - 1) / mcu_h
        @progressive = progressive
        @components.each do |component|
          component.width = (@width * component.h + @max_h - 1) / @max_h
          component.height = (@height * component.v + @max_v - 1) / @max_v
          component.columns, component.rows = @mcu_columns * component.h, @mcu_rows * component.v
          component.plane = "\x80".b * (component.columns * component.rows * 64)
          component.coefficients = Array.new(component.columns * component.rows * 64, 0) if progressive
        end
      end

      def read_scan_header(data)
        raise Error, "JPEG frame is missing" if @components.empty?
        raise Error, "too many JPEG scans" if (@scans += 1) > MAX_SCANS
        count = data.getbyte(0)
        raise Error, "invalid JPEG scan" unless count&.between?(1, @components.length) && data.bytesize == 1 + count * 2 + 3
        @first, @last, successive = data.byteslice(-3, 3).bytes
        @high, @low = successive >> 4, successive & 15
        valid = if @progressive
          (@first.zero? ? @last.zero? : count == 1 && @last.between?(@first, 63)) && (@high.zero? || @high == @low + 1) && @low <= 13
        else
          @first.zero? && @last == 63 && successive.zero?
        end
        raise Error, "invalid JPEG scan parameters" unless valid
        scan = data.byteslice(1, count * 2).bytes.each_slice(2).map do |id, selectors|
          component = @components.find { |item| item.id == id }
          raise Error, "unknown JPEG scan component" unless component
          component.quantization ||= @quantization[component.quant_id]
          raise Error, "missing JPEG quantization table" unless component.quantization
          component.dc_table, component.ac_table = @huffman[[0, selectors >> 4]], @huffman[[1, selectors & 15]]
          raise Error, "missing JPEG Huffman table" if (@first.zero? && @high.zero? && !component.dc_table) || (@last.positive? && !component.ac_table)
          component
        end
        raise Error, "duplicate JPEG scan component" if scan.uniq(&:id).length != count
        raise Error, "too many JPEG blocks per MCU" if count > 1 && scan.sum { |component| component.h * component.v } > 10
        scan
      end

      def decode_scan(scan)
        # A scan of one component holds that component's own blocks, not whole MCUs.
        alone = scan.first if scan.length == 1
        columns = alone ? (alone.width + 7) / 8 : @mcu_columns
        total = columns * (alone ? (alone.height + 7) / 8 : @mcu_rows)
        interval = @restart_interval.positive? ? @restart_interval : total
        (0...total).step(interval) do |first|
          unless first.zero? || next_marker == 0xd0 + (first / interval - 1) % 8
            raise Error, "expected JPEG restart marker"
          end
          reader = BitReader.new(read_entropy_segment)
          scan.each { |component| component.dc = 0 }
          @eob_run = 0
          first.upto([first + interval, total].min - 1) do |unit|
            row, column = unit.divmod(columns)
            next decode_block(alone, reader, column, row) if alone
            scan.each do |component|
              component.v.times do |y|
                component.h.times { |x| decode_block(component, reader, column * component.h + x, row * component.v + y) }
              end
            end
          end
        end
      end

      def read_entropy_segment
        finish = @bytes.index(/\xff+[^\x00\xff]/n, @offset)
        raise Error, "truncated JPEG scan" unless finish
        segment = @bytes.byteslice(@offset, finish - @offset).gsub("\xff\x00".b, "\xff".b)
        @offset = finish
        segment
      end

      def decode_block(component, reader, column, row)
        if !@progressive
          decode_sequential(component, reader)
          write_block(component, column, row)
        else
          base = (row * component.columns + column) * 64
          if @first.positive?
            @high.zero? ? decode_ac(component, reader, base) : refine_ac(component, reader, base)
          elsif @high.zero?
            component.coefficients[base] = decode_dc(component, reader) << @low
          elsif reader.bits(1) == 1
            component.coefficients[base] |= 1 << @low
          end
        end
        reader.verify!
      end

      def decode_dc(component, reader)
        size = reader.symbol(component.dc_table)
        raise Error, "invalid JPEG DC coefficient" if size > 11
        component.dc += reader.signed(size)
      end

      def decode_sequential(component, reader)
        block, quantization, table = @block.fill(0), component.quantization, component.ac_table
        block[0] = decode_dc(component, reader) * quantization[0]
        index = 1
        while index < 64
          value = reader.symbol(table)
          run, size = value >> 4, value & 15
          if size.zero?
            break if run.zero?
            raise Error, "invalid JPEG zero run" unless run == 15
            index += 16
            raise Error, "invalid JPEG coefficient run" if index > 64
          else
            raise Error, "invalid JPEG AC coefficient" if size > 10
            index += run
            raise Error, "invalid JPEG coefficient run" if index >= 64
            block[ZIGZAG[index]] = reader.signed(size) * quantization[index]
            index += 1
          end
        end
      end

      def decode_ac(component, reader, base)
        return @eob_run -= 1 if @eob_run.positive?
        coefficients, table, index = component.coefficients, component.ac_table, @first
        while index <= @last
          value = reader.symbol(table)
          run, size = value >> 4, value & 15
          if size.zero?
            if run < 15
              @eob_run = (1 << run) + reader.bits(run) - 1
              break
            end
            index += 16
          else
            raise Error, "invalid JPEG AC coefficient" if size > 10
            index += run
            raise Error, "invalid JPEG coefficient run" if index > @last
            coefficients[base + index] = reader.signed(size) << @low
            index += 1
          end
        end
      end

      # Every already nonzero coefficient passed over consumes one correction bit.
      def refine_ac(component, reader, base)
        coefficients, table, index, bit = component.coefficients, component.ac_table, @first, 1 << @low
        while @eob_run.zero? && index <= @last
          value = reader.symbol(table)
          run, size = value >> 4, value & 15
          if size.zero?
            if run < 15
              @eob_run = (1 << run) + reader.bits(run)
              break
            end
          else
            raise Error, "invalid JPEG AC coefficient" unless size == 1
            pending = reader.bits(1) == 1 ? bit : -bit
          end
          while index <= @last
            current = coefficients[base + index]
            if current.zero?
              break if run.zero?
              run -= 1
            elsif reader.bits(1) == 1
              coefficients[base + index] = current.positive? ? current + bit : current - bit
            end
            index += 1
          end
          if size == 1
            raise Error, "invalid JPEG coefficient run" if index > @last
            coefficients[base + index] = pending
          end
          index += 1
        end
        return unless @eob_run.positive?
        while index <= @last
          current = coefficients[base + index]
          if current != 0 && reader.bits(1) == 1
            coefficients[base + index] = current.positive? ? current + bit : current - bit
          end
          index += 1
        end
        @eob_run -= 1
      end

      def reconstruct(component)
        coefficients, quantization = component.coefficients, component.quantization
        component.rows.times do |row|
          component.columns.times do |column|
            base, index = (row * component.columns + column) * 64, 0
            while index < 64
              @block[ZIGZAG[index]] = coefficients[base + index] * quantization[index]
              index += 1
            end
            write_block(component, column, row)
          end
        end
        component.coefficients = nil
      end

      # Inverse transforms @block into the component plane: rows first, then columns.
      def write_block(component, column, row)
        block, work, plane = @block, @work, component.plane
        stride = component.columns * 8
        origin = row * 8 * stride + column * 8
        v = 0
        while v < 64
          a, b, c, d = block[v], block[v + 1], block[v + 2], block[v + 3]
          e, f, g, h = block[v + 4], block[v + 5], block[v + 6], block[v + 7]
          if b.zero? && c.zero? && d.zero? && e.zero? && f.zero? && g.zero? && h.zero?
            work[v] = work[v + 1] = work[v + 2] = work[v + 3] = work[v + 4] = work[v + 5] = work[v + 6] = work[v + 7] = C4 * a
          else
            sum, difference = C4 * (a + e), C4 * (a - e)
            wide, narrow = C2 * c + C6 * g, C6 * c - C2 * g
            even0, even1, even2, even3 = sum + wide, difference + narrow, difference - narrow, sum - wide
            odd0 = C1 * b + C3 * d + C5 * f + C7 * h
            odd1 = C3 * b - C7 * d - C1 * f - C5 * h
            odd2 = C5 * b - C1 * d + C7 * f + C3 * h
            odd3 = C7 * b - C5 * d + C3 * f - C1 * h
            work[v], work[v + 1], work[v + 2], work[v + 3] = even0 + odd0, even1 + odd1, even2 + odd2, even3 + odd3
            work[v + 4], work[v + 5], work[v + 6], work[v + 7] = even3 - odd3, even2 - odd2, even1 - odd1, even0 - odd0
          end
          v += 8
        end
        x = 0
        while x < 8
          a, b, c, d = work[x], work[x + 8], work[x + 16], work[x + 24]
          e, f, g, h = work[x + 32], work[x + 40], work[x + 48], work[x + 56]
          sum, difference = C4 * (a + e), C4 * (a - e)
          wide, narrow = C2 * c + C6 * g, C6 * c - C2 * g
          even0, even1, even2, even3 = sum + wide, difference + narrow, difference - narrow, sum - wide
          odd0 = C1 * b + C3 * d + C5 * f + C7 * h
          odd1 = C3 * b - C7 * d - C1 * f - C5 * h
          odd2 = C5 * b - C1 * d + C7 * f + C3 * h
          odd3 = C7 * b - C5 * d + C3 * f - C1 * h
          offset = origin + x
          plane.setbyte(offset, level(even0 + odd0))
          plane.setbyte(offset + stride, level(even1 + odd1))
          plane.setbyte(offset + stride * 2, level(even2 + odd2))
          plane.setbyte(offset + stride * 3, level(even3 + odd3))
          plane.setbyte(offset + stride * 4, level(even3 - odd3))
          plane.setbyte(offset + stride * 5, level(even2 - odd2))
          plane.setbyte(offset + stride * 6, level(even1 - odd1))
          plane.setbyte(offset + stride * 7, level(even0 - odd0))
          x += 1
        end
      end

      def level(value)
        value = (value * 0.25 + 128.5).to_i
        value < 0 ? 0 : value > 255 ? 255 : value
      end

      def render_pixels
        rgba = String.new(capacity: @width * @height * 4, encoding: Encoding::BINARY)
        samplers = @components.map { |component| row_sampler(component) }
        @height.times do |y|
          rows = samplers.map { |sampler| sampler.call(y) }
          rgba << if rows.length == 1
            rows.first.map { |gray| gray * 0x01010100 | 255 }
          elsif @adobe_transform == 0
            Array.new(@width) { |x| rows[0][x] << 24 | rows[1][x] << 16 | rows[2][x] << 8 | 255 }
          else
            convert_row(*rows)
          end.pack("N*")
        end
        rgba
      end

      RED = Array.new(256) { |cr| (1.402 * (cr - 128)).round }.freeze
      BLUE = Array.new(256) { |cb| (1.772 * (cb - 128)).round }.freeze
      GREEN_CB = Array.new(256) { |cb| 0.344136 * (cb - 128) }.freeze
      GREEN_CR = Array.new(256) { |cr| 0.714136 * (cr - 128) }.freeze
      private_constant :RED, :BLUE, :GREEN_CB, :GREEN_CR

      def convert_row(luma, blue, red)
        x, pixels = 0, Array.new(@width)
        while x < @width
          y, cb, cr = luma[x], blue[x], red[x]
          r, g, b = y + RED[cr], (y - GREEN_CB[cb] - GREEN_CR[cr]).round, y + BLUE[cb]
          r = r < 0 ? 0 : r > 255 ? 255 : r
          g = g < 0 ? 0 : g > 255 ? 255 : g
          b = b < 0 ? 0 : b > 255 ? 255 : b
          pixels[x] = r << 24 | g << 16 | b << 8 | 255
          x += 1
        end
        pixels
      end

      # Returns a callable producing one full-width row, interpolated from the component plane.
      def row_sampler(component)
        plane, stride = component.plane, component.columns * 8
        across = Array.new(@width) { |x| interpolation(x, component.h, @max_h, component.width) } unless component.h == @max_h
        lambda do |y|
          y0, y1, amount = interpolation(y, component.v, @max_v, component.height)
          line = plane.byteslice(y0 * stride, component.width).bytes
          unless amount.zero?
            below = plane.byteslice(y1 * stride, component.width).bytes
            line = line.zip(below).map { |a, b| a + (b - a) * amount }
          end
          if across
            across.map { |x0, x1, weight| a = line[x0]; (a + (line[x1] - a) * weight + 0.5).to_i }
          else
            amount.zero? ? line : line.map { |value| (value + 0.5).to_i }
          end
        end
      end

      def interpolation(position, factor, maximum, size)
        source = ((position + 0.5) * factor / maximum - 0.5).clamp(0.0, (size - 1).to_f)
        first = source.to_i
        [first, [first + 1, size - 1].min, source - first]
      end

      def orient(width, height, pixels)
        return [width, height, pixels] if @orientation == 1
        rows = Array.new(height) { |y| pixels.byteslice(y * width * 4, width * 4).unpack("N*") }
        rows = case @orientation
        when 2 then rows.map(&:reverse)
        when 3 then rows.reverse.map(&:reverse)
        when 4 then rows.reverse
        when 5 then rows.transpose
        when 6 then rows.reverse.transpose
        when 7 then rows.reverse.transpose.reverse
        when 8 then rows.transpose.reverse
        end
        output = String.new(capacity: pixels.bytesize, encoding: Encoding::BINARY)
        rows.each { |row| output << row.pack("N*") }
        [rows.first.length, rows.length, output]
      end

      def exif_orientation(data)
        return 1 unless data.start_with?("Exif\0\0".b) && data.bytesize >= 14
        tiff = data.byteslice(6..)
        endian = case tiff.byteslice(0, 2)
        when "II" then :little
        when "MM" then :big
        else return 1
        end
        u16 = ->(offset) { tiff.byteslice(offset, 2)&.unpack1(endian == :little ? "v" : "n") }
        u32 = ->(offset) { tiff.byteslice(offset, 4)&.unpack1(endian == :little ? "V" : "N") }
        return 1 unless u16.call(2) == 42
        ifd = u32.call(4)
        return 1 unless ifd && ifd + 2 <= tiff.bytesize
        count = u16.call(ifd)
        return 1 unless count && ifd + 2 + count * 12 <= tiff.bytesize
        count.times do |index|
          entry = ifd + 2 + index * 12
          next unless u16.call(entry) == 0x0112 && u16.call(entry + 2) == 3 && u32.call(entry + 4) == 1
          value = u16.call(entry + 8)
          return value if value&.between?(1, 8)
        end
        1
      rescue StandardError
        1
      end
    end
  end
end
