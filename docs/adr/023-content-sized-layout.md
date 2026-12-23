# ADR 023: Measure children again at their final width

- Status: Accepted
- Date: 2026-12-24

## Context

The layout engine measured every child once, at the width of the outer container.
Text in a padded card, a row beside an icon, or a grid cell is narrower than that,
so it wrapped into more lines than its container had room for. Wrapping rows and
grids reported the size of a plain row or column. Applications had to compute
heights by hand.

## Decision

A column measures a stretched child at the width the child will receive. A row
measures items at their natural width, distributes the space, and measures an item
again only when it became narrower. A grid settles its columns before it measures
its rows. The engine remembers item sizes during one `compute` or `measure` call,
so nested rows do not multiply the work.

`repeat(:auto_fill, track)` and `repeat(:auto_fit, track)` extend
[ADR 009](009-grid-scope.md). They apply to columns only, because rows have no
definite height to fill.

## Alternatives considered

- A complete min-content and max-content pass, as in CSS, would measure all text at
  least twice, and shaping text dominates the frame time.
- Letting measure callbacks report a range of sizes would break the callbacks of
  existing applications.

## Consequences

Containers fit their content without explicit heights. Rows shrink by their natural
width, not by a minimum content width, so an item can still become narrower than its
longest word.
