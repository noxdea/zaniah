# frozen_string_literal: true

require_relative "test_helper"
require "tempfile"
require "zaniah/ui"

class ImageFitTest < Minitest::Test
  T = Zaniah

  # Red, green, and blue thirds, 60 by 20 pixels.
  THIRDS = T::PNG.encode(60, 20, (["\xff\x00\x00\xff", "\x00\xff\x00\xff", "\x00\x00\xff\xff"].map { |color| color.b * 20 }.join) * 20)

  def render(element, width: 60, height: 60)
    window = T::Platform::Headless::Window.new(width: width, height: height)
    window.draw { T::Div.new.style(align_items: :start).flex_col.w(width).h(height).bg("#fff").child(element) }
    window.tick
    ->(x, y) { window.device.pixels.byteslice((y * width + x) * 4, 3).bytes }
  end

  def image = T::Image.from_bytes(THIRDS)

  def test_cover_crops_the_sides_and_contain_shows_everything
    pixel = render(image.fit(:cover).w(60).h(60))
    assert_equal [[0, 255, 0]] * 3, [pixel.(1, 1), pixel.(30, 30), pixel.(58, 58)]

    pixel = render(image.fit(:contain).w(60).h(60))
    assert_equal [[255, 255, 255], [255, 0, 0], [0, 0, 255], [255, 255, 255]], [pixel.(1, 1), pixel.(1, 30), pixel.(58, 30), pixel.(30, 58)]

    pixel = render(image.w(60).h(60))
    assert_equal [[255, 0, 0], [0, 0, 255]], [pixel.(1, 1), pixel.(58, 58)]
    assert_raises(ArgumentError) { image.fit(:zoom) }
  end

  def test_fitted_images_derive_the_missing_side
    pixel = render(image.fit(:contain).w(30))
    assert_equal [[0, 0, 255], [255, 255, 255]], [pixel.(28, 8), pixel.(15, 12)]
    pixel = render(image.fit(:cover).h(10))
    assert_equal [[0, 0, 255], [255, 255, 255]], [pixel.(28, 8), pixel.(32, 5)]
  end

  def test_rounded_corners_and_transparent_edges
    pixel = render(image.fit(:cover).w(40).h(40).rounded([20, 0, 0, 0]))
    assert_equal [[255, 255, 255], [0, 255, 0], [0, 255, 0]], [pixel.(2, 2), pixel.(38, 1), pixel.(1, 38)]

    # Columns of opaque red beside transparent black average to half red over white.
    stripes = T::PNG.encode(80, 80, "\xff\x00\x00\xff\x00\x00\x00\x00".b * 40 * 80)
    red, green, blue = render(T::Image.from_bytes(stripes).fit(:contain).w(20).h(20)).(10, 10)
    assert_equal 255, red
    assert_in_delta 128, green, 2
    assert_equal green, blue
  end

  def test_large_fitted_images_draw_the_crop_without_scaling
    pixel = render(image.fit(:cover).w(300).h(300), width: 300, height: 300)
    assert_equal [[0, 255, 0]] * 2, [pixel.(2, 2), pixel.(297, 297)]
  end

  def test_avatar_images_are_round
    Tempfile.create(["avatar", ".png"]) do |file|
      file.binmode
      file.write(THIRDS)
      file.close
      pixel = render(T::UI::Avatar.new("Ada", image: file.path, size: 40))
      assert_equal [[255, 255, 255], [0, 255, 0], [0, 255, 0]], [pixel.(1, 1), pixel.(20, 1), pixel.(4, 20)]
    end
  end
end
