# frozen_string_literal: true

require_relative "test_helper"

class LineBreakTest < Minitest::Test
  def test_unicode_18_line_break_conformance
    checked, failures = 0, []
    File.foreach(File.expand_path("fixtures/unicode/LineBreakTest.txt", __dir__), encoding: "UTF-8") do |line|
      next if line.start_with?("#") || line.strip.empty?
      text, expected = +"", []
      line.split.each do |part|
        case part
        when "÷" then expected << text.bytesize
        when "×" then next
        else text << part.to_i(16).chr(Encoding::UTF_8)
        end
      end
      actual = Zaniah::Unicode::LineBreak.offsets(text)
      failures << [line.strip, actual] unless actual == expected[0...-1]
      checked += 1
    end
    assert_operator checked, :>, 19_000
    assert_empty failures.first(10), "#{failures.length}/#{checked} failed"
  end

  def test_words_numbers_and_punctuation_stay_together
    {
      "a foo -5 b" => ["a foo ", "-5 b"],
      "aaaa 10\u00A0km" => ["aaaa ", "10\u00A0km"],
      "aaaa b\u2011c" => ["aaaa ", "b\u2011c"],
      "予定2025-01-05" => ["予定", "2025-01-05"],
      "aa 한국어 말" => ["aa 한국", "어 말"]
    }.each do |text, expected|
      assert_equal expected, wrap(text, expected.map(&:length).max), text
    end
  end

  def test_kinsoku_modes
    assert_equal ["あ", "い、う"], wrap("あい、う", 2).then { |lines| [lines[0], lines[1..].join] }
    assert_equal ["あい、", "う"], wrap("あい、う", 2, kinsoku: :hanging)
    assert_equal ["あい", "、う"], wrap("あい、う", 2, kinsoku: :none)
  end

  private

  def wrap(text, width, **options)
    Zaniah::TextSystem::LineBreaker.new(text, **options).ranges(width, &:length).map { |range| text.byteslice(range) }
  end
end
