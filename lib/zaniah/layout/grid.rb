# frozen_string_literal: true

module Zaniah
  module Layout
    module GridLayout
      private

      def layout_grid_children(node, content, children)
        children = children.reject { |child| child.style[:display] == :none && hide(child, node.bounds.x, node.bounds.y) }
        items, columns, rows, column_gap, row_gap = grid_tracks(node, children, content.width, content.height)
        widths = grid_track_sizes(columns, content.width, column_gap)
        measure_grid_rows(items, rows, widths, column_gap, content.width, content.height)
        heights = grid_track_sizes(rows, content.height, row_gap)

        items.each do |item|
          column, row = item.values_at(:column, :row)
          height = heights.slice(row, item[:row_span]).sum + row_gap * (item[:row_span] - 1)
          x = content.x + widths.take(column).sum + column_gap * column
          y = content.y + heights.take(row).sum + row_gap * row
          layout(item[:node], x, y, item[:width], height, content.width, content.height)
        end
      end

      # The size a grid needs for its items. Without a definite width, fractional
      # columns shrink to their widest content, but automatic repetition fills the space.
      def grid_content_size(node, children, width, height, definite)
        items, columns, rows, column_gap, row_gap = grid_tracks(node, children, width, height, !definite)
        unless definite || Array(node.style[:grid_template_columns]).flatten.any?(AutoRepeat)
          width = [grid_extent(columns, width, column_gap), width].min
        end
        widths = grid_track_sizes(columns, width, column_gap)
        measure_grid_rows(items, rows, widths, column_gap, width, height)
        [width, grid_extent(rows, height, row_gap)]
      end

      # Tracks are [spec, intrinsic size] pairs.
      def grid_tracks(node, children, width, height, measure_all = false)
        column_gap = resolve_length(node.style[:column_gap] || node.style[:gap], width, 0)
        row_gap = resolve_length(node.style[:row_gap] || node.style[:gap], height, 0)
        columns, collapsible = grid_template_columns(node.style[:grid_template_columns], width, column_gap)
        parsed = children.map do |child|
          column, column_span = grid_placement(child.style[:grid_column])
          row, row_span = grid_placement(child.style[:grid_row])
          {node: child, column: column, column_span: column_span || 1, row: row, row_span: row_span || 1}
        end
        column_count = [columns.length, parsed.filter_map { |item| item[:column] && item[:column] + item[:column_span] }.max || 1].max
        columns += Array.new(column_count - columns.length, :auto)
        items = place_grid_items(parsed, column_count)
        columns = collapse_empty_columns(columns, items, collapsible) if collapsible
        rows = Array(node.style[:grid_template_rows]).flatten
        raise ArgumentError, "automatic repetition is only supported for grid columns" if rows.any?(AutoRepeat)
        rows += Array.new([(items.map { |item| item[:row] + item[:row_span] }.max || 1) - rows.length, 0].max, :auto)
        intrinsic = if measure_all || columns.any? { |spec| grid_intrinsic_track?(spec) }
          items.each { |item| item[:natural] = item_size(item[:node], width, height).first }
          grid_intrinsic(items, :natural, :column, :column_span, columns.length)
        end
        [items, columns.each_with_index.map { |spec, index| [spec, intrinsic ? intrinsic[index] : 0.0] },
          rows.map { |spec| [spec, 0.0] }, column_gap, row_gap]
      end

      # Expands automatic repetition, and returns the range of columns that collapse when empty.
      def grid_template_columns(template, width, gap)
        specs = Array(template).flatten
        return [[:auto], nil] if specs.empty?
        index = specs.index { |spec| spec.is_a?(AutoRepeat) }
        return [specs, nil] unless index
        repeated = specs[index]
        others = specs[0...index] + specs[index + 1..]
        raise ArgumentError, "a grid allows one automatic repetition" if others.any?(AutoRepeat)
        used = others.sum { |spec| grid_definite_size(spec, width) + gap }
        pattern = repeated.tracks.sum { |spec| [grid_definite_size(spec, width), 1].max + gap }
        count = width.finite? ? [((width + gap - used) / pattern + 1e-6).floor, 1].max : 1
        tracks = repeated.tracks * count
        [specs[0...index] + tracks + specs[index + 1..], (index...index + tracks.length if repeated.mode == :auto_fit)]
      end

      def grid_definite_size(spec, available)
        candidates = spec.is_a?(MinMax) ? [spec.min, spec.max] : [spec]
        sizes = candidates.filter_map do |value|
          resolve_length(value, available) unless value.is_a?(Length) && value.unit == :fr
        end
        raise ArgumentError, "tracks beside or inside an automatic repetition need a fixed minimum or maximum" if sizes.empty?
        sizes.max
      end

      def collapse_empty_columns(columns, items, collapsible)
        used = items.flat_map { |item| Array.new(item[:column_span]) { |index| item[:column] + index } }
        empty = collapsible.to_a - used
        items.each { |item| item[:column] -= empty.count { |index| index < item[:column] } }
        columns.reject.with_index { |_spec, index| empty.include?(index) }
      end

      def measure_grid_rows(items, rows, widths, column_gap, width, height)
        items.each do |item|
          item[:width] = widths.slice(item[:column], item[:column_span]).sum + column_gap * (item[:column_span] - 1)
          item[:height] = item_size(item[:node], width, height, item[:width]).last
        end
        grid_intrinsic(items, :height, :row, :row_span, rows.length).each_with_index { |size, index| rows[index][1] = size }
      end

      def grid_extent(tracks, available, gap)
        weights = tracks.map { |spec, _| grid_fraction(spec) }
        sizes = tracks.each_with_index.map do |(spec, intrinsic), index|
          minimum = grid_track_min(spec, available, intrinsic)
          weights[index].positive? ? [minimum, intrinsic].max : grid_track_limit(spec, available, intrinsic, minimum)
        end
        unit = sizes.each_index.map { |index| weights[index].positive? ? sizes[index] / weights[index] : 0 }.max
        sizes.each_index.sum { |index| weights[index].positive? ? unit * weights[index] : sizes[index] } + gap * (tracks.length - 1)
      end

      def grid_intrinsic_track?(spec)
        (spec.is_a?(MinMax) ? [spec.min, spec.max] : [spec]).any? { |value| value.nil? || value == :auto }
      end

      def grid_placement(value)
        case value
        when nil then [nil, nil]
        when Integer
          raise ArgumentError, "grid positions start at 1" unless value.positive?
          [value - 1, 1]
        when Range
          first, last = Integer(value.begin), Integer(value.end)
          last -= 1 if value.exclude_end?
          raise ArgumentError, "invalid grid range" unless first.positive? && last >= first
          [first - 1, last - first + 1]
        else raise ArgumentError, "grid placement must be an Integer or Range"
        end
      end

      def place_grid_items(items, columns)
        occupied = {}
        cursor = [0, 0]
        items.each_with_index.sort_by { |item, index| [item[:row] && item[:column] ? 0 : item[:row] || item[:column] ? 1 : 2, index] }.each do |item, _index|
          explicit = item[:row] || item[:column]
          row, column = next_grid_cell(occupied, columns, item, cursor)
          item[:row], item[:column] = row, column
          item[:row_span].times { |dy| item[:column_span].times { |dx| occupied[[row + dy, column + dx]] = true } }
          cursor = column + item[:column_span] >= columns ? [row + 1, 0] : [row, column + item[:column_span]] unless explicit
        end
        items
      end

      def next_grid_cell(occupied, columns, item, cursor)
        column_span, row_span = item.values_at(:column_span, :row_span)
        raise ArgumentError, "grid item span exceeds column count" if column_span > columns
        fixed_row, fixed_column = item.values_at(:row, :column)
        row = fixed_row || (fixed_column ? 0 : cursor[0])
        column = fixed_column || (fixed_row ? 0 : cursor[1])
        loop do
          fits = column + column_span <= columns && row_span.times.all? do |dy|
            column_span.times.none? { |dx| occupied[[row + dy, column + dx]] }
          end
          return [row, column] if fits
          raise ArgumentError, "grid row is already occupied" if fixed_row && fixed_column
          if fixed_column
            row += 1
          else
            column += 1
            row, column = [row + 1, 0] if column + column_span > columns
            raise ArgumentError, "grid row is already occupied" if fixed_row && row > fixed_row
          end
        end
      end

      def grid_intrinsic(items, size_key, start_key, span_key, count)
        values = Array.new(count, 0.0)
        items.each do |item|
          start, span = item.values_at(start_key, span_key)
          wanted = item[size_key]
          share = ([wanted - values.slice(start, span).sum, 0].max / span)
          span.times { |index| values[start + index] += share }
        end
        values
      end

      def grid_track_sizes(tracks, available, gap)
        total = [available - gap * [tracks.length - 1, 0].max, 0].max
        sizes = tracks.map { |spec, intrinsic| grid_track_min(spec, total, intrinsic) }
        limits = tracks.each_with_index.map { |(spec, intrinsic), index| grid_track_limit(spec, total, intrinsic, sizes[index]) }
        weights = tracks.map { |spec, _| grid_fraction(spec) }
        grow_grid_tracks(sizes, limits, total)
        active = weights.each_index.select { |index| weights[index].positive? }
        remaining = total - sizes.each_index.reject { |index| active.include?(index) }.sum { |index| sizes[index] }
        until active.empty?
          unit = remaining / active.sum { |index| weights[index] }
          constrained = active.select { |index| unit * weights[index] < sizes[index] }
          if constrained.empty?
            active.each { |index| sizes[index] = unit * weights[index] }
            break
          end
          constrained.each { |index| remaining -= sizes[index]; active.delete(index) }
        end
        sizes
      end

      # Shares free space among tracks that are still below the maximum of their minmax.
      def grow_grid_tracks(sizes, limits, total)
        growing = sizes.each_index.select { |index| limits[index] > sizes[index] }
        free = total - sizes.sum
        until growing.empty? || free <= 0.001
          share = free / growing.length
          growing.each do |index|
            added = [share, limits[index] - sizes[index]].min
            sizes[index] += added
            free -= added
          end
          growing.select! { |index| limits[index] > sizes[index] + 0.001 }
        end
      end

      def grid_track_limit(spec, available, intrinsic, minimum)
        return minimum if !spec.is_a?(MinMax) || grid_fraction(spec).positive?
        [grid_track_min(spec.max, available, intrinsic), minimum].max
      end

      def grid_track_min(spec, available, intrinsic)
        spec = spec.min if spec.is_a?(MinMax)
        return intrinsic if spec.nil? || spec == :auto
        return 0.0 if spec.is_a?(Length) && spec.unit == :fr
        resolve_length(spec, available, 0)
      end

      def grid_fraction(spec)
        spec = spec.max if spec.is_a?(MinMax)
        spec.is_a?(Length) && spec.unit == :fr ? spec.value.to_f : 0.0
      end
    end
  end
end
