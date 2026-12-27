# frozen_string_literal: true

module Zaniah
  module TextSystem
    class Syllables
      # https://learn.microsoft.com/typography/script-development/khmer
      class Khmer < Syllables
        CATEGORIES = %i[X C V H ZWNJ ZWJ PLACEHOLDER DOTTEDCIRCLE Ra VAbv VBlw VPre VPst Robatic Xgroup Ygroup].freeze
        RULES = {
          letter: "C|Ra|V",
          shifted: "letter ((ZWJ|ZWNJ)? Robatic)?",
          signs: "((ZWJ|ZWNJ)* Xgroup)*",
          tail: "signs VPre? signs VBlw? signs ((ZWJ|ZWNJ)? VAbv)? signs VPst? signs (H letter)? Ygroup*",
          broken: "Robatic? (H shifted)*"
        }.freeze
        GRAMMAR = Grammar.new(CATEGORIES, RULES, [
          [:consonant, "(shifted|PLACEHOLDER|DOTTEDCIRCLE) broken H", "(shifted|PLACEHOLDER|DOTTEDCIRCLE) broken tail"],
          [:broken, "broken H", "broken tail"]
        ], joiners: "ZWJ|ZWNJ")
        MASKS = {"pref" => 512, "blwf" => 1024, "abvf" => 2048, "pstf" => 8192, "cfar" => 16_384}.freeze
        FIRST = %w[locl ccmp pref blwf abvf pstf cfar].freeze
        LAST = %w[pres abvs blws psts].freeze

        def stages = [:reorder, FIRST, LAST + COMMON]
        def masks = MASKS
        def strict = [*MASKS.keys, *LAST].to_h { |tag| [tag, 0] }
        def within = FIRST
        def left_out = %w[liga]

        private

        def categorize(item, character)
          range = lookup(Unicode::SyllableData::INDIC, character.ord)
          item.category = range && CATEGORIES.include?(range[2]) ? range[2] : :X
        end

        def reorder(items, font, layout, _plan)
          add_circles(items, font, layout, :DOTTEDCIRCLE)
          each_syllable(items) do |first, last, type|
            next if type == :other
            items[first + 1...last].each { |item| item.mask |= MASKS["blwf"] | MASKS["abvf"] | MASKS["pstf"] }
            subscripts = 0
            (first + 1...last).each do |index|
              if items[index].category == :H && subscripts < 2 && index + 1 < last
                subscripts += 1
                next unless items[index + 1].category == :Ra
                # The subscript ro goes before the base, whatever follows it.
                items[index, 2].each { |item| item.mask |= MASKS["pref"] }
                items.insert(first, *items.slice!(index, 2))
                join(items, first, index + 1)
                items[index + 2...last].each { |item| item.mask |= MASKS["cfar"] }
                subscripts = 2
              elsif items[index].category == :VPre
                move(items, index, first)
              end
            end
          end
        end
      end
    end
  end
end
