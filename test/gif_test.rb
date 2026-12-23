# frozen_string_literal: true

require_relative "test_helper"

class GifTest < Minitest::Test
  GIF = [
    "GIF89a".b, [1, 1, 0x80, 0, 0].pack("vvCCC"), [0, 0, 0, 255, 0, 0].pack("C*"),
    "!\xf9\x04\x01\x0a\x00\x00\x00".b, ",\x00\x00\x00\x00\x01\x00\x01\x00\x00\x02\x02D\x01\x00".b, ";".b
  ].join.b

  def test_decodes_gif_frame_to_rgba
    width, height, frames = Zaniah::GIF.decode(GIF)
    assert_equal [1, 1], [width, height]
    assert_equal 1, frames.length
    assert_equal [0, 0, 0, 0].pack("C4"), frames.first.pixels, "index 0 is the transparent index"
    assert_in_delta 0.1, frames.first.delay
  end

  def test_composites_frames_with_transparency_interlacing_and_disposal
    red, green, blue, clear = [255, 0, 0, 255], [0, 255, 0, 255], [0, 0, 255, 255], [0, 0, 0, 0]
    _width, _height, frames = Zaniah::GIF.decode(gif(2, 3,
      frame([1, 1, 2, 2, 3, 3], width: 2, height: 3, interlaced: true, disposal: 1),
      frame([0, 2], left: 1, top: 1, width: 1, height: 2, transparent: 0, disposal: 3),
      frame([3, 3], left: 1, top: 0, width: 2, height: 1, disposal: 2),
      frame([0], width: 1, height: 1, transparent: 0)))
    base = [red, red, blue, blue, green, green]
    assert_equal base, pixels(frames[0])
    assert_equal [red, red, blue, blue, green, green], pixels(frames[1])
    assert_equal [red, blue, blue, blue, green, green], pixels(frames[2])
    assert_equal [red, clear, blue, blue, green, green], pixels(frames[3])
  end

  def test_rejects_images_that_promise_more_pixels_than_they_carry
    truncated = gif(4, 4, frame([1] * 4, width: 4, height: 4))
    assert_raises(ArgumentError) { Zaniah::GIF.decode(truncated) }
    unterminated = frame([1], width: 2, height: 1)
    unterminated = unterminated.byteslice(0, 18) + "\x02\x01\x0c\x00".b
    assert_raises(ArgumentError) { Zaniah::GIF.decode(gif(2, 1, unterminated)) }
  end

  def test_limits_frame_dimensions_and_total_animation_size
    oversized = gif(1, 1, frame([1], width: 65_535, height: 65_535))
    assert_raises(ArgumentError) { Zaniah::GIF.decode(oversized) }
    frames = Array.new(17) { frame([1], width: 1, height: 1) }
    assert_equal 16, Zaniah::GIF.decode(gif(4, 4, *frames.first(16)), max_pixels: 16).last.length
    assert_raises(ArgumentError) { Zaniah::GIF.decode(gif(4, 4, *frames), max_pixels: 16) }
  end

  def test_accepts_bytes_tagged_with_a_text_encoding
    assert_equal [1, 1], Zaniah::GIF.decode(GIF.dup.force_encoding(Encoding::UTF_8)).first(2)
  end

  private

  def pixels(frame) = frame.pixels.bytes.each_slice(4).to_a

  def gif(width, height, *frames)
    palette = [0, 0, 0, 255, 0, 0, 0, 255, 0, 0, 0, 255].pack("C*")
    "GIF89a".b + [width, height, 0x81, 0, 0].pack("vvC3") + palette + frames.join + ";".b
  end

  # Codes stay three bits wide because a clear code precedes every index.
  def frame(indices, width:, height:, left: 0, top: 0, interlaced: false, disposal: 0, transparent: nil)
    bits = [*indices.flat_map { |index| [4, index] }, 5].map { |code| code.to_s(2).rjust(3, "0").reverse }.join
    data = [bits].pack("b*")
    "!\xf9\x04".b + [disposal << 2 | (transparent ? 1 : 0), 0, transparent || 0, 0].pack("CvCC") +
      ",".b + [left, top, width, height, interlaced ? 0x40 : 0, 2, data.bytesize].pack("v4C3") + data + "\0".b
  end
end
