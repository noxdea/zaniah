# frozen_string_literal: true

module Zaniah
  module TextSystem
    class Syllables
      # https://learn.microsoft.com/typography/script-development/myanmar
      class Myanmar < Syllables
        CATEGORIES = %i[X C V N H ZWNJ ZWJ SM PLACEHOLDER DOTTEDCIRCLE A Ra CS SMPst VAbv VBlw VPre VPst As MH MR MW MY PT VS ML].freeze
        RULES = {
          joiner: "ZWJ|ZWNJ",
          kinzi: "Ra As H",
          letter: "C|Ra|V",
          medials: "MY? As? MR? ((MW MH? ML?|MH ML?|ML) As?)?",
          vowels: "(VPre VS?)* VAbv* VBlw* A* (N As?)?",
          after_vowels: "VPst MH? ML? As* VAbv* A* (N As?)?",
          tones: "SM|SMPst|PT A* N? As?",
          subscripts: "(H letter VS?)*",
          complex: "As* medials vowels after_vowels* tones* joiner?"
        }.freeze
        GRAMMAR = Grammar.new(CATEGORIES, RULES, [
          [:consonant, *["H", "complex"].map { |tail| "(kinzi|CS)? (letter|PLACEHOLDER|DOTTEDCIRCLE) VS? subscripts #{tail}" }],
          [:other, "joiner|SMPst"],
          [:broken, *["H", "complex"].map { |tail| "kinzi? VS? subscripts #{tail}" }]
        ])
        BASIC = %w[rphf pref blwf pstf].freeze
        LAST = %w[pres abvs blws psts].freeze
        CONSONANTS = %i[C CS Ra V PLACEHOLDER DOTTEDCIRCLE].freeze

        def stages = [%w[locl ccmp], :reorder, *BASIC.map { |tag| [tag] }, LAST + COMMON]
        def strict = [*BASIC, *LAST].to_h { |tag| [tag, 1] }
        def within = ["locl", "ccmp", *BASIC]
        def zero_marks = :early

        private

        def categorize(item, character)
          range = lookup(Unicode::SyllableData::INDIC, character.ord)
          item.category = range && CATEGORIES.include?(range[2]) ? range[2] : :X
        end

        def reorder(items, font, layout, _plan)
          add_circles(items, font, layout, :DOTTEDCIRCLE)
          each_syllable(items) { |first, last, type| reorder_syllable(items, first, last) unless type == :other }
        end

        def reorder_syllable(items, first, last)
          syllable = items[first...last]
          kinzi = syllable.length >= 3 && syllable.first(3).map(&:category) == %i[Ra As H]
          limit = kinzi ? 3 : 0
          base = (limit...syllable.length).find { |index| CONSONANTS.include?(syllable[index].category) && !syllable[index].ligated }
          base ||= kinzi ? 0 : limit
          place = :after_main
          order = {before_signs: 0, before: 1, base: 2, after_main: 3, before_below: 4, below: 5, after_below: 6}
          places = []
          syllable.each_with_index do |item, index|
            places << if kinzi && index < 3 then :after_main
            elsif index < base then :before
            elsif index == [base, limit].max then :base
            elsif item.category == :MR then :before
            elsif item.category == :VPre then :before_signs
            elsif item.category == :VS then places.last
            elsif place == :after_main && item.category == :VBlw then place = :below
            elsif place == :below && item.category == :A then :before_below
            elsif place == :below && item.category == :VBlw then place
            elsif place == :below then place = :after_below
            else place
            end
          end
          sorted = syllable.zip(places).sort_by.with_index { |(_, name), index| [order.fetch(name), index] }
          signs = sorted.take_while { |_, name| name == :before_signs }
          # Signs before the letter stand in the reverse order, each with its variation selector.
          groups = signs.slice_before { |item, _| item.category == :VPre }.to_a.reverse.flatten(1)
          result = (groups + sorted.drop(signs.length)).map(&:first)
          return if result.each_with_index.all? { |item, index| item.equal?(syllable[index]) }
          items[first...last] = result
          join(items, first, last - 1)
        end
      end
    end
  end
end
