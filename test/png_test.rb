# frozen_string_literal: true

require_relative "test_helper"

class PngTest < Minitest::Test
  ADAM7 = [[0, 0, 8, 8], [4, 0, 8, 8], [0, 4, 4, 8], [2, 0, 4, 4], [0, 2, 2, 4], [1, 0, 2, 2], [0, 1, 1, 2]].freeze

  def test_decodes_indexed_images_at_every_depth_with_transparency
    palette, transparency = [[10, 20, 30], [40, 50, 60], [70, 80, 90]], [0, 128]
    expected = [[10, 20, 30, 0], [40, 50, 60, 128], [70, 80, 90, 255]]
    {1 => [0, 1, 1, 0, 1], 2 => [0, 1, 2, 1, 0], 4 => [2, 1, 0, 1, 2], 8 => [0, 2, 1, 2, 0]}.each do |depth, indices|
      bytes = png([indices.map { |index| [index] }], depth: depth, type: 3,
        extra: {"PLTE" => palette.flatten.pack("C*"), "tRNS" => transparency.pack("C*")})
      assert_equal [5, 1, indices.flat_map { |index| expected[index] }], decode(bytes), "depth #{depth}"
    end
  end

  def test_scales_gray_and_wide_samples_to_eight_bits
    {1 => {0 => 0, 1 => 255}, 2 => {1 => 85, 2 => 170}, 4 => {1 => 17, 15 => 255}, 8 => {7 => 7}, 16 => {0 => 0, 0x80ff => 128, 0xffff => 255}}.each do |depth, values|
      bytes = png([values.keys.map { |value| [value] }], depth: depth, type: 0)
      assert_equal values.values.flat_map { |gray| [gray, gray, gray, 255] }, decode(bytes).last, "depth #{depth}"
    end
    assert_equal [1, 2, 3, 255], decode(png([[[0x0101, 0x0202, 0x0303]]], depth: 16, type: 2)).last
    assert_equal [9, 9, 9, 128], decode(png([[[0x0909, 0x8080]]], depth: 16, type: 4)).last
    assert_equal [1, 2, 3, 4], decode(png([[[0x0101, 0x0202, 0x0303, 0x0404]]], depth: 16, type: 6)).last
  end

  def test_applies_color_keys_to_matching_samples_only
    gray = png([[[5], [6]]], depth: 8, type: 0, extra: {"tRNS" => [5].pack("n")})
    assert_equal [5, 5, 5, 0, 6, 6, 6, 255], decode(gray).last
    rgb = png([[[1, 2, 3], [1, 2, 4]]], depth: 8, type: 2, extra: {"tRNS" => [1, 2, 3].pack("n3")})
    assert_equal [1, 2, 3, 0, 1, 2, 4, 255], decode(rgb).last
    wide = png([[[0x0101], [0x0102]]], depth: 16, type: 0, extra: {"tRNS" => [0x0101].pack("n")})
    assert_equal [1, 1, 1, 0, 1, 1, 1, 255], decode(wide).last
  end

  def test_interlaced_images_match_their_sequential_form
    [[1, 1], [3, 2], [9, 11]].each do |width, height|
      {[0, 1] => 1, [2, 8] => 3, [3, 4] => 1, [6, 8] => 4}.each do |(type, depth), channels|
        rows = Array.new(height) { |y| Array.new(width) { |x| Array.new(channels) { |c| (x * 7 + y * 13 + c * 5) % (1 << depth) } } }
        extra = type == 3 ? {"PLTE" => (0...48).to_a.pack("C*")} : {}
        sequential = decode(png(rows, depth: depth, type: type, extra: extra))
        assert_equal [width, height, width * height * 4], [*sequential.first(2), sequential.last.length]
        assert_equal sequential, decode(png(rows, depth: depth, type: type, extra: extra, interlace: 1))
      end
    end
  end

  def test_reconstructs_every_filter
    raw = [[0, 10, 20, 30], [1, 5, 1, 255], [2, 1, 2, 3], [3, 4, 5, 6], [4, 7, 8, 9]].flatten.pack("C*")
    bytes = container([3, 5, 8, 0, 0, 0, 0].pack("NNC5"), Zlib::Deflate.deflate(raw))
    rows = [[10, 20, 30], [5, 6, 5], [6, 8, 8], [7, 12, 16], [14, 22, 31]]
    assert_equal rows.flatten, decode(bytes).last.each_slice(4).map(&:first)
  end

  def test_rejects_malformed_images
    assert_raises(ArgumentError) { decode(png([[[0]]], depth: 8, type: 3)) }
    assert_raises(ArgumentError) { decode(png([[[2]]], depth: 8, type: 3, extra: {"PLTE" => "\0" * 6})) }
    assert_raises(ArgumentError) { decode(png([[[0]]], depth: 4, type: 2)) }
    assert_raises(ArgumentError) { decode(container([1, 1, 8, 0, 0, 0, 0].pack("NNC5"), "not deflate")) }
    interlaced = png([[[0]] * 9] * 9, depth: 8, type: 0, interlace: 1)
    assert_raises(ArgumentError) { Zaniah::PNG.decode(interlaced, max_pixels: 80) }
  end

  def test_accepts_bytes_tagged_with_a_text_encoding
    bytes = Zaniah::PNG.encode(1, 1, "\xff\0\0\xff".b).force_encoding(Encoding::UTF_8)
    assert_equal [1, 1], Zaniah::PNG.decode(bytes).first(2)
    assert_equal [1, 1], Zaniah::Image.from_bytes(bytes).texture.then { |texture| [texture.width, texture.height] }
  end

  private

  def decode(bytes)
    width, height, rgba = Zaniah::PNG.decode(bytes)
    [width, height, rgba.bytes]
  end

  def png(rows, depth:, type:, interlace: 0, extra: {})
    passes = interlace == 1 ? ADAM7 : [[0, 0, 1, 1]]
    raw = passes.flat_map do |x, y, dx, dy|
      (y...rows.length).step(dy).filter_map do |row|
        pixels = (x...rows[row].length).step(dx).flat_map { |column| rows[row][column] }
        "\0".b + [pixels.map { |value| value.to_s(2).rjust(depth, "0") }.join].pack("B*") unless pixels.empty?
      end
    end.join
    container([rows.first.length, rows.length, depth, type, 0, 0, interlace].pack("NNC5"), Zlib::Deflate.deflate(raw), extra)
  end

  def container(header, compressed, extra = {})
    chunks = {"IHDR" => header, **extra, "IDAT" => compressed, "IEND" => ""}
    Zaniah::PNG::SIGNATURE + chunks.map { |kind, data| Zaniah::PNG.chunk(kind, data.b) }.join
  end
end
