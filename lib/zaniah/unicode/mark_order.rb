# frozen_string_literal: true

require_relative "combining_class_data"

module Zaniah
  module Unicode
    # The order of marks that fonts expect. It differs from the canonical order for Hebrew,
    # Arabic, and a few others: a shadda, for example, comes before the vowel sign above it.
    module MarkOrder
      CLASSES = {10 => 22, 11 => 15, 12 => 16, 13 => 17, 14 => 23, 15 => 18, 16 => 19, 17 => 20, 18 => 21, 19 => 14, 20 => 24,
        21 => 12, 22 => 25, 23 => 13, 24 => 10, 25 => 11, 27 => 28, 28 => 29, 29 => 30, 30 => 31, 31 => 32, 32 => 33, 33 => 27,
        84 => 4, 91 => 5, 103 => 3, 130 => 132, 132 => 131}.freeze
      EXCEPTIONS = {0x0F39 => 127, 0x0FC6 => 254, 0x1A60 => 254}.freeze
      # UTR #53: these belong to the letter and precede its vowel signs.
      WITH_LETTER = /[\u0654\u0655\u0658\u06DC\u06E3\u06E7\u06E8\u08CA\u08CB\u08CD-\u08CF\u08D3\u08F3]/
      SARA_AM = {"\u0E33" => %W[\u0E4D \u0E32], "\u0EB3" => %W[\u0ECD \u0EB2]}.freeze
      ABOVE_BASE = /[\u0E31\u0E34-\u0E37\u0E3B\u0E47-\u0E4E\u0EB1\u0EB4-\u0EB7\u0EBB\u0EC8-\u0ECE]/
      private_constant(*constants)

      module_function

      # Characters with their byte ranges. Those that change places share one range.
      def characters(text)
        offset = 0
        result = text.each_char.map { |character| [character, offset, offset += character.bytesize] }
        return result if text.ascii_only?

        result = split_sara_am(result) if text.match?(/[\u0E33\u0EB3]/)
        text.match?(/\p{M}\p{M}/) ? sort_marks(result) : result
      end

      def combining_class(point)
        range = CombiningClassData::RANGES.bsearch { |_, last, _| last >= point }
        klass = range && range[0] <= point ? range[2] : 0
        EXCEPTIONS.fetch(point) { CLASSES.fetch(klass, klass) }
      end

      # The circle of a Thai or Lao sara am belongs below the tone marks before it.
      def split_sara_am(characters)
        characters.each_with_object([]) do |entry, result|
          circle, vowel = SARA_AM[entry[0]]
          next result << entry unless circle
          marks = result.reverse_each.take_while { |character, _, _| character.match?(ABOVE_BASE) }.reverse
          result.pop(marks.length)
          first = marks.empty? ? entry[1] : marks.first[1]
          result.concat([circle, *marks.map(&:first), vowel].map { |character| [character, first, entry[2]] })
        end
      end

      def sort_marks(characters)
        characters.chunk_while { |before, after| before[0].match?(/\p{M}/) && after[0].match?(/\p{M}/) }.flat_map do |marks|
          next marks if marks.length == 1
          classed = marks.map { |entry| [combining_class(entry[0].ord), entry] }
          classed.chunk_while { |before, after| before[0].positive? && after[0].positive? }.flat_map do |run|
            sorted = run.sort_by.with_index { |(klass, _), index| [klass, index] }
            [230, 220].each do |klass|
              first = sorted.take_while { |other, _| other != klass }.length
              moved = sorted.drop(first).take_while { |other, entry| other == klass && entry[0].match?(WITH_LETTER) }
              sorted = moved + sorted.take(first) + sorted.drop(first + moved.length)
            end
            next run.map(&:last) if sorted == run
            start, finish = run.map { |_, entry| entry[1] }.min, run.map { |_, entry| entry[2] }.max
            sorted.map { |_, entry| [entry[0], start, finish] }
          end
        end
      end
      private_class_method :split_sara_am, :sort_marks
    end
  end
end
