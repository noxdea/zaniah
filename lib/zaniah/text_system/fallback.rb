# frozen_string_literal: true

module Zaniah
  module TextSystem
    module Fallback
      CJK = /noto.*cjk|hiragino (?:sans|kaku)|yu gothic|meiryo|pingfang|source han/i
      EMOJI = /emoji/i
      SYMBOL = /symbol|dingbat/i
      ARABIC = /geeza|naskh|noto sans arabic|segoe ui/i
      # On macOS these fonts have the tables that reorder and join the letters.
      INDIC = /sangam mn|tamil mn/i
      LATIN = /helvetica|arial|dejavu sans|liberation sans|noto sans|segoe ui/i
      # A font of placeholders that claims to support every character.
      PLACEHOLDER = /last\s?resort/i

      def self.rank(face, codepoint)
        preferred = preference(codepoint)
        preferred && face.families.join(" ").match?(preferred) ? 0 : 1
      end

      def self.preference(codepoint)
        if emoji?(codepoint) then EMOJI
        elsif symbol?(codepoint) then SYMBOL
        elsif cjk?(codepoint) then CJK
        elsif arabic?(codepoint) then ARABIC
        elsif (0x0900..0x109f).cover?(codepoint) || (0x1780..0x17ff).cover?(codepoint) then INDIC
        elsif codepoint < 0x0590 then LATIN
        end
      end

      # The order in which to try the faces: the preferred fonts, then upright faces of regular weight.
      def self.order(faces, preferred)
        faces.reject { |face| face.families.any? { |name| name.match?(PLACEHOLDER) } }.sort_by.with_index do |face, index|
          [preferred && face.families.join(" ").match?(preferred) ? 0 : 1, face.style == :normal ? 0 : 1, (face.weight - 400).abs, index]
        end
      end

      def self.arabic?(codepoint) = (0x0600..0x08ff).cover?(codepoint) || (0xfb50..0xfdff).cover?(codepoint) || (0xfe70..0xfefe).cover?(codepoint)

      def self.cjk?(codepoint) = (0x3000..0x30ff).cover?(codepoint) || (0x3400..0x9fff).cover?(codepoint) || (0xac00..0xd7af).cover?(codepoint)
      def self.emoji?(codepoint) = (0x1f000..0x1faff).cover?(codepoint) || (0x2600..0x27bf).cover?(codepoint)
      def self.symbol?(codepoint) = (0x2000..0x2bff).cover?(codepoint)
    end
  end
end
