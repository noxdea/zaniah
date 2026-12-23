# frozen_string_literal: true

module Zaniah
  module LengthUnits
    def px(value) = Length.new(value, :px)
    def rems(value) = Length.new(value, :rem)
    def percent(value) = Length.new(value, :percent)
    def fr(value) = Length.new(value, :fr)
    def minmax(min, max) = MinMax.new(min, max)

    def repeat(count, track)
      if %i[auto_fill auto_fit].include?(count)
        tracks = [track].flatten.freeze
        raise ArgumentError, "automatic repetition needs a track" if tracks.empty?
        return AutoRepeat.new(count, tracks)
      end
      raise ArgumentError, "repeat count must be a positive integer, auto_fill, or auto_fit" unless count.is_a?(Integer) && count.positive?
      Array.new(count, track)
    end
  end
end
