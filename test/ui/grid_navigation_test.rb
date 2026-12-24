# frozen_string_literal: true

require_relative "../test_helper"
require "zaniah/ui"

class GridNavigationTest < Minitest::Test
  UI = Zaniah::UI

  def setup
    @grid = UI::Grid.new(rows: 6, columns: 4) { |row, column, *| "#{row},#{column}" }
    @app = Zaniah::App.new
    grid = @grid
    @window = @app.open_window(backend: :headless, width: 400, height: 200) { grid }
    @window.tick
  end

  def teardown
    @window.close
    @app.executor.shutdown
  end

  def test_keys_continue_from_a_selection_set_by_the_application
    @grid.selection = [area(3, 2)]
    assert_equal [area(4, 2)], press(:next_option)
    @grid.selection = [area(1, 1)]
    assert_equal [UI::Grid::Area.new(rows: 1...3, columns: 1...2)], press(:extend_next)
  end

  def test_an_equal_selection_keeps_the_current_cell
    press(:extend_next)
    press(:extend_next)
    @grid.selection = @grid.selection.dup
    assert_equal [UI::Grid::Area.new(rows: 0...4, columns: 0...1)], press(:extend_next)
  end

  def test_keys_step_over_hidden_rows_and_columns
    @grid.hide_rows([0, 2, 3, 5], hidden: true)
    @grid.hide_columns([1], hidden: true)
    @grid.selection = [area(1, 0)]
    assert_equal [area(4, 0)], press(:next_option)
    assert_equal [area(4, 0)], press(:next_option)
    assert_equal [area(4, 2)], press(:next_column)
    assert_equal [area(1, 2)], press(:first)
    assert_equal [area(1, 2)], press(:previous_option)
    assert_equal [area(4, 2)], press(:last)
  end

  private

  def area(row, column) = UI::Grid::Area.new(rows: row...(row + 1), columns: column...(column + 1))

  def press(action)
    @window.dispatcher.focus(@grid.focus_handle)
    assert @window.dispatcher.perform(action), action
    @window.tick
    @grid.selection
  end
end
