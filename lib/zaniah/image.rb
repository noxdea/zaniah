# frozen_string_literal: true

module Zaniah
  class Image < Element
    def self.from_bytes(bytes, format: :auto) = new(nil, bytes: bytes, format: format)

    def initialize(path = nil, bytes: nil, format: :auto)
      super()
      bytes ||= File.binread(path)
      raise ArgumentError, "image bytes must be a String" unless bytes.is_a?(String)
      bytes = bytes.b
      format = :jpeg if format == :jpg
      format = detect_format(bytes) if format == :auto
      width, height, pixels = case format
      when :png
        PNG.decode(bytes)
      when :jpeg
        JPEG.decode(bytes)
      when :gif
        gif_width, gif_height, frames = GIF.decode(bytes)
        @frames = frames
        [gif_width, gif_height, frames.first.pixels]
      else
        raise ArgumentError, "unsupported image format #{format.inspect}"
      end
      @texture = GPU::Texture.new(width, height, data: pixels)
    end

    attr_reader :frames, :texture

    # How the pixels fill the bounds: +:fill+ stretches them, +:contain+ shows all of
    # them, and +:cover+ crops them. The last two keep the proportions, also in a layout
    # that sets only the width or only the height.
    def fit(mode)
      raise ArgumentError, "fit must be fill, contain, or cover" unless %i[fill contain cover].include?(mode)
      @fit = mode
      self
    end

    def request_layout(_cx)
      keep = @fit && @fit != :fill && !@style[:aspect_ratio]
      style = keep ? @style.merge(aspect_ratio: @texture.width.fdiv(@texture.height)) : @style
      @layout_node = Layout::Node.new(style: style, measure: ->(_width, _height) { [@texture.width, @texture.height] })
    end

    def paint(bounds, _state, _prepaint, cx)
      return if bounds.width <= 0 || bounds.height <= 0
      corners = corner_radii
      rounded = corners.any?(&:positive?)
      return draw(bounds, @texture, nil, cx) if !rounded && (@fit.nil? || @fit == :fill)
      area, source = placement(bounds)
      density = cx.window.respond_to?(:scale_factor) ? cx.window.scale_factor : 1
      width, height = [area.width, area.height].map { |length| [(length * density).round, 1].max }
      return draw(area, @texture, source, cx) if width * height > (rounded ? ROUNDED_PIXELS : SMOOTH_PIXELS)
      corners = corners.map { |radius| radius * density }
      key = [width, height, source, corners]
      @scaled ||= {}
      @scaled.shift if @scaled.length >= 4 && !@scaled.key?(key)
      @scaled[key] ||= GPU::Texture.new(width, height, data: scale(source, width, height, corners))
      draw(area, @scaled[key], nil, cx)
    end

    # Scaling runs in Ruby, so only small pictures such as avatars and thumbnails are
    # smoothed. Rounded corners need the scaled pixels at any size up to a megapixel.
    SMOOTH_PIXELS = 65_536
    ROUNDED_PIXELS = 1_048_576
    private_constant :SMOOTH_PIXELS, :ROUNDED_PIXELS

    private

    def draw(bounds, texture, source, cx)
      cx.scene.image(bounds.x, bounds.y, bounds.width, bounds.height, image: self, texture: texture, source: source)
    end

    def corner_radii
      radii = @style[:corner_radii] || 0
      corners = radii.is_a?(Numeric) ? [radii] * 4 : radii.is_a?(Corners) ? radii.to_h.values : radii.to_a
      raise ArgumentError, "four radii required" unless corners.length == 4
      corners
    end

    # The bounds to draw in, and the pixels to draw there.
    def placement(bounds)
      whole = Bounds.new(0, 0, @texture.width, @texture.height)
      scales = [bounds.width.fdiv(whole.width), bounds.height.fdiv(whole.height)]
      case @fit
      when :contain
        width, height = whole.width * scales.min, whole.height * scales.min
        [Bounds.new(bounds.x + (bounds.width - width) / 2, bounds.y + (bounds.height - height) / 2, width, height), whole]
      when :cover
        width, height = bounds.width / scales.max, bounds.height / scales.max
        [bounds, Bounds.new((whole.width - width) / 2, (whole.height - height) / 2, width, height)]
      else [bounds, whole]
      end
    end

    # Averages the source pixels under each target pixel. Colors count by their alpha, so
    # that transparent pixels do not darken an edge.
    def scale(source, width, height, corners)
      columns = samples(source.x, source.width, width, @texture.width)
      corners = corners.map { |radius| [radius, width / 2.0, height / 2.0].min }
      rounded = corners.any?(&:positive?)
      rows = {}
      samples(source.y, source.height, height, @texture.height).each_with_index.map do |ys, y|
        rows.delete_if { |key, _row| key < ys.first }
        lines = ys.map { |line| rows[line] ||= @texture.data.byteslice(line * @texture.width * 4, @texture.width * 4).unpack("N*") }
        columns.each_with_index.map do |xs, x|
          red = green = blue = alpha = 0
          lines.each do |line|
            xs.each do |column|
              pixel = line[column]
              opacity = pixel & 255
              alpha += opacity
              red += (pixel >> 24) * opacity
              green += (pixel >> 16 & 255) * opacity
              blue += (pixel >> 8 & 255) * opacity
            end
          end
          next 0 if alpha.zero?
          opacity = alpha / (lines.length * xs.length)
          opacity = (opacity * corner_coverage(x + 0.5, y + 0.5, width, height, corners)).round if rounded
          (red / alpha) << 24 | (green / alpha) << 16 | (blue / alpha) << 8 | opacity
        end.pack("N*")
      end.join
    end

    def samples(start, length, count, limit)
      step = length.fdiv(count)
      taps = step.ceil.clamp(1, 4)
      Array.new(count) do |index|
        Array.new(taps) { |tap| (start + (index + (tap + 0.5) / taps) * step).floor.clamp(0, limit - 1) }
      end
    end

    def corner_coverage(x, y, width, height, corners)
      radius = corners[y < height / 2.0 ? (x < width / 2.0 ? 0 : 1) : (x < width / 2.0 ? 3 : 2)]
      dx, dy = radius - [x, width - x].min, radius - [y, height - y].min
      return 1 if dx <= 0 || dy <= 0
      (radius - Math.sqrt(dx * dx + dy * dy) + 0.5).clamp(0, 1)
    end

    def detect_format(bytes)
      return :png if bytes.start_with?(PNG::SIGNATURE)
      return :gif if bytes.start_with?("GIF87a", "GIF89a")
      return :jpeg if bytes.start_with?("\xFF\xD8".b)
      raise ArgumentError, "unsupported image format"
    end
  end
end
