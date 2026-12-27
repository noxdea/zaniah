# frozen_string_literal: true

module Zaniah
  module TextSystem
    class Syllables
      # https://learn.microsoft.com/typography/script-development/use
      class Universal < Syllables
        CATEGORIES = %i[O B N GB CGJ SUB H HN ZWNJ WJ R CS IS Sk G J SB SE HVM HM HR RK SP FAbv FBlw FPst MAbv MBlw MPst MPre
          CMAbv CMBlw VAbv VBlw VPst VPre VMAbv VMBlw VMPst VMPre SMAbv SMBlw FMAbv FMBlw FMPst].freeze
        RULES = {
          halant: "H|HVM|IS|Sk",
          modifiers: "CMAbv* CMBlw* ((halant B|SUB) CMAbv* CMBlw*)*",
          start: "(R|CS)? (B|GB)",
          middle: "modifiers MPre? MAbv? MBlw? MPst? (H|VPre* VAbv* VBlw* VPst*) HVM? VMPre* VMAbv* VMBlw* VMPst* (Sk B)*",
          tail: "middle FAbv* FBlw* FPst* (FMAbv+ FMBlw*|FMBlw+|FMPst?)",
          virama_tail: "modifiers (IS|RK)",
          symbol_tail: "SMAbv+ SMBlw*|SMBlw+",
          signs: "SB* G HR? HM? SE* (J SB* (G HR? HM? SE*)?)*"
        }.freeze
        TAILS = ["tail", "middle Sk", "symbol_tail", "virama_tail"].freeze
        GRAMMAR = Grammar.new(CATEGORIES, RULES, [
          [:virama, "start virama_tail ZWNJ?"],
          [:sakot, "start middle Sk ZWNJ?"],
          [:standard, "start tail ZWNJ?"],
          [:number_joiner, "N (HN N)* HN ZWNJ?"],
          [:numeral, "N (HN N)* ZWNJ?"],
          [:symbol, "(O|GB|SB+) ZWNJ?", *TAILS.map { |tail| "(O|GB|SB+) #{tail} ZWNJ?" }],
          [:hieroglyph, "signs ZWNJ?"],
          [:other, "FMPst"],
          [:broken, *[*TAILS, "(HN N)* HN", "(HN N)+"].map { |tail| "R? #{tail} ZWNJ?" }]
        ])
        MASKS = {"rphf" => 256}.freeze
        JOINED = {isolated: 2, final: 4, middle: 8, initial: 16}.freeze
        AFTER_BASE = %i[FAbv FBlw FPst FMAbv FMBlw FMPst MAbv MBlw MPst MPre VAbv VBlw VPst VPre VMAbv VMBlw VMPst VMPre].freeze
        FIRST = %w[locl ccmp nukt akhn].freeze
        BASIC = %w[rkrf abvf blwf half pstf vatu cjct].freeze
        LAST = %w[abvs blws haln pres psts].freeze

        def initialize(joining) = @joining = joining

        def stages = [FIRST, :after_first, %w[rphf], :after_repha, %w[pref], :after_prebase, BASIC, :reorder, %w[isol init medi fina], LAST + COMMON]
        def masks = MASKS
        def strict = [*%w[akhn rphf pref], *BASIC, *LAST].to_h { |tag| [tag, 1] }
        def within = [*FIRST, "rphf", "pref", *BASIC]
        def zero_marks = :early

        private

        def categorize(item, character)
          range = lookup(Unicode::SyllableData::UNIVERSAL, character.ord)
          item.category = range ? range[2] : :O
        end

        # Joiners and selectors go with the glyph before them.
        def find(items, characters)
          seen = items.each_index.reject { |index| items[index].category == :CGJ }
          seen = seen.each_with_index.reject do |index, at|
            items[index].category == :ZWNJ && seen[at + 1] && characters[seen[at + 1]].match?(/\p{M}/)
          end.map(&:first)
          number = 0
          grammar.scan(seen.map { |index| grammar.letter(items[index].category) }.join) do |range, type|
            number += 1
            (seen[range.begin]...(seen[range.end + 1] || items.length)).each { |index| items[index].syllable = number * 16 + type }
          end
          each_syllable(items) do |first, last, _type|
            count = items[first].category == :R ? 1 : [3, last - first].min
            items[first, count].each { |item| item.mask |= MASKS["rphf"] }
          end
          mark_places(items) unless @joining
        end

        # Fonts may have other forms for the first and last syllables of a word.
        def mark_places(items)
          before = nil
          each_syllable(items) do |first, last, type|
            syllable = items[first...last]
            base = %i[R CS].include?(items[first].category) ? first + 1 : first
            type = :other if base < last && items[base].category == :GB
            if %i[hieroglyph other symbol].include?(type)
              before = nil
            else
              form = :isolated
              if before
                place(before[0], before[1] == :final ? :middle : :initial)
                form = :final
              end
              place(syllable, form)
              before = [syllable, form]
            end
            before = nil if syllable.any? { |item| item.category == :ZWNJ }
          end
        end

        def place(syllable, form)
          syllable.each { |item| item.mask = item.mask & ~JOINED.values.sum | JOINED[form] }
        end

        def after_first(items, *) = forget_changes(items)

        def after_repha(items, *)
          each_syllable(items) do |first, last, _type|
            repha = items[first...last].take_while { |item| item.mask & MASKS["rphf"] != 0 }.find(&:changed)
            repha.category = :R if repha
          end
          forget_changes(items)
        end

        def after_prebase(items, *)
          each_syllable(items) { |first, last, _type| items[first...last].find(&:changed)&.category = :VPre }
        end

        def reorder(items, font, layout, _plan)
          after_repha = lambda do |all, index|
            syllable = all[index].syllable
            index += 1 while all[index]&.category == :R && all[index].syllable == syllable
            index
          end
          add_circles(items, font, layout, :B, before: after_repha)
          each_syllable(items) do |first, last, type|
            next unless %i[virama sakot standard symbol broken].include?(type)
            if items[first].category == :R && last - first > 1
              # The repha belongs before the first sign after the base.
              sign = (first + 1...last).find { |index| AFTER_BASE.include?(items[index].category) || halant?(items[index]) }
              move(items, first, sign ? sign - 1 : last - 1)
            end
            front = first
            (first...last).each do |index|
              item = items[index]
              if halant?(item) then front = index + 1
              elsif %i[VPre VMPre].include?(item.category) && item.component.zero? && front < index then move(items, index, front)
              end
            end
          end
        end

        def halant?(item) = %i[H HVM IS].include?(item.category) && !item.ligated
      end
    end
  end
end
