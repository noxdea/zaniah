# frozen_string_literal: true

module Zaniah
  module Unicode
    # Ruby's Unicode-aware regexp engine implements extended grapheme clusters.
    def self.grapheme_clusters(text) = text.grapheme_clusters

    def self.grapheme_boundaries(text)
      offset = 0
      [0] + text.grapheme_clusters.map { |cluster| offset += cluster.bytesize }
    end

    def self.grapheme_boundary?(text, offset)
      offset.between?(0, text.bytesize) && line_boundaries(text, offset).include?(offset)
    end

    def self.previous_boundary(text, offset)
      return 0 unless offset.positive?
      line_boundaries(text, [offset, text.bytesize + 1].min - 1).reverse.find { |boundary| boundary < offset }
    end

    def self.next_boundary(text, offset)
      return 0 if offset.negative?
      return text.bytesize if offset >= text.bytesize
      line_boundaries(text, offset).find { |boundary| boundary > offset }
    end

    def self.word_range_at(text, offset)
      clusters, starts, byte = text.grapheme_clusters, [], 0
      clusters.each { |cluster| starts << byte; byte += cluster.bytesize }
      return 0...0 if clusters.empty?
      index = starts.bsearch_index { |start| start >= offset }
      index = index && starts[index] == offset ? index : (index || starts.length) - 1
      kind = word_kind(clusters[index])
      first = index
      first -= 1 while first.positive? && word_kind(clusters[first - 1]) == kind
      last = index + 1
      last += 1 while last < clusters.length && word_kind(clusters[last]) == kind
      starts[first]...(starts[last] || text.bytesize)
    end

    def self.word_boundary(text, offset, direction)
      raise ArgumentError, "direction must be left or right" unless %i[left right].include?(direction)
      if direction == :left
        return 0 if offset.zero?
        cursor = previous_boundary(text, offset)
        while cursor.positive? && text.byteslice(cursor...next_boundary(text, cursor)).match?(/\A\s+\z/)
          cursor = previous_boundary(text, cursor)
        end
        word_range_at(text, cursor).begin
      else
        return text.bytesize if offset >= text.bytesize
        cursor = word_range_at(text, offset).end
        while cursor < text.bytesize && text.byteslice(cursor...next_boundary(text, cursor)).match?(/\A\s+\z/)
          cursor = next_boundary(text, cursor)
        end
        cursor
      end
    end

    def self.neighbor_line_offset(text, offset, direction)
      lines = text.split("\n", -1)
      line = text.byteslice(0...offset).count("\n")
      target = (line + direction).clamp(0, lines.length - 1)
      start = lines.take(line).sum { |value| value.bytesize + 1 }
      column = text.byteslice(start...offset).grapheme_clusters.length
      lines.take(target).sum { |value| value.bytesize + 1 } + lines[target].grapheme_clusters.take(column).sum(&:bytesize)
    end

    def self.width(text, ambiguous: 1)
      require "rbconfig"
      require "unicode/display_width"
      ::Unicode::DisplayWidth.of(text, ambiguous, emoji: :rgi)
    end

    # A cluster never extends past a line feed, so one line decides its boundaries.
    def self.line_boundaries(text, offset)
      bytes = text.b
      first = offset.zero? ? 0 : (bytes.rindex("\n", offset - 1) || -1) + 1
      finish = (bytes.index("\n", offset) || bytes.bytesize - 1) + 1
      grapheme_boundaries(text.byteslice(first...finish)).map { |boundary| first + boundary }
    end
    private_class_method :line_boundaries

    def self.word_kind(cluster)
      case cluster
      when /\p{Hiragana}/ then :hiragana
      when /\p{Katakana}/ then :katakana
      when /\p{Han}/ then :han
      when /[\p{L}\p{N}_]/ then :word
      when /\s/ then :space
      else :punctuation
      end
    end
    private_class_method :word_kind
  end
end
