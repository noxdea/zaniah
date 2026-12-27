# frozen_string_literal: true

module Zaniah
  module TextSystem
    # y is the distance below the baseline, such as that of a mark placed on its letter.
    Glyph = Data.define(:font, :id, :start, :finish, :x, :advance, :y) do
      if Data == Struct
        def initialize(*values, y: 0.0, **fields)
          values = (members - [:y]).map { |member| fields.fetch(member) } if fields.any?
          values = [*values, y] if values.length == 6
          raise ArgumentError, "wrong number of members" unless values.length == 7
          super(*values)
          freeze
        end
      else
        def initialize(font:, id:, start:, finish:, x:, advance:, y: 0.0) = super
      end
    end
  end
end
