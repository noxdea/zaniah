# frozen_string_literal: true

require_relative "test_helper"

class LayoutModernTest < Minitest::Test
  T = Zaniah

  def test_scroll_state_clamps_preserves_anchor_and_reveals_rect
    state = T::ScrollState.new(axis: :vertical)
    state.update(content_size: T::Size.new(100, 500), viewport_size: T::Size.new(100, 100))
    state.scroll_to(450)
    assert_equal 400, state.offset.y
    assert state.at_bottom?

    state.preserve_anchor(-25)
    assert_equal 375, state.offset.y
    state.scroll_rect(T::Bounds.new(0, 100, 10, 20))
    assert_equal 100, state.offset.y
  end

  def test_grid_tracks_spans_gaps_and_minmax
    equal = grid([T.fr(1), T.fr(1)], 200, 100, 2)
    assert_equal [100, 100], equal.children.map { |child| child.bounds.width }

    mixed = grid([T.px(40), T.fr(1)], 200, 100, 2)
    assert_equal [40, 160], mixed.children.map { |child| child.bounds.width }

    span = T::Layout::Node.new(style: {display: :grid, grid_template_columns: T.repeat(3, T.fr(1))},
      children: [T::Layout::Node.new(style: {grid_column: 1..2})])
    T::Layout::Engine.new.compute(span, width: 300, height: 100)
    assert_equal 200, span.children.first.bounds.width

    gap = grid([T.fr(1), T.fr(1)], 200, 100, 2, column_gap: 10)
    assert_equal [95, 95], gap.children.map { |child| child.bounds.width }
    assert_equal 105, gap.children.last.bounds.x

    constrained = grid([T.minmax(T.px(120), T.fr(1)), T.fr(1)], 200, 100, 2)
    assert_equal [120, 80], constrained.children.map { |child| child.bounds.width }
  end

  def test_grid_places_explicit_items_before_auto_items
    auto = T::Layout::Node.new
    explicit = T::Layout::Node.new(style: {grid_column: 1, grid_row: 1})
    root = T::Layout::Node.new(style: {display: :grid, grid_template_columns: T.repeat(2, T.fr(1))},
      children: [auto, explicit])
    T::Layout::Engine.new.compute(root, width: 200, height: 100)
    assert_equal T::Bounds.new(0, 0, 100, 0), explicit.bounds
    assert_equal 100, auto.bounds.x
  end

  def test_wrapped_and_grid_containers_grow_to_fit_their_content
    boxes = ->(count) { Array.new(count) { node({width: 90, height: 20}) } }
    wrapped = node({flex_direction: :row, flex_wrap: :wrap, gap: 8, padding: 4}, *boxes.call(5))
    grid = node({display: :grid, grid_template_columns: T.repeat(2, T.fr(1)), gap: 8}, *boxes.call(5))
    footer = node({height: 10})
    compute(node({}, wrapped, grid, footer), 300)

    assert_equal [0, 56], [wrapped.bounds.y, wrapped.bounds.height]
    assert_equal [56, 76], [grid.bounds.y, grid.bounds.height]
    assert_equal 132, footer.bounds.y
  end

  def test_text_height_follows_the_width_the_text_receives
    card = ->(style, *siblings) { node({padding: 10, **style}, *siblings, text(300)) }
    column = card.call({})
    limited = card.call({max_width: 120, align_self: :start})
    row = card.call({flex_direction: :row, gap: 10}, node({width: 50, height: 10, flex_shrink: 0}))
    cells = Array.new(2) { card.call({}) }
    grid = node({display: :grid, grid_template_columns: [T.px(80), T.fr(1)]}, *cells)
    inset = node({margin: 20}, text(300))
    compute(node({}, column, limited, row, grid, inset), 220)

    assert_equal [40, 50, 50, 70, 20], [column, limited, row, grid, inset].map { |item| item.bounds.height }
    assert_equal 230, inset.bounds.y
  end

  def test_automatic_repetition_fits_columns_to_the_width
    track = T.minmax(T.px(100), T.fr(1))
    widths = lambda do |width, count, columns|
      items = Array.new(count) { node({height: 20}) }
      compute(node({}, node({display: :grid, grid_template_columns: columns, gap: 10}, *items)), width)
      items.map { |item| [item.bounds.x, item.bounds.y, item.bounds.width] }
    end

    assert_equal [[0, 0, 90], [0, 30, 90]], widths.call(90, 2, T.repeat(:auto_fill, T.minmax(T.px(90), T.fr(1))))
    assert_equal [[0, 0, 209], [0, 30, 209]], widths.call(209, 2, T.repeat(:auto_fill, track))
    assert_equal [[0, 0, 100], [110, 0, 100], [0, 30, 100]], widths.call(210, 3, T.repeat(:auto_fill, track))
    assert_equal [[0, 0, 100], [110, 0, 100]], widths.call(430, 2, T.repeat(:auto_fill, track))
    assert_equal [[0, 0, 210], [220, 0, 210]], widths.call(430, 2, T.repeat(:auto_fit, track))
    assert_equal [[0, 0, 40], [50, 0, 380]], widths.call(430, 2, [T.px(40), T.repeat(:auto_fit, track)])

    assert_raises(ArgumentError) { T.repeat(:auto_fill, []) }
    [T.repeat(:auto_fill, T.fr(1)), T.repeat(:auto_fill, :auto), [T.repeat(:auto_fill, track)] * 2, [T.fr(1), T.repeat(:auto_fit, track)]].each do |columns|
      assert_raises(ArgumentError) { widths.call(300, 1, columns) }
    end
  end

  def test_minmax_tracks_grow_to_their_fixed_maximum
    tracks = grid([T.minmax(T.px(50), T.px(80)), T.minmax(T.px(50), T.px(200))], 200, 100, 2)
    assert_equal [80, 120], tracks.children.map { |child| child.bounds.width }
  end

  def test_deeply_nested_rows_are_measured_in_reasonable_time
    measured = 0
    tree = T::Layout::Node.new(measure: ->(width, _height) { measured += 1; [[width, 5_000].min, 10] })
    30.times { tree = node({flex_direction: :row}, node({width: 5, height: 5}), tree) }
    compute(tree, 900)
    assert_operator measured, :<, 2_000
  end

  def test_aspect_ratio_and_logical_edges
    child = T::Layout::Node.new(style: {width: 80, aspect_ratio: 2})
    root = T::Layout::Node.new(style: {padding_start: 10, padding_end: 20, direction: :rtl}, children: [child])
    T::Layout::Engine.new.compute(root, width: 200, height: 100)
    assert_equal T::Bounds.new(20, 0, 80, 40), child.bounds
  end

  def test_fixed_container_size_does_not_measure_descendants_until_layout
    measurements = []
    text = T::Layout::Node.new(measure: ->(width, height) { measurements << [width, height]; [20, 10, 8] })
    fixed = T::Layout::Node.new(style: {width: 80, height: 40, padding: 5}, children: [text])
    engine = T::Layout::Engine.new

    assert_equal [80, 40], engine.measure(fixed, width: 200, height: 100)
    assert_empty measurements

    root = T::Layout::Node.new(children: [fixed])
    engine.compute(root, width: 200, height: 100)
    assert_equal [[70, 30]], measurements
    assert_equal T::Bounds.new(5, 5, 70, 10), text.bounds
    assert_equal 8, text.baseline
  end

  def test_scroll_view_offsets_clips_hits_and_sticks
    window = T::Platform.open_window(width: 100, height: 50)
    clicked = false
    sticky = T::Div.new.w(100).h(10).style(position: :sticky, top: 0).on_click { clicked = true }
    content = T::Div.new.w(100).h(120).on_hover {}.child(sticky)
    view = T::ScrollView.new.w(100).h(50).child(content)
    view.scroll_state.update(content_size: T::Size.new(100, 120), viewport_size: T::Size.new(100, 50))
    view.scroll_to(30)
    window.render(view)

    assert_equal(-30, content.layout_node.bounds.y)
    assert_equal 0, sticky.layout_node.bounds.y
    window.input(T::Input::MouseDown.new(T::Point.new(5, 5), :left, [], 1))
    assert clicked
    assert_equal 50, window.dispatcher.hits.find { |hit| hit.owner.equal?(content) }.bounds.height
  ensure
    window&.close
  end

  def test_flexible_scroll_view_reaches_the_end_of_its_content
    window = T::Platform.open_window(width: 300, height: 200)
    rows = Array.new(20) { T::Div.new.h(30) }
    view = T::ScrollView.new.flex_1.p(5).child(T::Div.new.children(rows))
    footer = T::Div.new.h(40)
    draw = -> { window.render(T::Div.new.p(10).h_full.children([view, footer])) }
    draw.call
    assert_equal T::Bounds.new(10, 10, 280, 140), view.layout_node.bounds
    assert_equal 270, rows.first.layout_node.bounds.width

    view.scroll_to(1_000)
    2.times { draw.call }
    assert_equal 470, view.scroll_state.offset.y
    assert_equal 145, rows.last.layout_node.bounds.bottom

    window.resize(300, 260)
    draw.call
    assert_equal 205, rows.last.layout_node.bounds.bottom
  ensure
    window&.close
  end

  def test_scrollbar_drag_updates_offset
    state = T::ScrollState.new(axis: :vertical)
    state.update(content_size: T::Size.new(10, 1_000), viewport_size: T::Size.new(10, 100))
    bar = T::UI::Scrollbar.new(state).h(100)
    window = T::Platform.open_window(width: 10, height: 100)
    window.render(bar)
    window.input(T::Input::MouseDown.new(T::Point.new(4, 5), :left, [], 1))
    window.input(T::Input::MouseMove.new(T::Point.new(4, 45), []))
    assert_in_delta 450, state.offset.y
    window.dispatcher.focus(bar.focus_handle)
    window.input(T::Input::KeyDown.new("end", false))
    assert_equal state.max_offset.y, state.offset.y
    assert_equal :scrollbar, bar.accessibility_node(nil).role
  ensure
    window&.close
  end

  private

  def node(style, *children) = T::Layout::Node.new(style: style, children: children)
  def compute(root, width) = T::Layout::Engine.new.compute(root, width: width, height: 10_000)

  # Content that needs +length+ pixels in one line, and wraps into 10 pixel lines.
  def text(length)
    T::Layout::Node.new(measure: ->(width, _height) { [[length, width].min, (length / width.to_f).ceil * 10] })
  end

  def grid(columns, width, height, count, **style)
    T::Layout::Node.new(style: {display: :grid, grid_template_columns: columns, **style},
      children: Array.new(count) { T::Layout::Node.new }).tap do |root|
      T::Layout::Engine.new.compute(root, width: width, height: height)
    end
  end
end
