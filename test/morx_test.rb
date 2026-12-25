# frozen_string_literal: true

require "test_helper"
require "alhena"

class MorxTest < Minitest::Test
  T = Zaniah::TextSystem
  class Font
    attr_reader :tables
    def initialize(**tables) = @tables = tables.transform_keys(&:to_s).transform_values { |value| Alhena::Binary.new(value) }
    def table(tag) = @tables.fetch(tag)
    def units_per_em = 1000
    def advance(id, size:, vertical: false) = id.to_f
    def ascent = 800
    def descent = -200
    def glyph_id(point, variation_selector: nil) = variation_selector ? 0 : point.ord
    def glyph_count = 100
  end

  def u16(*values) = values.flatten.pack("n*")
  def u32(*values) = values.flatten.pack("N*")
  def lookup(mapping) = u16(6, 4, mapping.length, 0, 0, 0, mapping.sort.flatten)

  # Rows of entry numbers for the classes end, other, deleted, line, and then those of the glyphs.
  def machine(classes, rows, entries, extra = [])
    header = 16 + extra.length * 4
    parts = [lookup(classes), u16(rows), u16(entries), *extra].map { |part| part + "\0" * (-part.bytesize % 4) }
    offsets = parts.each_index.map { |index| header + parts.first(index).sum(&:bytesize) }
    u32(rows.first.length, offsets) + parts.join
  end

  def morx(*subtables, features: [])
    body = subtables.map { |type, data, coverage| u32(12 + data.bytesize, type | coverage.to_i, 1) + data }.join
    settings = features.map { |type, setting, enable, disable| u16(type, setting) + u32(enable, disable) }.join
    u16(2, 0) + u32(1) + u32(1, 16 + settings.bytesize + body.bytesize, features.length, subtables.length) + settings + body
  end

  def shape(table, ids, **options)
    font = Font.new(morx: table)
    glyphs = ids.each_with_index.map { |id, index| T::Glyph.new(font, id, index, index + 1, 0, id.to_f) }
    T::Shaper.new.shape(glyphs, size: 10, **options)
  end

  # Glyphs 1 and 2 become 12.
  def ligature
    machine({1 => 4, 2 => 5}, [[0, 0, 0, 0, 1, 0], [0, 0, 0, 0, 1, 2]], [[0, 0, 0], [1, 0x8000, 0], [0, 0xa000, 0]],
      [u32(0x3fffffff, 0x80000000 | 0x3fffffff), u16(0, 1), u16(11, 12)])
  end

  def test_ligatures_join_their_text_and_take_the_new_advance
    shaped = shape(morx([2, ligature]), [1, 1, 2, 3])
    assert_equal [1, 12, 3], shaped.map(&:id)
    assert_equal [[0, 1], [1, 3], [3, 4]], shaped.map { |glyph| [glyph.start, glyph.finish] }
    assert_equal [0, 1, 13], shaped.map(&:x)
  end

  def test_features_and_directions_select_subtables
    table = morx([2, ligature], features: [[1, 2, 1, 0xffffffff], [1, 3, 0, 0xfffffffe]])
    assert_equal [12], shape(table, [1, 2]).map(&:id)
    assert_equal [1, 2], shape(table, [1, 2], features: {"liga" => false}).map(&:id)
    assert_equal [1, 2], shape(table, [1, 2], writing_mode: :vertical_rl).map(&:id)
    assert_equal [12], shape(morx([2, ligature, 0x80000000]), [1, 2], writing_mode: :vertical_rl).map(&:id)
    # A line from right to left is read from its end unless the subtable asks for logical order.
    assert_equal [2, 1], shape(table, [1, 2], direction: :rtl).map(&:id)
    assert_equal [12], shape(morx([2, ligature, 0x10000000]), [1, 2], direction: :rtl).map(&:id)
    assert_equal [12], shape(morx([2, ligature, 0x40000000]), [2, 1]).map(&:id)
  end

  def test_contextual_and_plain_substitution
    # A 1 turns into 5 once a 2 follows it, and that 2 into 6.
    context = machine({1 => 4, 2 => 5}, [[0, 0, 0, 0, 1, 0], [0, 0, 0, 0, 1, 2]],
      [[0, 0, 0xffff, 0xffff], [1, 0x8000, 0xffff, 0xffff], [0, 0, 0, 1]],
      [u32(8, 8 + lookup({1 => 5}).bytesize) + lookup({1 => 5}) + lookup({2 => 6})])
    assert_equal [2, 5, 6, 1], shape(morx([1, context]), [2, 1, 2, 1]).map(&:id)
    assert_equal [2, 9, 9, 2], shape(morx([1, context], [4, lookup({5 => 9, 6 => 9})]), [2, 1, 2, 2]).map(&:id)
  end

  def test_lookup_formats
    tables = [
      u16(0, (0...100).map { |id| id == 3 ? 30 : id }),
      u16(2, 6, 1, 0, 0, 0, 4, 3, 30),
      u16(4, 6, 1, 0, 0, 0, 4, 3, 18, 30, 30),
      u16(8, 3, 1, 30)
    ]
    tables.each { |table| assert_equal [2, 30], shape(morx([4, table]), [2, 3]).map(&:id) }
  end

  def test_rearrangement_moves_glyphs_and_joins_their_text
    # The verb 1 moves the first glyph behind the last one.
    move = machine({1 => 4, 2 => 5}, [[0, 0, 0, 0, 1, 0], [0, 0, 0, 0, 1, 2]], [[0, 0], [1, 0x8000], [0, 0x2001]])
    shaped = shape(morx([0, move]), [3, 1, 2, 4])
    assert_equal [3, 2, 1, 4], shaped.map(&:id)
    assert_equal [[0, 1], [1, 3], [1, 3], [3, 4]], shaped.map { |glyph| [glyph.start, glyph.finish] }
  end

  def test_insertion_adds_glyphs_and_stops_when_it_does_not_end
    insertion = ->(flags, glyphs) { machine({1 => 4}, [[0, 0, 0, 0, 1]], [[0, 0, 0xffff, 0xffff], [0, flags, 0, 0xffff]], [u16(glyphs)]) }
    assert_equal [1, 7, 8, 2], shape(morx([5, insertion.call(2 << 5, [7, 8])]), [1, 2]).map(&:id)
    assert_equal [7, 1, 2], shape(morx([5, insertion.call(0x0800 | 1 << 5, [7])]), [1, 2]).map(&:id)
    assert_equal [1, 2], shape(morx([5, insertion.call(0x4800 | 31 << 5, [1] * 31)]), [1, 2]).map(&:id)
  end

  def test_a_damaged_table_leaves_the_text
    table = morx([2, ligature])
    (0...table.bytesize - 4).step(3) { |size| assert_equal [1, 2], shape(table.byteslice(0, size), [1, 2]).map(&:id) }
    [4, 16, 20].each do |count|
      damaged = table.dup
      damaged[count, 4] = [0xffffffff].pack("N")
      assert_equal [1, 2], shape(damaged, [1, 2]).map(&:id)
    end
    random = Random.new(1)
    300.times do
      damaged = table.dup
      3.times { damaged.setbyte(random.rand(damaged.bytesize), random.rand(256)) }
      assert_operator shape(damaged, [1, 2, 1, 2]).length, :<=, 100
    end
  end

  def test_emoji_sequences_come_from_one_font_and_unknown_variants_keep_the_character
    text, emoji = Font.new, Font.new
    database = Object.new
    database.define_singleton_method(:find) { text }
    database.define_singleton_method(:fallback) { |point, primary| point >= 0x1F000 ? emoji : primary }
    typesetter = T::Typesetter.new(font: text, font_db: database, shaper: T::Shaper.new)
    fonts = ->(value) { typesetter.layout_line(value, size: 10).glyphs.map { |glyph| glyph.font.equal?(emoji) ? :emoji : :text } }
    assert_equal %i[text emoji emoji text], fonts.call("a1\u{FE0F}\u{20E3}1")
    assert_equal %i[emoji emoji emoji text], fonts.call("\u{1F468}\u{200D}\u{1F467}b")
    assert_equal %i[text text text], fonts.call("a\u{200D}b")
    line = typesetter.layout_line("\u{2764}\u{FE0F}", size: 10)
    assert_equal [0x2764], line.glyphs.map(&:id)
    assert_equal [0, 6], [line.glyphs.first.start, line.glyphs.first.finish]
  end

  def test_letters_and_marks_use_the_composed_glyph_if_the_font_has_it
    font = Font.new
    def font.glyph_id(point, variation_selector: nil) = point == 0x00E4 ? 0 : point
    typesetter = T::Typesetter.new(font: font, font_db: Struct.new(:find) { def fallback(_point, primary) = primary }.new(font), shaper: T::Shaper.new)
    line = typesetter.layout_line("e\u{301}a\u{308}か\u{3099}\u{1112}\u{1161}\u{11AB}", size: 10)
    assert_equal ["é".ord, "a".ord, 0x308, "が".ord, "한".ord], line.glyphs.map(&:id)
    assert_equal [0, 3, 4, 6, 12], line.glyphs.map(&:start)
    assert_equal line.width, line.glyphs.sum(&:advance)
  end

  Face = Struct.new(:families, :weight, :style)

  def test_fallback_prefers_fonts_for_the_script_and_never_placeholders
    faces = [[".LastResort", 400], ["Any", 400], ["Geeza Pro", 700], ["Geeza Pro", 400], ["Tamil Sangam MN", 400],
      ["Hiragino Maru Gothic Pro", 400], ["Hiragino Sans", 300]].map { |name, weight| Face.new([name], weight, :normal) }
    first = ->(character) { T::Fallback.order(faces, T::Fallback.preference(character.ord)).first }
    assert_same faces[3], first.call("س")
    assert_same faces[4], first.call("த")
    assert_same faces[6], first.call("あ")
    assert_same faces[1], first.call("ა")
    refute_includes T::Fallback.order(faces, nil), faces[0]
  end
end
