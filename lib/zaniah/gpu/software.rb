# frozen_string_literal: true

module Zaniah
  module GPU
    class Software
      attr_reader :width, :height, :pixels

      def initialize(width, height, scale_factor: 1)
        @scale_factor = Float(scale_factor)
        raise ArgumentError, "invalid scale factor" unless @scale_factor.positive? && @scale_factor.finite?
        @pixel_transform = Transform.scale(@scale_factor)
        resize(width, height)
      end

      def resize(width, height)
        raise ArgumentError, "invalid viewport" unless width.positive? && height.positive?
        pixel_width, pixel_height = width * @scale_factor, height * @scale_factor
        raise ArgumentError, "invalid viewport" unless pixel_width.finite? && pixel_height.finite?
        pixel_width, pixel_height = pixel_width.round, pixel_height.round
        raise ArgumentError, "invalid viewport" unless pixel_width.positive? && pixel_height.positive? && pixel_width * pixel_height <= 32_000_000
        @width, @height = pixel_width, pixel_height
        @viewport = Bounds.new(0, 0, @width, @height)
        @pixels = "\0".b * (@width * @height * 4)
        @gradient_cache ||= {}
      end

      def create_texture(width, height, **options) = Texture.new(width, height, **options)
      def create_buffer(size, **options) = Buffer.new(size, **options)
      def create_pipeline(shader:, blend: :premultiplied) = Pipeline.new(shader, blend)
      def begin_frame(clear: "#0000") = FrameEncoder.new(self, clear)

      def render(scene, clear: "#0000")
        @pixels.replace(Color.parse(clear).to_a.map { |value| (value.clamp(0, 1) * 255).round }.pack("C4") * (@width * @height))
        # Drawing slices the sprites, and an array copies itself on the first push after a slice.
        scene.sprites
        scene.each_command do |kind, offset, clip|
          bounds = clip ? @viewport.intersect(pixel_clip(clip)) : @viewport
          case kind
          when :quad then draw_quad(scene, offset, bounds)
          when :sprite then draw_sprite(scene, offset, bounds)
          when :sprite_batch
            first, count = scene.expand_sprite_batch(offset)
            count.times { |index| draw_sprite(scene, first + index * 13, bounds) }
          when :triangle then draw_triangle(scene.paths, offset, bounds)
          end
        end
        @pixels
      end

      def write_png(path) = PNG.write(path, @width, @height, @pixels)
      def release = @pixels.clear

      private

      def draw_quad(scene, offset, clip)
        values = scene.quads.slice(offset, Scene::QUAD_STRIDE)
        return draw_shadow(values, clip) if values[31] == 4
        x, y, width, height = values.first(4)
        color, secondary = values[4, 4], values[8, 4]
        radii, border_color, borders = values[12, 4], values[16, 4], values[20, 4]
        gradient = values[24, 7]
        # Every element emits a quad, even without a background.
        return if color[3] <= 0 && gradient[0].zero? && borders.all?(&:zero?)
        matrix = pixel_transform(values[32, 6])
        bounds = transformed_bounds(x, y, width, height, matrix).intersect(clip)
        if matrix.b.zero? && matrix.c.zero? && borders.all?(&:zero?) && color[3] == 1 &&
            radii.all?(&:zero?) && gradient[0].zero? &&
            [bounds.x, bounds.y, bounds.width, bounds.height].all? { |value| value == value.to_i }
          fill_rect(bounds, *color.first(3))
          return
        end
        gradient = gradient_parameters(gradient)
        if matrix == Transform.identity && borders.all?(&:zero?) && radii.all?(&:zero?) &&
            color[3] == 1 && secondary[3] == 1 && (1..2).cover?(gradient[0]) &&
            [x, y, width, height].all? { |value| value == value.to_i }
          fill_cached_gradient(bounds, x.to_i, y.to_i, width.to_i, height.to_i, color, secondary, gradient)
          return
        end
        ramp_data = scene.quad_texture(offset)&.data
        top, bottom = [bounds.y.floor, 0].max, [bounds.bottom.ceil, @height].min
        left, right = [bounds.x.floor, 0].max, [bounds.right.ceil, @width].min
        a, b, c, d, tx, ty = matrix.inverse.to_a
        return if top >= bottom || left >= right
        limit = [width, height].min / 2.0
        solid = gradient[0].zero?
        full, inset = solid ? opaque_spans(left, right, a, b, c, tx, x, width, limit, radii, borders) : nil
        pixel_y = top
        while pixel_y < bottom
          span = nil
          if full
            row_y = d * (pixel_y + 0.5) + ty - y
            edge_y = [row_y, height - row_y].min
            span = edge_y >= full[2] ? full : (inset if edge_y >= inset[2])
          end
          pixel_x = left
          while pixel_x < right
            if span && pixel_x == span[0]
              fill_span(pixel_y, pixel_x, span[1], color)
              pixel_x = span[1]
              span = nil
              next
            end
            point_x, point_y = pixel_x + 0.5, pixel_y + 0.5
            local_x, local_y = a * point_x + c * point_y + tx - x, b * point_x + d * point_y + ty - y
            radius = local_y < height / 2.0 ? (local_x < width / 2.0 ? radii[0] : radii[1]) : (local_x < width / 2.0 ? radii[3] : radii[2])
            radius = radius.clamp(0, limit)
            quad_x = (local_x - width / 2.0).abs - width / 2.0 + radius
            quad_y = (local_y - height / 2.0).abs - height / 2.0 + radius
            distance = corner_distance(quad_x, quad_y) - radius
            coverage = (0.5 - distance).clamp(0, 1)
            if coverage.positive?
              fill = if solid
                color
              elsif ramp_data
                ramp_index = (secondary[0].to_i * 256 + (gradient_offset(gradient, local_x, local_y, width, height) * 255).round) * 4
                4.times.map { |index| ramp_data.getbyte(ramp_index + index) / 255.0 }.tap { |sample| sample[3] *= color[3] }
              else
                mix(color, secondary, gradient_offset(gradient, local_x, local_y, width, height))
              end
              edge = nearest_edge(local_x, local_y, width, height)
              border = borders[edge]
              dashed = values[39] == 1 && ((edge.odd? ? local_y : local_x) % 6) >= 3
              fill = border_color if border.positive? && distance >= -border && !dashed
              blend(pixel_x, pixel_y, fill[0], fill[1], fill[2], fill[3] * coverage)
            end
            pixel_x += 1
          end
          pixel_y += 1
        end
      end

      # Pixel columns that a solid quad covers completely and without its border:
      # [first, last, minimum distance to the top and bottom edges], once for rows
      # clear of the corners and once for rows beside them. Nil when nothing qualifies.
      def opaque_spans(left, right, a, b, c, tx, x, width, limit, radii, borders)
        return unless b.zero? && c.zero? && a.positive?
        margin = [0.5, *borders].max + 0.001
        corner = [radii.max.clamp(0, limit), margin].max + 0.001
        columns = (left...right)
        spans = [margin, corner].map do |edge|
          first = columns.bsearch { |column| a * (column + 0.5) + tx - x >= edge }
          last = columns.bsearch { |column| width - (a * (column + 0.5) + tx - x) < edge } || right
          [first, last, edge == margin ? corner : margin] if first && last > first
        end
        [spans[0] || [right, right, Float::INFINITY], spans[1] || [right, right, Float::INFINITY]] if spans.any?
      end

      def corner_distance(x, y)
        across, down = x > 0 ? x : 0, y > 0 ? y : 0
        inside = x > y ? x : y
        Math.sqrt(across**2 + down**2) + (inside < 0 ? inside : 0)
      end

      # Edges are numbered top, right, bottom, left; the first wins a tie.
      def nearest_edge(x, y, width, height)
        edge, distance = 0, y
        edge, distance = 1, width - x if width - x < distance
        edge, distance = 2, height - y if height - y < distance
        x < distance ? 3 : edge
      end

      def fill_span(y, left, right, color)
        red, green, blue, alpha = color
        if alpha >= 1
          bytes = [red, green, blue, 1].map { |value| (value.clamp(0, 1) * 255).round }.pack("C4") * (right - left)
          @pixels[(y * @width + left) * 4, bytes.bytesize] = bytes
        else
          # Backgrounds repeat, so blend once per run of equal destination pixels.
          before = after = nil
          offset, finish = (y * @width + left) * 4, (y * @width + right) * 4
          while offset < finish
            pixel = @pixels.byteslice(offset, 4)
            if pixel == before
              @pixels[offset, 4] = after
            else
              blend(offset / 4 % @width, y, red, green, blue, alpha)
              before, after = pixel, @pixels.byteslice(offset, 4)
            end
            offset += 4
          end
        end
      end

      def draw_shadow(values, clip)
        x, y, width, height = values.first(4)
        color, radii = values[4, 4], values[12, 4]
        blur, spread, inset = values[30], values[38], values[39] == 1
        return if inset && blur.zero? && spread.zero?
        matrix = pixel_transform(values[32, 6])
        a, b, c, d, tx, ty = matrix.inverse.to_a
        bounds = transformed_bounds(x, y, width, height, matrix).intersect(clip)
        margin = inset ? 0 : spread + blur * 3 + 1
        origin_x, origin_y = x + margin, y + margin
        content_width, content_height = width - margin * 2, height - margin * 2
        top, bottom = [bounds.y.floor, 0].max, [bounds.bottom.ceil, @height].min
        left, right = [bounds.x.floor, 0].max, [bounds.right.ceil, @width].min
        limit = [content_width, content_height].min / 2.0
        red, green, blue, alpha = color
        return if left >= right
        # The rows above and below the center of an upright shadow mirror each other. Compute their coverage once,
        # and copy the blended pixels when the rows also had the same background.
        upright = b.zero? && c.zero?
        rows = {}
        (top...bottom).each do |pixel_y|
          center_y = d * (pixel_y + 0.5) + ty - origin_y - content_height / 2.0
          key = upright ? [center_y.abs, center_y.negative? ? radii[0, 2] : radii[2, 2].reverse] : pixel_y
          offset, bytes = (pixel_y * @width + left) * 4, (right - left) * 4
          background = @pixels.byteslice(offset, bytes)
          coverages, before, after = rows[key]
          next @pixels[offset, bytes] = after if after && background == before

          coverages ||= begin
            # Pixels along a straight edge share one distance, so keep the last coverage.
            distance = coverage = nil
            (left...right).map do |pixel_x|
              point_x, point_y = pixel_x + 0.5, pixel_y + 0.5
              local_x, local_y = a * point_x + c * point_y + tx - origin_x, b * point_x + d * point_y + ty - origin_y
              radius = local_y < content_height / 2.0 ? (local_x < content_width / 2.0 ? radii[0] : radii[1]) : (local_x < content_width / 2.0 ? radii[3] : radii[2])
              radius = radius.clamp(0, limit)
              qx = (local_x - content_width / 2.0).abs - content_width / 2.0 + radius
              qy = (local_y - content_height / 2.0).abs - content_height / 2.0 + radius
              previous, distance = distance, Math.hypot(qx > 0 ? qx : 0, qy > 0 ? qy : 0) + [qx > qy ? qx : qy, 0].min - radius
              distance == previous ? coverage : coverage = shadow_coverage(distance, blur, spread, inset)
            end
          end
          coverages.each_with_index { |value, index| blend(left + index, pixel_y, red, green, blue, alpha * value) if value.positive? }
          rows[key] = [coverages, background, @pixels.byteslice(offset, bytes)] if upright
        end
      end

      def shadow_coverage(distance, blur, spread, inset)
        if inset
          inside = (0.5 - distance).clamp(0, 1)
          inside * (blur.zero? ? (distance + spread + 0.5).clamp(0, 1) : (0.5 + 0.5 * erf_approx((distance + spread) / (blur * Math.sqrt(2)))))
        else
          blur.zero? ? (0.5 - distance + spread).clamp(0, 1) : (0.5 - 0.5 * erf_approx((distance - spread) / (blur * Math.sqrt(2))))
        end
      end

      def erf_approx(value)
        sign = value.negative? ? -1 : 1
        square = value * value
        sign * Math.sqrt(1 - Math.exp(-square * (4.0 / Math::PI + 0.147 * square) / (1 + 0.147 * square)))
      end

      def fill_rect(bounds, red, green, blue)
        left, right = [bounds.x.to_i, 0].max, [bounds.right.to_i, @width].min
        top, bottom = [bounds.y.to_i, 0].max, [bounds.bottom.to_i, @height].min
        return if left >= right || top >= bottom
        row = [red, green, blue, 1].map { |value| (value.clamp(0, 1) * 255).round }.pack("C4") * (right - left)
        (top...bottom).each { |pixel_y| @pixels[pixel_y * @width * 4 + left * 4, row.bytesize] = row }
      end

      def fill_cached_gradient(bounds, x, y, width, height, color, secondary, gradient)
        return if width <= 0 || height <= 0
        @gradient_cache.clear if @gradient_cache.length >= 256
        key = [width, height, color, secondary, gradient]
        tile = @gradient_cache[key] ||= gradient_tile(width, height, color, secondary, gradient)
        left, right = [bounds.x.ceil, 0].max, [bounds.right.floor, @width].min
        top, bottom = [bounds.y.ceil, 0].max, [bounds.bottom.floor, @height].min
        return if left >= right || top >= bottom
        bytes = (right - left) * 4
        (top...bottom).each do |pixel_y|
          source = ((pixel_y - y) * width + left - x) * 4
          @pixels[pixel_y * @width * 4 + left * 4, bytes] = tile.byteslice(source, bytes)
        end
      end

      def gradient_tile(width, height, left, right, gradient)
        kind, first, scale, cosine, sine, center_x, center_y, radius = gradient
        starts = left.first(3).map { |value| value * 255 }
        deltas = 3.times.map { |index| (right[index] - left[index]) * 255 }
        bytes = String.new(capacity: width * height * 4, encoding: Encoding::BINARY)
        height.times do |pixel_y|
          ny = (pixel_y + 0.5) / height
          width.times do |pixel_x|
            nx = (pixel_x + 0.5) / width
            raw = kind == 1 ? (nx - 0.5) * cosine + (ny - 0.5) * sine + 0.5 : Math.hypot(nx - center_x, ny - center_y) / radius
            amount = ((raw - first) * scale).clamp(0, 1)
            bytes << (starts[0] + deltas[0] * amount).round.clamp(0, 255)
            bytes << (starts[1] + deltas[1] * amount).round.clamp(0, 255)
            bytes << (starts[2] + deltas[2] * amount).round.clamp(0, 255)
            bytes << 255
          end
        end
        bytes.freeze
      end

      def draw_sprite(scene, offset, clip)
        x, y, width, height, red, green, blue, alpha, id, source_x, source_y, source_width, source_height = scene.sprite_data.slice(offset, Scene::SPRITE_STRIDE)
        return if width <= 0 || height <= 0
        texture = scene.textures.fetch(id)
        matrix = pixel_transform(scene.sprite_transform(offset))
        a, b, c, d, tx, ty = matrix.inverse.to_a
        bounds = transformed_bounds(x, y, width, height, matrix).intersect(clip)
        data, stride, mask = texture.data, texture.width, texture.format == :r8
        columns = ([bounds.x.ceil, 0].max...[bounds.right.ceil, @width].min)
        # Without rotation or skew, a column maps to the same texel on every row.
        texels = columns.map { |pixel_x| texel(a * (pixel_x + 0.5) + tx, x, width, source_x, source_width, stride) } if b.zero? && c.zero?
        ([bounds.y.ceil, 0].max...[bounds.bottom.ceil, @height].min).each do |pixel_y|
          if texels
            texture_y = texel(d * (pixel_y + 0.5) + ty, y, height, source_y, source_height, texture.height)
            next unless texture_y
            next blend_mask(data, texture_y * stride, texels, columns.begin, pixel_y, red, green, blue, alpha) if mask
          end
          columns.each_with_index do |pixel_x, column|
            if texels
              texture_x = texels[column]
            else
              point_x, point_y = pixel_x + 0.5, pixel_y + 0.5
              texture_x = texel(a * point_x + c * point_y + tx, x, width, source_x, source_width, stride)
              texture_y = texel(b * point_x + d * point_y + ty, y, height, source_y, source_height, texture.height)
            end
            next unless texture_x && texture_y
            index = texture_y * stride + texture_x
            if mask
              value = data.getbyte(index)
              blend(pixel_x, pixel_y, red, green, blue, alpha * value / 255.0) unless value.zero?
            else
              pixel = index * 4
              value = data.getbyte(pixel + 3)
              next if value.zero?
              blend(pixel_x, pixel_y, red * data.getbyte(pixel) / 255.0,
                green * data.getbyte(pixel + 1) / 255.0,
                blue * data.getbyte(pixel + 2) / 255.0,
                alpha * value / 255.0)
            end
          end
        end
      end

      # Texture coordinate for a sprite-space position, or nil outside the sprite.
      def texel(position, origin, size, source, source_size, limit)
        return unless position >= origin && position < origin + size
        (source + (position - origin) * source_size / size).floor.clamp(0, limit - 1)
      end

      def draw_triangle(data, offset, clip)
        x0, y0, x1, y1, x2, y2, red, green, blue, alpha, *transform = data.slice(offset, 16)
        matrix = pixel_transform(transform)
        x0, y0, x1, y1, x2, y2 = [[x0, y0], [x1, y1], [x2, y2]].flat_map do |x, y|
          point = matrix.apply(Point.new(x, y))
          [point.x, point.y]
        end
        area = (x1 - x0) * (y2 - y0) - (y1 - y0) * (x2 - x0)
        return if area.zero?
        bounds = Bounds.new([x0, x1, x2].min, [y0, y1, y2].min,
          [x0, x1, x2].max - [x0, x1, x2].min,
          [y0, y1, y2].max - [y0, y1, y2].min).intersect(clip)
        (bounds.y.floor...bounds.bottom.ceil).each do |pixel_y|
          (bounds.x.floor...bounds.right.ceil).each do |pixel_x|
            x, y = pixel_x + 0.5, pixel_y + 0.5
            u = ((x1 - x) * (y2 - y) - (y1 - y) * (x2 - x)) / area.to_f
            v = ((x2 - x) * (y0 - y) - (y2 - y) * (x0 - x)) / area.to_f
            blend(pixel_x, pixel_y, red, green, blue, alpha) if u >= 0 && v >= 0 && u + v <= 1
          end
        end
      end

      # One row of a mask, such as a glyph: #blend for each pixel, without a call for those over an opaque one.
      def blend_mask(data, row, texels, x, y, red, green, blue, opacity)
        pixels = @pixels
        index = (y * @width + x) * 4 - 4
        column = -1
        length = texels.length
        while (column += 1) < length
          index += 4
          texel = texels[column] or next
          value = data.getbyte(row + texel)
          next if value.zero?
          alpha = opacity * value / 255.0
          next blend(x + column, y, red, green, blue, alpha) if alpha <= 0 || pixels.getbyte(index + 3) != 255

          alpha = 1 if alpha > 1
          remaining = 1 - alpha
          result = red * alpha + pixels.getbyte(index) / 255.0 * remaining
          pixels.setbyte(index, result <= 0 ? 0 : result >= 1 ? 255 : (result * 255).round)
          result = green * alpha + pixels.getbyte(index + 1) / 255.0 * remaining
          pixels.setbyte(index + 1, result <= 0 ? 0 : result >= 1 ? 255 : (result * 255).round)
          result = blue * alpha + pixels.getbyte(index + 2) / 255.0 * remaining
          pixels.setbyte(index + 2, result <= 0 ? 0 : result >= 1 ? 255 : (result * 255).round)
        end
      end

      def blend(x, y, red, green, blue, alpha)
        return if alpha <= 0
        index = (y * @width + x) * 4
        alpha = 1 if alpha > 1
        destination_alpha = @pixels.getbyte(index + 3) / 255.0
        combined_alpha = alpha + destination_alpha * (1 - alpha)
        remaining = 1 - alpha
        red = (red * alpha + @pixels.getbyte(index) / 255.0 * destination_alpha * remaining) / combined_alpha
        green = (green * alpha + @pixels.getbyte(index + 1) / 255.0 * destination_alpha * remaining) / combined_alpha
        blue = (blue * alpha + @pixels.getbyte(index + 2) / 255.0 * destination_alpha * remaining) / combined_alpha
        @pixels.setbyte(index, red <= 0 ? 0 : red >= 1 ? 255 : (red * 255).round)
        @pixels.setbyte(index + 1, green <= 0 ? 0 : green >= 1 ? 255 : (green * 255).round)
        @pixels.setbyte(index + 2, blue <= 0 ? 0 : blue >= 1 ? 255 : (blue * 255).round)
        @pixels.setbyte(index + 3, (combined_alpha * 255).round)
      end

      def transformed_bounds(x, y, width, height, matrix)
        a, b, c, d, tx, ty = matrix.to_a
        far_x, far_y = x + width, y + height
        left, right = [a * x + c * y + tx, a * far_x + c * y + tx, a * x + c * far_y + tx, a * far_x + c * far_y + tx].minmax
        top, bottom = [b * x + d * y + ty, b * far_x + d * y + ty, b * x + d * far_y + ty, b * far_x + d * far_y + ty].minmax
        Bounds.new(left, top, right - left, bottom - top)
      end

      def pixel_transform(values)
        matrix = values.is_a?(Transform) ? values : Transform.new(*values)
        @scale_factor == 1 ? matrix : @pixel_transform.compose(matrix)
      end

      def pixel_clip(bounds)
        return bounds if @scale_factor == 1
        Bounds.new(bounds.x * @scale_factor, bounds.y * @scale_factor,
          bounds.width * @scale_factor, bounds.height * @scale_factor)
      end

      def gradient_parameters(values)
        kind, first, last, angle, center_x, center_y, radius = values
        radians = angle * Math::PI / 180
        [kind, first, 1.0 / [last - first, Float::EPSILON].max, Math.cos(radians), Math.sin(radians), center_x, center_y, radius]
      end

      def gradient_offset(gradient, x, y, width, height)
        kind, first, scale, cosine, sine, center_x, center_y, radius = gradient
        nx, ny = x / width, y / height
        raw = case kind
        when 1, 4 then (nx - 0.5) * cosine + (ny - 0.5) * sine + 0.5
        when 2, 5 then Math.hypot(nx - center_x, ny - center_y) / radius
        else ((Math.atan2(ny - center_y, nx - center_x) - Math.atan2(sine, cosine)) / (2 * Math::PI)) % 1
        end
        ((raw - first) * scale).clamp(0, 1)
      end

      def mix(left, right, amount)
        4.times.map { |index| left[index] + (right[index] - left[index]) * amount }
      end
    end
  end
end
