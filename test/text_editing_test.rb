# frozen_string_literal: true

require_relative "test_helper"
require "zaniah/ui"

class TextEditingTest < Minitest::Test
  def test_pointer_keyboard_text_and_ime_editing
    text = Zaniah::Text.new("ab").editable
    window = Zaniah::Platform.open_window(width: 100, height: 30)
    window.render(text)
    window.input(Zaniah::Input::MouseDown.new(Zaniah::Point.new(16, 5), :left, [], 1))
    window.input(Zaniah::Input::MouseUp.new(Zaniah::Point.new(16, 5), :left, []))
    assert_equal Zaniah::TextSelection.new(2), text.selection
    refute window.dispatcher.focus_visible?

    window.input(Zaniah::Input::TextInput.new("é"))
    assert_equal "abé", text.buffer.to_s
    window.input(Zaniah::Input::Composition.new("に", [3, 0]))
    window.render(text)
    assert_equal "abéに", window.text_runs.last[2]
    assert window.ime_state

    window.input(Zaniah::Input::Composition.new("", [0, 0]))
    window.input(Zaniah::Input::TextInput.new("本"))
    assert_equal "abé本", text.buffer.to_s
    window.input(Zaniah::Input::KeyDown.new("backspace", false))
    assert_equal "abé", text.buffer.to_s
    window.input(Zaniah::Input::KeyDown.new("shift-left", false))
    assert_equal "é", text.buffer.to_s.byteslice(text.selection.range)

    primary = RUBY_PLATFORM.include?("darwin") ? "cmd-a" : "ctrl-a"
    window.input(Zaniah::Input::KeyDown.new(primary, false))
    assert_equal 0...text.buffer.bytesize, text.selection.range
  ensure
    window&.close
  end

  def test_text_field_keeps_the_caret_inside_the_box
    field = Zaniah::UI::TextField.new("abcdefghijklmnopqrstuvwxyz")
    window = draw_field(field, 120)
    box = field.root.children.first.layout_node.bounds
    assert_equal box.x + 11, run_x(window)

    press(window, box.x + 12, box.y + 18)
    type_key(window, "end")
    assert_equal 26, field.caret
    caret = window.ime_state
    assert_operator caret.x, :<, box.right - 9
    assert_operator run_x(window), :<, box.x

    press(window, caret.x, box.y + 18)
    assert_equal 26, field.caret
    press(window, box.x + 12, box.y + 18)
    assert_operator field.caret, :>, 10

    type_key(window, "home")
    assert_equal box.x + 11, run_x(window)
    type_key(window, "end")
    window.dispatcher.focus(nil)
    window.request_frame
    window.tick
    assert_equal box.x + 11, run_x(window)
  ensure
    window&.close
  end

  def test_text_area_grows_to_max_rows_and_then_scrolls
    area = Zaniah::UI::TextArea.new("1", rows: 2, max_rows: 3)
    window = draw_field(area, 200)
    height = -> { area.root.children.first.layout_node.bounds.height }
    rows_2 = height.call
    line = area.instance_variable_get(:@editor).font_size * 1.4
    box = area.root.children.first.layout_node.bounds
    press(window, box.x + 12, box.bottom - 8)
    type_key(window, "end")
    %w[2 3].each do |text|
      window.input(Zaniah::Input::KeyDown.new("enter", false))
      window.input(Zaniah::Input::TextInput.new(text))
    end
    window.request_frame
    window.tick
    assert_in_delta rows_2 + line, height.call
    first_row = -> { window.text_runs.find { |run| run[2] == "1" }[1] }
    top = first_row.call

    window.input(Zaniah::Input::KeyDown.new("enter", false))
    window.request_frame
    3.times { window.tick }
    assert_in_delta rows_2 + line, height.call
    assert_in_delta top - line, first_row.call

    window.input(Zaniah::Input::ScrollWheel.new(Zaniah::Point.new(box.x + 12, box.y + 12), Zaniah::Point.new(0, -100), nil, []))
    window.tick
    assert_in_delta top, first_row.call
    assert_raises(ArgumentError) { Zaniah::UI::TextArea.new(rows: 3, max_rows: 2) }
  ensure
    window&.close
  end

  def test_text_area_with_a_height_fills_and_clips_its_box
    area = Zaniah::UI::TextArea.new("line\n" * 20, label: "Notes").h(100)
    window = draw_field(area, 200)
    window.tick
    label, field = area.root.children
    assert_in_delta area.layout_node.bounds.bottom, field.layout_node.bounds.bottom
    assert_operator label.layout_node.bounds.bottom, :<=, field.layout_node.bounds.y
  ensure
    window&.close
  end

  def test_double_and_triple_click_selection
    text = Zaniah::Text.new("hello world", wrap: :word).w(50).selectable
    window = Zaniah::Platform.open_window(width: 50, height: 60)
    window.render(text)
    window.input(Zaniah::Input::MouseDown.new(Zaniah::Point.new(5, 5), :left, [], 2))
    assert_equal "hello", text.text.byteslice(text.selection.range)
    window.input(Zaniah::Input::MouseUp.new(Zaniah::Point.new(5, 5), :left, []))
    window.input(Zaniah::Input::MouseDown.new(Zaniah::Point.new(5, 5), :left, [], 3))
    assert_operator text.selection.range.size, :>, 0
  ensure
    window&.close
  end

  private

  def draw_field(field, width)
    window = Zaniah::Platform.open_window(width: width, height: 200)
    window.draw { Zaniah::Div.new.child(field) }
    window.tick
    window
  end

  def press(window, x, y)
    window.input(Zaniah::Input::MouseDown.new(Zaniah::Point.new(x, y), :left, [], 1))
    window.input(Zaniah::Input::MouseUp.new(Zaniah::Point.new(x, y), :left, []))
    window.request_frame
    window.tick
  end

  def type_key(window, key)
    window.input(Zaniah::Input::KeyDown.new(key, false))
    window.request_frame
    window.tick
  end

  def run_x(window) = window.text_runs.last[0]
end
