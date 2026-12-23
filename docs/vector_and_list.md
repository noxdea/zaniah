# Vector icons and variable-height lists

`SVG` and `List` are normal elements and participate in layout, clipping, hit
testing, and scene painting.

## Static SVG icons

```ruby
icon = Zaniah::SVG.open("assets/search.svg", color: "#d8e4f0").w(24).h(24)
icon = Zaniah::SVG.parse(
  '<svg viewBox="0 0 24 24"><path d="M4 12H20" stroke="currentColor"/></svg>'
)
```

The renderer supports SVG paths, basic shapes, groups, transforms, view boxes,
inherited fill and stroke, `currentColor`, opacity, local `defs`/`use`,
user-space clip paths, linear/radial gradients, stroke dash arrays and offsets,
and local alpha/luminance masks. It is intended for static icons, not arbitrary
web SVG.

Scripts, external references, CSS stylesheets, filters, images,
text, markers, nested viewports, and object-bounding-box clips are
unsupported and raise `ArgumentError`. Input is bounded to 2 MiB, 10,000 XML
nodes, 64 levels, and 100,000 path operations; each output texture is limited to
one megapixel.

SVG gradients support `objectBoundingBox` and `userSpaceOnUse` coordinates,
`gradientTransform`, focal points, the `pad`, `reflect`, and `repeat` spread
methods, and inheritance from another local gradient through `href`. External
references remain unsupported. All CSS color names, hexadecimal colors, and
`rgb()`/`rgba()` are accepted. Masks rasterize within the same
one-megapixel output limit. Gradient, dashed, and masked shapes are represented
as a `Vector::Raster` fallback when recording; simple solid outlines remain
`Vector::Path` commands.

## Variable-height lists

```ruby
rows = Zaniah::List.new(count: 1_000_000, estimated_height: 24, overscan: 2) do |index|
  Zaniah::Div.new
    .h(index.even? ? 20 : 28)
    .child(Zaniah::Text.new("Row #{index}"))
end.w(600).h(400)

rows.scroll_to(500_000, align: :center)
```

Give the list a viewport height. Only visible rows and the overscan margin are
instantiated; other rows retain estimated heights until measured. Persistent row
state belongs in keyed window state or the application model.

`scroll_y=` changes the pixel offset. `scroll_to(index, align:)` accepts `:start`,
`:center`, `:end`, and `:nearest`. `update_height` supplies a measurement before
rendering, `visible_range` returns the instantiated exclusive-end range, and
`total_height` includes estimates. Both `List` and `UniformList` support `count=`:
change the count in place to preserve scrolling, inertia, and retained height measurements.
Shrinking clamps the scroll offset and discards measurements for removed rows.

```ruby
rows = Zaniah::UniformList.new(count: 0, row_height: 24, stick_to_bottom: true) do |index|
  Zaniah::Text.new(log_lines[index])
end.h(400)
rows.count = log_lines.size
rows.at_bottom?
```

`stick_to_bottom: true` follows appended rows while the viewport is at the bottom.
Scrolling upward suspends following until the user returns to the bottom.
The `stick_to_bottom` property can also be changed after construction.

See [the element declarations](../sig/elements.rbs) for the complete API.
