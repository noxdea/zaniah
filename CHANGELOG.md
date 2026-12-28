# Changelog

## 0.12.6 — 2026-12-28

- Shape Indic and Southeast Asian scripts with OpenType fonts, as on Linux and Windows. Vowel signs of Devanagari, Bengali, Tamil, Khmer, Burmese, Sinhala, Javanese, and about 90 other scripts stand in their places, and conjuncts join. macOS fonts already did this with their own tables.
- Keep zero-width joiners and nonjoiners with their letters in right-to-left text. An Arabic letter followed by a joiner, as in abbreviations, kept its isolated form.
- Inspect the elements of a window in about half the time.
- Draw long styled paragraphs faster. The time of `UI::RichText` grew with the square of the length, so 2,400 styled pieces took 1.5 seconds instead of 0.2.
- Place marks on their letters, as in Arabic, Hebrew, Thai, and decomposed Latin text, and connect cursive glyphs. The shaper now applies every GSUB and GPOS lookup type, script-specific and requested features such as `"ss01"`, and feature variations of variable fonts. `TextSystem::Glyph` has a new member `y`; custom painters must add it.
- Shape text up to three times as fast with fonts that have many kerning rules, such as Arial and Hiragino.
- Split Thai and Lao sara am, and order marks as fonts expect.
- Wrap words by the Unicode line breaking rules (UAX #14). Dates such as "2025-01-05", negative numbers, and text around no-break spaces and hyphens stay together, and a line can end between Japanese and Latin text and between Hangul syllables.
- Render software frames with much text in about a quarter less time. The time no longer grows with the square of the glyph count.
- Join emoji sequences such as families, flags, skin tones, and keycaps on macOS, and shape Arabic, Hindi, and other scripts with the `morx` table of Apple fonts.
- Keep a character whose font has no variant for a variation selector. "❤️" and "☺️" showed an empty box.
- Draw decomposed text, such as "か" and a voiced mark in file names of macOS, with the composed glyph of the font.
- Take all of an emoji sequence, including its digits and joiners, from the emoji font.
- Choose better fallback fonts: never the placeholder font of macOS, which replaced Thai, Tamil, and other scripts with boxes, and preferably upright faces of regular weight that suit the script.
- Draw an `SVG` that covers more than one megapixel a little softer instead of raising while painting, which ended the window. On a screen with scale 2, that was any drawing above 512 by 512.
- Lay out long `RichText` with many styles in nearly linear time. A text of 1,000 lines and 3,000 styled spans takes 1.4 instead of 6.9 seconds.
- Align the cells of a `Table` with their headers instead of centering them, and give the editor the width of its cell.
- Continue keyboard movement in a `Grid` from a selection that the application sets, and step over hidden rows and columns.
- Return from writing the clipboard on X11 only once other programs can read the new content.
- Draw nothing inside an empty clip. Content scrolled out of nested clipped containers could leave one-pixel lines at fractional positions.

## 0.12.5 — 2026-12-24

- Decode indexed, low-depth, 16-bit, transparent-key, and interlaced PNG images, and decode PNG images about twice as fast.
- Accept image bytes tagged with a text encoding, and report corrupt PNG data as `ArgumentError`.
- Fix JPEG decoding, which rejected nearly every photograph because of stuffed bytes in the image data.
- Decode progressive, extended sequential, and multi-scan JPEG images, and decode JPEG images about five times as fast.
- Honor GIF transparency, reject truncated or oversized GIF frames, and decode animations up to 18 times as fast.
- Render headless frames about six times as fast with identical pixels.
- Skip invisible quads in the software renderer, and draw box shadows about 1.6 times as fast.
- Fix SVG paths that continue after a closepath, zero-length round dashes, coarse curves in enlarged strokes, and `gradientTransform` on bounding-box gradients.
- Support SVG gradient focal points, `reflect` and `repeat` spreads, gradient inheritance through `href`, and every CSS color name, and paint gradients more than twice as fast.
- Wrap long text about four to six times as fast, and re-wrap edited English paragraphs over 100 times as fast.
- Edit large buffers about ten times as fast by examining only the current line for grapheme boundaries.
- Select by line with Shift+Up and Shift+Down in `Text`, `TextArea`, `RichText`, and `CodeEditor`, and collapse a selection to its edge with Left and Right.
- Keep the `CodeEditor` caret in view during keyboard movement and line insertion, stop vertical movement and undo from splitting characters, and keep the clipboard when cutting without a selection.
- Fix a crash on macOS after a file watcher is garbage collected without being closed, and stop its event stream.
- Explain how to install the `fiddle` gem when native windows, displays, or file watching need it and it is missing.
- Release GPU textures of images that are no longer drawn, keeping up to 256 MB of recently drawn ones on each device.
- Fit as many grid columns as the width allows with `repeat(:auto_fill, track)` and `repeat(:auto_fit, track)`.
- Give wrapping rows and grids the height of all their lines, and measure wrapped text at the width it receives. Text and later elements no longer overlap in padded cards, rows beside an icon, grid cells, and `max_width` boxes. Layouts that added a height to work around this may now be taller.
- Count the margins of children in the size of their container, and grow `minmax` tracks up to a fixed maximum.
- Use the space that a flexible `ScrollView` receives as its viewport. It assumed the size of the window, so the end of the content could not be reached and wrapped text was cut off.
- Keep long text inside `TextField` and `TextArea` and scroll it with the caret, instead of drawing it over the neighboring elements.
- Show `rows` lines in a `TextArea`, grow it up to `max_rows`, and scroll beyond that or beyond a fixed height.
- Draw `UI::Grid` cells directly below the frozen rows. They were one header height too low, so a click selected the row below the visible one.
- Let clicks, hovers, and scrolling reach the elements below a tooltip. The first click on a button that showed its tooltip was lost.
- Crop or letterbox images with `Image#fit(:cover)` and `fit(:contain)`, derive the missing side from the image, and clip images to `rounded` corners.
- Draw `UI::Avatar` images round and in proportion. They were stretched to a square and covered the round background.
- Draw text in native windows whose `text_system` was not assigned, instead of leaving the text out without a message.

## 0.12.4 — 2026-10-02

- Let applications name tables, trees, groups, and other components for screen readers, and announce property editor labels consistently.
- Support localized dialog close buttons and command palette titles, with accessible close actions. Preserve nested controls in dialog and tab accessibility trees.
- Show selected option captions in dropdowns and select fields while retaining their underlying values.
- Restore keyboard focus immediately when a dialog is closed, and retain menu bar and command palette search focus across redraws.

## 0.12.3 — 2026-10-02

- Improve redraw responsiveness in views with many styled controls.

## 0.12.2 — 2026-10-02

- Reduce redraw allocations to improve rendering responsiveness.

## 0.12.1 — 2026-10-02

- Prevent obsolete focus controls from accumulating across redraws, reducing memory use and keeping keyboard navigation on current controls.

## 0.12.0 — 2026-10-02

- Add streaming virtual tables with lazy cells, stable selection, row styling, configurable columns, and tail following.
- Add virtual hexadecimal and ASCII byte views with linked selection, highlights, keyboard navigation, and copying.
- Preserve scrolling and height measurements when virtual list counts change, with optional bottom following.
- Avoid stale rows and duplicated drawing when scrolling keyed virtual lists.
- Reduce layout work for fixed-size containers and reuse unchanged visible byte rows for faster redraws.
- Speed up vector recording by reusing resolved paint colors.
- Add text-field validation states and token completion with keyboard selection and Unicode-safe replacement.
- Add programmatic tree selection and item context menus.
- Add suggested filenames, starting directories, and extension filters for native file dialogs.
- Fix inspection snapshots for nested UI components, including select controls in dialogs.
- Preserve accessible content and actions inside wrapped split panes.

## 0.11.0 — 2026-09-25

- Add segmented controls, alerts, hover cards, calendar and date-range inputs.
- Add zoomable views, dockable workspaces, and editable property grids.
- Add typed drag-and-drop across desktop backends with explicit move completion.

## 0.10.0 — 2026-09-24

- Add Unicode bidirectional text layout, caret affinity, and Arabic joining.
- Add vertical writing, ruby annotations, inline embeds, and richer text decoration.
- Add a viewport-based code editor with optional buffer and syntax-highlighter adapters.
- Use DirectWrite shaping on Windows while retaining portable text fallback.

## 0.9.0 — 2026-09-24

- Add semantic vector recording for UI scenes, including text, images, and raster fallbacks for unsupported drawing.
- Render shadows analytically across backends; their edge appearance changes from earlier releases.
- Add shared multi-stop and conic gradient ramps across Software, OpenGL, Metal, and Vulkan rendering.
- Support SVG gradients, dashed strokes, and alpha and luminance masks.

## 0.8.0 — 2026-09-24

- Add native macOS and Windows menus, declarative context menus, and platform-aware shortcut labels.
- Add MIME-keyed clipboard content on desktop backends, including HTML, PNG, file URLs, and X11 incremental transfers.
- Add Grid and Table copy/paste hooks with TSV and HTML data.
- Add window state persistence, frameless windows, and draggable title regions across native backends.

## 0.7.0 — 2026-09-24

- Add a stable frame inspection API with accessibility queries and DevTools integration.
- Unify focused and application commands with validation, availability, and checked state.
- Add headless and TUI clipboard support, including OSC 52 output.
- Add desktop editing shortcuts and copy, cut, paste, undo, and redo for plain and rich text while leaving conflicting TUI shortcuts unbound.
- Add configurable matching and accessible, highlighted results to the command palette and combobox.

## 0.6.4 — 2026-09-24

- Share Cartesian chart scales, axes, grid lines, ticks, and color-keyed legends across chart types.

## 0.6.3 — 2026-09-23

- Render supplied text grid cells directly as cell surfaces, avoiding an extra wrapper per visible cell.
- Add a two-axis virtualized UI grid with frozen panes, range selection, variable sizing, resize, and fill callbacks.
- Preserve explicit grid row/column sizes across viewport rebuilds and support validated, batched row/column hide and unhide.
- Add editable rich text with style spans, paragraph alignment/lists, selection, caret, and IME composition.
- Decode baseline 8-bit JPEG images, including Exif orientation, grayscale, RGB, and common YCbCr sampling modes; detect JPEG images from bytes.
- Allow Alhena 0.3 while retaining compatibility with the existing Alhena 0.2 API.

## 0.6.2 — 2026-09-21

- Add GIF decoding and a damage-aware terminal grid view.

## 0.6.1 — 2026-09-21

- Add a deterministic headless demo image and regeneration task.

## 0.6.0 — 2026-09-19

- Add the validated declarative Describe layer for remote UI trees, including event routing, tree diffs, keyed surface reuse, and element descriptions.

## 0.5.3 — 2026-09-17

- Restore Ruby 4.0/json 3 compatibility for process messages and atlas caches while keeping JSON object additions disabled.

## 0.5.2 — 2026-09-16

- Preserve insertion order for inline overlays that share an offset and alignment.

## 0.5.1 — 2026-09-16

- Let lazy tree views accept externally loaded children and invalidate cached subtrees without blocking the UI thread.
- Prevent replacement tree sources from inheriting stale lazy children.

## 0.5.0 — 2026-09-15

- Make tree views lazy and viewport-virtualized while preserving stable-ID state across source rebuilds.
- Add bounded, thread-safe low-resolution text textures with per-line invalidation and repeated-shape raster reuse for minimaps.
- Add stable-ID pointer and keyboard reordering with virtual targets and live accessibility status.
- Add arbitrary stable-ID pane grids with resizable fixed, fractional, and minmax tracks.
- Preserve screen-reader identity across virtualization and reordering, with direct tree and pane actions plus native focus and live-region events.

## 0.4.0 — 2026-09-15

- Add inline and block text overlays with wrapping-aware layout, hit testing, and row-local relayout.

## 0.3.0 — 2026-09-14

- Improve large flex layouts, GPU scene submission, and software-rendered gradients for smoother frames.
- Add dark, light, and high-contrast themes with immediate hover, active, focus, and disabled styling.
- Add Grid, ScrollView/ScrollState, sticky and logical layout, spatial focus navigation, and platform cursors.
- Add gradients, transforms, paths, layered effects, and matching Software, OpenGL, Metal, and Vulkan scene rendering.
- Add paragraph layout, Japanese kinsoku, font fallback, selection, Unicode-safe editing, and native IME composition.
- Add the opt-in `zaniah/ui` component library with keyboard and TUI support.
- Add clock-driven animation, keyed transitions, inertial scrolling, and reduced-motion support.
- Add virtual data views, charts, validated forms, native screen-reader support on macOS, Windows, and Linux, DevTools, and a three-theme component gallery.

## 0.2.0 — 2026-09-11

- Add read-only element, hit-region, popup, and frame inspection APIs.
- Add injectable monotonic clocks and headless-window keymaps.
- Keep adjacent compact text rows separate in the TUI renderer.

## 0.1.0 — 2026-09-11

- Initial release.
