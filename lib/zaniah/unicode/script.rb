# frozen_string_literal: true

require_relative "script_data"

module Zaniah
  module Unicode
    # OpenType script tags of characters.
    module Script
      # Characters that many scripts share, such as digits and most marks, have none.
      def self.tag(character)
        code = character.ord
        range = ScriptData::RANGES.bsearch { |_, last, _| last >= code }
        range[2] if range && range[0] <= code
      end
    end
  end
end
