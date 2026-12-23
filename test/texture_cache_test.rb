# frozen_string_literal: true

require_relative "test_helper"
require "zaniah/gpu/texture_cache"

class TextureCacheTest < Minitest::Test
  def setup
    @created, @destroyed = [], []
  end

  def test_drops_the_least_recently_drawn_textures_over_the_byte_limit
    cache = cache(max_bytes: 3 * 16)
    a, b, c, d = Array.new(4) { Zaniah::GPU::Texture.new(2, 2) }
    [[a], [b], [c], [a], [d]].each { |textures| frame(cache, textures) }
    assert_equal [b], @destroyed
    frame(cache, [a, c, d])
    assert_equal [a, b, c, d], @created
    frame(cache, [b])
    assert_equal [a, b, c, d, b], @created
    assert_equal [b, a], @destroyed
  end

  def test_keeps_every_texture_of_the_current_frame
    cache = cache(max_bytes: 16, max_entries: 1)
    textures = Array.new(5) { Zaniah::GPU::Texture.new(2, 2) }
    3.times { frame(cache, textures) }
    assert_equal textures, @created
    assert_empty @destroyed
    frame(cache, [textures.last])
    assert_equal textures[0, 4], @destroyed
  end

  def test_limits_the_number_of_small_textures_and_clears
    cache = cache(max_entries: 2)
    textures = Array.new(4) { Zaniah::GPU::Texture.new(1, 1, format: :r8) }
    textures.each { |texture| frame(cache, [texture]) }
    assert_equal textures[0, 2], @destroyed
    cache.clear
    assert_equal textures, @destroyed
  end

  private

  def cache(**limits) = Zaniah::GPU::TextureCache.new(**limits) { |native| @destroyed << native }

  def frame(cache, textures)
    textures.each do |texture|
      native = cache.fetch(texture) do
        @created << texture
        texture
      end
      assert_same texture, native
    end
    cache.finish_frame
  end
end
