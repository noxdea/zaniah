# frozen_string_literal: true

module Zaniah
  module TextSystem
    # y is the distance below the baseline, such as that of a mark placed on its letter.
    Glyph = Data.define(:font, :id, :start, :finish, :x, :advance, :y) do
      def initialize(font:, id:, start:, finish:, x:, advance:, y: 0.0) = super
    end
  end
end
