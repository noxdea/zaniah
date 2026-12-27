# frozen_string_literal: true

require_relative "../unicode/arabic_joining"
require_relative "../unicode/script"
require_relative "morx"
require_relative "open_type"
require_relative "syllables"

module Zaniah
  module TextSystem
    # OpenType shaping with GSUB, GPOS, GDEF, and the legacy kern table, or with Apple's morx.
    # Arabic joining is based on Unicode Joining_Type.
    class Shaper
      # The features that apply without a request, in the order of their stages.
      STAGES = [%w[rvrn], %w[ltra ltrm rtla ccmp locl rlig calt clig liga rclt frac numr dnom vert vrt2]].freeze
      JOINING_STAGES = [%w[rvrn], %w[ltra ltrm rtla frac numr dnom ccmp locl], %w[isol], %w[fina], %w[medi], %w[init],
        %w[rlig], %w[calt], %w[rclt liga clig mset vert vrt2]].freeze
      MARK_JOINERS = {"mark" => 1, "mkmk" => 1}.freeze
      POSITIONING = %w[abvm blwm mark mkmk curs dist kern].freeze
      # These features apply only to the glyphs that carry their bit.
      MASKS = {"isol" => 2, "fina" => 4, "medi" => 8, "init" => 16, "frac" => 32, "numr" => 64, "dnom" => 128}.freeze
      SYLLABLE_STAGES = [%w[rvrn], %w[ltra ltrm rtla frac numr dnom]].freeze
      JOINING = ["arab", "syrc", "mand", "mong", "phag", "nko ", "mani", "adlm", "rohg", "sogd", "sogo", "chrs", "ougr", "phlp"].freeze
      IGNORABLE = /[\u00AD\u034F\u061C\u17B4\u17B5\u180B-\u180F\u200B-\u200F\u202A-\u202E\u2060-\u206F\uFE00-\uFE0F\uFEFF\uFFF0-\uFFF8\u{1D173}-\u{1D17A}\u{E0000}-\u{E0FFF}]/
      HIDDEN = /[\u034F\u180B-\u180D\u180F\u{E0020}-\u{E007F}]/
      Setup = Struct.new(:substitutions, :positions, :substitution, :positioning, :kern, :syllables, :marks)
      private_constant(*constants(false))

      def initialize = (@tables, @setups, @scripts, @morx = {}.compare_by_identity, {}, {}, {}.compare_by_identity)

      def shape(glyphs, size:, text: nil, script: nil, language: nil, direction: :ltr, features: {}, writing_mode: :horizontal_tb)
        raise ArgumentError, "font size must be finite and positive" unless size.is_a?(Numeric) && size.finite? && size.positive?
        raise ArgumentError, "direction must be ltr or rtl" unless %i[ltr rtl].include?(direction)
        raise ArgumentError, "writing mode must be horizontal_tb or vertical_rl" unless %i[horizontal_tb vertical_rl].include?(writing_mode)
        raise ArgumentError, "features must map OpenType tags to booleans" unless features.is_a?(Hash) && features.all? { |tag, enabled| tag.is_a?(String) && tag.bytesize == 4 && [true, false].include?(enabled) }
        vertical = writing_mode == :vertical_rl
        shaped = runs(glyphs, text, script).map do |font, tag, run|
          [font, shape_run(run, font, tag, text, size.to_f, language, direction, features, vertical)]
        end
        place(shaped, direction == :rtl)
      end

      private

      def runs(glyphs, text, script)
        inferred = glyphs.map { |glyph| script || (text && script_for(text.byteslice(glyph.start...glyph.finish))) }
        inherited = inferred.compact.first || "latn"
        result = []
        glyphs.each_with_index do |glyph, i|
          inherited = (inferred[i] || inherited).to_s
          result << [glyph.font, inherited, []] unless result.last && result.last[0] == glyph.font && result.last[1] == inherited
          result.last[2] << glyph
        end
        result
      end

      def script_for(text)
        @scripts.clear if @scripts.length >= 4096
        @scripts.fetch(text) { @scripts[text] = Unicode::Script.tag(text[0]) }
      end

      def place(runs, rtl)
        pen = 0.0
        runs = runs.reverse if rtl
        runs.flat_map do |font, items|
          items = items.reverse if rtl
          items.map do |item|
            glyph = Glyph.new(font: font, id: item.id, start: item.start, finish: item.finish, x: pen + item.x,
              advance: item.advance, y: item.y.zero? ? 0.0 : -item.y)
            pen += item.advance
            glyph
          end
        end
      end

      def shape_run(run, font, tag, text, size, language, direction, features, vertical)
        # Apple fonts with both tables keep the complete rules for a horizontal line in morx.
        morphed = morph(run, font, size, direction, features, vertical) if font.tables.key?("morx") && !(vertical && font.tables.key?("GSUB"))
        fraction = !morphed && text && !text.ascii_only? && text.include?("\u2044")
        setup = @setups[[font, tag, language, features, direction, vertical, fraction]] ||=
          setup(font, tag, language, features.dup.freeze, direction, vertical, fraction)
        layout = setup.substitution || setup.positioning
        characters = characters(morphed || run, text) unless text.nil? || text.ascii_only?
        items = items(morphed || run, characters, layout)
        unless morphed
          mark_forms(items, text) if JOINING.include?(tag) && text
          mark_fractions(items, text) if fraction
          substitute(items, characters, font, setup, layout, size, direction == :rtl)
          items.each { |item| item.advance = font.advance(item.id, size: size) if item.substituted }
        end
        if vertical
          items.each { |item| item.advance = vertical_advance(font, item, size) }
        else
          position(items, font, setup, size, direction == :rtl)
        end
        hide(items, font)
      end

      def setup(font, tag, language, features, direction, vertical, fraction)
        left_out = direction == :rtl ? %w[ltra ltrm] : %w[rtla]
        left_out += %w[vert vrt2] unless vertical
        left_out += %w[frac numr dnom] unless fraction
        left_out += features.reject { |_, enabled| enabled }.keys
        requested = features.select { |_, enabled| enabled }.keys
        scripts = Syllables.tags(tag)
        substitution, positioning = table(font, "GSUB"), (table(font, "GPOS") unless vertical)
        joining = JOINING.include?(tag)
        syllables = Syllables.for(tag, substitution&.script(scripts), joining: joining)
        left_out += syllables.left_out if syllables
        stages = syllables ? [*SYLLABLE_STAGES, *syllables.stages] : joining ? JOINING_STAGES : STAGES
        joiners = syllables ? syllables.strict : joining ? stages.flatten.to_h { |name| [name, 1] } : {}
        stages = stages.map { |tags| tags.is_a?(Array) ? tags - (left_out - requested) : tags }
        extra = requested - stages.flatten
        stages = [*stages[0...-1], stages.last + extra]
        positions = positioning&.plan(scripts, language, [POSITIONING - left_out + extra], joiners: MARK_JOINERS)
        kern = !vertical && !left_out.include?("kern") && !positions&.features&.include?("kern") && font.tables.key?("kern")
        masks = MASKS.except(*requested).merge(syllables ? syllables.masks : {})
        Setup.new(substitution&.plan(scripts, language, stages, masks: masks, joiners: joiners, within: syllables ? syllables.within : []),
          positions, substitution, positioning, kern, syllables, syllables ? syllables.zero_marks : tag == "hang" ? :none : :late)
      end

      def table(font, tag)
        return unless font.tables.key?(tag)
        (@tables[font] ||= {})[tag] ||= OpenType.new(font, tag)
      end

      # The character of each glyph. Reordered marks and the parts of a divided character share one range.
      def characters(glyphs, text)
        glyphs.chunk_while { |before, after| before.start == after.start && before.finish == after.finish }.flat_map do |group|
          part = text.byteslice(group[0].start...group[0].finish)
          next part if group.length == 1 && part.length == 1
          next part.unicode_normalize(:nfc)[0] if group.length == 1
          all = Unicode::MarkOrder.characters(part).map(&:first)
          all = Syllables.characters(part) unless all.length == group.length
          all.length == group.length ? all : [part[0]] * group.length
        end
      end

      def items(glyphs, characters, layout)
        glyphs.each_with_index.map do |glyph, index|
          character = characters && characters[index]
          klass = layout&.glyph_class(glyph.id) || (character&.match?(/\p{Mn}/) ? OpenType::MARK : OpenType::BASE)
          OpenType::Item.new(glyph.id, glyph.start, glyph.finish, glyph.advance, klass, character && ignorable(characters, index))
        end
      end

      def substitute(items, characters, font, setup, layout, size, rtl)
        table, plan, syllables = setup.substitution, setup.substitutions, setup.syllables
        return table&.apply(items, plan, size: size, rtl: rtl) unless syllables && characters
        syllables.split(items, characters, font, layout)
        step = ->(name) { syllables.call(name, items, font, layout, plan) }
        table ? table.apply(items, plan, size: size, rtl: rtl, &step) : syllables.stages.grep(Symbol).each(&step)
      end

      def ignorable(characters, index)
        character = characters[index]
        return unless character.match?(IGNORABLE)
        case character
        when "\u200C" then :zwnj
        when "\u200D" then :zwj
        when "\u034F" then joins_marks?(characters, index) ? :hidden : :plain
        else character.match?(HIDDEN) ? :hidden : :plain
        end
      end

      # Whether the grapheme joiner keeps marks from changing places.
      def joins_marks?(characters, index)
        before, after = [index - 1, index + 1].map { |at| at.negative? || at >= characters.length ? nil : Unicode::MarkOrder.combining_class(characters[at].ord) }
        before.nil? || after.nil? || (after.positive? && before > after)
      end

      def mark_forms(items, text)
        forms = Unicode::ArabicJoining.forms(text)
        items.each { |item| item.mask |= MASKS.fetch(forms[item.start], 0) }
      end

      # The digits around a fraction slash.
      def mark_fractions(items, text)
        digit = ->(item) { item && text.byteslice(item.start...item.finish).match?(/\A\p{Nd}\z/) }
        items.each_with_index do |item, index|
          next unless text.byteslice(item.start...item.finish) == "\u2044"
          first = last = index
          first -= 1 while first.positive? && digit.call(items[first - 1])
          last += 1 while digit.call(items[last + 1])
          next if first == index || last == index
          (first..last).each { |i| items[i].mask |= MASKS["frac"] | (i < index ? MASKS["numr"] : i > index ? MASKS["dnom"] : 0) }
        end
      end

      def position(items, font, setup, size, rtl)
        narrow_marks(items, setup, rtl) if setup.marks == :early
        setup.positioning&.apply(items, setup.positions, size: size, rtl: rtl)
        kern(items, font, size.to_f / font.units_per_em, rtl) if setup.kern
        narrow_marks(items, setup, rtl) if setup.marks == :late
        items.each { |item| item.advance = 0.0 if item.ignorable }
        OpenType.settle(items, rtl: rtl) if setup.positioning
      end

      # Marks take no space. Without positions from the font, they stand over the glyph before them.
      def narrow_marks(items, setup, rtl)
        items.each do |item|
          next unless item.klass == OpenType::MARK
          item.x -= item.advance unless setup.positioning || rtl
          item.advance = 0.0
        end
      end

      # Joiners and other invisible characters have done their work.
      def hide(items, font)
        return items unless items.any?(&:ignorable)
        space = font.glyph_id(0x20)
        items = items.reject(&:ignorable) if space.zero?
        items.each do |item|
          item.id, item.advance, item.x, item.y = space, 0.0, 0.0, 0.0 if item.ignorable
        end
      end

      # Applications do not choose the installed fonts, so a damaged table counts as missing.
      def morph(run, font, size, direction, features, vertical)
        morx = @morx.fetch(font) { @morx[font] = Morx.new(font) }
        morx&.apply(run, size: size, direction: direction, features: features, vertical: vertical)
      rescue Error, Alhena::Error
        @morx[font] = nil
      end

      def vertical_advance(font, item, size)
        if font.tables.key?("vmtx") && font.tables.key?("vhea") &&
            font.method(:advance).parameters.any? { |kind, name| name == :vertical && %i[key keyreq].include?(kind) }
          font.advance(item.id, size: size, vertical: true)
        else
          item.advance
        end
      end

      # The table lists pairs as they stand on the line.
      def kern(items, font, factor, rtl)
        items.reject { |item| item.klass == OpenType::MARK }.each_cons(2) do |left, right|
          pair = rtl ? [right.id, left.id] : [left.id, right.id]
          left.advance += legacy_kern(font, *pair) * factor
        end
      end

      def legacy_kern(font, left, right)
        return 0 unless font.tables.key?("kern")
        data = font.table("kern")
        return 0 unless data.u16(0).zero?
        cursor, result = 4, 0
        data.u16(2).times do
          length, flags = data.u16(cursor + 2), data.u16(cursor + 4)
          raise Error, "invalid kern table length" if length < 6
          data.check(cursor, length)
          if flags >> 8 == 0 && flags & 7 == 1
            count = data.u16(cursor + 6)
            raise Error, "kern pairs exceed subtable" if 14 + count * 6 > length
            pair = (left << 16) | right
            index = (0...count).bsearch { |j| data.u32(cursor + 14 + j * 6) >= pair }
            if index && data.u32(cursor + 14 + index * 6) == pair
              value = data.i16(cursor + 18 + index * 6)
              result = flags & 8 == 0 ? result + value : value
            end
          end
          cursor += length
        end
        result
      end
    end
  end
end
