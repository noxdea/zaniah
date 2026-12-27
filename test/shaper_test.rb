# frozen_string_literal: true

require "test_helper"
require "alhena"
require "timeout"

class ShaperTest < Minitest::Test
  T = Zaniah::TextSystem
  class Font
    attr_reader :tables
    def initialize(**tables) = @tables = tables.transform_keys(&:to_s).transform_values { |value| Alhena::Binary.new(value) }
    def table(tag) = @tables.fetch(tag)
    def units_per_em = 1000
    def advance(_id, size:, vertical: false) = vertical ? size.to_f * 2 : size.to_f
    def ascent = 800
    def descent = -200
    def glyph_id(point, variation_selector: nil) = {"ل".ord => 2, "ا".ord => 3}.fetch(point, point)
  end

  def u16(*values) = values.flatten.map { |v| v & 0xffff }.pack("n*")
  def patch(bytes, offset, value) = bytes[offset, 2] = u16(value)
  def coverage(*ids) = u16(1, ids.flatten.length, ids)
  def classes(mapping) = u16(2, mapping.length, mapping.sort.flat_map { |glyph, value| [glyph, glyph, value] })

  def tagged(records)
    body, header = "".b, u16(records.length)
    records.each do |tag, value|
      header << tag << u16(2 + records.length * 6 + body.bytesize)
      body << value
    end
    header + body
  end

  def script_table(languages, required = 0xffff)
    language = ->(indices) { u16(0, required, indices.length, indices) }
    defaults = languages[nil] && language.call(languages[nil])
    others = languages.reject { |tag, _| tag.nil? }
    header, body = u16(0, others.length), (defaults || "".b)
    patch(header, 0, 4 + others.length * 6) if defaults
    others.each do |tag, indices|
      header << tag << u16(4 + others.length * 6 + body.bytesize)
      body << language.call(indices)
    end
    header + body
  end

  def layout(lookups, features: {"liga" => [0]}, scripts: {"latn" => {nil => [0]}}, required: 0xffff)
    script_list = tagged(scripts.transform_values { |languages| script_table(languages, required) })
    feature_list = tagged(features.transform_values { |indices| u16(0, indices.length, indices) })
    lookup_list = u16(lookups.length)
    body = "".b
    lookups.each { |value| lookup_list << u16(2 + lookups.length * 2 + body.bytesize); body << value }
    u16(1, 0, 10, 10 + script_list.bytesize, 10 + script_list.bytesize + feature_list.bytesize) + script_list + feature_list + lookup_list + body
  end

  def lookup(type, *subtables, flags: 0, mark_set: 0)
    header_size = 6 + subtables.length * 2 + (flags & 16 != 0 ? 2 : 0)
    header, body = u16(type, flags, subtables.length), "".b
    subtables.each { |subtable| header << u16(header_size + body.bytesize); body << subtable }
    header << u16(mark_set) if flags & 16 != 0
    header + body
  end

  def single(mapping)
    ids = mapping.keys.sort
    u16(2, 6 + ids.length * 2, ids.length, ids.map { |id| mapping[id] }) + coverage(ids)
  end

  def ligature(input, output)
    set = u16(1, 4, output, input.length, input.drop(1))
    u16(1, 8 + set.bytesize, 1, 8) + set + coverage(input.first)
  end

  def chained(format, input:, back: [], ahead: [], actions:)
    if format == 3
      header, fixups = u16(3), []
      [back, input, ahead].each do |sequence|
        header << u16(sequence.length)
        sequence.each { |id| fixups << [header.bytesize, id]; header << u16(0) }
      end
      header << u16(actions.length, actions.flatten)
      fixups.each { |offset, id| patch(header, offset, header.bytesize); header << coverage(id) }
      return header
    end
    sequences = [back, input, ahead]
    if format == 2
      mappings = sequences.map { |sequence| sequence.uniq.each_with_index.to_h.transform_values { |index| index + 1 } }
      sequences = sequences.each_with_index.map { |sequence, i| sequence.map { |id| mappings[i].fetch(id) } }
    end
    b, i, a = sequences
    rule = u16(b.length, b, i.length, i.drop(1), a.length, a, actions.length, actions.flatten)
    set = u16(1, 4) + rule
    if format == 1
      u16(1, 8 + set.bytesize, 1, 8) + set + coverage(input.first)
    else
      header = u16(2, 0, 0, 0, 0, mappings[1].length + 1, Array.new(mappings[1].length + 1, 0))
      patch(header, 12 + mappings[1].fetch(input.first) * 2, header.bytesize)
      header << set
      patch(header, 2, header.bytesize)
      header << coverage(input.first)
      mappings.each_with_index { |mapping, index| patch(header, 4 + index * 2, header.bytesize); header << classes(mapping) }
      header
    end
  end

  def gdef(mapping, mark_classes: {}, mark_sets: [])
    header = u16(1, mark_sets.empty? ? 0 : 2, mark_sets.empty? ? 12 : 14, 0, 0, 0)
    header << u16(0) unless mark_sets.empty?
    header << classes(mapping)
    unless mark_classes.empty?
      patch(header, 10, header.bytesize)
      header << classes(mark_classes)
    end
    unless mark_sets.empty?
      patch(header, 12, header.bytesize)
      sets, body = u16(1, mark_sets.length), "".b
      mark_sets.each { |ids| sets << [4 + mark_sets.length * 4 + body.bytesize].pack("N"); body << coverage(ids) }
      header << sets << body
    end
    header
  end

  def glyphs(font, ids)
    ids.each_with_index.map { |id, i| T::Glyph.new(font, id, i, i + 1, i * 10, 10) }
  end

  def shape(font, ids, **options) = T::Shaper.new.shape(glyphs(font, ids), size: 10, **options)

  def test_all_chained_context_formats_match_backtrack_input_and_lookahead
    [1, 2, 3].each do |format|
      rule = chained(format, input: [3, 4], back: [2, 1], ahead: [5, 6], actions: [[1, 1]])
      font = Font.new(GSUB: layout([lookup(6, rule), lookup(1, single(4 => 40))]))
      assert_equal [1, 2, 3, 40, 5, 6], shape(font, [1, 2, 3, 4, 5, 6]).map(&:id)
      [[1, 9, 3, 4, 5, 6], [1, 2, 3, 9, 5, 6], [1, 2, 3, 4, 9, 6], [3, 4, 5, 6]].each do |ids|
        assert_equal ids, shape(font, ids).map(&:id)
      end
    end
  end

  def test_context_positions_survive_ligatures_and_ignored_marks
    [1, 2, 3].each do |format|
      # Sequence indices refer to the current matched sequence after edits.
      rule = chained(format, input: [1, 2, 3], actions: [[0, 1], [1, 2]])
      font = Font.new(GSUB: layout([lookup(6, rule, flags: 8), lookup(4, ligature([1, 2], 10), flags: 8), lookup(1, single(3 => 30))]), GDEF: gdef({1 => 1, 2 => 1, 3 => 1, 99 => 3}))
      result = shape(font, [1, 99, 2, 3])
      assert_equal [10, 99, 30], result.map(&:id)
      assert_equal [0, 3], [result.first.start, result.first.finish]
    end
  end

  def test_context_input_is_skipped_but_lookahead_is_not
    rule = chained(1, input: [1, 1], ahead: [1], actions: [[0, 1]])
    font = Font.new(GSUB: layout([lookup(6, rule), lookup(1, single(1 => 2))]))
    assert_equal [2, 1, 2, 1, 1], shape(font, [1, 1, 1, 1, 1]).map(&:id)
  end

  def test_mark_filtering_sets_and_attachment_classes
    [0x100, 0x10].each do |flags|
      # Mark 99 must be skipped, mark 98 must participate.
      font = Font.new(GSUB: layout([lookup(4, ligature([1, 98, 2], 10), flags: flags)]),
                      GDEF: gdef({1 => 1, 2 => 1, 98 => 3, 99 => 3}, mark_classes: {98 => 1, 99 => 2}, mark_sets: [[98]]))
      assert_equal [10, 99], shape(font, [1, 99, 98, 2]).map(&:id)
    end
  end

  def test_script_language_required_features_and_lookup_order
    font = Font.new(GSUB: layout([lookup(1, single(1 => 2)), lookup(1, single(2 => 3)), lookup(1, single(1 => 4))],
      features: {"liga" => [1, 0], "calt" => [2]}, scripts: {"latn" => {nil => [0], "TRK " => [1]}, "kana" => {nil => [1]}}))
    assert_equal [3], shape(font, [1]).map(&:id)
    assert_equal [4], shape(font, [1], language: "TRK ").map(&:id)
    assert_equal [4], shape(font, [1], script: "kana").map(&:id)
    assert_equal [1], shape(font, [1], script: "hani").map(&:id)
    required = Font.new(GSUB: layout([lookup(1, single(1 => 9))], features: {"rlig" => [0]}, scripts: {"DFLT" => {nil => []}}, required: 0))
    assert_equal [9], shape(required, [1], script: "hani").map(&:id)
  end

  def arabic_glyphs(font, text, ids)
    offset = 0
    text.each_char.zip(ids).map do |character, id|
      glyph = T::Glyph.new(font, id, offset, offset + character.bytesize, 0, 10)
      offset += character.bytesize
      glyph
    end
  end

  def test_arabic_joining_forms_apply_only_to_eligible_glyphs
    features = {"isol" => [0], "fina" => [1], "medi" => [2], "init" => [3]}
    tables = [10, 20, 30, 40].map { |id| lookup(1, single(1 => id)) }
    font = Font.new(GSUB: layout(tables, features: features, scripts: {"arab" => {nil => [0, 1, 2, 3]}}))
    text = "ببب"
    shaped = T::Shaper.new.shape(arabic_glyphs(font, text, [1, 1, 1]), size: 10, text: text, direction: :rtl)
    assert_equal [20, 30, 40], shaped.map(&:id)
    assert_equal [0, 10, 20], shaped.map(&:x)
    assert_equal [10], T::Shaper.new.shape(arabic_glyphs(font, "ب", [1]), size: 10, text: "ب").map(&:id)
    assert_equal [20, 99, 40], T::Shaper.new.shape(arabic_glyphs(font, "بَت", [1, 99, 1]), size: 10, text: "بَت", direction: :rtl).map(&:id)
  end

  def test_arabic_required_ligature_runs_after_contextual_forms
    features = {"init" => [0], "fina" => [1], "rlig" => [2]}
    tables = [lookup(1, single(2 => 12)), lookup(1, single(3 => 13)), lookup(4, ligature([12, 13], 90))]
    font = Font.new(GSUB: layout(tables, features: features, scripts: {"arab" => {nil => [0, 1, 2]}}, required: 2))
    text = "لا"
    shaped = T::Shaper.new.shape(arabic_glyphs(font, text, [2, 3]), size: 10, text: text, direction: :rtl)
    assert_equal [90], shaped.map(&:id)
    assert_equal [0, text.bytesize], [shaped.first.start, shaped.first.finish]

    database = Object.new
    database.define_singleton_method(:find) { font }
    database.define_singleton_method(:fallback) { |_point, _primary| font }
    line = T::Typesetter.new(font: font, font_db: database, shaper: T::Shaper.new).layout_line(text, size: 10)
    assert_equal [90], line.glyphs.map(&:id)
    assert_equal [0, text.bytesize], [line.glyphs.first.start, line.glyphs.first.finish]
    assert_equal [0, 2, 4], line.carets.map(&:first)
  end

  def test_vertical_substitutions_and_vmtx_advance
    font = Font.new(GSUB: layout([lookup(1, single(1 => 2)), lookup(1, single(2 => 3))],
      features: {"vert" => [0], "vrt2" => [1]}, scripts: {"kana" => {nil => [0, 1]}}),
      vhea: "", vmtx: "")
    shaped = shape(font, [1], script: "kana", writing_mode: :vertical_rl)
    assert_equal [3], shaped.map(&:id)
    assert_equal [20.0], shaped.map(&:advance)
    assert_equal [1], shape(font, [1], script: "kana", writing_mode: :vertical_rl,
      features: {"vert" => false, "vrt2" => false}).map(&:id)

    database = Object.new
    database.define_singleton_method(:find) { font }
    database.define_singleton_method(:fallback) { |_point, _primary| font }
    line = T::Typesetter.new(font: font, font_db: database).layout_line("あ", size: 10, writing_mode: :vertical_rl)
    assert_equal :vertical_rl, line.writing_mode
    assert_equal 20, line.width
    assert_equal [[0, 0.0], [3, 20.0]], line.carets
  end

  def pair(first, second, values1, values2 = [], first_format: 4, second_format: 0)
    set = u16(1, second, values1, values2)
    u16(1, 12 + set.bytesize, first_format, second_format, 1, 12) + set + coverage(first)
  end

  def test_pair_positioning_accumulates_all_lookups_and_both_value_records
    font = Font.new(GPOS: layout([lookup(2, pair(1, 2, [50, -100], [-20, -30], first_format: 5, second_format: 5)), lookup(2, pair(1, 2, [-40]))], features: {"kern" => [0, 1]}))
    result = shape(font, [1, 2, 3])
    assert_in_delta 0.5, result[0].x
    assert_in_delta 8.6, result[0].advance
    assert_in_delta 8.4, result[1].x
    assert_in_delta 9.7, result[1].advance
    assert_in_delta 18.3, result[2].x
  end

  def test_class_pair_matrix_and_extension_lookup
    # Two classes in each dimension; only class1/class1 changes advance.
    subtable = u16(2, 24, 4, 0, 30, 40, 2, 2, 0, 0, 0, -75) + coverage(1) + classes(1 => 1) + classes(2 => 1)
    extension = u16(1, 2) + [8].pack("N") + subtable
    font = Font.new(GPOS: layout([lookup(9, extension)], features: {"kern" => [0]}))
    assert_in_delta 9.25, shape(font, [1, 2]).first.advance
    assert_in_delta 10, shape(font, [1, 3]).first.advance
    gsub_extension = u16(1, 1) + [8].pack("N") + single(1 => 5)
    assert_equal [5], shape(Font.new(GSUB: layout([lookup(7, gsub_extension)])), [1]).map(&:id)
  end

  def test_device_deltas_and_pair_iteration_with_second_values
    [1, 2, 3].each do |format|
      bits = 1 << format
      packed_delta = ((1 << bits) - 1) << (16 - bits) # -1 at 10 ppem
      set = u16(1, 2, -100, 8, 10, 10, format, packed_delta)
      subtable = u16(1, 12 + set.bytesize, 0x44, 0, 1, 12) + set + coverage(1)
      font = Font.new(GPOS: layout([lookup(2, subtable)], features: {"kern" => [0]}))
      assert_in_delta 8, shape(font, [1, 2]).first.advance
    end
    # A present second record means that glyph is consumed by this lookup.
    font = Font.new(GPOS: layout([lookup(2, pair(1, 1, [-100], [-50], second_format: 4))], features: {"kern" => [0]}))
    assert_equal [9, 9.5, 9, 9.5], shape(font, [1, 1, 1, 1]).map(&:advance)
    overlap = Font.new(GPOS: layout([lookup(2, pair(1, 1, [-100]))], features: {"kern" => [0]}))
    assert_equal [9, 9, 9, 10], shape(overlap, [1, 1, 1, 1]).map(&:advance)
  end

  def test_multiple_alternate_and_reverse_substitution
    sequence = u16(1, 8, 1, 14) + coverage(1) + u16(2, 5, 6)
    assert_equal [5, 6, 2], shape(Font.new(GSUB: layout([lookup(2, sequence)])), [1, 2]).map(&:id)
    alternates = Font.new(GSUB: layout([lookup(3, sequence)], features: {"ss01" => [0]}))
    assert_equal [1], shape(alternates, [1]).map(&:id)
    assert_equal [5], shape(alternates, [1], features: {"ss01" => true}).map(&:id)
    # Each glyph sees the glyph after it as it is after the substitution.
    reverse = u16(1, 14, 0, 1, 22, 1, 5) + coverage(1) + u16(0) + coverage(5, 9)
    assert_equal [5, 5, 9, 1], shape(Font.new(GSUB: layout([lookup(8, reverse)])), [1, 1, 9, 1]).map(&:id)
  end

  def test_unchained_context_and_removed_glyphs
    rule = u16(1, 8, 1, 14) + coverage(1) + u16(1, 4) + u16(2, 1, 2, 1, 1)
    font = Font.new(GSUB: layout([lookup(5, rule), lookup(1, single(2 => 20))]))
    assert_equal [1, 20, 2], shape(font, [1, 2, 2]).map(&:id)
    removal = u16(1, 8, 1, 14) + coverage(2) + u16(0)
    result = shape(Font.new(GSUB: layout([lookup(2, removal)])), [1, 2, 3])
    assert_equal [[1, 0, 2], [3, 2, 3]], result.map { |glyph| [glyph.id, glyph.start, glyph.finish] }
  end

  def anchor(x, y) = u16(1, x, y)

  # Attaches mark 9, whose anchor is at 100, 0, to each row of anchors.
  def attachment(targets, rows)
    marks = u16(1, 0, 6) + anchor(100, 0)
    header = u16(1, 12, 12 + coverage(9).bytesize, 1)
    after = 12 + coverage(9).bytesize + coverage(targets).bytesize
    header + u16(after, after + marks.bytesize) + coverage(9) + coverage(targets) + marks + rows
  end

  def test_marks_attach_to_bases_ligatures_and_marks
    classes = gdef({1 => 1, 2 => 1, 9 => 3, 10 => 2})
    base = attachment([1], u16(1, 4) + anchor(600, 500))
    stacked = attachment([9], u16(1, 4) + anchor(100, 300))
    font = Font.new(GPOS: layout([lookup(4, base), lookup(6, stacked)], features: {"mark" => [0], "mkmk" => [1]},
      scripts: {"latn" => {nil => [0, 1]}}), GDEF: classes)
    result = shape(font, [1, 9, 9, 2])
    assert_equal [0.0, 5.0, 5.0, 10.0], result.map { |glyph| glyph.x.round(6) }
    assert_equal [0.0, -5.0, -8.0, 0.0], result.map { |glyph| glyph.y.round(6) }
    assert_equal [10.0, 0.0, 0.0, 10.0], result.map(&:advance)
    rtl = shape(font, [1, 9], direction: :rtl)
    assert_equal [[9, 5.0], [1, 0.0]], rtl.map { |glyph| [glyph.id, glyph.x.round(6)] }

    # The mark between the parts belongs to the first of them, the one after them to the last.
    parts = u16(1, 4) + u16(2, 6, 12) + anchor(200, 700) + anchor(800, 700)
    ligated = Font.new(GSUB: layout([lookup(4, ligature([1, 2], 10), flags: 8)]),
      GPOS: layout([lookup(5, attachment([10], parts))], features: {"mark" => [0]}), GDEF: classes)
    assert_equal [0.0, 1.0, 7.0], shape(ligated, [1, 9, 2, 9]).map { |glyph| glyph.x.round(6) }
  end

  def test_many_marks_on_one_letter_stay_fast
    base = attachment([1], u16(1, 4) + anchor(600, 500))
    font = Font.new(GPOS: layout([lookup(4, base)], features: {"mark" => [0]}), GDEF: gdef({1 => 1, 9 => 3}))
    result = Timeout.timeout(5) { shape(font, [1] + [9] * 20_000) }
    assert_equal [5.0], result.drop(1).map { |glyph| glyph.x.round(6) }.uniq
  end

  def test_cursive_connections_stack_glyphs
    entry_and_exit = u16(1, 10, 1, 16, 22) + coverage(1) + anchor(0, 200) + anchor(800, 0)
    font = Font.new(GPOS: layout([lookup(3, entry_and_exit)], features: {"curs" => [0]}))
    result = shape(font, [1, 1, 1])
    assert_equal [0.0, 8.0, 16.0], result.map { |glyph| glyph.x.round(6) }
    assert_equal [0.0, 2.0, 4.0], result.map { |glyph| glyph.y.round(6) }
  end

  def test_marks_without_positions_take_no_space_and_invisible_characters_vanish
    font = Font.new
    text = "a\u0327\u200Db"
    result = T::Shaper.new.shape(arabic_glyphs(font, text, [1, 2, 3, 4]), size: 10, text: text)
    assert_equal [1, 2, 0x20, 4], result.map(&:id)
    assert_equal [10, 0.0, 0.0, 10], result.map(&:advance)
  end

  def test_mark_order_that_fonts_expect
    order = ->(text) { Zaniah::Unicode::MarkOrder.characters(text) }
    assert_equal [["ب", 0, 2], ["\u0651", 2, 6], ["\u064E", 2, 6]], order.call("ب\u064E\u0651")
    assert_equal [["ก", 0, 3], ["\u0E4D", 3, 9], ["\u0E48", 3, 9], ["\u0E32", 3, 9]], order.call("ก\u0E48\u0E33")
    assert_equal [["e", 0, 1], ["\u0301", 1, 3], ["\u0302", 3, 5]], order.call("e\u0301\u0302")
  end

  # The glyphs of a font whose glyph ids are code points.
  def line(font, text)
    database = Object.new
    %i[find fallback].each { |name| database.define_singleton_method(name) { |*| font } }
    T::Typesetter.new(font: font, font_db: database).layout_line(text, size: 10).glyphs
  end

  def order(font, text) = line(font, text).map { |glyph| [glyph.id].pack("U") }.join

  def test_vowel_signs_stand_before_their_letters
    font = Font.new
    {"\u0915\u093F" => "\u093F\u0915", "\u0995\u09CB" => "\u09C7\u0995\u09BE", "\u0B95\u0BCA" => "\u0BC6\u0B95\u0BBE",
     "\u1780\u17C5" => "\u17C1\u1780\u17C5", "\u1780\u17D2\u179A" => "\u17D2\u179A\u1780", "\u1000\u1031" => "\u1031\u1000",
     "\uA98F\uA9BA" => "\uA9BA\uA98F", "\u0D9A\u0DD9" => "\u0DD9\u0D9A", "\u0915\u0915\u093F" => "\u0915\u093F\u0915"}.each do |text, expected|
      assert_equal expected, order(font, text), text
    end
    assert_equal [[0, 6]], line(font, "\u0915\u093F").map { |glyph| [glyph.start, glyph.finish] }.uniq
  end

  def test_signs_without_a_letter_get_a_dotted_circle
    font = Font.new
    {"\u093F" => "\u093F\u25CC", "\u17B6" => "\u25CC\u17B6", "\u102C" => "\u25CC\u102C", "\uA9BA" => "\uA9BA\u25CC",
     "\u0905\u093E" => "\u0905\u25CC\u093E", "\u0915 \u0941" => "\u0915 \u25CC\u0941"}.each do |text, expected|
      assert_equal expected, order(font, text), text
    end
  end

  def test_reph_and_conjuncts_follow_the_version_of_the_font
    rules = [lookup(4, ligature([0x930, 0x94D], 500)), lookup(4, ligature([0x915, 0x94D], 501))]
    font = Font.new(GSUB: layout(rules, features: {"rphf" => [0], "half" => [1]}, scripts: {"dev2" => {nil => [0, 1]}}))
    assert_equal [0x915, 500], line(font, "\u0930\u094D\u0915").map(&:id)
    assert_equal [0x93F, 501, 0x937], line(font, "\u0915\u094D\u0937\u093F").map(&:id)
    assert_equal [0x93F, 0x937, 500], line(font, "\u0930\u094D\u0937\u093F").map(&:id)
    # A joiner after the virama asks for the half form, a nonjoiner for the visible sign.
    assert_equal [501, 0x20], line(font, "\u0915\u094D\u200D").map(&:id)
    assert_equal [0x915, 0x94D, 0x20, 0x937], line(font, "\u0915\u094D\u200C\u0937").map(&:id)
  end

  def test_long_syllables_stay_fast
    font = Font.new
    result = Timeout.timeout(5) { [line(font, "\u0915" + "\u093F" * 10_000), line(font, "\uA98F" + "\uA9BA" * 10_000)] }
    assert_operator result.map(&:length).min, :>, 10_000
  end

  def test_joiners_shape_the_letters_beside_them
    features = {"init" => [0], "medi" => [1], "fina" => [2]}
    letters = [0x647, 0x645, 0x6CC, 0x62E]
    forms = [1, 2, 3].map { |form| lookup(1, single(letters.to_h { |id| [id, id + form * 0x1000] })) }
    font = Font.new(GSUB: layout(forms, features: features, scripts: {"arab" => {nil => [0, 1, 2]}}))
    assert_equal [0x1647], line(font, "\u0647\u200D").map(&:id) - [0x20]
    assert_equal ["x".ord, 0x20, 0x20, 0x1647, 0x20, "y".ord], line(font, "x \u0647\u200D y").map(&:id)
    assert_equal ["x".ord, 0x20, 0x3647, 0x20, 0x20, "y".ord], line(font, "x \u200D\u0647 y").map(&:id)
    assert_equal [0x62E, 0x20, 0x36CC, 0x1645].sort, line(font, "\u0645\u06CC\u200C\u062E").map(&:id).sort
  end

  def test_source_script_inference_and_empty_shape
    font = Font.new(GSUB: layout([lookup(1, single(1 => 2)), lookup(1, single(1 => 3))],
      features: {"liga" => [0], "calt" => [1]}, scripts: {"latn" => {nil => [0]}, "kana" => {nil => [1]}}))
    input = [T::Glyph.new(font, 1, 0, 1, 0, 10), T::Glyph.new(font, 1, 1, 4, 0, 10)]
    result = T::Shaper.new.shape(input, size: 10, text: "aあ")
    assert_equal [2, 3], result.map(&:id)
    assert_equal [0, 10], result.map(&:x)
    assert_empty T::Shaper.new.shape([], size: 10)
  end

  def test_bounds_reserved_values_and_recursive_lookups_fail_explicitly
    recursive = chained(3, input: [1], actions: [[0, 0]])
    assert_raises(Zaniah::Error) { shape(Font.new(GSUB: layout([lookup(6, recursive)])), [1]) }
    assert_raises(Zaniah::Error) { shape(Font.new(GSUB: layout([lookup(1, single(1 => 2), flags: 0x20)])), [1]) }
    bad_value = pair(1, 2, [0], first_format: 0x100)
    assert_raises(Zaniah::Error) { shape(Font.new(GPOS: layout([lookup(2, bad_value)], features: {"kern" => [0]})), [1, 2]) }
    assert_raises(Alhena::InvalidFont) { shape(Font.new(GSUB: layout([lookup(1, u16(2, 1000, 1, 5))])), [1]) }
  end

  def test_truncated_and_mutated_layout_tables_are_bounded
    tables = [1, 2, 3].map do |format|
      layout([lookup(6, chained(format, input: [1, 2], actions: [[1, 1]])), lookup(1, single(2 => 20))])
    end
    tables.each do |table|
      table.bytesize.times do |length|
        assert_raises(Zaniah::Error, Alhena::InvalidFont) { shape(Font.new(GSUB: table.byteslice(0, length)), [1, 2]) }
      end
    end
    random = Random.new(821)
    500.times do
      bytes = tables.sample(random: random).dup
      bytes.setbyte(random.rand(bytes.bytesize), random.rand(256))
      begin
        result = shape(Font.new(GSUB: bytes), [1, 2])
        assert_operator result.length, :<=, 2
      rescue Zaniah::Error, Alhena::InvalidFont
        assert true
      end
    end
  end
end
