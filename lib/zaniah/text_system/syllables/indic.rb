# frozen_string_literal: true

module Zaniah
  module TextSystem
    class Syllables
      # https://learn.microsoft.com/typography/script-development/devanagari
      class Indic < Syllables
        CATEGORIES = %i[X C V N H ZWNJ ZWJ M SM A PLACEHOLDER DOTTEDCIRCLE RS MPst Repha Ra CM Symbol CS SMPst].freeze
        RULES = {
          joiner: "ZWJ|ZWNJ",
          reph: "Ra H|Repha",
          sign: "SM|SMPst",
          dotted: "((ZWNJ? RS)? (N N?)?)",
          letter: "(C|Ra) ZWJ? dotted",
          matra: "joiner* (M|sign? MPst) N? H?",
          signs: "(joiner? sign sign? ZWNJ?)? A*",
          halant: "joiner? H (ZWJ N?)?",
          tail: "(halant letter)* CM? (H ZWNJ|halant|matra*) signs"
        }.freeze
        GRAMMAR = Grammar.new(CATEGORIES, RULES, [
          [:consonant, "(Repha|CS)? letter tail"],
          [:vowel, "reph? V dotted ZWJ", "reph? V dotted tail"],
          [:standalone, "((Repha|CS)? PLACEHOLDER|reph? DOTTEDCIRCLE) dotted tail"],
          [:symbol, "Symbol N? signs"],
          [:other, "SMPst"],
          [:broken, "reph? dotted tail"]
        ], joiners: "joiner")
        MASKS = {"rphf" => 256, "pref" => 512, "blwf" => 1024, "abvf" => 2048, "half" => 4096, "pstf" => 8192}.freeze
        INITIAL = 16
        BASIC = %w[nukt akhn rphf rkrf pref blwf abvf half pstf vatu cjct].freeze
        LAST = %w[init pres abvs blws psts haln].freeze
        CONSONANTS = %i[C CS Ra CM V PLACEHOLDER DOTTEDCIRCLE].freeze
        JOINERS = %i[ZWJ ZWNJ].freeze
        MATRAS = %i[M MPst].freeze
        # From left to right
        POSITIONS = %i[START REPH PRE_M PRE_C BASE_C AFTER_MAIN ABOVE_C BEFORE_SUB BELOW_C AFTER_SUB BEFORE_POST POST_C AFTER_POST SMVD END]
          .each_with_index.to_h.freeze
        Script = Struct.new(:virama, :reph_position, :reph, :below)
        SCRIPTS = {
          "deva" => Script.new(0x094D, :BEFORE_POST, :implicit, :both), "beng" => Script.new(0x09CD, :AFTER_SUB, :implicit, :both),
          "guru" => Script.new(0x0A4D, :BEFORE_SUB, :implicit, :both), "gujr" => Script.new(0x0ACD, :BEFORE_POST, :implicit, :both),
          "orya" => Script.new(0x0B4D, :AFTER_MAIN, :implicit, :both), "taml" => Script.new(0x0BCD, :AFTER_POST, :implicit, :both),
          "telu" => Script.new(0x0C4D, :AFTER_POST, :explicit, :after), "knda" => Script.new(0x0CCD, :AFTER_POST, :implicit, :after),
          "mlym" => Script.new(0x0D4D, :AFTER_MAIN, :letter, :both)
        }.freeze

        def initialize(script, tag)
          @name, @script, @old = script, SCRIPTS.fetch(script), !tag&.end_with?("2")
        end

        def stages = [%w[locl ccmp], :reorder, *BASIC.map { |tag| [tag] }, :finish, LAST + COMMON]
        def masks = MASKS
        def strict = [*BASIC, *LAST].to_h { |tag| [tag, 0] }
        def within = ["locl", "ccmp", *BASIC, *LAST]
        def left_out = %w[liga]

        private

        def categorize(item, character)
          _, _, category, position = lookup(Unicode::SyllableData::INDIC, character.ord)
          known = category && CATEGORIES.include?(category)
          item.category, item.position = known ? category : :X, POSITIONS[known ? position : :END]
          item.within_word = character.match?(/[\p{L}\p{M}\p{Cf}\p{Co}\p{Cn}]/)
        end

        def at(name) = POSITIONS.fetch(name)
        def consonant?(item) = CONSONANTS.include?(item.category) && !item.ligated
        def joiner?(item) = JOINERS.include?(item.category) && !item.ligated
        def halant?(item) = item.category == :H && !item.ligated
        def matra?(item) = MATRAS.include?(item.category)
        def formed?(item) = item.ligated && !item.multiplied

        def reorder(items, font, layout, plan)
          @plan, @font = plan, font
          virama = font.glyph_id(@script.virama)
          unless virama.zero?
            items.each { |item| item.position = consonant_position(item.id, virama) if item.position == at(:BASE_C) }
          end
          after_reph = lambda do |all, index|
            syllable = all[index].syllable
            index += 1 while all[index]&.category == :Repha && all[index].syllable == syllable
            reph = all[index, 2].map(&:category) == %i[Ra H] && all[index + 1].syllable == syllable
            reph ? index + 2 : index
          end
          add_circles(items, font, layout, :DOTTEDCIRCLE, position: at(:END), before: after_reph)
          each_syllable(items) { |first, last, type| reorder_syllable(items, first, last) unless %i[symbol other].include?(type) }
        end

        def replaces?(tag, *ids) = @plan&.replaces?(tag, ids, alone: !@old && @name != "mlym")

        # The font decides whether a consonant goes below or after the base.
        def consonant_position(id, virama)
          pairs = [[virama, id], [id, virama]]
          found = ->(tag) { pairs.any? { |pair| replaces?(tag, *pair) } }
          return at(:BELOW_C) if found.call("blwf") || found.call("vatu")
          found.call("pstf") || found.call("pref") ? at(:POST_C) : at(:BASE_C)
        end

        def reorder_syllable(items, first, last)
          syllable = items[first...last]
          if @name == "knda" && syllable.first(3).map(&:category) == %i[Ra H ZWJ]
            syllable[1], syllable[2] = syllable[2], syllable[1]
          end
          base, reph = find_base(syllable)
          syllable.first(base).each { |item| item.position = [at(:PRE_C), item.position].min }
          syllable[base].position = at(:BASE_C) if base < syllable.length
          syllable[0].position = at(:REPH) if reph
          move_first_halant(syllable, base) if @old
          keep_signs_with_letters(syllable, base)
          syllable = syllable.sort_by.with_index { |item, index| [item.position, index] }
          base = syllable.index { |item| item.position == at(:BASE_C) } || syllable.length
          syllable = reverse_left_matras(syllable, base)
          mark_forms(syllable, base)
          changed = syllable.each_index.reject { |index| syllable[index].equal?(items[first + index]) }
          items[first...last] = syllable
          join(items, first + changed.first, first + changed.last) if changed.any?
        end

        def find_base(syllable)
          limit, reph = 0, false
          if @plan&.feature?("rphf") && syllable.length >= 3 &&
              (@script.reph == :implicit ? !joiner?(syllable[2]) : @script.reph == :explicit && syllable[2].category == :ZWJ)
            ids = syllable.first(3).map(&:id)
            reph = replaces?("rphf", *ids.first(2)) || (@script.reph == :explicit && replaces?("rphf", *ids))
            limit = 2 if reph
          elsif @script.reph == :letter && syllable[0].category == :Repha
            limit, reph = 1, true
          end
          limit += 1 while reph && limit < syllable.length && joiner?(syllable[limit])
          base, below = reph ? 0 : syllable.length, false
          (syllable.length - 1).downto(limit) do |index|
            item = syllable[index]
            if consonant?(item)
              base = index
              break if item.position != at(:BELOW_C) && (item.position != at(:POST_C) || below)
              below ||= item.position == at(:BELOW_C)
            elsif index.positive? && item.category == :ZWJ && syllable[index - 1].category == :H
              break
            end
          end
          reph = false if reph && base.zero? && limit <= 2
          [base, reph]
        end

        # Fonts for the older rules expect the halant after the last consonant.
        def move_first_halant(syllable, base)
          index = (base + 1...syllable.length).find { |i| syllable[i].category == :H } or return
          target = (index + 1...syllable.length).reverse_each.find do |i|
            consonant?(syllable[i]) || (@name == "knda" && syllable[i].category == :H)
          end
          syllable.insert(target, syllable.delete_at(index)) if target && syllable[target].category != :H
        end

        def keep_signs_with_letters(syllable, base)
          last = at(:START)
          syllable.each_with_index do |item, index|
            if %i[ZWJ ZWNJ N RS CM H].include?(item.category)
              item.position = last
              if item.category == :H && last == at(:PRE_M)
                other = syllable.first(index).reverse_each.find { |before| before.position != at(:PRE_M) }
                item.position = other.position if other
              end
            elsif item.position != at(:SMVD)
              if item.category == :MPst && index.positive? && syllable[index - 1].category == :SM
                syllable[index - 1].position = item.position
              end
              last = item.position
            end
          end
          owner = base
          (base + 1...syllable.length).each do |index|
            item = syllable[index]
            if consonant?(item)
              (owner + 1...index).each { |i| syllable[i].position = item.position if syllable[i].position < at(:SMVD) }
              owner = index
            elsif matra?(item)
              owner = index
            end
          end
        end

        # Matras before the letter stand in the reverse order, each with its own signs.
        def reverse_left_matras(syllable, base)
          left = syllable.first(base).each_index.select { |index| syllable[index].position == at(:PRE_M) }
          return syllable if left.length < 2
          groups = syllable[left.first..left.last].slice_before { |item| matra?(item) }.to_a
          [*syllable.first(left.first), *groups.reverse.flatten(1), *syllable.drop(left.last + 1)]
        end

        def mark_forms(syllable, base)
          add = ->(items, *tags) { items.each { |item| item.mask |= tags.sum { |tag| MASKS[tag] } } }
          add.call(syllable.take_while { |item| item.position == at(:REPH) }, "rphf")
          add.call(syllable.first(base), *(!@old && @script.below == :both ? %w[half blwf] : %w[half]))
          add.call(syllable.drop(base + 1), "blwf", "abvf", "pstf")
          if @old && @name == "deva"
            (0...base - 1).each do |index|
              next unless syllable[index].category == :Ra && syllable[index + 1].category == :H
              add.call(syllable[index, 2], "blwf") if index + 2 == base || syllable[index + 2].category != :ZWJ
            end
          end
          if @plan&.feature?("pref") && base + 2 < syllable.length
            index = (base + 1..syllable.length - 2).find { |i| replaces?("pref", syllable[i].id, syllable[i + 1].id) }
            add.call(syllable[index, 2], "pref") if index
          end
          syllable.each_with_index do |item, index|
            next unless index.positive? && item.category == :ZWNJ && !item.ligated
            (index - 1).downto(0) do |i|
              syllable[i].mask &= ~MASKS["half"]
              break if consonant?(syllable[i])
            end
          end
        end

        def finish(items, font, _layout, _plan)
          virama = font.glyph_id(@script.virama)
          each_syllable(items) { |first, last, _type| finish_syllable(items, first, last, virama) }
        end

        def finish_syllable(items, first, last, virama)
          items[first...last].each do |item|
            next unless item.id == virama && virama.positive? && item.ligated && item.multiplied
            item.category, item.ligated, item.multiplied = :H, false, false
          end
          base, prebase = find_base_again(items, first, last)
          base = finish_matras(items, first, last, base) if first + 1 < last && first < base
          if first + 1 < last && items[first].position == at(:REPH) && (items[first].category == :Repha) ^ formed?(items[first])
            target = reph_target(items, first, last, base)
            move(items, first, target)
            base -= 1 if first < base && base <= target
          end
          finish_prebase(items, first, last, base) if prebase && base + 1 < last
          return unless items[first].position == at(:PRE_M) && !(first.positive? && items[first - 1].within_word)
          items[first].mask |= INITIAL
        end

        def find_base_again(items, first, last)
          prebase = @plan&.feature?("pref")
          base = (first...last).find { |index| items[index].position >= at(:BASE_C) } || last
          if base < last
            candidate = prebase && (base + 1...last).find { |index| items[index].mask & MASKS["pref"] != 0 }
            if candidate && !(items[candidate].changed && formed?(items[candidate]))
              base = candidate
              base += 1 while base < last && halant?(items[base])
              items[base].position = at(:BASE_C) if base < last
              prebase = false
            end
            base = skip_below_forms(items, base, last) if @name == "mlym" && base < last
            base -= 1 if base < last && first < base && items[base].position > at(:BASE_C)
          end
          base -= 1 if base == last && first < base && items[base - 1].category == :ZWJ && !items[base - 1].ligated
          base -= 1 while base < last && first < base && %i[N H].include?(items[base].category) && !items[base].ligated
          [base, prebase]
        end

        # Below forms that the font did not make
        def skip_below_forms(items, base, last)
          index = base + 1
          pass = -> { index += 1 while index < last && joiner?(items[index]) }
          while index < last
            pass.call
            break if index == last || !halant?(items[index])
            index += 1
            pass.call
            if index < last && consonant?(items[index]) && items[index].position == at(:BELOW_C)
              base = index
              items[base].position = at(:BASE_C)
            end
            index += 1
          end
          base
        end

        def finish_matras(items, first, last, base)
          target = base == last ? base - 2 : base - 1
          unless %w[mlym taml].include?(@name)
            loop do
              target -= 1 while target > first && !((matra?(items[target]) || items[target].category == :H) && !items[target].ligated)
              if halant?(items[target]) && items[target].position != at(:PRE_M)
                break unless target + 1 < last && items[target + 1].category == :ZWJ && target > first
                target -= 1
              else
                target = first
                break
              end
            end
          end
          return base unless first < target && items[target].position != at(:PRE_M)
          target.downto(first + 1) do |index|
            next unless items[index - 1].position == at(:PRE_M)
            base -= 1 if index - 1 < base && base <= target
            items.insert(target, items.delete_at(index - 1))
            join(items, target, [last, base + 1].min - 1) if target < [last, base + 1].min
            target -= 1
          end
          base
        end

        def reph_target(items, first, last, base)
          target = (first + 1...base).find { |index| halant?(items[index]) }
          return target + 1 < base && joiner?(items[target + 1]) ? target + 1 : target if target
          case @script.reph_position
          when :AFTER_MAIN
            target = base
            target += 1 while target + 1 < last && items[target + 1].position <= at(:AFTER_MAIN)
            return target if target < last
          when :AFTER_SUB
            ends = [at(:POST_C), at(:AFTER_POST), at(:SMVD)]
            target = base
            target += 1 while target + 1 < last && !ends.include?(items[target + 1].position)
            return target if target < last
          end
          target = last - 1
          target -= 1 while target > first && items[target].position == at(:SMVD)
          target -= 1 if halant?(items[target]) && (base + 1...target).any? { |index| matra?(items[index]) }
          target
        end

        def finish_prebase(items, first, last, base)
          index = (base + 1...last).find { |i| items[i].mask & MASKS["pref"] != 0 }
          return unless index && formed?(items[index])
          target = base
          unless %w[mlym taml].include?(@name)
            target -= 1 while target > first && !((matra?(items[target - 1]) || items[target - 1].category == :H) && !items[target - 1].ligated)
          end
          target += 1 if target > first && halant?(items[target - 1]) && target < last && joiner?(items[target])
          move(items, index, target)
        end
      end
    end
  end
end
