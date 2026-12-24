# frozen_string_literal: true

require "rexml/document"

module Zaniah
  # Static vector icons. No scripting, external resources, or browser engine.
  class SVG < Element
    IDENTITY = [1, 0, 0, 1, 0, 0].freeze
    RASTER_PIXELS = 1_048_576
    DEFAULTS = {"fill" => "black", "stroke" => "none", "stroke-width" => "1",
      "fill-rule" => "nonzero", "fill-opacity" => "1", "stroke-opacity" => "1",
      "stroke-linecap" => "butt", "stroke-linejoin" => "miter", "stroke-miterlimit" => "4"}.freeze
    PRESENTATION = (DEFAULTS.keys + %w[color opacity display visibility clip-path clip-rule
      stroke-dasharray stroke-dashoffset mask mask-type stop-color stop-opacity]).freeze
    ELEMENTS = %w[svg g path rect circle ellipse line polyline polygon defs use clipPath mask
      linearGradient radialGradient stop title desc metadata].freeze
    attr_reader :width, :height, :view_box

    def self.parse(source, **options) = new(source, **options)
    def self.open(path, **options) = new(File.binread(path), **options)

    def initialize(source, color: "#000")
      super()
      require "alhena"
      raise ArgumentError, "SVG exceeds 2 MiB" if source.bytesize > 2 * 1024 * 1024
      raise ArgumentError, "SVG document types and entities are forbidden" if source.match?(/<!\s*(?:DOCTYPE|ENTITY)/i)
      @root = REXML::Document.new(source).root
      raise ArgumentError, "expected an SVG root" unless @root&.name == "svg"
      @ids, @paths, @textures, @color = {}, {}, {}, color
      validate(@root, 0, [0])
      @view_box = numbers(@root.attributes["viewBox"]) if @root.attributes["viewBox"]
      if @view_box && (@view_box.length != 4 || !@view_box[2].positive? || !@view_box[3].positive?)
        raise ArgumentError, "viewBox must contain x y width height with positive dimensions"
      end
      @width = length(@root.attributes["width"], @view_box ? @view_box[2] : 300, percentage: true)
      @height = length(@root.attributes["height"], @view_box ? @view_box[3] : 150, percentage: true)
      raise ArgumentError, "SVG dimensions must be positive" unless @width.positive? && @height.positive?
      @view_box ||= [0, 0, @width, @height]
    rescue REXML::ParseException => error
      raise ArgumentError, "invalid SVG: #{error.message.lines.first}"
    end

    def request_layout(_cx)
      @layout_node = Layout::Node.new(style: @style, measure: ->(_w, _h) { [@width, @height] })
    end

    def paint(bounds, _state, _pre, cx)
      return if bounds.width <= 0 || bounds.height <= 0
      captured = cx.scene.vector_sink && record_paths(cx.scene, bounds)
      scale = cx.window.respond_to?(:scale_factor) ? cx.window.scale_factor : 1
      width, height = (bounds.width * scale).ceil, (bounds.height * scale).ceil
      if width * height > RASTER_PIXELS
        # A larger drawing is stretched, because raising here would end the window.
        fit = Math.sqrt(RASTER_PIXELS.fdiv(width * height))
        width, height = [width, height].map { |side| (side * fit).floor.clamp(1, RASTER_PIXELS) }
      end
      raster = texture(width: width, height: height)
      if captured
        cx.scene.without_vector_recording { cx.scene.sprite(bounds.x, bounds.y, bounds.width, bounds.height, texture: raster) }
      else
        cx.scene.sprite(bounds.x, bounds.y, bounds.width, bounds.height, texture: raster)
      end
    end

    def texture(width: @width.ceil, height: @height.ceil, color: @color)
      unless width.is_a?(Integer) && height.is_a?(Integer) && width.positive? && height.positive? && width * height <= RASTER_PIXELS
        raise ArgumentError, "SVG raster dimensions must be positive and at most 1 megapixel"
      end
      key = [width, height, color]
      return @textures[key] if @textures.key?(key)
      pixels = "\0".b * (width * height * 4)
      render(@root, pixels, viewport(width, height), DEFAULTS.merge("color" => color), width, height, [])
      @textures.shift if @textures.length >= 8
      @textures[key] = GPU::Texture.new(width, height, data: pixels)
    end

    def self.rasterize_outline(outline, stroke_width: nil, stroke_cap: :round,
      stroke_join: :round, stroke_miter: 4, fill_rule: :nonzero, transform: nil)
      require "alhena"
      renderer = allocate
      if stroke_width
        stroke_width = Float(stroke_width)
        raise ArgumentError, "stroke width must be positive" unless stroke_width.positive? && stroke_width.finite?
        style = DEFAULTS.merge("stroke-linecap" => stroke_cap.to_s,
          "stroke-linejoin" => stroke_join.to_s, "stroke-miterlimit" => stroke_miter.to_s)
        tolerance = renderer.send(:curve_tolerance, transform ? transform.to_a : IDENTITY)
        outline = renderer.send(:stroke, outline, stroke_width, style, tolerance)
      end
      outline = outline.transform(transform.to_a) if transform
      return [Bounds.new(0, 0, 0, 0), nil] if outline.empty?
      left, top, right, bottom = outline.bounds
      left, top, right, bottom = left.floor, top.floor, right.ceil, bottom.ceil
      width, height = right - left, bottom - top
      return [Bounds.new(left, top, width, height), nil] unless width.positive? && height.positive?
      translated = outline.transform([1, 0, 0, 1, -left, -top])
      coverage = renderer.send(:mask, translated, width, height, fill_rule.to_s)
      [Bounds.new(left, top, width, height), GPU::Texture.new(width, height, format: :r8, data: coverage)]
    end

    private

    def record_paths(scene, bounds)
      matrix = multiply([1, 0, 0, 1, bounds.x, bounds.y], viewport(bounds.width, bounds.height))
      paths = []
      return false unless collect_paths(@root, matrix, DEFAULTS.merge("color" => @color), paths)
      paths.each do |outline, fill, stroke, thickness, rule, cap, join, miter, local_transform|
        scene.record_vector(Vector::Path, outline: outline, fill: fill, stroke: stroke,
          stroke_width: thickness, fill_rule: rule, stroke_cap: cap, stroke_join: join,
          stroke_miter: miter, transform: scene.current_transform.compose(Transform.new(*local_transform)))
      end
      true
    end

    def collect_paths(element, matrix, inherited, paths)
      return true if %w[title desc metadata defs clipPath mask linearGradient radialGradient stop].include?(element.name)
      return false if element.name == "use"
      style = properties(element, inherited)
      return true if style["display"] == "none" || style["visibility"] == "hidden"
      return false if style["clip-path"] && style["clip-path"] != "none"
      return false if style["mask"] && style["mask"] != "none"
      return false if style["stroke-dasharray"] && style["stroke-dasharray"] != "none"
      return false if number(style.fetch("opacity", "1")) != 1
      matrix = multiply(matrix, transform(element.attributes["transform"]))
      if (outline = @paths[element])
        rule = style["fill-rule"]
        return false unless %w[nonzero evenodd].include?(rule)
        return false if [style["fill"], style["stroke"]].any? { |value| value&.start_with?("url(") }
        fill = vector_color(style["fill"], style["color"], style["fill-opacity"])
        stroke = vector_color(style["stroke"], style["color"], style["stroke-opacity"])
        thickness = stroke ? length(style["stroke-width"]) : 0
        raise ArgumentError, "negative SVG stroke width" if thickness.negative?
        stroke = nil if thickness.zero?
        cap, join = style.values_at("stroke-linecap", "stroke-linejoin")
        miter = number(style["stroke-miterlimit"])
        return false if stroke && (!%w[butt round square].include?(cap) || !%w[miter round bevel].include?(join) || miter < 1)
        paths << [outline, fill, stroke, thickness, rule.to_sym, cap.to_sym, join.to_sym, miter, matrix] if !outline.empty? && (fill || stroke)
      else
        element.elements.each { |child| return false unless collect_paths(child, matrix, style, paths) }
      end
      true
    end

    def vector_color(value, current, opacity)
      return if value == "none"
      rgba = color(value, current).map { |channel| channel / 255.0 }
      Color.parse(rgba).opacity(number(opacity).clamp(0, 1))
    end

    def validate(element, depth, count)
      count[0] += 1
      raise ArgumentError, "SVG tree is too complex" if depth > 64 || count[0] > 10_000
      raise ArgumentError, "unsupported SVG element #{element.name}" unless ELEMENTS.include?(element.name)
      raise ArgumentError, "nested SVG viewports are not supported" if depth.positive? && element.name == "svg"
      %w[filter marker-start marker-mid marker-end].each do |attribute|
        raise ArgumentError, "unsupported SVG attribute #{attribute}" if element.attributes[attribute]
      end
      @ids[element.attributes["id"]] = element if element.attributes["id"]
      @paths[element] = geometry(element) if %w[path rect circle ellipse line polyline polygon].include?(element.name)
      element.elements.each { |child| validate(child, depth + 1, count) }
    end

    def number(value)
      text = value.to_s.strip
      raise ArgumentError, "invalid SVG number #{value.inspect}" unless text.match?(/\A#{Path::NUMBER}\z/)
      result = Float(text)
      raise ArgumentError, "SVG number out of range" unless result.finite? && result.abs <= 1e9
      result
    end

    def numbers(value)
      scanner, result = StringScanner.new(value.to_s), []
      until scanner.eos?
        scanner.skip(/[\s,]*/)
        break if scanner.eos?
        token = scanner.scan(Path::NUMBER)
        raise ArgumentError, "invalid SVG number list" unless token
        result << number(token)
      end
      result
    end

    def length(value, fallback = 0, percentage: false)
      return fallback unless value
      text = value.to_s.strip
      if text.end_with?("%")
        raise ArgumentError, "percentage SVG geometry is not supported" unless percentage
        return number(text.delete_suffix("%")) * fallback / 100
      end
      number(text.delete_suffix("px"))
    end

    def geometry(element)
      attr = element.attributes
      get = ->(key, fallback = 0) { length(attr[key], fallback) }
      case element.name
      when "path" then Path.parse(attr["d"].to_s)
      when "line" then Alhena::Outline.new.move_to(get.call("x1"), get.call("y1")).line_to(get.call("x2"), get.call("y2"))
      when "polyline", "polygon"
        points = numbers(attr["points"])
        raise ArgumentError, "polygon needs coordinate pairs" if points.length.odd?
        outline = Alhena::Outline.new
        points.each_slice(2).with_index { |point, i| outline.public_send(i.zero? ? :move_to : :line_to, *point) }
        outline.close if element.name == "polygon" && !outline.empty?
        outline
      when "circle", "ellipse"
        cx, cy = get.call("cx"), get.call("cy")
        rx, ry = element.name == "circle" ? [get.call("r")] * 2 : [get.call("rx"), get.call("ry")]
        raise ArgumentError, "negative ellipse radius" if rx.negative? || ry.negative?
        return Alhena::Outline.new if rx.zero? || ry.zero?
        Path.parse("M#{cx + rx} #{cy} A#{rx} #{ry} 0 1 1 #{cx - rx} #{cy} A#{rx} #{ry} 0 1 1 #{cx + rx} #{cy}Z")
      when "rect"
        x, y, w, h = get.call("x"), get.call("y"), get.call("width"), get.call("height")
        raise ArgumentError, "negative rectangle size" if w.negative? || h.negative?
        return Alhena::Outline.new if w.zero? || h.zero?
        rx, ry = get.call("rx", get.call("ry")), get.call("ry", get.call("rx"))
        raise ArgumentError, "negative rectangle radius" if rx.negative? || ry.negative?
        rx, ry = [rx, w / 2].min, [ry, h / 2].min
        if rx.zero? || ry.zero?
          Alhena::Outline.new.move_to(x, y).line_to(x + w, y).line_to(x + w, y + h).line_to(x, y + h).close
        else
          Path.parse("M#{x + rx} #{y}H#{x + w - rx}A#{rx} #{ry} 0 0 1 #{x + w} #{y + ry}V#{y + h - ry}A#{rx} #{ry} 0 0 1 #{x + w - rx} #{y + h}H#{x + rx}A#{rx} #{ry} 0 0 1 #{x} #{y + h - ry}V#{y + ry}A#{rx} #{ry} 0 0 1 #{x + rx} #{y}Z")
        end
      end
    end

    def multiply(left, right)
      a, b, c, d, e, f = left
      g, h, i, j, k, l = right
      [a * g + c * h, b * g + d * h, a * i + c * j, b * i + d * j, a * k + c * l + e, b * k + d * l + f]
    end

    def transform(source)
      scanner, matrix = StringScanner.new(source.to_s), IDENTITY
      until scanner.eos?
        scanner.skip(/[\s,]*/)
        break if scanner.eos?
        name = scanner.scan(/[a-zA-Z]+/)
        scanner.skip(/\s*/)
        raise ArgumentError, "invalid SVG transform" unless name && scanner.scan(/\(/)
        values = scanner.scan(/[^)]*/)
        raise ArgumentError, "unclosed SVG transform" unless scanner.scan(/\)/)
        values = numbers(values)
        operation = case name
        when "matrix" then values if values.length == 6
        when "translate" then [1, 0, 0, 1, values[0], values.fetch(1, 0)] if (1..2).cover?(values.length)
        when "scale" then [values[0], 0, 0, values.fetch(1, values[0]), 0, 0] if (1..2).cover?(values.length)
        when "rotate"
          if [1, 3].include?(values.length)
            angle = values[0] * Math::PI / 180
            rotation = [Math.cos(angle), Math.sin(angle), -Math.sin(angle), Math.cos(angle), 0, 0]
            values.length == 1 ? rotation : multiply(multiply([1, 0, 0, 1, values[1], values[2]], rotation), [1, 0, 0, 1, -values[1], -values[2]])
          end
        when "skewX", "skewY"
          if values.length == 1
            tangent = Math.tan(values[0] * Math::PI / 180)
            name == "skewX" ? [1, 0, tangent, 1, 0, 0] : [1, tangent, 0, 1, 0, 0]
          end
        end
        raise ArgumentError, "invalid SVG transform #{name}" unless operation && operation.all?(&:finite?)
        matrix = multiply(matrix, operation)
      end
      matrix
    end

    def viewport(width, height)
      x, y, w, h = @view_box
      sx, sy = width.to_f / w, height.to_f / h
      alignment, mode = (@root.attributes["preserveAspectRatio"] || "xMidYMid meet").split
      return [sx, 0, 0, sy, -x * sx, -y * sy] if alignment == "none"
      raise ArgumentError, "invalid preserveAspectRatio" unless alignment.match?(/\Ax(Min|Mid|Max)Y(Min|Mid|Max)\z/) && [nil, "meet", "slice"].include?(mode)
      scale = mode == "slice" ? [sx, sy].max : [sx, sy].min
      ax = alignment.include?("xMin") ? 0 : (alignment.include?("xMax") ? 1 : 0.5)
      ay = alignment.include?("YMin") ? 0 : (alignment.include?("YMax") ? 1 : 0.5)
      [scale, 0, 0, scale, (width - w * scale) * ax - x * scale, (height - h * scale) * ay - y * scale]
    end

    def properties(element, inherited)
      style = inherited.reject { |key, _| %w[opacity clip-path mask display].include?(key) }
      PRESENTATION.each { |key| style[key] = element.attributes[key] if element.attributes[key] }
      element.attributes["style"].to_s.split(";").each do |declaration|
        key, value = declaration.split(":", 2).map(&:strip)
        next unless key && value
        raise ArgumentError, "unsupported SVG style #{key}" unless PRESENTATION.include?(key)
        style[key] = value
      end
      style.each { |key, value| style[key] = inherited.fetch(key, DEFAULTS[key]) if value == "inherit" }
      style
    end

    def render(element, pixels, matrix, inherited, width, height, references, definition: false)
      return if %w[title desc metadata linearGradient radialGradient stop].include?(element.name)
      return if %w[defs clipPath mask].include?(element.name) && !definition
      style = properties(element, inherited)
      return if style["display"] == "none"
      matrix = multiply(matrix, transform(element.attributes["transform"]))
      opacity = number(style.fetch("opacity", "1")).clamp(0, 1)
      isolated = opacity < 1 || style["clip-path"] || style["mask"]
      target = isolated ? "\0".b * pixels.bytesize : pixels
      if element.name == "use"
        href = element.attributes["href"] || element.attributes["xlink:href"]
        raise ArgumentError, "SVG use must reference a local id" unless href&.start_with?("#")
        raise ArgumentError, "cyclic SVG use" if references.include?(href) || references.length >= 32
        referenced = @ids.fetch(href.delete_prefix("#")) { raise ArgumentError, "unknown SVG reference #{href}" }
        shifted = multiply(matrix, [1, 0, 0, 1, length(element.attributes["x"]), length(element.attributes["y"])])
        render(referenced, target, shifted, style, width, height, references + [href], definition: true)
      elsif (outline = @paths[element]) && style["visibility"] != "hidden"
        unless style["fill"] == "none" || outline.empty?
          coverage = mask(outline.transform(matrix), width, height, style["fill-rule"])
          paint_svg_fill(target, coverage, style["fill"], style["color"], number(style["fill-opacity"]).clamp(0, 1), outline, matrix, width, height)
        end
        unless style["stroke"] == "none" || outline.empty?
          thickness = length(style["stroke-width"])
          raise ArgumentError, "negative SVG stroke width" if thickness.negative?
          if thickness.positive?
            tolerance = curve_tolerance(matrix)
            dashed = dashed_outline(outline, style, tolerance)
            stroked = stroke(dashed, thickness, style, tolerance).transform(matrix)
            coverage = mask(stroked, width, height, "nonzero")
            paint_svg_fill(target, coverage, style["stroke"], style["color"], number(style["stroke-opacity"]).clamp(0, 1), outline, matrix, width, height)
          end
        end
      else
        element.elements.each { |child| render(child, target, matrix, style, width, height, references) }
      end
      if isolated
        if style["clip-path"] && style["clip-path"] != "none"
          id = style["clip-path"][/\Aurl\(\s*#([^\s)]+)\s*\)\z/, 1]
          clipping = @ids[id]
          raise ArgumentError, "invalid SVG clipping reference" unless clipping&.name == "clipPath"
          raise ArgumentError, "cyclic SVG clip" if references.include?(id) || references.length >= 32
          clip = clip_mask(clipping, matrix, width, height, references + [id])
          (width * height).times { |i| target.setbyte(i * 4 + 3, (target.getbyte(i * 4 + 3) * clip.getbyte(i) / 255.0).round) }
        end
        if style["mask"] && style["mask"] != "none"
          id = style["mask"][/\Aurl\(\s*#([^\s)]+)\s*\)\z/, 1]
          masking = @ids[id]
          raise ArgumentError, "invalid SVG mask reference" unless masking&.name == "mask"
          raise ArgumentError, "cyclic SVG mask" if references.include?(id) || references.length >= 32
          layer = "\0".b * pixels.bytesize
          render(masking, layer, matrix, DEFAULTS.merge("color" => @color), width, height, references + [id], definition: true)
          type = masking.attributes["mask-type"] || "luminance"
          raise ArgumentError, "unsupported SVG mask type" unless %w[alpha luminance].include?(type)
          (width * height).times do |i|
            j = i * 4
            mask_alpha = layer.getbyte(j + 3)
            if type == "luminance"
              luminance = layer.getbyte(j) * 0.2126 + layer.getbyte(j + 1) * 0.7152 + layer.getbyte(j + 2) * 0.0722
              mask_alpha = (mask_alpha * luminance / 255).round
            end
            target.setbyte(j + 3, (target.getbyte(j + 3) * mask_alpha / 255.0).round)
          end
        end
        composite(pixels, target, opacity)
      end
    end

    def color(value, current)
      value = current if value == "currentColor"
      value = NAMES.fetch(value.downcase, value)
      if (match = value.match(/\Argba?\(([^)]+)\)\z/i))
        channels = match[1].split(/[\s,\/]+/)
        raise ArgumentError, "invalid SVG rgb color" unless (3..4).cover?(channels.length)
        rgba = channels.each_with_index.map { |channel, i| channel.end_with?("%") ? number(channel.delete_suffix("%")) / 100 : number(channel) / (i == 3 ? 1 : 255.0) }
        rgba << 1 if rgba.length == 3
        return rgba.map { |channel| (channel.clamp(0, 1) * 255).round }
      end
      Color.parse(value).to_a.map { |channel| (channel * 255).round }
    end

    def paint_mask(pixels, coverage, rgba, opacity)
      coverage.bytes.each_with_index do |alpha, index|
        next if alpha.zero?
        blend(pixels, index * 4, rgba[0], rgba[1], rgba[2], (alpha * rgba[3] * opacity / 255.0).round)
      end
    end

    def paint_svg_fill(pixels, coverage, value, current, opacity, outline, matrix, width, height)
      id = value[/\Aurl\(\s*#([^\s)]+)\s*\)\z/, 1]
      return paint_mask(pixels, coverage, color(value, current), opacity) unless id
      gradient = @ids[id]
      raise ArgumentError, "invalid SVG gradient reference" unless gradient && %w[linearGradient radialGradient].include?(gradient.name)
      chain = gradient_chain(gradient)
      attribute = ->(name) { chain.find { |item| item.attributes[name] }&.attributes&.[](name) }
      stops = gradient_stops(chain, current)
      units = attribute.call("gradientUnits") || "objectBoundingBox"
      raise ArgumentError, "unsupported SVG gradient units" unless %w[objectBoundingBox userSpaceOnUse].include?(units)
      spread = attribute.call("spreadMethod") || "pad"
      raise ArgumentError, "unsupported SVG gradient spread" unless %w[pad reflect repeat].include?(spread)
      if units == "objectBoundingBox"
        left, top, right, bottom = outline.bounds
        # A straight line has an empty box; unit scale keeps its gradient axis usable.
        box_width, box_height = [right - left, bottom - top].map { |size| size.zero? ? 1.0 : size }
        matrix = multiply(matrix, [box_width, 0, 0, box_height, left, top])
      end
      a, b, c, d, tx, ty = Transform.new(*multiply(matrix, transform(attribute.call("gradientTransform")))).inverse.to_a
      horizontal = ->(name, fallback) { gradient_coordinate(attribute.call(name), fallback, @view_box[0], @view_box[2], units) }
      vertical = ->(name, fallback) { gradient_coordinate(attribute.call(name), fallback, @view_box[1], @view_box[3], units) }
      linear = gradient.name == "linearGradient"
      if linear
        x1, y1 = horizontal.call("x1", 0), vertical.call("y1", 0)
        dx, dy = horizontal.call("x2", 1) - x1, vertical.call("y2", 0) - y1
        extent = [dx * dx + dy * dy, Float::EPSILON].max
      else
        cx, cy = horizontal.call("cx", 0.5), vertical.call("cy", 0.5)
        diagonal = Math.hypot(@view_box[2], @view_box[3]) / Math.sqrt(2)
        radius = gradient_coordinate(attribute.call("r"), 0.5, 0, diagonal, units)
        raise ArgumentError, "SVG gradient radius must be positive" unless radius.positive?
        fx = attribute.call("fx") ? horizontal.call("fx", 0.5) : cx
        fy = attribute.call("fy") ? vertical.call("fy", 0.5) : cy
        offset = Math.hypot(cx - fx, cy - fy)
        # A focal point outside the circle moves just inside its edge.
        fx, fy = [[fx, cx], [fy, cy]].map { |focal, center| center + (focal - center) * radius * 0.999 / offset } if offset >= radius
        ex, ey = cx - fx, cy - fy
        focal_area = radius * radius - ex * ex - ey * ey
      end
      coverage.each_byte.with_index do |alpha, index|
        next if alpha.zero?
        pixel_x, pixel_y = index % width + 0.5, index / width + 0.5
        x, y = a * pixel_x + c * pixel_y + tx, b * pixel_x + d * pixel_y + ty
        position = if linear
          ((x - x1) * dx + (y - y1) * dy) / extent
        else
          x, y = x - fx, y - fy
          along = x * ex + y * ey
          (Math.sqrt(along * along + focal_area * (x * x + y * y)) - along) / focal_area
        end
        position = case spread
        when "pad" then position.clamp(0, 1)
        when "repeat" then position % 1
        else 1 - (position % 2 - 1).abs
        end
        right_index = stops.bsearch_index { |stop| stop.first >= position } || stops.length - 1
        from, to = stops[[right_index - 1, 0].max], stops[right_index]
        amount = to[0] == from[0] ? 1 : ((position - from[0]) / (to[0] - from[0])).clamp(0, 1)
        red, green, blue, visible = from[1]
        to_red, to_green, to_blue, to_visible = to[1]
        visible = (visible + (to_visible - visible) * amount).round
        blend(pixels, index * 4, (red + (to_red - red) * amount).round, (green + (to_green - green) * amount).round,
          (blue + (to_blue - blue) * amount).round, (alpha * visible * opacity / 255.0).round)
      end
    end

    # The gradient followed by the gradients it inherits from through href.
    def gradient_chain(gradient)
      chain = [gradient]
      while (href = chain.last.attributes["href"] || chain.last.attributes["xlink:href"])
        template = href.start_with?("#") ? @ids[href.delete_prefix("#")] : nil
        raise ArgumentError, "invalid SVG gradient reference" unless template && %w[linearGradient radialGradient].include?(template.name)
        raise ArgumentError, "cyclic SVG gradient" if chain.length >= 32 || chain.any? { |item| item.equal?(template) }
        chain << template
      end
      chain
    end

    def gradient_stops(chain, current)
      elements = chain.map { |item| item.elements.to_a.reject { |child| %w[title desc metadata].include?(child.name) } }.find(&:any?)
      raise ArgumentError, "SVG gradient needs a stop" unless elements
      minimum = 0
      elements.map do |stop|
        raise ArgumentError, "invalid SVG gradient stop" unless stop.name == "stop"
        style = properties(stop, DEFAULTS.merge("color" => current, "stop-color" => "black", "stop-opacity" => "1"))
        minimum = unit_number(stop.attributes["offset"], 0).clamp(minimum, 1)
        [minimum, color(style["stop-color"], style["color"]).tap { |rgba| rgba[3] = (rgba[3] * number(style["stop-opacity"]).clamp(0, 1)).round }]
      end
    end

    def unit_number(value, fallback)
      return fallback unless value
      value.end_with?("%") ? number(value.delete_suffix("%")) / 100.0 : number(value)
    end

    def gradient_coordinate(value, fallback, origin, size, units)
      fraction = value.nil? ? fallback : value.end_with?("%") ? number(value.delete_suffix("%")) / 100.0 : nil
      return number(value) if fraction.nil?
      units == "userSpaceOnUse" ? origin + fraction * size : fraction
    end

    def composite(pixels, layer, opacity)
      (pixels.bytesize / 4).times do |index|
        offset = index * 4
        blend(pixels, offset, layer.getbyte(offset), layer.getbyte(offset + 1), layer.getbyte(offset + 2), (layer.getbyte(offset + 3) * opacity).round)
      end
    end

    def blend(pixels, offset, r, g, b, alpha)
      return if alpha.zero?
      previous = pixels.getbyte(offset + 3) * (255 - alpha) / 255.0
      result = alpha + previous
      pixels.setbyte(offset, ((r * alpha + pixels.getbyte(offset) * previous) / result).round)
      pixels.setbyte(offset + 1, ((g * alpha + pixels.getbyte(offset + 1) * previous) / result).round)
      pixels.setbyte(offset + 2, ((b * alpha + pixels.getbyte(offset + 2) * previous) / result).round)
      pixels.setbyte(offset + 3, result.round)
    end
  end

end

require_relative "svg/color_names"
require_relative "svg/path"
require_relative "svg/rasterizable"
Zaniah::SVG.include(Zaniah::SVG::Rasterizable)
