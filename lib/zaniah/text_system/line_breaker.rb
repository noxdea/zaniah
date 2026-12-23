# frozen_string_literal: true

module Zaniah
  module TextSystem
    class LineBreaker
      # ponytail: simplified UAX #14; add property tables when unsupported scripts require them.
      def initialize(text, wrap: :word, kinsoku: :push, atomic_ranges: [])
        raise ArgumentError, "wrap must be none, word, or anywhere" unless %i[none word anywhere].include?(wrap)
        raise ArgumentError, "atomic ranges must be nonoverlapping byte ranges" unless atomic_ranges.is_a?(Array) &&
          atomic_ranges.all? { |range| range.is_a?(Range) && range.exclude_end? && range.begin.is_a?(Integer) && range.end.is_a?(Integer) && range.begin >= 0 && range.end <= text.bytesize && range.end > range.begin }
        @atomic_ranges = atomic_ranges.sort_by(&:begin)
        raise ArgumentError, "atomic ranges overlap" if @atomic_ranges.each_cons(2).any? { |first, following| first.end > following.begin }
        @text, @wrap, @kinsoku = text, wrap, kinsoku
      end

      def ranges(width, &measure)
        ranges_with_offsets(width) { |value, _first, _finish| measure.call(value) }
      end

      def ranges_with_offsets(width, &measure)
        width = Float(width)
        raise ArgumentError, "width must be nonnegative" if width.nan? || width.negative?
        result, offset = [], 0
        segments = @text.empty? ? [""] : @text.split("\n", -1)
        segments.each do |segment|
          result.concat(segment_ranges(segment, offset, width, measure))
          offset += segment.bytesize + 1
        end
        result
      end

      private

      def segment_ranges(segment, base, width, measure)
        return [base...base] if segment.empty?
        return [base...(base + segment.bytesize)] if @wrap == :none || width.infinite?
        clusters = segment.grapheme_clusters
        if @atomic_ranges.any?
          raw_bytes, total = [0], 0
          clusters.each { |cluster| raw_bytes << (total += cluster.bytesize) }
          grouped, index = [], 0
          while index < clusters.length
            range = @atomic_ranges.find { |item| item.begin == base + raw_bytes[index] }
            if range
              ending = raw_bytes.index(range.end - base)
              raise ArgumentError, "atomic range must follow grapheme boundaries within one line" unless ending && ending > index
              grouped << clusters[index...ending].join
              index = ending
            else
              grouped << clusters[index]
              index += 1
            end
          end
          clusters = grouped
        end
        bytes, total = [0], 0
        clusters.each { |cluster| bytes << (total += cluster.bytesize) }
        ranges, first, guess = [], 0, 16
        while first < clusters.length
          fit = fitting_end(first, clusters.length, guess) do |finish|
            candidate = segment.byteslice(bytes[first]...bytes[finish])
            measure.call(candidate, base + bytes[first], base + bytes[finish]) <= width
          end
          guess = fit - first
          last_word = fit
          last_word -= 1 until last_word == first || break_after?(clusters[last_word - 1])
          cut = fit == clusters.length ? fit : @wrap == :word && last_word > first ? last_word : fit
          cut = Kinsoku.adjust(clusters, first, cut, @kinsoku) if cut < clusters.length
          ranges << (base + bytes[first]...base + bytes[cut])
          first = cut
        end
        ranges
      end

      # Exclusive end of the longest run from first that fits; one cluster always does.
      # Each probe shapes a whole candidate line, so search outward from the previous
      # line's length instead of growing the line one cluster at a time.
      def fitting_end(first, count, guess)
        low, high, probe, step = first + 1, count + 1, first + guess, 1
        while high - low > 1
          probe = probe.clamp(low + 1, high - 1)
          if yield(probe)
            low = probe
            probe += step
          else
            high = probe
            probe -= step
          end
          step *= 2
          probe = (low + high) / 2 unless probe > low && probe < high
        end
        # Joining and kerning can narrow a line as it grows, so honor the first overflow.
        ([first + 2, low - 4].max...low).each { |finish| return finish - 1 unless yield(finish) }
        low
      end

      def break_after?(cluster) = cluster.match?(/\s|[-‐‑‒–—\/]|[\p{Han}\p{Hiragana}\p{Katakana}]/)
    end
  end
end
