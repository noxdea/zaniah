# frozen_string_literal: true

require_relative "../unicode/mark_order"
require_relative "../unicode/syllable_data"
require_relative "syllables/grammar"

module Zaniah
  module TextSystem
    # Scripts in which the font sees the letters of a syllable in another order than the text.
    # The grammars and the order of the letters follow HarfBuzz; see LICENSE-HarfBuzz.txt.
    class Syllables
      UNIVERSAL = %w[adlm ahom bali batk berf bhks brah bugi buhd cakm cham chrs cpmn diak dogr dupl egyp elym gara gong gonm
        gran gukh hano hmng hmnp java jurc kali kawi khar khoj kits krai kthi lana lepc limb mahj maka mand mani marc medf modi
        mong mtei mult nagm nand newa nko\  onao ougr pcun phag phlp plrd rjng rohg saur seal shrd sidd sidt sind sinh sogd sogo
        soyo sund sunu sylo tagb takr tale tavt tayo tfng tglg tibt tirh tnsa todr tols toto tutg vith wcho yezi zanb].freeze
      INDIC = %w[beng deva gujr guru knda mlym orya taml telu].freeze
      # Fonts for these scripts have rules for the newest tag, an older one, or several.
      NEWER_TAGS = {"beng" => "bng2", "deva" => "dev2", "gujr" => "gjr2", "guru" => "gur2", "knda" => "knd2",
        "mlym" => "mlm2", "orya" => "ory2", "taml" => "tml2", "telu" => "tel2", "mymr" => "mym2"}.freeze
      COMMON = %w[rlig calt clig liga rclt vert vrt2].freeze
      DOTTED_CIRCLE = 0x25CC
      # Longer syllables are not words, and moving their glyphs would take too long.
      LONGEST = 256
      DIVIDED = /[\u0900-\u0DFF\u0F00-\u0FFF\u1780-\u17FF\u1B00-\u1B7F\u{11000}-\u{11FFF}\u{16D40}-\u{16D7F}]/
      INVALID = Regexp.union(Unicode::SyllableData::INVALID)

      class << self
        def tags(script)
          newer = NEWER_TAGS[script] or return [script]
          script == "mymr" ? [newer, script] : [newer.sub("2", "3"), newer, script]
        end

        # Vowel signs with parts on several sides of the letter, and letters that no font needs in one piece.
        def parts(character)
          return unless character.match?(DIVIDED)
          @parts ||= {}
          @parts.fetch(character) { @parts[character] = divide(character) }
        end

        def characters(text)
          Unicode::MarkOrder.characters(text).flat_map { |character, *| parts(character) || [character] }
        end

        # The tag that the font uses tells which rules it was made for.
        def for(script, tag, joining: false)
          return if tag == "DFLT" || tag == "latn"
          if INDIC.include?(script) && !tag&.end_with?("3") then Indic.new(script, tag)
          elsif script == "khmr" then Khmer.new
          elsif script == "mymr" then Myanmar.new unless tag == "mymr"
          elsif INDIC.include?(script) || UNIVERSAL.include?(script) then Universal.new(joining)
          end
        end

        private

        def divide(character)
          return ["\u17C1", character] if character.match?(/[\u17BE-\u17C0\u17C4\u17C5]/)
          return if character.match?(/[\u0931\u09DC\u09DD\u09DF\u0B94]/)
          parts = character.unicode_normalize(:nfd)
          # A letter with a mark stays whole if Unicode prefers that.
          return if parts.length == 1 || (!character.match?(/\p{M}/) && character.unicode_normalize(:nfc) == character)
          parts.chars
        end
      end

      def masks = {}
      def left_out = []
      def zero_marks = :none

      # Finds the syllables. The categories stay with the glyphs while the font replaces them.
      def split(items, characters, font, layout)
        if characters.join.match?(INVALID)
          breaks = invalid_breaks(characters)
          circles = breaks.to_h { |index| [index, dotted_circle(items[index], font, layout)] }.compact
          unless circles.empty?
            items.replace(items.each_with_index.flat_map { |item, index| circles.key?(index) ? [circles[index], item] : [item] })
            characters = characters.each_with_index.flat_map { |character, index| circles.key?(index) ? ["\u25CC", character] : [character] }
          end
        end
        items.each_with_index { |item, index| categorize(item, characters[index]) }
        find(items, characters)
      end

      # Runs a step of the plan between the lookups of the font.
      def call(step, items, font, layout, plan) = send(step, items, font, layout, plan)

      private

      def invalid_breaks(characters)
        text, offsets = characters.join, {}
        characters.each_with_index.inject(0) { |at, (character, index)| offsets[at] = index; at + character.length }
        found, at = [], 0
        while (match = INVALID.match(text, at))
          at = match.end(0) - 1
          found << offsets.fetch(at)
        end
        found
      end

      def find(items, characters)
        letters = items.map { |item| grammar.letter(item.category) }.join
        number = 0
        grammar.scan(letters) do |range, type|
          number += 1
          range.each { |index| items[index].syllable = number * 16 + type }
        end
      end

      def grammar = self.class::GRAMMAR

      def each_syllable(items)
        first = 0
        while first < items.length
          syllable, last = items[first].syllable, first + 1
          last += 1 while last < items.length && last - first < LONGEST && items[last].syllable == syllable
          yield first, last, grammar.type(syllable % 16) if syllable
          first = last
        end
      end

      # A syllable without a letter gets a dotted circle in its place.
      def add_circles(items, font, layout, category, position: nil, before: ->(_items, index) { index })
        starts = []
        each_syllable(items) { |first, _last, type| starts << first if type == :broken }
        starts.reverse_each do |first|
          circle = dotted_circle(items[first], font, layout) or return
          circle.category, circle.position, circle.syllable = category, position, items[first].syllable
          circle.mask = items[first].mask
          items.insert(before.call(items, first), circle)
        end
      end

      def dotted_circle(item, font, layout)
        id = font.glyph_id(DOTTED_CIRCLE)
        return if id.zero?
        OpenType::Item.new(id, item.start, item.finish, 0.0, layout&.glyph_class(id) || OpenType::BASE, nil).tap { |circle| circle.substituted = true }
      end

      def move(items, from, to)
        return if from == to
        items.insert(to, items.delete_at(from))
        join(items, *[from, to].minmax)
      end

      # Glyphs that changed places stand for their text together.
      def join(items, first, last)
        range = items[first..last]
        start, finish = range.map(&:start).min, range.map(&:finish).max
        range.each { |item| item.start, item.finish = start, finish }
      end

      def forget_changes(items) = items.each { |item| item.changed = false }

      def lookup(ranges, code)
        range = ranges.bsearch { |_, last, *| last >= code }
        range if range && range[0] <= code
      end
    end
  end
end

require_relative "syllables/universal"
require_relative "syllables/khmer"
require_relative "syllables/myanmar"
require_relative "syllables/indic"
