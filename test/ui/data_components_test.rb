# frozen_string_literal: true

require_relative "../test_helper"
require "zaniah/ui"

class DataComponentsTest < Minitest::Test
  T = Zaniah

  def setup
    @clock = T::TestClock.new
    @app = T::App.new(clock: @clock)
    @window = @app.open_window(width: 640, height: 480)
  end

  def teardown
    @window.close
    @app.executor.shutdown
  end

  def render(component)
    @window.draw { component }
    @window.request_frame
    @window.tick
    component
  end

  def test_table_sorts_selects_resizes_edits_and_virtualizes
    rows = Array.new(10_000) { |index| {id: index, name: "Row #{10_000 - index}"} }
    table = render(T::UI::DataGrid.new(rows,
      columns: [{key: :id, width: 80}, {key: :name, width: 140, editable: true}],
      height: 160, selection: :multiple, row_key: ->(row) { row[:id] }))

    assert_operator table.instance_variable_get(:@body).children.length, :<, 20
    table.sort_by(:id, direction: :desc)
    render(table)
    assert_equal 9_999, table.instance_variable_get(:@display_rows).first[:id]

    @window.input(T::Input::MouseDown.new(T::Point.new(20, 45), :left, [], 1))
    assert_includes table.selection, 9_999
    @window.input(T::Input::MouseDown.new(T::Point.new(100, 45), :left, [], 2))
    render(table)
    assert_equal [9_999, :name], table.instance_variable_get(:@editing)

    before = table.instance_variable_get(:@widths)[:id]
    @window.input(T::Input::MouseDown.new(T::Point.new(70, 10), :left, [], 1))
    @window.input(T::Input::MouseMove.new(T::Point.new(90, 10), []))
    @window.input(T::Input::MouseUp.new(T::Point.new(90, 10), :left, []))
    assert_operator table.instance_variable_get(:@widths)[:id], :>, before
    assert_equal :table, table.accessibility_node(nil).role

    @window.dispatcher.focus(table.focus_handle)
    @window.input(T::Input::KeyDown.new("down", false))
    assert_includes table.selection, 9_998
    @window.input(T::Input::KeyDown.new("shift-down", false))
    assert_includes table.selection, 9_997
    primary = RUBY_PLATFORM.include?("darwin") ? "cmd" : "ctrl"
    @window.input(T::Input::KeyDown.new("#{primary}-a", false))
    assert_equal rows.length, table.selection.length

    table = render(T::UI::DataGrid.new([{id: 2, name: "B"}, {id: 1, name: "A"}],
      columns: [{key: :id}, {key: :name, editable: true}], height: 120))
    @window.input(T::Input::MouseDown.new(T::Point.new(20, 45), :left, [], 1))
    table.sort_by(:id, direction: :asc)
    render(table)
    assert_equal Set[0], table.selection
    selected_index = table.instance_variable_get(:@display_identities).index(table.selection.first)
    assert_equal 2, table.instance_variable_get(:@display_rows)[selected_index][:id]
    @window.dispatcher.focus(table.focus_handle)
    @window.input(T::Input::KeyDown.new("enter", false))
    assert_equal [0, :name], table.instance_variable_get(:@editing)
  end

  def test_table_cells_start_under_their_headers
    box = T::Div.new.w(20).h(10)
    table = render(T::UI::Table.new([{id: 1, name: "A"}], height: 120,
      columns: [{key: :id, width: 80, editable: true}, {key: :name, width: 140, render: ->(*) { box }}]))
    assert_equal 8, box.layout_node.bounds.x - box.parent.layout_node.bounds.x

    @window.input(T::Input::MouseDown.new(T::Point.new(20, 45), :left, [], 2))
    render(table)
    cell = box.parent.parent.children.first
    field = cell.layout_node.children.first.bounds
    assert_equal [8, 64], [field.x - cell.layout_node.bounds.x, field.width]
  end

  def test_tree_lazy_load_and_keyboard_navigation
    loads = 0
    tree = render(T::UI::TreeView.new([{id: :root, label: "Root", children: ->(_value) { loads += 1; [{id: :child, label: "Child"}] }}]))
    @window.dispatcher.focus(tree.focus_handle)
    @window.input(T::Input::KeyDown.new("right", false))
    render(tree)
    assert_equal 1, loads
    assert_includes tree.expanded, :root
    @window.input(T::Input::KeyDown.new("down", false))
    assert_equal :child, tree.selected_id
    assert_equal :tree, tree.accessibility_node(nil).role
  end

  def test_charts_emit_paths_tooltips_and_accessibility
    chart = render(T::UI::LineChart.new({Requests: [1, 3, 2], Errors: [0, 1, 0]}, width: 240, height: 120))
    assert_operator @window.scene.sprites.length, :>, 0
    assert_equal :image, chart.accessibility_node(nil).role
    assert_includes chart.tui_cells, "█"
    @window.dispatcher.focus(chart.focus_handle)
    @window.input(T::Input::KeyDown.new("right", false))
    assert_includes chart.accessibility_node(nil).value[:selected], "Requests"

    render(T::UI::BarChart.new([1, 2, 3], width: 240, height: 120))
    assert_operator @window.scene.sprites.length, :>, 0
  end

  def test_line_chart_uses_one_value_range_for_every_series
    chart = T::UI::LineChart.new({Large: [0, 10], Small: [2, 6]})
    range = chart.series.values.flatten.minmax

    assert_equal [[0.0, 80.0], [100.0, 40.0]], chart.__send__(:chart_points,
      T::Bounds.new(0, 0, 100, 100), chart.series.fetch("Small"), range: range)
  end

  def test_pie_donut_scatter_area_and_stacked_charts_render_accessibly
    charts = [
      T::UI::PieChart.new({Requests: 3, Errors: 1}),
      T::UI::DonutChart.new([2, 3, 4]),
      T::UI::ScatterChart.new({Requests: [[1, 2], [2, 4]], Errors: [[1, 1], [2, 3]]}),
      T::UI::AreaChart.new({Requests: [1, 3, 2], Errors: [0, 1, 2]}),
      T::UI::AreaChart.new({Requests: [1, 3, 2], Errors: [2, 1, 3]}, stacked: true),
      T::UI::StackedBarChart.new({Requests: [1, -2], Errors: [3, -1]})
    ]

    charts.each do |chart|
      render(chart)
      assert_operator @window.scene.sprites.length, :>, 0, chart.class.name
      assert_equal :image, chart.accessibility_node(nil).role, chart.class.name
    end

    pie = charts.first
    @window.dispatcher.focus(pie.focus_handle)
    @window.input(T::Input::KeyDown.new("right", false))
    assert_includes pie.accessibility_node(nil).value[:selected], "Errors"
  end

  def test_new_chart_types_reject_invalid_data
    assert_raises(ArgumentError) { T::UI::PieChart.new([0, 0]) }
    assert_raises(ArgumentError) { T::UI::PieChart.new([1, -1]) }
    assert_raises(ArgumentError) { T::UI::ScatterChart.new([[1]]) }
    assert_raises(ArgumentError) { T::UI::AreaChart.new({A: [1], B: [1, 2]}, stacked: true) }
    assert_raises(ArgumentError) { T::UI::AreaChart.new({A: [-1]}, stacked: true) }
  end

  def test_form_validation_and_describedby_relationship
    submitted = nil
    validation = T::UI::Validation.new.required.format(/@/, message: "must be an email")
    form = T::UI::Form.new.field(name: :email, value: "", validation: validation).on_submit { |values, *_| submitted = values }
    render(form)
    form.submit
    field = form.fields.first
    refute field.errors.empty?
    node = field.accessibility_node(nil)
    assert_equal true, node.children.first.states[:invalid]
    assert_equal field.error_id, node.children.first.states[:describedby]
    refute submitted
  end
end
