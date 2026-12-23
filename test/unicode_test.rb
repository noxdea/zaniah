# frozen_string_literal: true
require_relative "test_helper"
require "stringio"

class UnicodeTest < Minitest::Test
  def test_grapheme_cell_width_uses_pinned_unicode_tables
    {"日本" => 4, "e\u0301" => 1, "👩🏽‍💻" => 2, "🇯🇵" => 2, "1️⃣" => 2}.each do |text, width|
      assert_equal width, Zaniah::Unicode.width(text)
    end
  end
  def test_tui_wide_cells_and_control_bytes_cannot_inject_terminal_commands
    output = StringIO.new
    window = Zaniah::Platform.open_window(backend: :tui, width: 160, height: 40, output: output)
    window.draw { Zaniah::Text.new("日🙂e\u0301\e[31m") }
    window.tick
    assert_includes output.string, "日🙂e\u0301␛[31m"
    refute_includes output.string, "\e[31m"
    assert_equal 20, Zaniah::Unicode.width(output.string.gsub(/\e\[[\d;]*[mH]/, "").split("\r\n").first)
    window.close
  end

  def test_boundary_lookup_agrees_with_clusters_of_the_whole_text
    text = "ab\r\ne\u0301\n\n👨‍👩‍👧🇯🇵\u0301\r\u0301日\n"
    offset = 0
    boundaries = [0] + text.grapheme_clusters.map { |cluster| offset += cluster.bytesize }
    (-1..text.bytesize + 1).each do |byte|
      assert_equal boundaries.include?(byte), Zaniah::Unicode.grapheme_boundary?(text, byte), byte
      assert_equal boundaries.reverse.find { |edge| edge < byte } || 0, Zaniah::Unicode.previous_boundary(text, byte), byte
      assert_equal boundaries.find { |edge| edge > byte } || text.bytesize, Zaniah::Unicode.next_boundary(text, byte), byte
    end
    assert_equal 0, Zaniah::Unicode.next_boundary("", 0)
  end
end
