# Architecture

The engine as it stands, kept current by the tickets that change it. A ticket that adds a module, a public type, an
invariant or an extension point updates this file in the same branch; the reviewer checks it and the milestone audit
reads the whole milestone against it. It describes what exists. Plans live in tickets, reasons in `Decisions.md`.

As of HE-2 the engine draws flat and textured quads, opaque or premultiplied-over, headless (the harness's
foundation since HE-1) and on screen through a frame loop (HE-9): display link, frame-rate policy, lifecycle gate and
pipelines warmed at init, one render pass per frame or the two-pass fallback. Since HE-21 a frame description is
written to and read from a versioned scene file (D18). Textures load from the engine's own container into a texture
library that accounts, evicts, purges and replaces them; since HE-47 the frame loop hands its library to the host and
purges it on a memory warning. Since HE-3 the scene is composited in linear light and encoded once, by the final
stage (D1, decided 2026-12-04). Since HE-4 a frame also holds sprites: stacks of layers with named slots, glow,
intensity, tint, alpha and fill modes, all through the one premultiplied blend state. Since HE-5 a layer has a pose
(turned about a pivot, or one cell of a sheet) and a sprite a canvas and a mirror axis. Since HE-35 the harness
converts a pinned art export into the oracle tier of the corpus, vendored under `Tests/` (D21 amendment). Since
HE-7 a frame holds the ground as tiles on its grid projection: opaque, clipped by the tile outline, with shared
vertices, a per-tile overlay, dim and desaturation, and a crossfade between two fills. Since HE-8 a frame may be
in world units under a camera: one scale, one translation and the display's pixels per point, with an exact
inverse, one snapping rule and sprites in screen space. Since HE-23 the ground has height (D13): a tile has an
integer level and cliff-face art, and a terraced map is drawn far to near without a seam. Since HE-131 a macOS
shell hosts the frame loop in `HearthHost.HostView`, a library beside the engine; the engine still owns no view.
Since HE-24 a sprite may carry a sort box in grid units (D14): within its band it is drawn after every boxed sprite
its box is in front of, the key orders the rest, and cycles are broken deterministically and reported. Since HE-25
the ground may also be retained tile layers (D16): edited by region in sparse chunks, pinned by each frame as an
immutable snapshot, culled against the camera padded for elevation, and drawn as the same tiles loose would be;
`GridProjection.minimumScale` is the zoom a visible-tile budget allows. Since HE-26 a quad and a sprite may carry a
consumer's opaque id and a hit shape (D17), and every plan leaves a `Picking`: what is under a point with a slop
radius, front to back; the tile under a point with its height; what is inside a rectangle; answered on the CPU for
the frame the loop last presented. Since HE-51 the harness reads a consumer's mover trace and converts it to one
scene file per frame (D25 consequence 3); the engine reads no trace. Since HE-132 the box sort of the frames on
screen keeps the frame before in a cache and tests only the boxes that moved (E-SORT-9). Since HE-133 the harness
plays a converted trace under continuous motion on a frame loop and reports what the loop did against the budgets
(D25 consequence 4), and an iOS app outside the package, `Apps/DeviceRunner`, hosts that run on a device; since
HE-158 `scripts/device-run` runs it on a TestingBot real iPad through one XCUITest and brings its report back (since
HE-176 through TestingBot's documented API, the report carried by a UI test's failure in the JUnit report). Since
HE-42 a frame may name tile layers as overlays: blended over the ground in list order, a colour and an alpha per
tile, with the ground's draws untouched. Since HE-15 a frame may hold bars: anchored in the world, sized in view
points, filled to a fraction by a branch of the sprite shader, in a band over every world sprite and under screen
space; since HE-154 a bar may have rounded, antialiased ends, square until the owner approves soft ones. Since HE-138 the package has a second library a simulation imports without the renderer, `HearthGrid`
(D26): the grid's positions, which moved there and which the engine re-exports, the level model as a value,
exact line of sight over terraces and a sight table with a stable digest. Since HE-68 the frame loop tells the
host which textures a load evicted for the budget (`EngineEvent.texturesEvicted`). Since HE-148 the scene
catalogue holds tiles: a flat tile scene and a terraced one, each held to a stored reference of its own. Since
HE-89 a debug build of a running host can ask its frame loop for the frame report of the frame it presented and
for a capture of that frame; a release build holds neither. Since HE-182 the on-screen frame path tells a hook
each phase it passes, and the device run's report breaks the frame's CPU time down by those phases. Since HE-186
the device run also sorts the sort pass's frames once per frame of its warm-up, in the loop, and reports that beside
the pass. Since HE-12 a debug build's frame may hold debug shapes, lines, outlined diamonds, ellipses and
rectangles, drawn over everything as instances of the colour stage, and the wireframe of its sort boxes and hit
shapes as such shapes; a release build holds none of it.

## Invariants

Numbered so a review can cite them. Each names where it comes from; an invariant with a catalogue id is also a test.

1. **Time is injected.** No clock read outside the display-link adapter (E-HAR-2, lint `clock`). It binds the
   engine and the harness, everything under `Sources/`. A host has its own clock: the device runner's shell
   (`Apps/DeviceRunner`, HE-133) reads one in one place, the stopwatch it injects into the run, which measures
   and never reaches a frame (B-HOST-1).
2. **A frame is a function of an immutable description and a time.** The render thread reads only an immutable
   `Sendable` frame description (E-API-2). Same inputs, same pixels on one GPU (E-HAR-3).
3. **Game-agnostic.** No consumer type, name or rule in the engine (D5, lint `agnostic`). The engine never reads a
   kit manifest (D21).
4. **One GPU boundary.** Metal 3-era API and Apple5 features only (D4, E-API-3). The small internal GPU protocol,
   `GPUBackend`, covers the offscreen submit and nothing else that draws: the on-screen frame path, the page
   binding and `capture` are the Metal back end's own, and nothing holds the protocol's type, until a ticket that
   adds a second back end moves them behind it (*Extension points*). What holds today is its input: a `FramePlan`
   names no graphics API. Capabilities are probed by feature.
5. **Typed errors, never a crash** (E-HAR-4, lint `crash`).
6. **Swift 6 strict concurrency, warnings as errors, no dependencies** (E-API-1, lints `concurrency`, `deps`).
   The SDK does not mark Metal protocols `Sendable`; `GPU/MetalHandle` is the one crossing for them (a lock-held
   handle, the only `lint:allow concurrency` in `Sources/`).
7. **Proof has rules** (D22): references are human-approved, skipped is not passed, every golden test has a
   negative control, scenes carry checkable intent. Each is code since HE-28 (E-PROOF-1..4): the approval record
   is read and never written by the harness, every gate run writes a receipt, the trace fails a golden id
   without a test named as its control, and `verify` holds a scene's report to its statements. The ids a ticket
   is held to are derived in each gate run from the ticket and the catalogue at the head (E-GATE-3, HE-83), so
   a row a branch adds is owed its test by that branch.
8. **The engine never owns the host's state.** It reads the host's pause flag, lifecycle and interaction and
   reports `contentRate`; it never writes them (E-LIFE-3, `research/engine-pitfalls.md` 1.7). It renders on demand:
   nothing changing, no frame (D3, E-RATE-2).
9. **No pipeline after warm-up.** Every pipeline is built at init, off the main thread; the set is frozen
   (E-PSO-1..3).
10. **One compositing space.** The scene holds premultiplied linear light. A colour enters it through
    `ColorPipeline.sceneColor`, a texel through `TexturePolicy.sampling`; the only encode is the final stage
    (E-COL-1). Decided (D1, 2026-12-04). E-COL-5 still measures both spaces against Blender, and holds the one
    the pinned kit's layers were split in, until a kit split in linear light is vendored (HE-49, D1 consequences).

## Module map

One package (`Package.swift`: Swift 6 language mode and warnings as errors on every target, no dependencies; iOS
26.4 and macOS 14 as the development host, D19).

**Build switch** (HE-89, E-DBG-4). `HEARTH_DEBUG_REPORT` is defined `.when(configuration: .debug)` on
`HearthEngine`, `HearthHarness` and the test target (`debugReport`), and on nothing else. What a running host's
debug report and capture are made of sits inside `#if HEARTH_DEBUG_REPORT`, so a release build holds none of it
(the submitter's internal `recording` switch and `recordedPlans` count exist in every build, and nothing in a
release build turns the switch on):
the gate's full step `release` builds HearthEngine and HearthHarness with `-c release` and reads their objects
with `nm` and `swift demangle` (beside the debug build's, which must show every name it looks for), and the lint `debug-report` fails a use of those names in `Sources/` or `Tests/` outside the guard (the
perf step builds the tests in release too). A game imports HearthHarness only in its own debug builds.
Debug drawing (HE-12, E-DBG-1, -2) is gated on `DEBUG`, which SwiftPM defines in the debug configuration of every
target and of a consumer's build of the package, and on nothing in `Package.swift`: everything of it is in
`Sources/HearthEngine/Debug/`, each file inside `#if DEBUG` from its first to its last code line, and the few
places outside the folder that name it (the field `FrameDescription.debugShapes`, the plan's call and its trace
entry, `RenderOptions.Controls.debugShapeCamera`, `EngineError.invalidDebugShape`, `DrawList.Source.debug`, the
scene file's refusal and the harness's `ReportID.debug`) are inside `#if DEBUG` too. The lint `debug-gated` holds
both: a code line of the folder outside the guard, or a use of `DebugShape`, `DebugShapes` or `debugShapes` in
`Sources/` or `Tests/` outside an `#if` that holds `DEBUG`, is a hit. A consumer's overlay code is `#if DEBUG`
as well. No release nm check reads these names: the release step's list is E-DBG-4's.

| Target | Path | Owns | May import |
|---|---|---|---|
| `HearthGrid` | `Sources/HearthGrid` | Grid logic a simulation imports without the renderer (D26, HE-138): the grid's positions, `GridPoint` and `LatticePoint`, the level model of D13 as a value, `LevelMap`, exact line of sight over it, `SightRule`, and sight computed once per source cell with a stable digest, `SightTable`. A library product of its own, without a dependency | nothing: the standard library only; lint `grid-imports` (E-API-5) |
| `HearthEngine` | `Sources/HearthEngine` | The engine: values, errors, the frame plan, the GPU boundary, shaders, the frame loop. It re-exports `HearthGrid` from one file, `HearthGrid.swift` (`@_exported import`), so `import HearthEngine` finds the grid's positions too | Metal, QuartzCore, Foundation, os (and Dispatch, which Foundation re-exports), `HearthGrid`; lint `engine-imports` (E-HOST-1) |
| `HearthHost` | `Sources/HearthHost` | The AppKit host view of a macOS shell (D19 amendment, HE-131): `HostView`, which hosts the loop's `CAMetalLayer` and tells the loop its layout, scale and lifecycle. Optional, beside the engine; macOS only (on iOS the module is empty) | AppKit, `HearthEngine`; lint `host-imports` (E-HOST-1) |
| `HearthHarness` | `Sources/HearthHarness` | What tests, the D22 harness tool, the device runner and later the viewer and the benchmark app are built on: device probe, receipts, golden comparison, synthetic corpus, scene catalogue, the frame report, the tool's commands and the device run (HE-133) | `HearthEngine`, Metal, QuartzCore, Foundation, CryptoKit, Darwin |
| `hearth-harness` | `Sources/hearth-harness` | The D22 harness as a command: `HarnessCommand` hands the process's arguments to `HarnessTool.run`, prints what it returns and exits with its code. No logic of its own; the test target depends on it so that the entry is compiled and reached by a test | `HearthHarness`, Foundation |
| `HearthEngineTests` | `Tests/HearthEngineTests` | The E and B suites that run on the Mac; `Fixtures/` holds a scene file of every version the engine reads (E-SER-2) and the version-1 file whose rendering is pinned (E-SER-4); `Oracle/` is the vendored oracle tier of the art corpus (HE-35, E-CORPUS-3), the one folder with binary assets; `References/<family>/` holds the engine's own stored references, one folder per GPU family (HE-106, E-GOLD-10): renders of synthetic scenes, PNGs `ReferenceStore` wrote, excluded from the target and read in the checkout; `Traces/` holds the pinned mover trace, a consumer's export copied byte for byte, and the README that states its format, its source commit and its SHA-256 (HE-51, E-TRACE-3), likewise excluded from the target and read in the checkout | the four libraries, `hearth-harness`, AppKit for the host view's tests |

Outside the package, `Apps/DeviceRunner` (HE-133, B-HOST-1) is the device runner: an Xcode project of one iOS app
target with one source, `App/RunnerApp.swift`, that names the package by a local reference (`../..`), links
`HearthHarness` and `HearthEngine`, and bundles the pinned trace by reference
(`Tests/HearthEngineTests/Traces/peak-wave.json`: one copy). It is a host, like a game: a SwiftUI window over a
`UIView` whose layer is a `CAMetalLayer`, which forwards layout and scene phase, injects the stopwatch and writes
the report (*Device*, below) to the screen, its Documents folder and the device log, where it logs
`DeviceRunReport.consoleLines` through `os.Logger` (one public `notice` per line; no `print`), and then gives its
status the accessibility identifier `consoleEnd` (`HEARTH-DEVICE-RUN-FAULT` when the run cannot start) and, since
HE-176, the accessibility value `carrierMessage`. Nothing in it decides a number. Since HE-158 the project has a
second target, `DeviceRunnerUITests`, a UI testing bundle of the app with one source, `UITests/RunnerUITests.swift`.
Its measuring test launches the app, makes no query while it sleeps through the sort pass, the warm-up and the
measured 60 s plus a two-minute margin (HE-164: XCUITest answers a query by snapshots the app serves on the frame
loop's main thread), then waits up to the rest of 15 minutes for that identifier, failing on the fault and on a run
not ended within the sleep; the shell takes its status overlay out of the view tree from the run's start until the
run ends, so nothing is composited over the Metal layer in the window. The measuring test keeps
the status's value once it names the end marker; since HE-176 its carrier test, `testZCarriesTheReport`, last in
XCTest's alphabetical order, fails on purpose with that value, so the report comes back in TestingBot's JUnit
report (E-BENCH-8). Its shared scheme runs the Release configuration, for Run and for Test. The
gate's `ios` step lists the project and builds that scheme for testing (`build-for-testing`: the app and the UI
test) for generic iOS, unsigned, after the package; the Mac never runs it, and the clock lint does not read it (its
scope is `Sources/` and `Tests/`): its one clock read is held by B-HOST-1's test.

`scripts/device-run` (HE-158, HE-176, HE-180, HE-181, E-BENCH-5..8) runs the runner on a TestingBot real iPad, started by
hand and never by the gate: it reads `~/.testingbot` and the runner's OS floor (the project's highest
`IPHONEOS_DEPLOYMENT_TARGET`, at run time), picks an available iPad (9th generation) on that iOS version or later
(a refusal names each one offered and the best rehearsal candidate with version and availability), builds the scheme for testing
for the device (unsigned for TestingBot to re-sign, or with `--team`), and follows TestingBot's documented XCUITest
API (its header, A1 to A9, says which answers stay assumptions): it uploads the app as an ipa and then the UI test
runner as a zip to that app's project, starts the XCUITest with a JSON body that asks TestingBot not to record the
screen (`tb:options` `{"screenrecorder": false}`, unless `--video`; a start refused with it stops, not retried
without it), polls each run until it ends and stops
every run still going at the poll limit or when TestingBot cancelled one, then reads each run's session logs as
bytes (a gzip one decompressed) and JUnit report and writes the report,
from the logs when they hold exactly one and else from the carrier test's failure, with both sources (one
`log-<where>.txt` per log) and `video.txt` (`video: recorded` with where an answer of a run or its session names a
video, else `video: none`, also printed), under `.build/device-runs/<UTC time>/`; the measuring test's verdict is read from the
JUnit report apart from the carrier, and only when it holds no measuring test do a run that says it did not
install, or JUnit reports holding no test case, end as no test ran, naming the files saved. Its one network seam is one `curl`
process per call, with the credentials on its stdin and only for the API's host; every line it prints and every
file it writes has them masked. Whether a report is evidence stays the report's (`evidence`, E-BENCH-4).

Inside `HearthGrid` (D26, HE-138), every type a `Sendable` value, no stored global, no time and no generator:

- **`GridPoint.swift`, `LatticePoint.swift`**: the grid's positions, moved from the engine as they were. A
  `LatticePoint` is also the cell of a map, its centre the grid position (i + 0.5, j + 0.5); `neighbours` is
  the four cells that share an edge with it, in the one order (i, j-1), (i+1, j), (i, j+1), (i-1, j), wrapping
  at the ends of `Int` as the staggered addressing does (E-CELL-1). Eight neighbours are not built (D26: a
  feature enters with the consumer that needs it).
- **`LevelMap.swift`** (E-CELL-1): `width` by `height` cells and an integer level per cell, row-major, cell
  (i, j) being column i of row j. The initialiser refuses, in this order, a side outside 1...4096
  (`maximumSide`, D16's size), a level count that is not `width * height` and a level outside 0...255
  (`maximumLevel`), each a `LevelMapFault`; `level(at:)` is nil off the map. A map that exists is within those
  bounds, so what reads one checks nothing again. The engine's `Tile` and its own level check stay in the
  engine, and nothing in the renderer reads a `LevelMap`; the one thing the two share is the bound:
  `Tile.maximumLevel` is declared in the engine's `HearthGrid.swift`, beside the re-export, as
  `LevelMap.maximumLevel`, so every level a map holds is one a tile is drawn at, by construction.
- **`Sight.swift`** (E-SIGHT-1, -2): `SightRule`, exact line of sight over a level map. Heights are integers,
  `subdivisions` to a level (1...1024); `eye` and `target` are the heights of the line's two ends above their
  own cells' ground (0...1,048,576 each; a negative one would put an end under its own ground). The
  initialiser refuses anything else with a `SightFault`. `isClear(from:to:on:)` is the one public entry: the
  line from above the source cell's centre to above the target cell's is blocked exactly when, at a point
  where it crosses a cell edge, the ground there (the highest cell touching the point: two at an edge, four
  at a corner) is strictly higher than the line. Ground level with the line does not block, the two ends
  never do, a cell sees itself, and a cell off the map is `SightFault.offMap`, the source first. It is integer
  arithmetic throughout (`clear`, internal): positions in doubled tiles, a centre odd and an edge even, the
  line's parameter at a crossing a fraction over the span, heights compared multiplied out. The edges across
  `i` are walked and then those across `j`; a corner is found by both walks and judged the same by both. With
  the bounds of the rule and of a level map every product and sum is below 2^35 (a height of at most 1,309,696
  units times a span of at most 8,190 half tiles, twice), so nothing overflows or wraps. The rule is symmetric in its two ends when `eye == target` and in the two axes always; raising a
  cell that is no end never clears a line, and raising an end's height never blocks one, while raising an
  end's *cell* can (a source does not see what is tucked under its own cliff). `SightRule.Controls`
  (internal: the strict comparison, the corner's four cells, both axes) is what the negative controls turn
  off; every public path runs with all of it on. Cost: a line of n tiles is n crossings per axis, each a
  few integer operations; nothing is allocated.
- **`SightTable.swift`, `StableDigest.swift`** (E-SIGHT-3): `SightTable`, sight computed once: built from a
  level map, a rule, a list of source cells and a list of target cells, it holds the targets as given and one
  `Row` per source in the order of the sources (`source`, its `level`, and `sightings`: per target the line
  reaches clear a `Sighting` of the target's index, the squared distance between the two centres in tiles as
  an exact `Int`, and the source's level minus the target's, ascending by index). Which cells are sources and
  targets, what is in reach and what standing higher is worth are the caller's: the table knows no rule of a
  game, and a caller that wants a distance takes the root. A source or a target off the map is
  `SightFault.offMap` and a cell named twice as a source `duplicateSource` (the sources judged first, in
  order); a target may repeat and is then two targets. The rows are built through one internal initialiser
  that visits the sources in a given order and writes each row into its source's slot, so no visiting order
  reaches the table (the seam a build spread over tasks would use; none is built). `row(at:)` reads a
  dictionary by key; nothing iterates it. `digest` is FNV-1a 64 (`StableDigest`, internal) over the table's
  integers in order, each as the eight bytes of its `Int64`, least significant first: the number of targets
  and each target's `i` and `j`, the number of rows, and per row its source's `i` and `j`, its level, the
  number of its sightings and per sighting the index, the squared distance and the level difference. No
  `Hasher`: the digest is the same in every process. Cost: sources times targets lines, once; a table of s
  sources and t targets holds up to s times t sightings of three `Int`s.

The engine imports nothing of the harness or the host view, and `HearthGrid` nothing of the engine. Inside
`HearthEngine`:

- **Values** (`EngineTime.swift`, `PixelImage.swift`, `FrameDescription.swift`, `FrameTextures.swift`, `EngineError.swift`): plain `Sendable`
  values with no GPU object and no closure. A `Sprite` (HE-4) is one of them: a rectangle, a stack of
  `SpriteLayer`s and named slots (bottom first), the layers inserted into those slots, and what applies to the
  whole instance (tint, alpha, fill mode). `Sprite.eachLayer` is the one walk that puts every insert at
  its slot (`resolvedLayers()` is its list form); a slot nothing is inserted into is nothing (E-BLEND-6). A plan
  goes over a sprite twice, `check()` and then `eachLayer`, and neither allocates.
  `Sprite.check()` holds the rules on the
  description (finite rectangle and values, slots declared once, no insert without its slot), each a `SpriteFault`.
  It runs for every sprite of every frame, so a sprite that passes builds no name and no array (`Sprite.eachUnitValue` walks the
  values as `Sprite.UnitValue` places; a name is made for the one refused, and for a scene file's validation) and
  a sprite without slots resolves without a set or a search. `alpha` fades each layer, not the composited stack.
  Where a sprite is drawn (HE-5) is also in the description: its `canvas` (the units of pivots and of the mirror
  axis; `nil` is the rectangle's size), its `mirrorAxis`, and per layer a `SpriteLayer.Pose`: `.rest`,
  `.turned(degrees:pivot:)` (counter-clockwise on screen, the pivot a `CanvasPoint` in canvas pixels from the
  top-left, y down) or `.cell(column:count:row:rows:)`. A cell cannot be turned: the pose is one enum. `checkedLayers` also
  refuses a pose, canvas or axis that is not finite, a canvas without area and a cell outside its sheet;
  `Sprite.eachPlacementValue` is the one list of the numbers that must be finite, as `eachUnitValue` is for the
  clamped ones. Finite values can still place a corner past the largest `Float` (a pivot or an axis far out, times
  the canvas's scale): that is refused in the plan, where the map exists (`positionNotFinite`).
- **`Bar.swift`** (HE-15, E-SHAPE-1..3, -5): `Bar`, a health or progress bar as a value, and `BarFault`.
  `FrameDescription.bars` is the list. A bar has an `anchor` (`.world(WorldPoint)`, or `.grid(GridPoint)`
  through the frame's projection and so its height: a sprite's own grid point), a `rect` in view points laid
  out from where the anchor is in the view, a `fraction` clamped to `0...1`, and two colours, `fill` and
  `track`. `Bar.check()` holds it to finite values; a grid anchor without a projection and a rectangle the
  camera takes past a `Float` are refused in the plan (`EngineError.invalidBar(index:_:)`). A bar has no key,
  no hit, no texture and no time. **The placement ghost** (E-SHAPE-4) is no type: it is its sprite with `tint`
  and `alpha` set, E-BLEND-5's multiplier, keeping its `order`, `grid` and `box`, so it is sorted in its
  tile's band where the thing itself will stand; like any `alpha` it fades each layer, not the composited
  stack. **Ends** (HE-154, E-SHAPE-6..10): `Bar.ends`, a `Bar.Ends` of a corner `radius` in view points (held
  to half the shorter side once placed) and an `edgeWidth` in device pixels (the coverage ramp across the
  outline). `.square`, both 0, is the default and HE-15's bar bit for bit; a negative value counts as 0 and one
  that is not finite is refused (`valueNotFinite("ends.radius")`, `"ends.edgeWidth"`). Soft ends are opt-in:
  the proposal (edge width 1, radius half the height) waits for the owner in the gallery as the stored
  reference `E-SHAPE-10-soft-ends`, and becomes the default only once approved. **Not built** (the rest of
  HE-15's first sketch, a later ticket's): ground and range rings, shaped tile highlights, a screen-space drag
  rectangle; and of a bar: a border, a vertical fill, an alpha of its own, a textured bar, `ends` in the scene
  file (version 11 refuses them, and with it every frame report of a frame that holds them, a live one
  included: see `Report/`), culling of bars outside the view, anything that hides a bar.
- **`Debug/`** (HE-12, E-DBG-1..3; debug builds only, *Build switch* above): `DebugShape.swift`, `DebugShapes.swift`,
  `FramePlan+Debug.swift`. A `DebugShape` is a value of the description: a `Form` (`.line(from:to:)`;
  `.diamond(center:size:)` outlined, `size` its full width and height; `.ellipse(in:)` outlined, inscribed in a
  `WorldRect`; `.rect(_:filled:)`), a premultiplied `color`, a stroke `width` in view points (default 1) and a
  `Sprite.Space`: in `.world` its points go through the frame's camera (`Camera.pixel(of:)`, in `Double`, narrowed
  once, the map a tile vertex takes), in `.screen` they are view points times the display scale, and without a
  camera they are target pixels. `FrameDescription.debugShapes` is the list. **No pipeline**: the plan
  (`appendDebugShapes`) turns every stroke segment into one `.color` draw, premultiplied-over with the identity
  shading, on the four corners `FramePlan.debugStroke` gives it, the segment's ends moved `width * pixelsPerPoint /
  2` along its unit normal either way (ends cut square at the points, so a stroke keeps its width on screen at any
  zoom, and two strokes that meet at an outside corner leave its notch undrawn); a filled rectangle is one draw on
  its rectangle. An outlined diamond and rectangle are 4 segments (the diamond from its top vertex clockwise), an
  ellipse a closed polyline of `DebugShape.segments(radiusX:radiusY:)`, `max(16, ceil(perimeter / 8))` by
  Ramanujan's second approximation in target pixels, held to `maximumSegments` (4096: an ellipse inscribed in the
  largest target needs 3217, so only an ellipse larger than any target is held, and no finite radius can overflow
  the count). The shapes are the frame's **top band**: planned after the bars and the screen sprites, in list order,
  the last draws, so they join the frame's last batch whenever it is premultiplied-over and add at most one draw
  (E-DBG-3, `draws.debug_500_shapes`); on a frame that plans sprite depth they get the `.nearest` form, as a bar
  does. Their draws are counted into the plan's reservation (`FramePlan.debugDrawCount`), so 500 shapes allocate what
  none do (`plan.allocations_500_debug_shapes` is 0). They are checked as they are drawn, after everything else: a
  number that is not finite is `EngineError.invalidDebugShape(index:reason:)` naming it (`line.from.x`,
  `diamond.size.y`, `ellipse.minX`, `rect.maxY`, `width`), a corner past a `Float` `reason: "position"`. A segment of
  no length, a stroke of width 0 or below, and a filled rectangle or an ellipse without area draw nothing. Nothing
  of them reaches `picking`. A recorded plan traces each shape's range of draws (`Trace.debugShapes`), and the draw
  list lists each as `Source.debug(index)` after the bars: one surface layer of its colour per draw, one
  `.absent(.noArea)` layer for a shape that draws nothing, its `rect` the bounds of its points, no hit. A scene file
  holds none: `SceneFile.validate` refuses a frame with one (`views[n].frame.debugShapes`), so a file is never
  written short, and a live report of such a frame is refused with it. `RenderOptions.Controls.debugShapeCamera`,
  off, takes world points as target pixels (E-DBG-1's control). **The wireframe** (E-DBG-2):
  `DebugShapes.wireframe(of:boxes:hits:width:)` reads the description alone, never the sort: per sprite with a box,
  a grid point and a frame projection the box's 12 edges, corners `projection.worldPoint(of: grid + corner)` (h along
  `k`); per quad and sprite with a hit its shape's outline mapped from canvas pixels as `Picking.Entry` maps it
  (scale into the rectangle, mirror about the axis, the grid point's place), in the drawable's space: canvas and
  rectangle a `.rect`, ellipse an `.ellipse`, diamond a `.diamond`, polygon one `.line` per edge (closed from three
  points). The colours are the caller's. **Not built**: antialiased or joined strokes, dashes, a polyline form of
  its own, shapes in the scene file or in a frame report.
- **`Tile.swift`** (HE-7, D7, D12): `Tile`, one tile of the ground as a value: the lattice point it lies on
  (`at`), its ground `fill`, an optional `crossfade` (`to` and a `progress` the caller writes; the engine holds no
  time), an optional `overlay` and the per-tile numbers `desaturate` and `dim`. `FrameDescription.tiles` is the
  list: loose per-frame tiles, which D16 keeps beside the retained layers of #25. A tile is drawn as the four
  vertices of `GridProjection.tileOutline(at)` and nothing else, so the vertices two tiles share are the same
  `Float`s and the rasteriser's fill rule gives every pixel between them to exactly one: no seam and no double
  cover at any zoom or offset (E-TILE-1, -2; pitfall 2.4). The ground is opaque, blending off, so there is no
  alpha on an internal edge and no conflation. A fill is laid over the *bounding box* of the outline,
  screen-aligned, as a tile's art is rendered (D6); the outline cuts the tile out of it, and sampling is clamped
  to the fill's region as a quad's is (E-TILE-3). `Tile.check()` holds the description to finite values; the rest
  is refused in the plan as a `TileFault` (`EngineError.invalidTile`): tiles without a projection, an outline
  that is not four vertices (hex is a later draw path, D12) or not a convex quadrilateral in perimeter order (the
  four turns go one way, exact in lattice integers: `GridProjection.outlineTurnsOneWay`; the two triangles of an
  instance are the outline only then), a vertex past a `Float` or a box wider than one, a trimmed region as a
  fill. The tiles' crossfade targets and overlays follow the last opaque quad (E-PASS-3), so an opaque quad over
  a fading or overlaid tile is covered by them: what stands on the ground is a sprite.
  `desaturate` and `dim` shade every layer of the tile, as `Sprite.FillMode.desaturated` does a sprite's; the
  crossfade target is drawn over the ground with every channel times its progress, which is the mix in linear
  light for opaque art, the ground alone at 0 (no draw) and the target alone at 1 (E-TILE-4, -5). Under a camera
  (HE-8) a vertex is its world point through `Camera.pixel(of:)`, still one function of the same integers
  narrowed once, so the shared vertices are the same `Float`s at any zoom and pan.
  **Elevation** (HE-23, D13, E-ELEV-1..3). A tile has a `level`, an integer in `0...Tile.maximumLevel` (255),
  and optional `cliff` art. Its top is the outline with every vertex the lattice point `(i, j, level)` through
  `GridProjection.worldPoint(of:)`, the transform every vertex already went through, so the height is a term of
  the one sum and not a second step: tiles of one level share their vertices bit for bit, a run of equal height
  has no seam, and level 0 is the expression a flat tile always evaluated (`h * k` with `h = 0`). A raised tile
  with a cliff is a prism: for each level step from the top down and each outline edge that faces the viewer
  (`GridProjection.cliffEdges`) one opaque draw on that edge's two vertices at the step's two levels. Every
  vertex of every top and face is therefore a lattice point at an integer level, and any edge two draws share
  has the same two end points: D7's argument one dimension up. A face that ran from the top to the ground in
  one piece would have a lower neighbour's vertex on the middle of its edge, exact only for a `k` without an
  x component; step by step there is no such vertex for any `k`. The cliff's art is laid over the bounding
  box of one level step of the whole tile (the outline at two neighbouring levels), screen-aligned as the
  ground's art is over the outline's box (D6): a picture of a slab one level high, the same at any height, of
  which each face shows the part its own box takes. Once a tile of a frame is raised, the frame's tiles are
  drawn far to near (`FramePlan.tileOrder`: ascending `depth(of:)` of the lattice point on the ground, ties in
  the order given; tiles of one depth are translates of one cell across the view direction and do not
  overlap), each tile's top and faces together. A raised tile covers what is behind it and nothing in front,
  so every tile is covered by exactly the tiles nearer the viewer, and the cliff of the higher tile covers the
  step to the lower one in front of it without any tile knowing its neighbours. Every prism covers its own
  ground cell, so a pixel over the map's ground is closed by ground-level edges, which are shared exactly. A
  frame whose tiles are all at level 0 takes no step of this: the order given and the plan it always had
  (E-ELEV-3). A level outside the range is refused (`TileFault.levelOutOfRange`): below the ground a pit's
  walls would be its neighbours' to draw, and the upper end bounds the draws of one tile. Sprites needed
  nothing: `GridPoint.h` was placed along `k` since HE-22. **What a tile blends behind a raised tile**
  (HE-147, E-ELEV-4). Once a ground tile of a frame is raised (and `RenderOptions.Controls.tileDepth` is on,
  the default), the plan carries one `DepthRange` (`FramePlan+Depth.swift`): the nearest and farthest
  `depth(of:)` of any vertex of any top or face of the ground the frame walked (the layers' visible tiles and
  the loose tiles, not the overlay layers, so an overlay layer changes nothing of the ground's draws,
  E-LAYER-10). Every vertex of a top, a face, a crossfade target, an overlay and an overlay layer's tile
  carries `z = (nearest - depth) / (nearest - farthest)` in its instance (`Instance.flat`, flag
  `Instance.depth` 128; the instance stays 128 bytes), not clamped on the CPU; the back end sets
  `setDepthClipMode(.clamp)` on such a frame, so an overlay tile outside the ground's range is held at its end
  and not clipped. D1: the ground's tops and faces write depth with compare `always`
  (`MetalBackend.groundDepth`), so the far-to-near order and not the depth test decides between ground
  surfaces, and the ground's bytes are the ones it had without depth. Everything blended after it is tested
  `lessEqual` and writes none (`testedDepth`): a layer on its own top passes on the same `z`, computed from the
  same corner sum, and a layer behind a nearer raised top or face fails. That a layer's `z` equals its
  ground's bit for bit through every scene pipeline is held on the gate host's GPU until the device run of
  D-GPU-1 (HE-133), which owes E-ELEV-4's "a layer passes on its own ground through every scene pipeline".
  Batches split where the depth write changes, so a raised frame gains one batch at most
  (`draws.terraced32_blended`: the 32x32 terraced map with a crossfade and an overlay on every tile is two
  draws). D2: once any ground tile is raised, `FramePlan.tileOrder(layers:ends:raised:loose:across:on:)`
  orders every ground place of the frame (each layer's visible tiles, then the loose ones) in one far-to-near
  order, depth then place, so a nearer tile of an earlier group covers a raised tile of a later one
  (`Controls.groundOrderAcrossGroups` is E-ELEV-4's control). Overlay layers keep their per-layer list order
  (E-LAYER-9). Of two groups with a tile on one lattice point at different levels the later one paints over
  the raised one, as loose tiles always did; what the covered one blends still shows where its own top lies
  nearer than the later ground. The one sort of a flat layer with one raised loose tile sorts what a raised
  layer's visible tiles already cost (`layer.plan_time_256_terraced_min_zoom`). The tile query reads the same
  order (E-PICK-3) and so does the id map (E-RPT-8). A flat frame plans no depth, writes none and batches as
  it did (E-ELEV-3). Where two surfaces meet at an edge or a corner the rasteriser decides which owns a pixel
  centre exactly on it; the tests judge such pixels by "one of the colours that meet there". **Not built:**
  every face of every cliff is drawn, hidden or not, since a loose tile does not know its neighbours (a
  retained layer could and does not: leaving a face out in the chunk would make an edit at a chunk's edge
  rebuild its neighbour too, against E-LAYER-2, so it would be done per frame from the snapshot); and
  **a quad, a bar and a sprite without a grid point are not hidden by a raised tile**: each is at `z` 0 and
  planned after every tile, so one that stands behind a nearer raised tile is drawn over its cliff and top (a
  quad has no grid place, so "behind" is not defined for it). **A sprite behind a nearer raised tile**
  (HE-155, E-ELEV-5, `FramePlan+SpriteDepth.swift`). On a frame that plans a `DepthRange` and holds a sprite
  with a grid point (and `Controls.spriteDepth` on, the default; off is E-ELEV-5's control), every draw from
  the frame's first sprite draw to the end (its sprites, bars and screen sprites) is `Draw.fragmentDepth`,
  and its record `FramePlan.SpriteDepth` (48 bytes, `plan.spriteDepths`, from `plan.spriteDepthStart`) rides
  in the instance buffer after the instances (`instanceBytes` counts it; no second buffer). The fragment
  function writes the depth of the first point of the sprite's model the view ray through the pixel centre
  meets: the ray's entry into its sort box (slab method), else an L-shaped card (upright, holding the
  screen's horizontal, through the grid point; for a boxed sprite through its footprint's centre, so the
  depth is continuous across the box's outline; and a foot on the plane of the grid point or the box's base),
  `z = anchor z + zPerDepth * (offset along the view)`, the anchor's depth moved `SpriteDepth.bias` (1/64 of a
  depth unit) toward the viewer so a sprite standing on its own top is not cut by it, every record field
  clamped to `±2^24`, the output `saturate`d and the depth clip mode `.clamp`. The record of a bar or a
  sprite without a grid point is `.nearest`, z 0. It is tested `lessEqual` against the ground's depth and
  writes none, so sprites among sprites keep their order (`SpriteOrder`, `BoxSort`) and one sprite never
  hides another by depth. `SpriteDepth.height(at:in:)` and `z(at:in:)` are the CPU statement of the shader,
  in its order; `SpriteDepthFrame` (40 bytes, fragment buffer 5) is the per-frame part (pixel to grid, `a`,
  `b`, the rise per pixel, `zPerDepth`). A batch holds one `fragmentDepth` value, so such a frame gains one
  batch at most, where its sprites begin (`draws.terraced32_sprites`); where the range itself splits (more
  pages than the texture set holds, or `Controls.instancesPerDraw`), each of its batches moves fragment buffer
  4 to the record of its own first draw (`MetalBackend.offsetSpriteDepth`). `spriteDepths` is reserved once
  per such frame, one allocation and not one per sprite, which no allocation probe measures yet. Textured
  art takes the textured depth stages, colour and id alike. The draws use their own pipelines
  (`PipelineKey.fragmentDepth`), so a flat frame keeps the pipelines it had and pays no late depth test.
  CPU picking (D17) does not know the ground's depth: on a raised frame it still answers a sprite the
  render and the id map hide behind a raised tile (E-PICK-1's limit; follow-up). A terraced map
  costs what its draws cost: `tileOrder` and the faces are reserved per frame, never per tile
  (`plan.allocations_per_1000_terraced_tiles` is 0), and the 32x32 terraced map of the seam tests, 1024 tops
  and 3120 faces, is one draw (`draws.terraced32`).
- **`TileLayer.swift`** (HE-25, D16, E-LAYER-2, -3, -5, -6): `TileLayer`, a retained tile layer as a resource:
  a `Sendable` final class over one `OSAllocatedUnfairLock`, made over `GridBounds` and edited by region
  (`edit(clearing:setting:)`: the region, clamped to the bounds, cleared, then the tiles set in order, a later
  tile on one point replacing an earlier one). An edit is all or nothing: a tile that fails `Tile.check()` or
  lies outside the bounds is `EngineError.invalidLayerEdit` (`TileLayerFault`) and nothing is applied. The
  layer is kept in chunks of `chunkSide` (16) by 16 tiles, addressed by `ChunkAddress` (the lattice point
  shifted right by 4: floor division for every `Int`; `origin` is the chunk's first point), in a table of the
  chunks that hold a tile and no other, so storage is sparse. A `Chunk` is immutable: a cell per tile place
  (0 none, else a palette index plus one), a level per cell and a palette of `TileLook`s (a tile minus its
  point and level); a tile's lattice point is the chunk's origin plus its cell, added as integers. An edit
  **rebuilds** exactly the chunks a set tile or the region falls in that hold a tile before or after
  (decoded, edited, encoded with a fresh palette), counts them (`rebuilds`, E-LAYER-2), and publishes a new
  `Storage` with the version one higher; an edit that touches no such chunk publishes nothing. A
  `TileLayer.Snapshot` is one version, immutable (`version`, `bounds`, `tileCount`, `maxLevel`, `chunks` row by
  row, `tile(at:)`, `tiles(in:)`), equal and hashed by the identity of its storage, so it is cheap to keep in a
  frame description and an edit cannot reach a snapshot already taken (E-LAYER-3). Every snapshot shares the
  chunks it did not change with the one before it; an edit copies the table of chunk references, O(chunks),
  which at 4096x4096 would become a paged table behind the same API. `bytes` is counted from capacities: per
  chunk its arrays' capacities times their strides plus `chunkOverhead`, per layer the table's capacity times
  its entry plus `layerOverhead`; a layer cleared whole costs `layerOverhead` (E-LAYER-5). Made with a
  `TextureLibrary` (`accountedIn:`), a layer posts its bytes to that library's registry when it is made and on
  every edit, under its own lock, and takes them out in `deinit` (below, *Accounting*). A layer does not know
  what it is drawn as: the frame names its snapshot in `tileLayers` (ground) or in `overlayLayers` (HE-42,
  *Overlay layers* under `FramePlan`), so a highlight that follows a pointer is edits of a layer of its own and
  rebuilds no chunk of the ground's (E-LAYER-10).
- **`SpriteOrder.swift`** (HE-6): `SpriteOrder`, the total order key of a sprite, (band, depth, id, part),
  ascending, the greater on top (E-SORT-1). `Sprite.order` is optional: sprites without a key are drawn first, in
  the order given, and a frame with no key sorts nothing; the keyed ones follow, by the key, each sprite's layers
  together. `SpriteOrder.sorted(of:projection:tieBreak:boxSort:)` is that order as indices with what the box sort
  found (`BoxSort.Result`), and `drawOrder(of:)` its order alone: pure and internal. `sortCost(of:)` (HE-133,
  `package`, with `SortCost`: sprites ordered, pair tests, cycles) is that sort of a frame's sprites alone and
  without a cache, for the harness's device run to time off the frame path. The key compares (band,
  depth, id, part) and nothing else: a box is the sprite's, not the key's (HE-24). The file also holds `SortBox`
  and `SortCycle` (below). Two sprites with one key are refused whatever their boxes (`duplicateOrder`, the
  later naming the earlier), and so is a depth that is not finite: the
  order is total or the frame is not drawn (E-SORT-2, pitfall 2.6). A glow is a layer of its sprite, so it is
  drawn before any nearer sprite's surface and additive layers respect depth with no further rule (E-SORT-5).
  An asset sliced in depth is one sprite per slice with the asset's id, its own part and its own depth (E-RIG-4).
  Since HE-22 `depth` is optional: a key without one gets `GridProjection.depth(of:)` of its sprite's grid point,
  resolved in `drawOrder(of:projection:tieBreak:)` before the sort, and a depth the caller writes wins (E-GRID-5).
  A key without a depth on a sprite without a grid point, or in a frame without a projection, is refused
  (`depthWithoutGrid`). The resolved depth is a `Float` like any other, so ties and duplicates are decided as
  between explicit depths.
  **The box sort** (HE-24, D14, E-SORT-3, -6..8, -10, -12). `Sprite.box` (`SortBox?`: `min` and `max` grid points
  relative to `Sprite.grid`, as `rect` is, so a mover moves its grid point and its box goes with it) needs a key
  (`boxWithoutOrder`), a grid point and a frame projection (`boxWithoutGrid`), six finite numbers named
  `box.min.i` to `box.max.h`, and no minimum above its maximum (`boxInverted(axis:)`; equal is a flat box);
  `Sprite.checkedBox()` holds the rules the sprite alone decides, from `check()` and from the sort, which runs
  before it. A frame without a box takes no step of what follows. **`BoxSort.swift`** (internal, pure) is the rest:
  the keyed sprites come sorted by the key, so a sprite's place in that list is its rank and a band is a run of
  it. Per band, a pair of boxes is tested only when their screen rectangles (the bounds of the eight corners
  under the frame's projection without its origin, never its camera: a zoom cannot reorder) share area; that is
  `Result.pairTests`, what the cache below spares and D14's screen-space bucketing would cut. `BoxSort.judge` is
  the one place "behind" is decided (`relation` is its answer without the rule that gave it), along `v = (-a, -b, 1)`, the direction `depth(of:)` measures: no relation
  where the silhouettes share no area (two zonotopes of the axes' images: separating axes along the screen normal
  of each axis whose image is not a point, sums of per-axis products, no corners); for separated boxes the first
  axis with a view component that separates them, touching counting as separated (a box stacked on another is in
  front, a flat road under one behind), which for disjoint boxes is the true occlusion (E-SORT-3 holds it to a
  brute force on 10,000 seeds of every test projection). Touching is taken with the rounding of the sums that
  place a box (`BoxSort.touching`): a box may end past the start of another by four units in the last place of
  1, times the largest coordinate the two have on that axis, and still be separated from it, so boxes that touch
  in decimal coordinates (0.4 wide at 1.28 ends at 1.6800000000000002, past a box at 1.68) are ordered as those
  that touch in whole tiles (HE-144's review). The outlines on screen have no such allowance: two that only
  touch in decimal coordinates can share area by the last bit and be related, which no test holds. For boxes of two sizes that intersect (a mover standing
  in a stair box, E-SORT-10) each axis with a view component on which one box's centre lies strictly outside the
  other's range, when they all agree, and otherwise the depth of the centres, equal centres unrelated. Its limit,
  held by a test: where those axes disagree (a box lower than the centre of the box it stands in, at that box's
  edge) the centres decide and may draw it behind; the art fix is one box per step. Boxes of one size that
  intersect (movers walking through each other, E-SORT-12, HE-144) take the depth of their centres alone, which
  is one order of them all where the axes order three of them in a ring. One size is the size given
  (`BoxSort.Extent.size`, `SortBox.max - SortBox.min`), equal as numbers: the far corner less the near one of a
  box where it stands differs in the last bit from place to place. `judge` also says whether the two boxes are
  apart (the separation decided: the edge is an occlusion) or stand in each other, and the edge
  (`BoxSort.Edge`) carries it. The order is Kahn's algorithm with a
  heap of ranks: the least key whose predecessors are drawn, so unboxed and unrelated sprites take the key's
  place and the result does not depend on the order given (E-SORT-6). When nothing is free the strongly
  connected components are found once (Tarjan, an explicit stack) of the relation and once of its occlusions
  alone, on the same graph with the other edges passed over. Each component of two or more sprites of the occlusions is a `SortCycle` (band, its ids ascending and
  once) and is reported (E-SORT-8); a ring that needs two boxes standing in each other to close is broken and
  not reported (E-SORT-12), since neither order of such a pair is wrong and there is nothing for the host to
  fix. The least rank is drawn next whose undrawn predecessors are all in its own component and each either
  stands in it or shares a cycle of occlusions with it, those edges ignored: only edges inside a component are
  broken, by the keys, and an occlusion only inside a cycle of occlusions, so a crowd's ring never draws a box
  before one that hides it. Where every edge is an occlusion this is the rule HE-24 had. What stays possible
  and quiet: boxes of two sizes standing in each other in a ring, a mover standing in a stair drawn before it
  where two occlusions through a third box close the ring (a constructed case of E-SORT-12), and three boxes of one size where two are
  apart and the third stands in both (the pinned trace holds such rings in some frames); no rule for a pair alone
  removes the second, as `Decisions.md` D14 records.
  Layers, glows and turned parts are walked with their sprite after its place is fixed, so they ride with it and
  add no pair test (E-SORT-7); slices are sprites with their own part and box. The arrays (rectangles, the edges
  in one array reserved from a first counting pass, the adjacency, in-degrees, the heap) are per frame, never
  per pair (`plan.allocations_300_boxed_sprites` is 0).
  **The sort's cache** (HE-132, E-SORT-9). The sort itself holds nothing between frames; its caller may hand it
  a `BoxSort.Cache` (internal, a final class), and `MetalFrameSubmitter` holds one for the frames on screen
  (`FramePlan.init(sortCache:)`; the offscreen renderer and `DrawList` hand none). The cache is the frame last
  sorted through it: the view (the projection's vectors without its origin, so a pan keeps it), the keyed
  sprites in key order with their boxes where they stand, the relation's edges by rank (each with whether it
  is an occlusion), the order and the cycles. The same view and the same keyed sprites again (key, index and box of each) are the kept order and
  cycles: no pair test, no topological pass. Otherwise one merge of the two key-ordered lists finds each boxed
  sprite's kept entry by its whole key, which is unique in a frame (`duplicateOrder`), so there is no table and
  no hash; a box that stands exactly where it stood, with the size it was given, keeps its edges to every other
  such box, and every other
  boxed sprite (new, moved, resized, re-keyed, in another band) is `Result.resorted`: tested against every box
  of its band, a pair of two of them once, so a frame costs the moved boxes times the band, not the band
  squared. Kahn's pass then runs over kept and new edges alike. **The cache changes what a sort costs, never
  what it returns** (invariant 2 stands): an edge is a function of two boxes where they stand and of the view
  and is kept only while all three are equal, so a cache of any earlier frame, drawn or refused, gives the
  order and cycles of the sort without one; E-SORT-9 holds that on 1,000 seeded sequences of edits. A frame
  that is refused before the box sort, has no box, or runs under E-SORT-2's or E-SORT-3's control neither
  reads nor writes it. Its price is a boxed sprite whose key changes while its box stands: re-sorted. A
  mover's depth comes from its grid point, so its key changes exactly when its box does. With a cache a frame
  still allocates per frame and never per box (`sort.cached_allocations_300_boxes` is 0): the kept edges and
  the new ones go into one array reserved once, after the counting pass, for the edges the cache holds plus
  the overlaps counted, so a step allocates the same whether its box meets many boxes or none. **Measured**
  (E-SORT-11): on the pinned peak-wave trace every mover moves on every tick, so the cache spares it nothing
  and each frame is a full sort of up to 220 boxes; the numbers and what they decide about bucketing are in
  `Decisions.md` D14. On that trace the sort reports no cycle (E-SORT-12, HE-144; before it 54 of 90 frames
  did): the movers are of one size, and the rings left in some frames are no cycles of occlusions.
- **`SpriteRig.swift`** (HE-6): `SpriteRig`, a layered character as a value that writes a `Sprite`: sheets of one
  grid (`columns`, `rows`), back to front, all showing the rig's one `column` (the frame) and `row` (the facing),
  so that they agree is true by construction (E-RIG-1). A layer is a sheet, a kind and its own alpha (the
  layer's `intensity`); swapping a sheet changes one fill and keeps the frame (E-RIG-2); the rig's mirror axis,
  tint, alpha, mode and order are its sprite's (E-RIG-3). The engine draws `rig.sprite` and knows no rig; no
  limit on the number of layers (a rig of more pages than the bound set holds is two draws). A layer's cell is
  `SpriteLayer.Pose.cell(column:count:row:rows:)`, one row by default.
- **`GridProjection.swift`** (HE-22, D12): the grid as a pure value. `GridProjection` holds what one tile along
  `i` and along `j` and one unit of height (`k`) move a point by, an `origin` and the tile `outline` as a polygon
  in integer lattice coordinates; every stored value is a `let` and the initialiser refuses numbers that are not
  finite, axes that do not span the plane and an outline of fewer than three vertices (`invalidGrid`, a
  `GridFault`), so a projection that exists has an inverse. World points are `Double` (`WorldPoint`): the world is
  the frame's own plane, target pixels, and a pan is the projection's `origin`. `worldPoint(of:)` and
  `gridPoint(at:height:)` are the map and its exact inverse on a height plane (E-GRID-1). `tileOutline` adds a
  tile's lattice point and the outline's as integers and puts the sum through the one transform, so the vertices
  two tiles share have the same bits (E-GRID-2, D7 for any parallelogram). A staggered map is the diamond lattice
  under another addressing (`LatticePoint(staggeredColumn:row:)`; `GridPoint` and `LatticePoint` are declared in
  `HearthGrid` since HE-138 and re-exported). `depth(of:)` is the coordinate along the view
  direction, the grid direction that projects to nothing, with the viewer on the +h side: `h - a*i - b*j` for
  `k = a*i + b*j` (E-GRID-5). `cliffEdges` (internal, HE-23) is the same view direction asked of the outline:
  the edges the lift moves a raised tile's top inward across, whose sides face the viewer, exact in the
  outline's turn and the sign of `di*b - dj*a`; a flat projection has none (E-ELEV-2).
  `visibleTiles(in:padding:within:)` is the culling range: exactly the tiles of a
  `GridBounds` whose `tileBounds` (outline, raised by `GridPadding.maxHeight`, widened by the overhang) intersect
  a `WorldRect`, edges included, as one run of `i` per row (`GridRange`). The runs are found by binary search on
  that predicate itself, which is monotone along a row under rounding; the inverse only bounds the rows
  (E-GRID-4). `eachVisibleRow` (internal, HE-25) is the same walk handing each row and its run to a body, which
  returns false to stop it (HE-163), and allocating nothing (no variadic argument, no variable a local function
  captures: both are heap objects in a debug build; E-LAYER-7 holds it to 0), which `visibleTiles` collects and a
  frame's retained layers walk in place (E-LAYER-4).
  `minimumScale(visibleTileBudget:viewWidth:viewHeight:padding:)` (HE-25, E-LAYER-7) is the least camera scale
  at which no pan of a view shows more tiles than the budget: a visible tile's lattice point lies in the view's
  rectangle grown by the padded tile's box, and the lattice's cells anchored there do not overlap and lie in it
  grown once more by a cell's box, so `count * cellArea <= (w + extentX + cellX) * (h + extentY + cellY)`; the
  scale is the positive root of that product equal to the budget's area, solved in the form that does not
  cancel. A budget below 1 or below what the padded tile needs, or a view whose scale is past a `Double`, is
  `GridFault.budgetTooSmall`; a side not positive `viewNotPositive`. The camera holds no range: the host clamps
  its zoom to this, and a level of detail would take over below it; a frame far below it is refused by the
  plan's ceiling (HE-163, *The ceiling* under `FramePlan`).
  To the grid a camera is the world rectangle the screen shows (`Camera.visibleWorld`, HE-8).
  A frame may carry one projection (`FrameDescription.projection`) and a sprite a grid point (`Sprite.grid`).
  Such a sprite's `rect` is relative to the point: `FramePlan` moves it by `GridProjection.placed(_:at:)`, the
  one place a grid point becomes target pixels (the sum in `Double`, narrowed once), before anything else reads
  the rectangle, so pose, mirror, trim and level of detail know no grid and a sprite on the grid plans exactly as
  the same sprite at the projected point (E-GRID-3). A grid point without a projection is refused
  (`gridWithoutProjection`), and so is a rectangle the move takes past a `Float` (`rectNotFinite`). A frame
  whose sprites have no grid point takes none of these steps, with a projection or without (E-GRID-6); placing
  and resolving a depth allocate nothing.
- **`Camera.swift`** (HE-8): `Camera`, where the world is on screen, as a pure value: `scale` (view points per
  world unit), `translation` (where the world's origin is in the view, a `ViewPoint`: points from the view's
  top-left corner, y down) and `pixelsPerPoint` (the display scale). `view = translation + world * scale` and
  `pixel = view * pixelsPerPoint`. Every stored value is a `let` and the initialiser refuses numbers that are
  not finite and a scale, a display scale or their product nothing maps back through (`invalidCamera`, a
  `CameraFault`), so a camera that exists has an inverse: `viewPoint(of:)` and `worldPoint(at:)` round-trip in
  `Double` (E-CAM-1), `matrix` is the 3x3 affine, and `visibleWorld(width:height:)` is the `WorldRect` culling
  is handed. `Camera(fitScale:fitPosition:zoom:pan:pixelsPerPoint:)` is the composition a host's camera state
  has (`scale = fitScale * zoom`, `translation = fitPosition + pan`, the offset in points and after the scale)
  and `zoomed(by:about:)` a pinch about its centroid folded into the translation (E-CAM-2; the consumer's
  formulas are written out in the test, from the ticket's Decision). The camera holds no range, no clamp and
  no time: those are the host's. **Snapping is one rule** (E-CAM-5, pitfall 2.5): `Camera.whole`, the nearest
  whole device pixel with a half going up, which unlike rounding away from zero commutes with a shift by whole
  pixels. `settled()` is the camera with its translation on a whole device pixel, what a camera at rest is
  drawn with (E-QUAL-5); `snapped(_:)` is the nearest point of the device-pixel grid in world space, where a
  sprite that stands still puts its origin, so that all of them have the camera's sub-pixel phase while it moves
  and land on whole pixels when it settles. Nothing else rounds: the frame plan draws the camera and the
  rectangles it is given, so whatever moves stays fractional (E-QUAL-6), and the host eases to `settled()`.
  A sprite that follows the camera is placed from the camera the frame is drawn with, in `Double` through a
  grid point: a rectangle of `Float`s holds a world position to about 1e-4 pt and no better.
- **`PartMotion.swift`**: `PartMotion`, how a part moves, as pure maths from an `EngineTime` to a pose: `spin`
  (`speed * t`, the one product, so exact, E-XF-2), `sway` (`amplitude * sin(2π(t / period + phase))`, the time
  wrapped into the period first, E-XF-3) and `frames` (a flipbook's column, `EngineTime.frameIndex` at
  `count / period` columns per second, E-XF-4). `scaled(amplitude:)` multiplies a sway's amplitude and keeps its
  period and phase (E-XF-7). `pose(at:pivot:)` wraps the angle to one turn in `Double` before it becomes a `Float`.
  A motion never gives a value that is not finite: where there is nothing to compute the part stands still. A
  flipbook without a sheet (a count below 1) gives a cell of no sheet, a pose the renderer refuses. The
  engine holds no motion and no time (invariant 2): the caller evaluates one and writes the pose into the frame.
- **`SpriteTransform.swift`** (internal, pure): the affine map from a layer's rest position in target pixels to
  where it is drawn, in `Double`: the layer's turn on the canvas, then the instance's mirror, with the canvas scaled
  into the rectangle. The one place a pose and a mirror axis become positions. With one scale on both axes a turn is
  rigid (E-XF-8); a rectangle of another aspect than its canvas stretches the instance, turned parts included.
  Quarter turns use exact sines and cosines, so a turn of 0 or of a whole turn is the rest pose bit for bit.
  Its terms are finite `Double`s for any sprite that passed `checkedLayers`; a position is narrowed to `Float`
  unchecked, and `isFinite(over:)` says whether the four corners of a rectangle survive that.
- **`ColorPipeline.swift`**: `SRGB` (the exact piecewise transfer functions, clamped, a table for bytes),
  `RGBA8.premultiplied()` and, internal, `ColorPipeline` and `OutputTransfer`: where D1 lives outside the page
  mapping. An `RGBA8` the engine draws or reads back is sRGB-encoded and premultiplied in linear light
  (`rgb = encode(linear rgb * a)`), the convention of a premultiplied sRGB page; `sceneColor` decodes it for solid
  quads and the clear colour. Decode, float16 and encode are the identity on all 256 values, so an opaque draw
  reads back the bytes it was given.
- **`SceneFile`** (`SceneFile.swift`, `SceneFileLayers.swift`, `SceneFileHits.swift`, `SceneJSON.swift`): the scene
  file of D18. A scene is a list of tile layers and a list of views (D24); a view is a name, a `RenderTarget` and a
  `FrameDescription`. Versions 1 to 10 name their layers and hold nothing else of them, and their frames hold no
  layer, bar or hit. Version 11 (HE-145, E-SER-5..7) writes all of a frame. A `SceneTileLayer` is a name and an
  optional `TileLayer.Snapshot`; with one it is written as its `bounds`, a `palette` (the distinct looks in first-use
  order, each a tile without its place and level) and `runs` (`at`, `looks`, `levels`: a maximal stretch of present
  tiles along `i`, rows ascending, from `TileLayer.Snapshot.content()`), so an empty place writes nothing and one
  layer has one spelling whatever its edits and chunks were; without one as `bounds: null` and two empty lists. A
  frame writes `tileLayers` and `overlayLayers` as lists of layer names. `SceneFile.init(layers:views:)` collects the
  frames' snapshots it was not given into `layers` in first-use order, named `layer-<k>` past the names taken; a
  frame snapshot that is not among `layers` (a scene changed afterwards) is refused on encode at
  `views[n].frame.tileLayers[k]` or `.overlayLayers[k]`, never written short. A decoded layer is a new `TileLayer`
  filled by one edit (version 1, or 0 without tiles), in no library's account, shared by every frame that names it;
  it never compares equal to the snapshot it was written from, so a round trip is checked tile by tile. The reader
  canonicalises what says the same (runs that touch, another palette order, a repeated palette entry) and refuses
  what a re-encode would lose or cannot hold: a palette entry no run uses, runs out of walk order or overlapping,
  bounds past `GridBounds.limit`, a tile `TileLayer.edit` refuses (at `layers[n].runs[r]`, with the tile's place in
  the run), a frame naming an unknown layer or one without content. A `Hit` is `id` as a decimal string (a JSON
  number does not hold a `UInt64`), `shape` as one key (`canvas`, `rectangle`, `ellipse`, `diamond`, `polygon`) and
  `mask`, an index into the file's `masks` or `null`; a mask is its sides and the base64 of its flags packed
  row-major, most significant bit first (`HitMask.packedBits`), written once per distinct mask in first-use order,
  and one no hit uses is refused. A `Bar` is `anchor` (`{"world": [x, y]}` or `{"grid": <grid point>}`), `rect`,
  `fraction`, `fill` and `track`, as given: nothing is clamped. Version 11 has no place for a bar's `ends`
  (HE-154): a bar whose ends are not `.square` is refused, `frame.bars[i].ends`, rather than written square. The bytes are UTF-8
  JSON with one spelling (E-SER-3): keys sorted by UTF-8 bytes, two-space indent, a container that is empty or holds
  only scalars on one line, `Float` as Swift's shortest round-trip decimal without a trailing `.0` (and a `Double`,
  which no scene holds but a frame report does, likewise through `SceneJSON.double`, never narrowed). `SceneJSON`,
  `SceneValue` and `SceneSpelling` (how a fill, a pose, a mode, a rectangle and a colour are spelled in version 5)
  are `package`, so the harness's frame report shares the writer, the bounded parser and those spellings (HE-27).
  `SceneJSON` is the engine's own writer and parser, not `JSONEncoder`: a number keeps its text and becomes a `Float` once,
  correctly rounded, so floats round-trip bit for bit (E-SER-1); the parser bounds nesting at 32 and never traps.
  Decoding reads `format`, then `version` (outside `supportedVersions` is `unsupportedSceneVersion`, whatever the
  body), then the body of that version; unknown, missing and duplicate keys are refused. Encode and decode check the
  same rules (names non-empty and unique, target sides in range, rectangles finite), so whatever encodes decodes.
  Textures are named, never embedded: a fill is a colour or a texture by name, and from version 2 (HE-2, which
  writes it) a named region of one (`region`: `texture`, `name`, `sampling`); version 1 reads as HE-21 wrote it.
  Version 3 (HE-4) adds `frame.sprites`: per sprite `alpha`, `inserts` (`layer`, `slot`), `mode` (exactly one of
  `plain`, `silhouette`, `desaturated`), `rect`, `stack` (each element exactly one of `layer` and `slot`) and
  `tint`; a layer is `fill`, `intensity`, `kind`. A frame of version 1 or 2 has no `sprites` key. A sprite's
  numbers must be finite; its slots are written whether they resolve or not, and a value outside `0...1` as it is.
  Version 4 (HE-5) adds to a sprite `canvas` (`null`, or `height` and `width`) and `mirrorAxis` (`null` or a
  number), and to a layer `pose` (exactly one of `rest`, `turned` with `degrees` and `pivot`, and `cell` with
  `column` and `count`); `null` is how the file says an optional value is absent. A sprite of version 3 has none of
  the three keys and reads as it did: no canvas, not mirrored, every layer at rest. A cell outside its sheet and a
  canvas without area are written as they are, like a slot that does not resolve.
  Version 5 (HE-6) adds to a sprite `order` (`null`, or `band`, `depth`, `id`, `part`; the three integers are read
  exactly) and to a cell `row` and `rows`. A sprite of version 3 or 4 has no `order` key and is drawn in the
  order given; a cell of version 4 is a column of one row.
  Version 6 (HE-22) adds to a frame `projection` (`null`, or `i`, `j`, `k` and `origin` as `[x, y]` and
  `outline` as a list of `[i, j]`) and to a sprite `grid` (`null`, or `h`, `i`, `j`), and lets an order's `depth`
  be `null`: the projection's depth of the grid point. These numbers are `Double`s and are written whole. A
  projection the engine would refuse is refused on read at its path, with the engine's reason. A frame of version
  5 has no `projection` key, its sprites no `grid` key, and every order key a depth.
  Version 7 (HE-7) adds to a frame `tiles`: per tile `at` (`[i, j]`, integers read exactly), `fill`, `crossfade`
  (`null`, or `progress` and `to`), `overlay` (`null` or a fill), `desaturate` and `dim`. A tile is written as it
  is, on a projection or not; its numbers must be finite. A frame of version 6 has no `tiles` key and no tile.
  Version 8 (HE-8) adds to a frame `camera` (`null`, or `pixelsPerPoint`, `scale` and `translation` as
  `[x, y]`, `Double`s written whole) and to a sprite `space` (`world` or `screen`). A camera the engine would
  refuse is refused on read at its path, with the engine's reason; a screen sprite with a grid point is written
  as it is. A frame of version 7 has no `camera` key and no camera, its sprites no `space` key: all in the world.
  Version 9 (HE-23) adds to a tile `cliff` (`null` or a fill) and `level` (an integer, read exactly and written
  as it is: the range is the renderer's to refuse). A tile of version 7 or 8 has neither key: on the ground,
  without a cliff.
  Version 10 (HE-24) adds to a sprite `box` (`null`, or `max` and `min` as `[i, j, h]`, `Double`s written
  whole, as the box is: relative to `grid`, an inverted or unplaced box written as it is). A sprite of version 9
  or earlier has no `box` key and no box.
  Names compare as `String`s (canonical equivalence) while the bytes follow
  the scalars, so `==` scenes may encode differently; one value always encodes the same. `RenderOptions` are not
  in the file: they are the replaying caller's choice. Colour bytes are read as written in every version and mean
  what an `RGBA8` means today (invariant 10): a file written before HE-3 is not converted and does not reproduce
  its pre-HE-3 pixels (D18 amendment; `Fixtures/scene-v1-blend.json` pins the rendering, E-SER-4).
- **`FramePlan`** (internal): a frame validated against a target and one pinned `TextureTable`, turned into
  draws and batches, opaque draws first. Since HE-6 it holds one `Draw` (source, blend, shading) and one
  `Placement` (four corners in target pixels and the uv rectangle) per visible quad or layer, in draw order, and
  `batches`: the instanced draws, from the pure `FramePlan.batches(of:limit:)`. A batch is a maximal run of one
  blend whose pages fit a bound set of `textureSetCapacity` (16, provisional until D-BATCH-1 measures it); its
  `textures` are table slots in the order first used, and a draw's slot index is its page's place there (D15). A
  batch with a page is drawn by the textured stage, where a colour draws as its colour, so a colour between two
  textures splits nothing. The split depends on the draws in their order and on nothing else (E-BATCH-5).
  `FramePlan.Instance` is a draw as the shader reads it, 128 bytes: corners, uv, clamp, multiplier, flat colour,
  source colour, level, desaturation and the bytes `slot`, `layer`, `flags`, `mask`, then four reserved bytes.
  `layer` (D15's array layer), `mask` and `reserved` (D24's mask slot and per-instance colour) are written 0 and
  read by nothing. With `flags` bit `Instance.depth` (128, HE-147) `flat` holds the four corners' depths
  (top-left, top-right, bottom-left, bottom-right) and the vertex stage writes them as `position.z`; only a
  tile's draw on a frame that plans depth sets it, so no silhouette or bar shares `flat` with it. Instances are not kept: `write(to:)` packs them straight into the instance buffer. Four
  corners and not an affine: they are the `Float`s `SpriteTransform` produced, so batching moved no pixel.
  Tiles (HE-7) are planned first: every tile's ground as one opaque draw on `FramePlan.corners(of:on:)`, the four
  vertices of its outline narrowed once, in the order given. What the tiles blend (per tile the crossfade target,
  then the overlay, on the corners of its ground) follows the last opaque quad, so every opaque draw of a frame
  still precedes every blended one (E-PASS-3) and a map of any size is one instanced draw, two with overlays. A
  tile's `Placement` is `boxed`: its uv rectangle lies over the bounding box of its four corners, and the level
  of detail and the clamp are `geometry` of the fill's region over that box. A frame without tiles takes no
  step of this. `RenderOptions.Controls.sharedTileVertices`, off, snaps each tile's anchor and edges to whole
  pixels on their own: the tile map of rectangles the tile tests' controls break the guarantee with.
  With a raised tile in the frame (HE-23) the grounds are planned in `tileOrder` instead of the order given,
  and after each ground `appendCliff` plans the tile's faces from the top down, each `boxed` on its own four
  corners with the uv rectangle `FramePlan.part` cuts for it out of the art laid over its level step, so the
  shader's boxed path is the one a tile's ground takes and nothing of the instance or the pipelines changed.
  What the tiles blend follows in the same order. `drawCount(of:cliffEdges:)` is what a tile reserves, so a
  terraced map still allocates per frame; the outcomes of a tile's faces lie between its ground's and its
  blended layers' in the trace, by the tile's index whatever the draw order.
  **Retained layers** (HE-25, D16, E-LAYER-1, -4, -6). `FrameDescription.tileLayers` names pinned
  `TileLayer.Snapshot`s; the plan reads them once, in `gather`, and from then on a layer's visible tiles
  are tiles of the one tile walk: `layerTiles` (layer by layer, `layerEnds` where each ends) are the walk's first
  places and the loose tiles follow them, each place through the same `corners`, `appendCliff` and
  `appendTileLayers` (and `Tile.check()`, which a layer tile passed when it was set), so a layer's pixels are
  those of the same tiles loose by construction. A refusal of a
  layer tile is `invalidLayerTile(layer:at:)` (`refusal`); a layer on a frame without a usable projection names
  its first tile row by row. A layer is walked by `FramePlan.walk`: the rows and runs of
  `GridProjection.eachVisibleRow` over the target's rectangle in the world (`Camera.visibleWorld` of the target in
  points, or the target itself without a camera), each tile's box raised by the snapshot's `maxLevel`, within the
  rows and columns the layer's chunks span; per run one table lookup per chunk it crosses and one cell read per
  tile, so a chunk no visible row reaches is never looked up and a frame costs what it shows, whatever the map's
  size. The tiles are counted in a first pass and the array made once (`plan.allocations_layer_frame_more_visible_tiles`
  is 0). On a frame that moves the camera the walk runs twice (count, then fill), and a chunk is looked up once
  per visible row it crosses, so up to 16 times per chunk row, not once; both are bounded by the visible-tile
  budget (D10), not by the map, and that cold path's limit is HE-189's (E-LAYER-11 there).
  **The ceiling** (HE-163, E-LAYER-7). The budget is the host's zoom clamp; what keeps a frame far past it from
  costing the process is the plan's. The counting pass is `FramePlan.count(_:on:in:_:from:past:)`, which reads
  each cell's look and builds no `Tile`, and it and `walk` go through one cell walk (`eachCell`) that stops once
  its body says so. `gather` counts the walk's layers together (all ground layers, or all overlay layers) and stops
  at the first tile past the walk's ceiling, `RenderOptions.visibleTileLimit` (default 16,000, four times D10's
  4,000) or `visibleOverlayTileLimit` (default 32,000, four times E-LAYER-7's 8,000), read never below 0
  (`visibleLimit(overlay:)`); past it the walk throws `tooManyVisibleTiles(count:limit:)` or
  `tooManyVisibleOverlayTiles(count:limit:)` with `count` `limit + 1`, before `reserveCapacity` and before any
  draw, place or instance buffer exists, so a refused frame allocates what the same frame refused at the top of
  `gather` does, before any count or reserve (`plan.allocations_refused_past_ceiling`, that difference, is 0). The
  count reads every cell `eachCell` visits, empty cells of present chunks too, so a walk reads at most the ceiling's
  tiles plus the empty cells visited before the stop, beside the rows `eachVisibleRow` gives up to it (the stop ends
  the row walk too, and neither allocates): a sparse layer whose chunks span the view can read every visible cell
  (`layer.plan_time_refused_4096_tenth_min_zoom`, a full 4096x4096 layer, no empty cell, at a tenth of the minimum
  zoom). The ground is gathered first, so a frame past both ceilings names the ground. Loose tiles are not
  counted. One refusal is one value while the camera stays past the ceiling, so `FrameLoop` reports it once and
  keeps the frame it presented (E-PICK-5). Why these numbers: D16, from pitfall 2.15's per-app memory limit.
  **The walk's cache** (HE-159, E-LAYER-12). A still camera repeats none of it: the caller may hand the plan a
  `FramePlan.LayerCache` (`LayerCache.swift`, internal, a final class; `FramePlan.init(layerCache:)`), and
  `MetalFrameSubmitter` holds one beside the sort's (the offscreen renderer and `DrawList` hand none). It keeps
  one entry per walk, the ground's and the overlay layers', each the key it was gathered under, what `gather`
  returned (the tiles and the ends) and, once it was asked for, the walk's `tileOrder`. The key is what the walk
  and the order read besides the snapshots' tiles: the snapshots by storage identity (held, so no identity is
  reused while the entry stands), the projection, the camera, the target, the plan's `RenderOptions.Controls` and
  the walk's ceiling (HE-163: a kept walk is handed back only under the ceiling it passed).
  A frame whose key is the entry's gathers no tile and orders none (`FramePlan.walkStats`, `gathered` and
  `ordered`, both 0); any other gathers as above and replaces the entry; a refused gather keeps nothing; a frame
  with no tile in a walk drops its entry. The ground's order is kept only for a frame without loose tiles, which
  join that order and are not in the key: a frame with them orders anew from the kept tiles. **The cache changes
  what a plan costs, never what it returns** (invariant 2): a snapshot never changes (E-LAYER-3), so an entry is
  a function of its key; E-LAYER-12 holds every plan through it to the plan without it over 1,000 seeded steps of
  edits, camera moves and the rest. What a still frame keeps (corners, draws, faces of every visible tile) is
  `layer.plan_time_256_terraced_min_zoom_still_camera`. A layer tile is not checked again in the ground loop:
  `TileLayer.edit` checked it when it was set, as the overlay path already relies on; a loose tile is checked as
  it is drawn. The groups are ordered each in itself by `tileOrder(layers:ends:raised:loose:on:)`: a layer far to near
  when it holds a raised tile anywhere (`maxLevel > 0`), visible or not, so culling only filters the whole
  layer's order and a camera never changes the order of what it keeps (E-LAYER-4); the loose tiles once one of
  them is raised, as before. Grounds go layer by layer in list order, then the loose tiles; what they blend
  follows the last opaque quad in the same order (E-PASS-3). A recorded plan traces each visible layer tile
  (`Trace.layerTiles`: its layer, the tile and its outcomes, in walk order); the frame path builds no such array.
  Controls: `layerCulling` off walks every tile (E-LAYER-4's draw-everything reference), `layerElevationPadding`
  off culls against the ground's box (its control), `chunkOrigin` off places every chunk's tiles at the first
  chunk (E-LAYER-1's), `cameraInDouble` off maps a vertex in `Float` from a world point narrowed first
  (E-LAYER-6's, through `corners(...precise:)`).
  **Overlay layers** (HE-42, E-LAYER-8..10). `FrameDescription.overlayLayers` names pinned snapshots too, and
  `gather` reads their visible tiles by the same walk and culling (each layer padded by its own highest level)
  into `overlayTiles` and `overlayEnds`, apart from the ground's walk. An overlay tile has no ground: in
  `appendOverlays` its `fill` is one `.premultipliedOver` draw on `FramePlan.corners` of its lattice point and
  level, the function a ground tile's vertices come from, so an overlay's edge is the ground tile's edge bit for
  bit; `appendBlended` then plans its crossfade target and its overlay as it does a ground tile's, and
  `shading(of:)` shades all three. Its cliff art draws nothing and is marked in use. A `.color` fill is the
  per-tile colour and alpha (a premultiplied `RGBA8`): there is no colour field, no multiply in the ground's
  shader, no new instance field and no new pipeline. The layers are planned in list order, each a group of
  `tileOrder` (as walked, or far to near once the layer holds a raised tile anywhere), directly after what the
  ground's tiles blend (`appendTileLayers`), so they follow every ground and every opaque quad and precede
  every blended quad and every sprite (E-LAYER-9, E-PASS-3). The ground's draws are the values a frame without
  overlays plans: the overlay draws are one run that can be taken out (E-LAYER-10), a frame of grounds and
  overlay layers is two instanced draws (`draws.ground_and_two_overlay_layers`), and the overlay tiles and
  their draws are reserved per frame (`plan.allocations_overlay_frame_more_visible_tiles` is 0). The
  projection is asked for the ground first (the three guards on a frame with ground tiles precede the overlay
  `gather`), so `invalidTile` and `invalidLayerTile` are named before `invalidOverlayTile(layer:at:)`, which is
  what `refusal` gives a place past the ground's (`groundPlaces`): where the tile lands, or a trimmed fill. A
  layer's tiles passed `Tile.check()` when they were set, so the overlay path does not check again. A recorded
  plan traces each visible overlay tile (`Trace.overlayTiles`). `Picking` gets nothing of them: the tile query
  answers for the ground. Budget (E-LAYER-7): the budget is the host's and counts no overlay; a layer no higher than the padding
  the zoom was computed with shows at most the view's visible tiles, so at the minimum zoom of a 4,000-tile budget two overlay layers at full coverage are at most
  8,000 instances (`layer.overlay_instances_min_zoom_ipad`). Only the ceiling refuses overlay tiles: the overlay
  walk is counted apart from the ground's against `RenderOptions.visibleOverlayTileLimit` (32,000) and refused
  with `tooManyVisibleOverlayTiles` (*The ceiling*, above). **Not built:** a colour that multiplies a textured
  overlay (one outline texture in several state colours is one texture per colour, or a `.color` cell under
  an outline); overlays ordered with sprites or hidden by a nearer raised ground tile (they lie over every
  ground, as the ground tiles' own blended layers do); overlay layers in a frame report (a scene file holds them
  since version 11, HE-145).
  **Bars** (HE-15, E-SHAPE-1..3, -5). `appendBars` plans `FrameDescription.bars` in list order at one place
  in the sprite walk: before the first sprite in screen space, or after the last sprite when there is none, so
  every bar's draw follows every world sprite's whatever their keys, bands and boxes, and precedes every
  screen sprite's. Bars are no part of the sort and add no pair test. `FramePlan.barRect` is the one place a
  bar becomes target pixels: `(camera.viewPoint(of: anchor) + rect.origin) * pixelsPerPoint`, the size
  `rect.size * pixelsPerPoint`, in `Double`, narrowed once; the camera's scale moves the anchor and never the
  size, and without a camera a point is a pixel. Nothing is rounded. A bar is one `.premultipliedOver` draw
  with the identity shading. Between its ends its source is `Source.bar(fill:track:)` and its uv are
  `(-edge, 0, width - edge, 1)` with `edge = fraction * width` in device pixels, so the interpolated `u` is
  the distance of a pixel's centre from the fill's edge; the instance carries the fill in `color`, the track
  in `flat` and the flag `Instance.bar` (64), in the 128 bytes it had. At fraction 0 and at 1 the draw is a
  plain `.color` of the track or the fill, equal to a colour sprite's draw at that rectangle: a full bar has
  no mixed pixel wherever its edges fall. Limit: just inside either end, on a bar whose edges are not on whole
  pixels, the last (or first) pixel is mixed as if the whole pixel were the bar's, off by at most the part
  of that pixel the bar does not cover. A bar samples nothing, so `PipelineKey.scene` maps it to the solid
  stage and in a batch with a page it is an instance of the textured stage like any colour: 200 bars over 200
  sprites of one page are one draw (`draws.sprites_and_200_bars`), and the bars' draws are reserved with the
  frame's (`plan.allocations_200_more_bars` is 0). A frame without bars takes no step of this, and a bar
  without area leaves no draw. A recorded plan traces one outcome per bar (`Trace.bars`). `Picking` gets
  nothing of them. **Shaped bars** (HE-154, E-SHAPE-6..9). `FramePlan.barShape` turns a bar's `ends` into a
  `BarShape` in device pixels (size, the fill's edge `fraction * width`, the radius `min(radius *
  pixelsPerPoint, width / 2, height / 2)`, the edge width held to `max(1, min(width, height))`, so the quad
  reaches at most half the bar's shorter side, or half a pixel, past its rectangle), or nil when radius and
  edge width come to 0: then the bar takes the path above unchanged. Otherwise its draw is `Source.bar(fill:track:shape:)` at every
  fraction, 0 and 1 included (its outline stays), its quad the rectangle widened by `edgeWidth / 2` on every
  side (refused `rectNotFinite` past a `Float`) and its uv `(-pad, -pad, width + pad, height + pad)`, the
  pixel's place in the bar. The instance carries width, height, edge and radius in `clamp` and the edge width
  in `lod` (no new flag, still 128 bytes); a square bar keeps the default `clamp`, whose `x` is 0. It is the
  same blend and no texture, so batches are what they were (`draws.sprites_and_200_soft_bars` is 1), and the
  draw list's corners are the widened quad. Limits: a square bar with a soft edge gives a pixel that holds a
  corner up to 0.25 more coverage than the box filter (a distance ramp at a right angle), and a bar thinner
  than its edge width (after the hold only one under 1 pixel thick) is over-covered where the ramps of its long
  edges overlap. Cost: a shaped bar blends over its widened quad, at most `(width + e) * (height + e)` pixels
  for the held edge width `e`, against HE-15's `width * height`.
  `picking` (HE-26) is the frame's `Picking`: per quad and per sprite with a `hit` and an area, after its rectangle
  is final (grid point, camera, screen space), one entry in draw order (quads, then sprites as `sprites` lists
  them), the array reserved once and only in a frame that has a hit (`pick.plan_allocations_300_hit_sprites` is
  0); and the tile walk's own `layerTiles`, `layerEnds`, loose tiles and `tileOrder`, held, not copied. A hit
  whose numbers are not finite is refused with its drawable, area or not (`invalidSprite(index:,
  .valueNotFinite("hit"))`, `invalidQuad(index:)`).
  `sortCycles` (HE-24) holds the cycles the box sort broke, for the frame loop to report; `RenderOptions.Controls.boxSort`,
  off, ignores every box (E-SORT-3's control).
  `sprites` holds one `SpriteSpan` per sprite in draw order (its index in the description and the range of its
  draws): with the batches' ranges it is what a frame report needs without a device (#27, E-RPT-3). Pure; every refusal (target size, format, a quad that is not finite, a
  missing texture or region, an opaque quad after a blended one) is decided here, before a Metal call exists. The
  resolve step is the only place a name is looked up (E-BATCH-6): one lookup of the id per textured fill and one
  of the region per region fill (`FramePlan.Stats` counts them); after it draws and batches hold slots and
  numbers, and the back end sees no `TextureID`. A sprite is checked by `Sprite.check()` and its layers walked in
  place by `eachLayer`, and the plan's arrays are reserved from the description, so planning allocates per frame
  and never per quad; that is also why `SpriteOrder.drawOrder` sorts with its own in-place heap sort. `used` is a
  bit per slot of the pinned table for every texture the frame names, whether or not it draws (a faded layer, a
  quad without area, a page still loading), which the library records once the plan is built. Per textured draw it computes where the region lands (a trimmed region in the part of the rectangle its trim describes, each edge the origin plus a share of the side formed in `Double`, so every edge lies inside the rectangle and is finite whenever the rectangle passed its check, at any finite size: E-TEX-12), the region's uv, the level of detail (from the canvas size over the quad size, clamped to the
  region's `maxLevel`) and the clamp rectangle, per axis and never past half the region: linear sampling insets by half
  a texel of the coarsest level its footprint reads, nearest by half a level-0 texel (it reads the texel it falls
  in, which on an aligned region is always the region's own). Sprites are planned after every quad, in order, one
  draw per layer, bottom first, every one `.premultipliedOver`: the one blend state of E-BLEND-2. Each draw
  carries a `Shading` (`.identity` for a quad): one premultiplied `multiplier` (the tint through
  `ColorPipeline.sceneColor`, times alpha, times the layer's intensity, with dim on rgb), the silhouette's `flat`
  colour, `desaturate`, and whether the layer is a glow. Values from outside clamp to `0...1` and are refused
  when not finite (`invalidSprite`). A layer with nothing left of it (alpha times intensity 0), and a glow under a
  silhouette, is absent: no draw, its texture not resolved. A missing or non-resident texture of a layer draws
  what the options say, shaded like the layer. A layer's pose and its sprite's mirror move the four corners of its
  quad through `SpriteTransform` and change nothing else: the uv stay with their corners, and the level of detail,
  the clamp and the shading are the rest pose's (rotation does not change the scale). A layer whose transform puts
  a corner of the sprite's rectangle at a position that is not finite is refused (`positionNotFinite`, with the
  layer's place among those drawn), whether or not the layer draws, so the refusal does not wait for a texture or
  a fade; a sprite without area has no corners and is skipped as before. A layer in `.cell` draws
  `FramePlan.cell`: that column and row of its texture or region as a region of its own, so the clamp is the
  cell's and no neighbour is sampled; a sheet whose width the columns do not divide or whose height the rows do
  not, or a trimmed one, is refused (`sheetNotDivisible`, `sheetRowsNotDivisible`, `sheetTrimmed`), and a colour
  has no cells.
  A frame with a camera (HE-8) is mapped here and nowhere else, once per position, in `Double`, narrowed once:
  a tile's vertices in `corners(of:on:shared:camera:)`, a quad's and a sprite's rectangle through
  `Camera.pixelRect` (a sprite on the grid stays a world point, `projection.worldPoint(of:)`, until that one
  map). Everything after reads the mapped rectangle and knows no camera: pose, mirror, trim, level of detail
  (so art drawn one texel per device pixel is sampled at level 0 at any display scale) and the clamp. A canvas
  left to the rectangle's size is that size in the units it was given in, so a pivot and a mirror axis keep
  their place on the sprite at any zoom. The plan rounds nothing (E-CAM-5). The sort reads the frame's own
  projection, so a zoom cannot reorder. Finite numbers the camera takes past a `Float` are refused as the same
  numbers always were (`invalidQuad`, `rectNotFinite`, a tile's `positionNotFinite`). A sprite in
  `Sprite.Space.screen` is mapped by `pixelsPerPoint` alone and drawn after every world sprite, each group in
  the order it had (unkeyed first, then by key): the screen layer is made of sprites, because a quad is drawn
  under every sprite and opaque quads before blended ones (E-PASS-3), so a quad could never tint the scene.
  A screen sprite with a grid point is refused by `Sprite.check()` (`gridInScreenSpace`). A frame without a
  camera takes no step of this, and without a screen sprite builds no order of its own; the identity camera
  gives the places of no camera (E-CAM-3).
  A plan built with `recording: true` (HE-27) also holds a `Trace`: what became of every quad and of every layer
  `eachLayer` visits (drawn as which draw, showing which rectangle of which slot, in place of what; or absent
  because it has no area, faded, is a glow under a silhouette or is not resident), written at the places that
  decide it. No frame path records: the outcome is a plain value the walk writes either way, and the arrays exist
  only when asked for, so E-BATCH-6's allocation and lookup probes did not move.
- **`DrawList.swift`** (HE-27, `package`): D17's draw list as a `Sendable`, `Hashable` value, read from a recorded
  plan beside its description: `drawables` (the retained layers' visible tiles in walk order, each
  `Source.layerTile(layer:at:)`, HE-25; then the loose tiles in the order given, then the overlay layers' visible
  tiles in walk order, each `Source.overlayTile(layer:at:)` with its fill, crossfade target and overlay as its
  layers (HE-42); then quads in the order given, then sprites
  in draw order, then bars in the order given, each `Source.bar(index)` with one surface layer of its fill
  colour, its `rect` as given and its grid anchor as `grid` (HE-15; the track, the fraction and a world anchor
  are not in the list, and the frame report names it `bar:<index>`), in a debug build then the debug shapes in
  the order given, each `Source.debug(index)` (HE-12, *`Debug/`* above), each with what the description says of it and its layers' outcomes; a tile is said in a
  sprite's terms: `grid` its lattice point, `rect` the outline's box from there, `mode` its dim and
  desaturation, its layers the ground, the faces of its cliff from the top down (HE-23), the crossfade target at its progress and the overlay; `grid.h` is its level), `draws` (the four corners that are rasterised, blend,
  batch index, the page rectangle sampled or the colour) and `batches`. Textures are named by `TextureID`, never by
  slot, and nothing of a device is in it, so it is the same value on any GPU and on none.
  `DrawList(frame:target:options:textures:)` plans against the library's pinned table and records no use (a
  description is not a use). `mapIDs` gives each draw its drawable's id in an id map: its place in `drawables`
  plus 1. `IDColor` is how an id becomes a pixel (24 bits in rgb, alpha 255; 0 is nothing). The id image is
  picking's test oracle (E-PICK-1) and nothing else: it exists only in the offscreen renderer's and the harness's
  capture, never on the frame path (E-PICK-8, a source audit beside the warm-up's keys).
- **`Picking.swift`** (HE-26, D17, E-PICK-1..8): the consumer's side of picking as values. `PickID` is the
  consumer's id (`UInt64`), stored and returned and never read (E-PICK-7). `Hit` (`id`, `shape`, `mask`) is what
  `Quad.hit` and `Sprite.hit` carry (`nil`: never returned). `HitShape` is declared in canvas pixels, the units of
  pivots and of the mirror axis: `.canvas` (the default), `.rectangle`, `.ellipse` (inscribed), `.diamond` (the
  edge midpoints), each over a `CanvasRect`, and `.polygon` (even-odd; fewer than three points a segment or a
  point, none nowhere); all closed. `HitMask(alphaOf:threshold:)` is an asset's alpha as one flag per texel laid over
  the whole canvas; with one, a drawable is hit on the opaque texels whose centre its shape holds, so a point on a
  transparent texel is not a hit (E-PICK-6). `Picking` is the three queries of D17, synchronous and pure:
  `hits(at:radius:)` (every hit whose region lies within the radius, front to back: the exact reverse of the draw
  order, E-PICK-2), `ids(in:)` (every hit whose region meets the closed rectangle, front to back, E-PICK-4) and
  `tile(at:)` (`PickedTile`: lattice point, level and layer, E-PICK-3). Points are in the frame's view space: view
  points under a camera (times `pixelsPerPoint`), target pixels without one. The frame plan writes it (below), so
  the order and the placement are the frame's own. A `Picking.Entry` is a pickable quad or sprite: its hit as given
  (arrays shared, never copied) and the map from its canvas to target pixels, two scales and two offsets
  (`x = ax * cx + bx`, a mirror being `ax < 0`): a sprite has no rotation of its own, so every shape stays itself
  under it and the geometry is exact: box and segment distances, the ellipse's by Eberly's bisection, a rectangle
  against an ellipse in the ellipse's scaled coordinates, a segment against a box by Liang-Barsky. The tile query
  takes the point to the world once and to the grid on two height planes: the grid positions under it are a line
  `g(t)` in lattice space, and a tile of level `L` holds the point when `g(t)`, `t` in `0...L`, meets its outline
  (Cyrus-Beck), or `g(L)` alone when it draws no face (no cliff art, or a projection with no facing edge): its top
  and faces are exactly the prism's silhouette. Tiles are tried from the last drawn to the first through the
  plan's own `tileOrder`, so "topmost" is "last drawn" and a culled tile is no candidate; O(visible tiles) per
  query. A tile carries no consumer id: it is answered by its address. Not done: a hit shape that follows a
  layer's turn (the shape is the sprite's), tiles in `hits` and `ids(in:)`, and a candidate walk along `g(t)`
  for the tile query, which waits for a probe to ask.
- **`Textures/`**: `TextureContainer` and `KTX2Reader` (the container of D6: a strict KTX2 subset, parsed without
  touching texels; nothing else knows the byte format), `TextureRegistry` (internal, pure: entries, accounting, LRU
  by a counter, the published `TextureTable`) and `TextureLibrary` (the concurrency shell: one lock over the
  registry; loads run off the caller's thread). **`Textures/UploadGate`** (HE-71, E-LIFE-5, E-LIFE-6; internal)
  is where a library's loads wait while uploads may not be committed (pitfall 2.14). Its rule is a pure value
  (`UploadGate.Rule`: open or closed; `opening`, how often a closed gate opened; and whether it has a keeper);
  the gate holds the rule and the parked loads under one lock. Every library owns one. A gate closes only
  while it has a keeper, someone who will open it again: `TextureLibrary.setUploads(open:)` makes its caller
  the keeper and `leaveUploads(forGood:)` ends that, opening the gate; only the frame loop calls either. So
  the gate of the offscreen renderer's library, of a described library, of a loop's library after
  `invalidate()` and of one under a macOS host view has no keeper: it is open, no load waits at it, and
  nothing closes it.
  A `load` or `replace` awaits the gate after its page is admitted and before the back end's upload: a waiting
  load is pending (E-TEX-5), holds its page, counted, and no staging buffer, and nothing ends the wait but the
  gate opening (the host's return, or the keeper leaving); there is no timeout, since that would need a clock
  (invariant 1). A waiting `replace` leaves the old page resident and drawn. A load unloaded or superseded
  while it waits keeps its page until the gate opens, then uploads and is dropped by the registry's token check.
  When the back end reports that an upload lost the GPU (`UploadOutcome.lostGPU`) and the gate has a keeper,
  the library logs it, revokes the gate for the opening that upload passed in, and repeats the upload into the
  same page: the id is never `.failed` by the lifecycle. A loss reported from an earlier opening (the upload
  was committed before a suspension and its failure arrives after the host came back) closes nothing, as
  `LifecycleGate.revoke` has it for frames, and is repeated at once; so a load attempts once per opening. On a
  gate without a keeper nobody would end the wait, so the loss closes nothing and the load throws the
  `gpuFailure` the outcome carries (`unrepeated`), as before there was a gate; the id is `.failed` and the next
  load starts afresh. The synchronous `install` (`setTexture`) never waits.
- **`GPU/GPUBackend`** (internal protocol, invariant 4) and **`GPU/MetalBackend`**, its only conformer. The
  protocol is `deviceName`, `capabilities`, `counters` and one drawing requirement, `submit(_:target:)`: a plan
  into a fresh private target, committed, read back by the `SubmittedFrame` it returns. Nothing holds
  `any GPUBackend`: the offscreen renderer and the frame submitter hold `MetalBackend` and call what the protocol
  does not have, the shared `encode` (its parameters are a Metal texture, command buffer and buffer) and
  `capture` (*Extension points*). `warm`
  probes the device (programmable blending by building the single pass's own final stage; never a family name),
  takes the texture limit from the environment (8192 in the Simulator, 16384 elsewhere: Metal has no query and
  allocating past it trips validation) and builds every pipeline of `PipelineKey.precompiled` for the requested
  target formats concurrently, off the caller's thread, before the renderer exists (E-PSO-3). The on-screen loop
  warms the drawable's format only (7 pipelines in the single pass, two of them `fragmentDepth`, HE-155), the
  harness both (14). The set is then frozen: a key outside it
  is a `gpuFailure`, never a build (E-PSO-1). `build` is the engine's only caller of `makeRenderPipelineState`
  and every build is counted in one place. One `encode` serves the offscreen target (then a blit readback) and a
  drawable, so the goldens prove the on-screen encode; offscreen, `submit` commits and returns and the frame holds
  its plan (and so its pages) until it completes. `encode` issues one instanced draw per batch (six vertices per
  instance, the instance buffer bound at the batch's first instance for the vertex and the fragment function, no
  vertex descriptor). Per batch it binds only the indices of the texture set whose page differs from what the
  encoder already has there, by page identity, so the cast to a Metal page and its handle's lock happen once per
  bound page and never per instance; an index past a batch's set keeps its stale page (a valid binding the
  pinned table keeps alive), and an index never bound is padded once per frame, at the first textured batch.
  `GPUCounters` (passes, draws, instances, pipeline binds, texture binds and pads per frame; pipelines ever
  built, and on the main thread) back the audits and the PERF probes (E-BATCH-2). `textureBinds` counts pages of
  scene batches, not the pads and not the two-pass layout's scene attachment. Every allocation goes through
  `requireGPU`, so a refusal is an `EngineError.gpuFailure`. The offscreen `submit` runs in an autorelease pool
  (`drained`), since its caller may be a thread without one; the on-screen encode runs inside the main run
  loop's turn, whose pool drains it.
  `capture` (HE-27) encodes a frame as `submit` does and, in the same command buffer, the **id pass**: the frame's
  own instance buffer drawn again, batch by batch, into an `rgba8Unorm` target cleared to 0, blending off, each
  fragment writing its draw's id from a buffer of one `uint` per draw. The last writer is the topmost. An opaque
  draw owns its whole quad; a blended one owns a pixel where `shade`'s alpha is at least half a framebuffer step
  (0.5/255, below which the target's alpha byte stays 0), so a glow owns nothing and a fade too faint to show
  hides nothing. Two stages, `solidID` and `texturedID` (a function that declares the texture array needs every
  index bound, and a frame of colours has no page), each also with `fragmentDepth` for a sprite range (HE-155:
  four id pipelines), built only when the warm-up is asked (`idMap`): the harness's
  capturing renderer asks (18 pipelines in the single pass, 12 in two), nothing on screen does, and a capture on any
  other renderer is refused by the frozen set. The id pass is the same in both pass layouts and counts nothing in
  `GPUCounters`.
- **`GPU/PageBackend`** is the texture half of the boundary; **`GPU/MetalPageBackend`** fills private pages from a
  shared staging buffer with one blit per level, on its own queue, and refuses a side past a probed limit below
  8192 (`textureTooLarge`). The asynchronous `upload` returns an `UploadOutcome`: `.completed`, or `.lostGPU`
  when its command buffer ended `notPermitted` or `accessRevoked` (mapped by the same
  `CommandBufferOutcome(status:error:)` as a frame's), which the library repeats or, with no keeper at its
  gate, throws (`Textures/UploadGate`); every other failed completion throws `gpuFailure`, and the synchronous
  `uploadAndWait` throws it for a lost GPU too, having no lifecycle to wait for (HE-71, E-LIFE-6). The
  message names the failure and then carries the command buffer's error as Metal describes it (domain, code,
  description), when it gave one. `Controls.completion` is the test seam for that: it replaces what the n-th
  commit is reported to have ended as, Metal's words included, the buffer itself running as it would.
  **`GPU/StagingReuse`** (HE-69, E-MEM-5; internal, pure, generic over the buffer) is
  the rule for that buffer: an upload is in flight from its start until it returns its buffer, on the
  asynchronous path and on `setTexture`'s synchronous one; a returned buffer is kept idle only while another
  upload is in flight (the larger of it and the one already idle), for the next upload to take when it is large
  enough; the last upload to end leaves nothing idle, and `purge` drops an idle buffer at once. So a burst of
  overlapping loads reuses a buffer, loads one after another (a preload's members) make one each, and after a
  preload the engine holds its pages and no scratch memory: the staging buffer is never counted in
  `TextureUsage`, since a budget must not evict pages for memory the host cannot release, and for the same
  reason it is not kept (341 MiB after one 8192-square RGBA8 page with mips, before HE-69). **`GPU/DescribedPages`** (HE-27) is a
  second `PageBackend` with no Metal: pages are audited and accounted (the sum of their level bytes) and hold no
  texture. `TextureLibrary.described(budget:)` is a library over it, which can feed a `DrawList` and nothing
  else: the Metal back end refuses a page that is not its own. **`GPU/TexturePolicy`** (pure) audits
  every texture spec (purpose page, render target or scene attachment; usage, storage, sides, levels) and holds the
  provisional flag mapping; **`GPU/TextureDoor`** is the one place a texture is created (lint `texture-create`):
  pages, the offscreen target and the scene attachment, each audited, and logs what was made.
- **`GPU/PassLayout`**: `GPUFeatures`, `GPURestrictions` (what a renderer may use; `.floor` is every optional
  feature off and the Simulator's 8192 limit), `GPUCapabilities` and the two pass layouts as data. Single pass: the
  target (don't-care, store) is attachment 0, the scene a memoryless `rgba16Float` attachment 1 (clear,
  don't-care) that the final stage reads through `[[color(1)]]`. Two passes (D18): the scene is a stored private
  texture the final stage samples. The pass the scene is drawn in, on both layouts, has a memoryless
  `depth32Float` depth attachment (clear to 1, don't-care; `TexturePurpose.depth`, `TexturePolicy.depth`, private
  in the iOS Simulator and still not stored), which only a frame with a raised ground tile writes and tests
  (E-ELEV-4, E-PASS-1); the two-pass fallback's final pass has none. Every pipeline of a pass with the
  attachment names its format (`PipelineKey.hasDepth`: every key but the two-pass final stage, E-PSO-2), and
  the key set is unchanged. The final stage clamps the scene to `0...1` and encodes it (sRGB) through one
  shader function, `final_color`, shared by both layouts and driven by a small uniform block (`FinalStage`: the
  transfer, from `FramePlan.output`); grade and dither join that function and that block (#11).
- **`GPU/PipelineKey`**: stage (solid, textured, final), blend, layout, target format and `fragmentDepth`
  (HE-155: the sprite range of a raised frame, `premultipliedOver` only, its functions the `_depth_fragment`
  ones); each key's attachments (in the single pass, scene stages never write attachment 0 and the final stage
  never writes attachment 1) and shader functions.
- **`GPU/MetalFrameSubmitter`**: the on-screen half: plans a frame against its own `TextureLibrary`'s pinned
  table (held with the command buffer until it completes), encodes it into the drawable with the shared encoder,
  presents (after the measured interval on the `CADisplayLink` path) and commits; completions mapped to
  `CommandBufferOutcome` and handed to the loop on the main actor. It holds the box sort's cache (`sortCache`,
  HE-132, E-SORT-9) and the layer walks' (`layerCache`, HE-159, E-LAYER-12) and hands both to every plan it builds. Its `onPhase` (HE-182, E-BENCH-10; `FrameLoop.onPhase`
  is the same hook) is told each `FramePhase` (`Loop/FrameLoop.swift`) a submit passes, once each and in order:
  `sortBegins` and `sorted` by the plan (`FramePlan.init(phases:)`, around the sprite sort), then `planned` (texture
  use recorded), `written` (instances in the ring), `encoded` and `committed` here; a refused frame has passed
  those before its refusal only. The hook sees no value of the frame and the engine reads no clock for it: the
  device run's injected stopwatch reads at each mark. Without a hook (every plan but the on-screen one's, unless a
  host sets it) the frame path checks an optional six times and does nothing else. Instances go through a ring of
  `FrameLoop.maximumInFlight` (three) shared buffers. A slot's buffer grows geometrically and never shrinks
  (HE-161): **`GPU/RingGrowth`** (pure) gives the length, the slot's first buffer exactly the frame's instance
  bytes, and a frame that needs more than the slot holds half again of its length, rounded up, or the need when
  that is more, the growth clamped to the device's `maxBufferLength` but never below the need. So a need that
  rises frame by frame (a zoom-out, a wave) allocates at most 1 + ceil(log1.5(largest / first)) buffers per slot,
  and a buffer is under 1.5x the frame that grew it. `instanceBufferAllocations` counts the buffers made and
  `ringLengths` gives each slot's length (E-API-4's PERF count, `ring.instance_allocations_zoom_out_120`);
  `growsExactly` is that row's control, the exact-length growth of before, and nothing else. Instance buffers
  are not texture memory and are not in the library's usage (D-MEM-1, E-MEM-1). A buffer is its frame's from the commit until the completion
  is reported, since the command buffer reads it when it runs: **`GPU/FrameSlots`** (HE-72, pure) is that rule,
  who holds which slot, and a frame takes the lowest slot nobody holds, so nothing depends on the order
  completions arrive in. A submit that finds every slot held is refused (`framesInFlight`) before the table is
  pinned or anything is encoded; the loop's own cap is the same number, so the loop is never refused. A submit
  that throws holds no slot and takes no id. `submit(_:to:presentAfter:)` is `submit(_:into:finish:)` with the
  present as `finish`, which is handed the id the frame takes and registers the drawable's presented handler
  before the present (HE-162): `presentationHandler(for:)` hands the drawable's `presentedTime` and the id to
  `onPresentation` on the main actor, as a completion goes to `onCompletion`. The second takes any texture of the drawable's format (another is a `gpuFailure`), which
  is how E-API-4 reads frames back from this path, holding the queue with an enqueued, uncommitted command
  buffer so that "in flight" is exact. `reusesSlotsInFlight` is that test's negative control and nothing else.
  `recordedPlans` counts, in every build, the plans built with a trace (0 per frame while nothing records: the
  PERF probe of E-RPT-13). `recording` (HE-89) also exists in every build, and each plan is built with
  `recording: recording`, so the plan the perf step measures in release is the one the debug build makes with
  recording off; only a debug build's `FrameLoop.debugRecording` writes it, so in release it stays false. In debug
  builds a frame planned recording is kept as `recorded`; a capture armed through `captureNext` is taken by the next submit to a drawable, whose `finish`
  adds `MetalBackend.readback` of the drawable's texture before the present, and `deliverCapture(of:_:)`, called
  from the completion before `onCompletion`, hands the pixels (`MetalBackend.image(from:target:)`) to every
  callback that frame took, or `gpuFailure("capture: the frame's command buffer failed")`. A texture that is
  still framebuffer-only is not read back: its captures fail once the frame is committed, and the frame is
  presented as ever.
- **`Loop/`**: the frame loop. Pure parts: `FramePolicy` (D3's table, E-RATE-1: `ContentMotion.still` is paused
  unless a frame is asked for, `.ambient` 10...30 preferred 20 and paused at `.critical`, `.moving` (HE-152) and
  `interacting` 30...60 preferred 60, 120 only for a touch where the host allows it; Low Power Mode and `.serious`
  cap a running range at 30, `.critical` at 15 with ambience off), `FrameClock` (time from link
  targets, absolute, `dt` clamped to 0.1 s, `discontinuity` on a jump; E-TIME-2..4), `RateEstimator` (the delivered
  rate snapped to the display's cadences, E-RATE-4), `LifecycleGate` (E-LIFE-1), `PixelSize` (drawable size from
  layout, E-LIFE-4), `HostChecks` (E-PLIST-1). `FrameLoop` ties them to four seams, each faked in the tests:
  `DisplayLinkDriver`, `DrawableLayer`, `FrameSubmitter` (which also carries the `TextureLibrary` its frames pin,
  handed to the host as `FrameLoop.textures`) and the host's `FrameSource`. The loop is the keeper of that
  library's upload gate from its initialiser to `invalidate()` (HE-71, E-LIFE-5): every change of
  `FrameLoop.lifecycle` sets it, closed in `.background`, open in `.inactive` and `.active`, so frames stop
  when the host is not active and texture uploads only when it is not visible; a preload begun before a trip
  to the home screen goes on after it. `invalidate()` (and so the loop's `deinit`) leaves the gate for good:
  a load still waiting goes on at once, whatever the lifecycle says, and the library is from then one without
  a loop. `.background` means "the platform forbids GPU work" only where the host sets it from a scene phase.
  `uploadsWaitInBackground` (package; true by default) is how a host view says its `.background` is not that:
  set to false, the loop leaves the gate (not for good), so no load waits for the lifecycle and a lost upload
  throws; frames stop in `.background` all the same. `HearthHost.HostView` sets it. `DisplayLink.swift` holds
  the `CAMetalDisplayLink` driver and the iOS `CADisplayLink` one (D9): the one file the clock lint exempts, though
  it reads no clock. `MetalLayerSurface` configures the host's layer once, from
  `LayerConfiguration.engine`: `bgra8Unorm` (not `_srgb`: the final stage encodes), colour space sRGB set
  explicitly, extended range off (D11), `framebufferOnly`, three drawables, `.topLeft` gravity so a pending resize
  never scales old pixels. `LayerConfiguration(snapshotOf:)` reads a layer back; E-COL-3 holds it to a literal. The
  engine does not watch for a host changing the layer afterwards. `SystemConditions` watches Low Power Mode and
  thermal state. `MemoryWarnings` is the memory-warning adapter: a dispatch memory-pressure source on the main queue,
  one mechanism on iOS and macOS (UIKit's warning comes from the same events; the engine imports no UIKit);
  critical pressure purges `.all`, a warning `.unused`, a return to normal nothing. It is made with the system
  source or without (`init(observingSystem:)`, no default; HE-141, E-MEM-4): the public loop makes it with, and
  without there is no source, `isObserving` is `false` and only `deliver` reaches the loop. That is the adapter
  of a test that feeds its own events and asserts what the loop reported, so a pressure event of the machine
  the suite runs on cannot add a purge to it; one test makes the adapter with the source and asserts that it
  installs and is cancelled. A test of the public loop initialiser still has the source. The loop purges in any
  lifecycle
  state, reports `texturesPurged(level, bytes:)` and requests no frame. What the budget evicted since the frame
  before is reported at the start of each frame the loop draws, as `texturesEvicted` (HE-68, E-MEM-7;
  *Evictions reach the host*, below). `FrameLoop.presented` (HE-8, E-CAM-6)
  is the frame the loop last handed to the display, as a `PresentedFrame`: its time and its camera. It is
  written when a submit succeeds and at no other time, so a refused frame, a completion and a host that has
  since moved its own camera leave it; a host overlay pinned to the world asks
  `presented?.camera?.viewPoint(of:)` and gets the point of the picture on its way to the glass. Reading it
  requests nothing. `FrameLoop.onPresented` (HE-131, E-HOST-4) is the signal: called with the new value each
  time `presented` is written, so once per frame handed to the display and never for a refused frame or a
  tick that drew nothing. What a failed completion does to `presented` is not decided: it keeps the frame.
  When the frame reached the glass is the display's to say, later (HE-162, D-PACE-1): `FrameDrawable` takes a
  presented handler, the submitter registers it before the present and reports the drawable's `presentedTime`
  with the submission id, and the loop, which kept each submitted frame's engine time until then, counts it in
  `FrameLoopStats` (`framesDisplayed`; `presentsDropped` for a `presentedTime` of 0, a drawable never on the glass;
  `lastPresentedTime`) and calls `onDisplayed` (package, for the device run) with a `DisplayedFrame`, the frame's
  engine time and its `presentedTime`. When a frame's command buffer completes, the submitter hands its
  `gpuStartTime` and `gpuEndTime` with the id (`FrameSubmitter.onGPUTimes`, HE-187), before the completion and
  only for a buffer that completed, and the loop, which keeps each frame in flight's engine time beside its
  activation, calls `onCompleted` (package, for the device run) with a `CompletedFrame`, the frame's engine time and
  the two times as Metal gave them; an id not in flight is ignored. `onPhase` (package, HE-182, the submitter's hook, above) is called at each
  point of the frame path between the host's `frame(for:)` and `onPresented`. An id reported twice or never submitted is ignored; a refused frame
  registers no handler. The frames awaited are bounded, so a drawable that never reports (a layer on no
  display) leaks nothing: when a frame completes, every frame more than `maximumInFlight` submissions older is
  no longer awaited (its drawable has long been replaced on the glass), nor is a frame whose command buffer
  failed, nor any at `invalidate()`; a later report for one is ignored. At most `2 * maximumInFlight + 1` are
  awaited. The submitter takes any `MetalBackedDrawable` and registers through its `addPresentedHandler`, so a
  test wraps a real drawable and sees the registration. The time is the drawable's: no clock is read (invariant 1).
  The box sort's cycles (HE-24, E-SORT-8) reach the host the same way: `FrameSubmitter.sortCycles` is what the
  plan of the frame last submitted broke, and after each submitted frame the loop emits
  `EngineEvent.warning(.sortCycle(_:))` for every cycle the frame before did not have, compared as `SortCycle`
  values: a second cycle beside a lasting one, or a cycle that gained or lost a box, is new; a lasting one is
  reported once; a frame without it forgets it, so it is reported again when it returns. A refused frame
  changes nothing.
  `layoutChanged(size:scale:)` is also where the display scale is stated (HE-131, E-HOST-2): the loop keeps the
  scale of the last layout that has a drawable and hands it to every frame as `FrameContext.pixelsPerPoint`,
  the value a host builds its `Camera` with, so the scale is read from the screen once (by the host view on
  macOS) and not a second time for the camera. A scale that changes at an unchanged pixel size asks for a
  frame and writes no drawable size. Picking (HE-26, E-PICK-5) answers for the same snapshot:
  `PresentedFrame.picking` is `FrameSubmitter.picking`, the plan's `Picking` of the frame last submitted, written
  with the rest of `presented` and at no other time; a query reads that value, waits for no frame in flight and
  requests none. **The debug report and capture** (HE-89, E-RPT-13, E-DBG-5) exist in debug builds only: every
  symbol and branch of them is inside `#if HEARTH_DEBUG_REPORT` (*Build switch*, above), except the submitter's
  `recording` switch and `recordedPlans` count, which exist in every build and which only a debug build's loop can
  turn on (`MetalFrameSubmitter` in the GPU section). `FrameLoop.debugRecording`
  (off by default) sets `FrameSubmitter.recording`, so the frames are planned with a trace and the submitter keeps
  the frame, its target and `DrawList(plan:frame:)` (`RecordedFrame`), and sets the layer's `framebufferOnly`
  (`DrawableLayer.framebufferOnly`) to false, back to `LayerConfiguration.engine`'s when it goes off. A setting
  that changes nothing does nothing, and neither requests a frame. `FrameLoop.debugFrame` (`DebugFrame`: that
  with the frame's engine time) is written with `presented`, after a submit succeeds and before `onPresented`;
  a refused frame leaves it, and turning recording off makes it nil. `captureNextFrame(_:)` arms a capture
  (`FrameSubmitter.captureNext`) with recording on and fails at once without it or after `invalidate()`; the next
  frame submitted takes every armed capture, a refused one none. `invalidate()` and turning recording off fail the
  armed captures (`cancelCaptures`); one a frame took is delivered when that frame completes. A released loop invalidates its link and
  observers (`isolated deinit`): the run loop would keep a
  link firing for an owner that is gone. Command-buffer failures carry the activation they were submitted in; one
  from before the latest return to `.active` is logged and does not pause the loop.
- **`Shaders/Quad.metal`**: compiled by the build into the target's bundle. Nothing compiles shader source at run
  time. Every scene draw is instanced: the vertex function picks one of the instance's four corners by vertex id
  and passes the instance index flat; the fragment function reads its `Instance` from the same buffer. One
  textured fragment function for every texture: the instance carries its slot in
  `array<texture2d<float>, 16>`, the clamp rectangle, the level, the sampling mode (both samplers bound once)
  and whether to multiply by alpha. An instance flagged `boxed` (a tile, HE-7) takes each vertex's uv from where
  the vertex is in the bounding box of its four corners, so art that is screen-aligned lies straight on an
  outline that is not; the map is affine in the position, so both triangles agree. One function, `shade`, decides what
  a draw outputs from its source and its instance, for the solid and the textured path
  of both pass layouts, in linear light: a glow's alpha becomes 0, so the premultiplied blend adds it; a
  silhouette becomes `flat * alpha`, anything else moves toward its Rec. 709 luminance by `desaturate`; the result
  is multiplied by `multiplier` on all four channels. The identity leaves the source bit for bit, so a quad draws
  as it did before HE-4. No pipeline was added for any of it. `flat_source` (HE-15, E-SHAPE-2) is the source
  of an instance without a texture, for the solid stages, the textured stages' colour instances and the id
  pass: the instance's colour as it is, or for an instance flagged `bar` `mix(flat, color, saturate(0.5 - u))`,
  the track and the fill mixed by the part of the pixel left of the fill's edge, in premultiplied linear
  light, before `shade`. It is where a later shape adds its flag. A bar whose `clampRect.x` is above 0 is a
  shaped bar (HE-154) and takes `bar_shape`: coverage `saturate(0.5 - d / edgeWidth)` from the signed distance
  `d` to its rounded rectangle (`d <= 0` at edge width 0), the fill's share `saturate((edge - lo) / (hi - lo))`
  over the pixel's footprint `x +- max(0.5, edgeWidth / 2)` clamped into `0...width`, so that the end pixel
  counts only the bar's own part of it and the fill grows without a jump (E-SHAPE-8), and the source
  `mix(track, fill, share) * coverage`. `sprite_depth` (HE-155) is the depth a
  `fragmentDepth` draw writes (`[[depth(any)]]`) from its `SpriteDepth` record (fragment buffer 4, at the
  batch's first record) and the frame's `SpriteDepthFrame` (buffer 5): six `*_depth_fragment` functions, the
  solid and textured scene functions of both layouts and the two id functions, each otherwise the function it
  shadows, so a pixel's colour is the bytes it was. The Metal Toolchain it needs is checked
  by `scripts/metal-toolchain` before every build (B-TOOL-1).

Texture rules the code holds:

- **Residency.** A texture is unknown, pending, resident, evicted or failed. A frame draws only resident ones; a
  known non-resident one draws nothing or the caller's placeholder, and is listed in the plan's `nonResident`. A
  table is published only when residency changes; a frame's pin publishes nothing.
- **Non-resident on screen (HE-47).** The frame loop draws a frame naming a pending, evicted, purged or failed
  texture at once, as `FrameLoopConfiguration.options.nonResident` says; it never waits for a load and never reloads
  on its own. The host owns its sources: it reloads through `FrameLoop.textures`, and learns of a purge from
  `EngineEvent.texturesPurged` and of a budget eviction from `EngineEvent.texturesEvicted` (below). An id the
  library never knew is still `missingTexture` (`frameRefused`).
- **Evictions reach the host (HE-68, E-MEM-7).** `TextureRegistry.admit` keeps each id it evicts in
  `evictedUnreported`; `takeEvictions()` hands the set out in name order and clears it, so an eviction is
  reported once. An id leaves the set unreported when the host has overtaken the news: a load, replace or
  install of it starts (`begin`), a replace that was running when it was evicted lands (`complete`), or it is
  unloaded. A replace that fails after its id was evicted leaves it listed. A purge neither adds to the set
  nor takes from it: a purge has its own event, which names a level and bytes and no ids, and an id the budget
  evicted before a purge is still reported. The library has no event sink and `admit` runs on a loader's task,
  so nothing is pushed: `FrameLoop.tick` takes the evictions once it is going to draw a frame, before it asks
  the source for it, and emits one `texturesEvicted([TextureID])` when there are any. Evictions of several
  loads between two frames are one event; a tick that draws nothing (nothing asked, no drawable, a stale
  one, not active) takes nothing and the library keeps them for the next frame that is drawn; a frame that is
  then refused has still reported. Until that frame a host that reads `info(_:)` sees the id non-resident
  before it is told. Offscreen nothing takes them: `OffscreenRenderer` has no event sink, and its host reads
  `info(_:)` (not built: no consumer). `TextureRegistry.Controls.clearsEvictions` (internal) is what E-MEM-7's
  negative control turns off.
- **Frame boundary (D20).** A frame pins the table when its plan is built. Replace, eviction and purge publish a new
  table; a pinned one keeps its pages alive until its frame completes. `TextureLibrary.pin()` records nothing;
  once the plan exists `recordUse(plan.used, of: table)` marks the ids of the used slots as most recently used,
  as the last frame's set and as named (`TextureRegistry.Entry.named`), read against the pinned table
  (`TextureTable.ids`), not a later one. A frame that is refused in planning records no use; one that fails
  after its plan (an instance buffer, a command buffer, the encode) has recorded it.
- **What a warning releases (HE-70, E-MEM-3, E-MEM-6).** `purge(.unused)` releases a resident when a frame has
  named it since its page landed and the last recorded frame did not name it. A page no frame has named yet is
  kept: `named` is reset whenever a page lands (a first load, a reload after an eviction or a purge, a
  replace), so what a preload has loaded stays through a warning that arrives before the first frame that
  draws it, however many frames of other content (a loading screen of solid quads) are drawn meanwhile, since
  a frame changes the flag of the ids it names and of no other. The cost: a texture a host loads and never
  draws stays through every warning. `purge(.all)`, critical pressure, releases every resident, and the
  budget still evicts unnamed pages in LRU order. A purge that releases nothing publishes no table, still
  releases the back end's caches, and on the loop is still reported, as `texturesPurged(.unused, bytes: 0)`.
  `TextureRegistry.Controls.keepsUnnamed` (internal) is what E-MEM-6's negative control turns off. The
  library sets no control of its own: its internal initialiser hands on the ones it is given (HE-68), and
  only a test gives any.
- **Accounting (E-MEM-1).** Bytes are `MTLTexture.allocatedSize`, counted from admission (before the upload) until
  release; a load that does not fit evicts least-recently-used residents, or throws `textureOverBudget` and evicts
  nothing. The registry keeps a file source's URL only, never a `.bytes` payload. Tile layers made with the
  library (HE-25, E-LAYER-5) are accounted beside the pages, by the layer's identity (`accountLayer`,
  `releaseLayer`): `usage.bytes` is pages plus layers and `usage.layerBytes` the layers' part. A layer is never
  evicted or purged and its edit is never refused for the budget, since a layer is not regenerable; a load fits
  in the budget less the layers' bytes, evicting textures to make room or throwing `textureOverBudget`, whose
  `budget` is that room (0 once the layers outgrow the budget), so a host sees what the page was judged against.
- **Flags (D1).** An sRGB page has an `_srgb` format, so the GPU decodes
  before it filters; a linear page's texels are linear light and read back encoded; a straight page is multiplied by
  alpha after sampling, in linear light. The mapping is `TexturePolicy.sampling`, one function. A straight page that
  is filtered still averages the colour of its transparent texels before the multiply (the halo of pitfall 2.3):
  pages ship premultiplied, with mips averaged in linear light and no texel brighter than its quantised coverage
  (E-ALPHA-1, E-ALPHA-3). The engine does not check a page for that: it is the mip builder's rule (the kit's,
  offline; in the harness `MipChain`).
- **The kit's contract for atlases** (D6, atlas part, decided on HE-43). Mips are built per region, offline: a
  texel of any level inside a region takes light only from that region's level 0, so no filter wider than 2x2
  crosses a region border. A region is aligned to 2^L for
  the levels it should use, on a page whose sides are multiples of 2^L too (levels floor, so on any other page level
  L's grid does not line up); a region is sampled no deeper than the level it is aligned to (`maxLevel`), an odd one
  at level 0 only. A trimmed region's rectangle and offset, and
  its page's sides, are multiples of 2^(levelCount - 1) (the reader refuses others), and the trimmed rectangle
  includes a transparent margin of that width, so it
  renders as its full canvas does at every level (E-TEX-4). A cell of a sheet is drawn as a region of its own
  (`FramePlan.cell`), so the first two rules hold per cell; a region drawn by column and row ships untrimmed, with
  width divisible by its columns and height by its rows (`sheetTrimmed`, `sheetNotDivisible`,
  `sheetRowsNotDivisible` otherwise), and a sheet with trimmed cells is one named region per cell. The engine holds
  the alignment half (the level cap, the reader's refusal, the sheet refusals); what the mips and the margin contain
  it never reads, and a page that breaks that half loads and bleeds.

Inside `HearthHost` (HE-131, D19 amendment; every file `#if os(macOS)`):

- **`HostView`** (`NSView`, `@MainActor`): its backing layer is `metalLayer`, a `CAMetalLayer` (redraw policy
  `.never`: AppKit never draws into it), on which the host builds its `FrameLoop` as on iOS and then calls
  `attach(_:)`. The view talks to the loop through the internal `HostedLoop` (`layoutChanged`, `lifecycle`,
  `uploadsWaitInBackground`, `onPresented`, `invalidate`), to which `FrameLoop` conforms here; the tests count calls through it. **Layout**
  (E-HOST-1, -2): `setFrameSize`, `viewDidChangeBackingProperties`, `viewDidMoveToWindow` and `attach` go to one
  rule: with a window and a loop, the layer's `contentsScale` becomes the window's `backingScaleFactor` and the
  loop is told `bounds.size` in points with that scale when the pair differs from what this loop was last told.
  A resize to the size the view has, a move, or a backing notification that changed nothing tells nothing; a
  view in no window tells nothing (there is no scale). The view is the one reader of the backing scale; the loop
  hands it to the frames (`FrameContext.pixelsPerPoint`). **Lifecycle** (E-HOST-3): the view observes its own
  window's `didChangeOcclusionStateNotification` and `willCloseNotification` (selector observers for that window
  only, removed by name when the view leaves it: removing the view from every notification would also drop
  AppKit's own). Visible is `.active`; occluded, or in no window, `.background`, written only when it differs
  from the loop's. The view's `.background` is a window nobody sees, not an app without the GPU (macOS takes
  nothing from a covered or minimised window, or from one on another Space), so `attach` first sets the loop's
  `uploadsWaitInBackground` to false: under the view frames stop in `.background` and texture uploads go on,
  a load begun under another window completes there, and a load that was waiting on the loop before `attach`
  goes on (HE-71). Close sets `.background` (which waits for the last buffer to be scheduled), invalidates the
  loop, which also leaves its library's upload gate for good so that no load is left waiting for a window that
  will not come back, clears its `onPresented` and lets go of it, so nothing reaches it afterwards. A loop the
  view replaced or closed keeps `uploadsWaitInBackground` as the view set it. While attached the view owns
  the loop's `lifecycle`; `isPaused`, `interacting` and `setNeedsFrame()` stay the host's. **Presented**
  (E-HOST-4): `attach` sets the loop's `onPresented` to call the view's (the view held weakly) and clears it on a
  loop it replaces. No second display link: `CAMetalDisplayLink` drives macOS 14 already.

Inside `HearthHarness`:

- **`HarnessGPU`**: the one place that asks for the system device. The provider is injectable and
  `HEARTH_NO_GPU=1` hides the device, so "no GPU" is testable (E-HAR-5).
- **`Receipt`** (HE-1, HE-28): what a run proved. The commit it ran, its GPU, an outcome per catalogue id (the
  worst of the id's tests), how many tests passed, were skipped and failed, and the stored references with their
  hashes and whether each is approved. `record(test:_:)` takes the ids from a test's function name as
  `scripts/catalogue.py` does. It is complete only with a GPU, at least one id and nothing skipped or failed, by id
  or by test: the rule of E-PROOF-2. `rejection(requiring:)` is the done-check, in words that name the ids.
  `encoded()` and `init(data:)` are its file, `hearth.receipt` version 1 (`docs/schema/receipt.md`), in the scene
  file's canonical JSON; `complete` is written from the rule and a file whose `complete` is not what its content
  says is refused, so the mark cannot be edited. A receipt holds no date and no host; the commit is handed in.
- **`Proof/`** (HE-28): the other three rules of D22 as values. `ReferenceApproval` reads the record
  `scripts/references.py decide` writes beside a reference (`<image>.approval.json`,
  `hearth.reference-approval/1`); `status(of:)` is approved only when the record reads, names that file, has an
  approver and a time, and carries the SHA-256 of the image's bytes, and `audit(folder:as:)` is that judgement
  over every `.png` under a folder, plus the records left without an image. The audit knows each image's path
  and holds the record to it: `image` must be that path whole (`status(of:at:)`), so an approved image copied
  with its record into another folder, another GPU family's, is not approved there, and the folder is named as
  the records name it, from the repository root (`Tests`, as the gate does). `diff` and `report` are handed one
  file from anywhere and compare the file name only. The harness has no writer for a
  record. A stale record is not an error: a reference changed since its approval is simply unapproved until the
  owner decides again. `IntentStatement` is a scene's intent as a statement a frame report bears out or not:
  `inFront(_:of:)` (drawn later and, where the frame was observed, hiding at least one pixel of the other),
  `visible`, `regionColor` (every pixel of a region the report measured, within a tolerance per channel) and
  `draws(atMost:)` (`intended.sceneDraws`). `evaluate(_:)` reads a `FrameReport` and nothing else and answers
  `holds`, `fails` (the text starts with the statement: it quotes itself) or `unevaluated` (it needs an observed
  half the report lacks; never counted as held).
- **`Golden/`**: `NearExact` (the catalogue's 2/255 on 99.9% and 8/255 on all, and `exact`), `FLIP` (LDR-FLIP from
  the paper: mean and 99th percentile; it equals NVlabs' `flip-evaluator` 1.7 on four corpus pairs at 67, 67.2 and
  95 pixels per degree, numbers from `scripts/flip-reference.py`, which runs the reference by hand outside the
  package and never in the gate, E-GOLD-6; since HE-49 `compare` applies its seven filters separably,
  `FLIP.filter` over a `SeparableFilter`, rows then columns over raw buffers, and reads its planes and matrices
  without an array subscript per pixel, because the gate's tests run unoptimised and an oracle scene is a
  megapixel: about six seconds for one where the dense form took minutes; `convolve` with the dense kernels
  stays as the definition the separable form is tested against), `GoldenCheck` (one comparison; a failure writes actual, expected and the
  difference map as PNG, a pass writes nothing; `control(_:against:tier:breaking:)` is the same comparison as the
  negative control of a golden test, E-PROOF-3: it passes only when the comparison fails, says how the feature
  was broken, refuses a control that does not say, and writes no file), `DeltaE2000` (CIEDE2000 on sRGB bytes, checked against the
  formula's published pairs; the measure of E-COL-2). `PNGEncoder` writes stored-deflate PNG with no image
  framework, the pixels exactly as given; its two checksums run from a table over raw buffers (HE-49), for the
  same reason as FLIP's filters. `StraightAlpha` (`unpremultiplied()` on `RGBA8` and `PixelImage`) is the
  inverse of the engine's `premultiplied()`, divided in linear light: the form of an image a person opens, since PNG
  is straight alpha and a readback is not (HE-60). `GoldenCheck` writes its actual and expected files through it;
  comparisons, hashes and whatever is stored for a machine keep the premultiplied image. Alpha 0 becomes clear and
  light beyond its alpha clamps: straight alpha holds neither. `ReferenceView` is what the owner is shown of a
  stored reference (HE-66, E-GOLD-7): an opaque image as stored, a partly transparent one as two opaque composites
  over `ReviewBackground.dark` and `.light`, made by `composited(over:)` (premultiplied-over in linear light, the
  engine's blend and encode on the CPU, held to the engine's own render by a GPU test). `write` leaves the
  composites and a view file (`hearth.reference-view/1`) that names the stored file's hash, and throws
  `referenceMismatch`, writing nothing, for stored bytes that are not `PNGEncoder.encode` of the image: the stored
  reference is the premultiplied readback, and a view exists only for the image it shows. `scripts/references.py`
  stages from that file and decodes nothing. A composite is a picture for a person: it is never compared, hashed
  into a row or stored as a reference. `ReferenceStore` (HE-75, E-GOLD-8) is the one way a stored reference is
  written and read: a value of two folders, the references under `Tests/` and the views (`viewFolder`,
  `.build/reference-views`). `record` writes `PNGEncoder.encode(image)` as `<stem>.png` and its view through
  `ReferenceView.write` (the view first, so a failure leaves no reference without one) and returns the file, its
  SHA-256 and the view; `read` gives the image back; `writeBaseView` writes, from the bytes a changed reference had
  at the base, the view a manifest names as `old_view` (`<stem>.at-base.view.json`); `writeBaseDiff` (HE-86)
  writes that view together with the difference of the new image from the old one, the manifest's `diff`
  (`<stem>.at-base.diff.png` beside the view): the map of the comparison on the tier the caller names (`GoldenCheck.measure`:
  the near-exact map or the FLIP map, opaque), written whether the new image is within the tier or not, since a
  reference that changed in bytes and still passes is the case no failed comparison leaves a map for. The view
  records the map under `diff` (its file, its hash and `candidate_sha256`, the hash of the new stored file), so
  with `reference_sha256` it names both images, and `scripts/references.py stage` holds a changed reference's
  diff to that record and refuses any other picture. Images of two sizes have no map (`sizeMismatch`). All four refuse a name that
  ends like evidence (`.actual`, `.expected`, `.diff`, `.flip`, `.over-RRGGBB`, with or without `.png`, in any case): the files a
  comparison leaves are straight alpha or a measurement and not the image. They refuse a name ending `.at-base` the same way: its
  view would be the files of another reference's base view. Recording approves nothing (D22 rule 1). `PNGDecoder` is
  the reader of what `PNGEncoder` writes and of nothing else: it inflates nothing, every refusal is a `PNGFault`,
  and it returns an image exactly when the bytes are that image's encoding, so whatever it reads
  `ReferenceView.write` accepts. `GPUFamily` (HE-106, E-GOLD-10) is where an engine reference lies: the family
  is the chip generation read from the device's name (`Apple M1 Pro` is `apple-m1`; finer than Metal's
  families, and no family is asked of the device), `ReferenceStore(repository:family:)` is the store of
  `ReferenceStore.engineFolder/<family>`, and a device that is no Apple chip generation (the Simulator, a
  paravirtual device) has no family (`unknownGPUFamily`), so it has no folder and is never a source of
  references (E-SIM-2). A family without its folder is `referenceFolderMissing`: a run on a GPU nobody recorded
  on fails, it does not skip, and the folder is made by hand. The harness has no command that records an
  engine render: a golden test records a missing reference as a candidate through `record` and fails that run
  (the test target's `EngineReference.resolve`).
- **`Corpus/SyntheticCorpus`**: the synthetic tier of D21, generated with integer arithmetic; no binary asset. It
  also holds the swatch chart (`swatches`, `swatchChart`), outside `generate()`. `CorpusProjection` names the
  three test projections and gives each its three integer vectors (`axisI`, `axisJ`, `axisK`: half a tile height
  per height unit) and, from the same numbers, the engine's value (`grid(origin:)`). `box(footprint:height:projection:)`
  (HE-22) draws a box with those vectors, top and viewer-facing sides in three flat colours, and returns it as a
  `CorpusBox` with the pixel its ground corner lies at, so a sprite showing it at a grid point needs no number
  that is not the projection's; three boxes per projection are entries of `generate()`. `box` takes a
  `BoxPaint` (HE-106): the corpus's is three flat faces, and `shaded(_:)` is one hue on top, two shades of it
  on the sides and a darker edge, the outermost pixels of every face, with the shape unchanged.
  `latticeLines` draws a projection's lines of whole `i` and `j` from an origin, as thin as an edge. A scene
  that paints its own boxes or ground (the grid scenes) makes synthetic textures of its own with these; they
  are not entries of `generate()`.
- **`Corpus/ContainerWriter`** (`KTX2File`, `ASTCBlock`, `MipChain`) and **`Corpus/TextureFixtures`**: synthetic
  containers for the texture tests: every field of a file settable so one fault can be written, ASTC void-extent
  blocks, box and wide-filter mips, the neighbour atlas and the trimmed sheet. Pages are sRGB unless asked and
  `MipChain` averages colour in linear light for them (bytes for a linear page). It is told what its texels are
  (`alpha`, premultiplied unless asked): a premultiplied mip texel has its coverage quantised first and its colour
  held to `MipChain.cap`, what white has at that coverage (`byte(encode(a))` on an sRGB page, the rounding of
  `RGBA8.premultiplied()`; `a` on a linear one), so no texel carries light at coverage 0 (HE-61, E-ALPHA-3); a
  straight chain is averaged and left, and level 0 is never rewritten. The alpha fixtures (`square`,
  `building`, `premultiplied`, `alphaPage`) start from straight texels; `alphaPage`'s defaults are the page as it
  ships and each argument breaks one thing for a negative control.
- **`Corpus/ForeignPNG`** (HE-35): the reader of an 8-bit RGBA, non-interlaced PNG from any writer: chunks and
  CRCs through `PNGDecoder.chunks`, inflate through Foundation, the Adler-32 checked, the five filter types
  undone. The pixels come back as the file holds them, straight alpha, a colour under alpha 0 included; every other
  file is a `PNGFault`. No image framework. It serves the conversion below and nothing else: a stored reference
  is read by `PNGDecoder` only.
- **`Corpus/OracleTier`** (HE-35, D21 amendment, E-CORPUS-3): the oracle tier of the art corpus, until the
  consumer's adapter exports it. The tier is the folder `Tests/HearthEngineTests/Oracle`: `KIT_VERSION` (the
  export's version and commit), `sources.json` (`OracleSources`, `hearth.oracle-sources` version 2: per container
  the export's file it was converted from and that file's SHA-256, per reference its size and the containers it
  is laid out from, each at a pixel, both written by hand; and `vendored`, per container file the SHA-256 of the
  bytes the conversion wrote, HE-113), the containers, three scene files written by hand (`oracle-glow`,
  `oracle-buildings`, `oracle-tiles`, version 11, canonical) and their references. `OracleTier.vendor(export:tier:views:)`
  is the conversion and the one entry point: it holds the pin to the stamp of the export's index (`corpus.json`),
  refuses a dirty export, a source the index does not list and a hash that is not the index's or not the file's,
  converts each source through `ForeignPNG` and `container(_:)` (`KTX2File`: RGBA8, sRGB, straight alpha, one
  level, the PNG's bytes unchanged) and records each reference through `ReferenceStore`. Everything is converted
  and laid out before anything is written. The listing is written back with the containers, all or none
  (`OracleSources.encoded()`, the scene file's canonical JSON), its `vendored` section replaced whole by the
  hashes of the containers just written: the section it read is ignored, and the reader holds an entry to its
  shape only, so a listing edited by hand still converts. `OracleSources.holds(_:as:)` says whether bytes are the
  container recorded under a name; the vendored tier's test asks it of every `.ktx2` in the folder, so a container
  changed without a conversion fails the gate and a conversion by a build that writes other bytes shows in the
  listing's diff. Version 1 of the listing is not read. `layout(_:pages:)` (internal, HE-49) lays a reference out from the
  containers' pixels in straight alpha and composites nothing: a pixel two parts both cover is
  `OracleFault.overlap`, because how two renders look on top of each other is what the oracle is asked.
  `reference(_:pages:)` is that layout premultiplied by `RGBA8.premultiplied()`, the form of a readback; how a
  straight pixel is premultiplied is the compositing space's rule, so E-COL-5 starts from the layout. So only
  a scene whose layers the engine stacks (the glow scene) sets the engine's compositing against Blender's; a
  scene laid out side by side holds the texture path to Blender's pixels. The export's index is read for its
  stamp and its hashes; no manifest of the kit is read by anything (invariant 3), and which layers a scene stacks
  is in the scene file. The containers are drawn one texel per pixel: they have no mips and are not for filtered
  use (a straight page that is filtered halos, pitfall 2.3).
- **`Corpus/MoverTrace`** (HE-51, D25 consequence 3, E-TRACE-1..3): a consumer's mover trace becoming scene
  files, D21's pattern again: the consumer exports neutral data, the harness makes engine formats of it, and the
  engine reads none of it (invariant 3). `MoverTrace` is a trace of format version 1 as a value (the step, the
  units per tile, the kind ids and, per frame, its tick and every mover's id, kind index, `x`, `y`, `h` and
  facing); the format is the consumer's and is stated beside the pinned trace
  (`Tests/HearthEngineTests/Traces/README.md`). Its only initialiser is the reader, `init(data:)`, over the
  engine's bounded `SceneJSON` parser, so a trace that exists holds every rule and the converter repeats none.
  Every refusal is a `MoverTraceFault`: another version (`unsupportedVersion`, decided before any other key is
  asked for or refused, though the bytes must be JSON first), a missing key or a mover of fewer than six
  numbers (`missingField` with its path), a kind outside the list, a facing outside the eight, a tick that is
  not the tick before plus 1 (subtracted with its overflow), a mover id twice in one frame (it becomes the
  sprite's key, and two sprites of one key are no order), and `invalidField` with its path for the rest: an
  unknown key, a seventh number, another type, a number that is no `Int`, a step or a tile size below 1, a kind
  listed twice. `MoverScenes` is the conversion: a `GridProjection`, a `RenderTarget`, a band and the caller's
  table of one `MoverLook` (fill, rectangle and `SortBox`, both relative to the mover's point) per kind id.
  The kind ids are opaque strings from the trace; no source names one. `frames(of:)` gives a
  `FrameDescription` per frame, every mover one sprite in the order given: key (band, the mover's id, depth
  left to the projection), grid point, the look's rectangle and box, and one layer of the look's fill showing
  row `facing` of a sheet of 8 rows (`.cell`; the facing is a sheet's row as in `SpriteRig`, and a colour has no
  cells and draws as it is). `gridPoint(of:in:)` is the one place the trace's units become the grid's:
  `x / unitsPerTile` and `y / unitsPerTile` plus the centre of the projection's tile outline (the mean of its
  vertices, `tileCentre`), because the trace's whole coordinates are cell centres and the engine's tile at a
  lattice point is its outline from there; the height is `h / unitsPerTile`, continuous. `scenes(of:)` is the
  entry point: each frame as a `MoverScene` (its tick, the file name `tick-<tick>.json`, the `SceneFile` of one
  view named `tick-<tick>` and its canonical bytes), pure, so the same trace and table give the same bytes; a
  kind without a look is `kindWithoutLook`, a scene the engine refuses to write `scene(tick:)` with the
  engine's error. One scene per frame, not a scene with time (HE-51 Decision): scene files are frame
  descriptions. Nothing is written to disk and no scene of the pinned trace is stored: the 90 scenes are a
  function of the trace. **Not built:** a `hearth-harness` command for the conversion (a projection and a look
  table have no command-line spelling and nothing calls for one yet), a camera or ground tiles in the scenes,
  and any use of `ticksPerSecond`, `seed` and `wave` beyond reading them.
- **`Device/`** (HE-133, D25 consequence 4, E-BENCH-1..4): a measured run of a converted trace on a frame loop,
  what `Apps/DeviceRunner` hosts and #13's suite grows from. Everything that decides a number is here and runs
  on the Mac under the tests; the device rows it measures are D-WAVE-1..3.
  `PeakWavePlayback` (pure) is a trace as a function of time: the converted frames (`MoverScenes.frames(of:)`)
  walked back and forth at the trace's `ticksPerSecond`, turning at both ends (`position(at:)`: even in time, a
  time that is not finite is 0), and between two ticks the earlier frame with the grid point of every mover that
  is also in the later one on the line between its two points (`frame(at:view:)`), so each display frame differs
  from the one before and the box sort gets new input every frame; at a whole tick it is the converted frame bit
  for bit. `bounds` is the world rectangle of every mover's rectangle of every frame, and with a `PlaybackView`
  a frame carries `camera(fitting:)`: the bounds whole in the view, centred, `nil` without area. A trace
  without frames is `DeviceRunFault.noFrames`, a refused conversion `conversion`. `MoverLooks.sheets(for:)`
  gives each kind of a trace, by its place in the list and never by its name (invariant 3), a look and a
  placeholder sheet: one column of 8 facing rows of 32 by 48 texels, opaque body in a clear margin, as a
  `KTX2File` container, so the movers are textured, blended draws with a sort box and the run holds texture
  memory. `SampleSummary` is a list of samples as count, p50, p99 and maximum by nearest rank (integer ranks;
  no summary without samples or with one that is not finite). `BudgetCheck` is one number against one limit:
  `within` at the limit and below, `over` above, `notMeasured` without a finite value, never `within`.
  `DeviceBudgets` holds the limits, each quoted from the device row it names (D-PACE-1, D-HITCH-1, D-GPU-1,
  D-SORT-1, D-MEM-1, and D3's 60), and `checks(for:)`, the nine checks of a run in a fixed order, the glass's
  first. D-PACE-1 is checked on presented intervals (HE-162), and so is D-HITCH-1 (HE-177): the presented
  intervals over 1.5x target (`presentedHitches`, one each) and the presents dropped, each limit 0, since a p99
  leaves up to 1% of a run unseen (36 of 3600 frames); a drop counts in both when the interval spanning it is over
  1.5x target. The link's target intervals, multiples of the refresh period at a steady rate, are reported as the
  ticks they skipped (`ticksSkipped`, D-HITCH-1's last check), since a frame on the glass a period late leaves
  them untouched (pitfall 2.11).
  `RunMeasurements` is what a run measured, as plain numbers. `DeviceRun` (`@MainActor`) is the run: the loop's
  `FrameSource`, which answers each frame with the playback at the time since its first frame, fitted to the
  view the host laid out, and after the warm-up records the interval to the frame before (differences of
  `FrameContext.time`, the link's targets), the stopwatch from the end of `frame(for:)` to `onPresented` (the
  engine's CPU time of a presented frame, broken down below), a described frame that was never presented (refused), and a frame
  presented while `contentRate` prefers under 60. From the loop's `onDisplayed` it records, for each frame built
  after the warm-up (by its engine time) that reached the glass, the interval of its `presentedTime` to the frame
  on the glass before it, and counts a dropped present; a report out of order, not after the latest
  `presentedTime`, gives no interval, so none is negative; reports after the end are not waited for. The CPU
  sample is broken down (HE-182, E-BENCH-10): `attach(to:)` sets the loop's `onPhase` (`stop()` clears it), the
  run reads its stopwatch at each mark of a measured frame, the next phase only and none outside such a frame,
  and a presented frame whose six marks came in order with no reading below the one before gives
  `DeviceRun.breakdown(start:marks:end:)`, its seven `CPUPhase`s (`prepare`, `sort`, `sprites`, `instances`,
  `encode`, `commit`, `loop`, the last from the commit to `onPresented`), which add up to its CPU sample. Into
  `RunMeasurements.cpuPhases` they go as parallel lists, one entry per frame broken down; a frame without a full
  breakdown keeps its CPU sample, and a refused frame's marks are dropped. `CPUBreakdown` is what the report
  writes of them (`display.cpuPhases`): the frames, a summary per phase and `slowest`, the frames whose total is
  at or above the totals' p99 with each phase's mean over them; no check reads it, so the report stays version 3.
  Each presented interval also gives a `GlassFrame` (HE-183, E-BENCH-11; `RunMeasurements.glassFrames`, parallel
  to `presentedIntervals`): the frame that ended it, with its time from the run's first frame, its lag
  (`presentedTime` less engine time: target to glass plus one constant of the run), and, from the measured frames
  the run awaits (at most 16, by engine time; a refused frame's entry goes with it), its target interval and CPU
  sample, and the drops since the frame on the glass before it. `LateFrames` (pure) is what the report writes of
  them (`display.lateFrames`): the frames over 1.5x target (`DeviceBudgets.isHitch`, the comparison the hitch
  counts share), each given the first cause that holds, `dropped`, `linkSkipped` (its target interval over 1.5x
  target), `lateToGlass` (its lag over half a period above the median lag, which cancels the constant) or
  `unattributed`, the lags less the median, the late frames' CPU, and the first 32 listed; no check reads it either.
  GPU time per frame (HE-187, E-BENCH-13): from the loop's `onCompleted` (set by `attach(to:)`, cleared by
  `stop()`), a frame built after the warm-up, before the end, whose command buffer times are finite with a start
  above 0 and an end not below it, gives a sample (`RunMeasurements.gpu`, `gpuEndTime` less `gpuStartTime`;
  `DeviceRun.gpuTime(start:end:)`) and its GPU end (`gpuEndTime` less engine time, the lag's construction), which go
  onto the frame awaited or, when the display reported it first, onto its glass frame among the last 16
  (`GlassFrame.gpu`, `gpuEnd`). `LateFrames.gpu` is the late frames' GPU times, and `Late.gpuEnd` a listed frame's
  GPU end less the median GPU end, on the lag's scale: a late frame whose GPU end is at the median and whose lag is
  not was late after the GPU. The report writes `display.gpuMs` and the late frames' `gpuMs` and `gpuEndMs`; no
  check reads them.
  The first frame at or past warm-up plus duration ends it:
  texture bytes from `FrameLoop.textures.usage`, the footprint, `motion` back to `.still`, `onFinished` once.
  **The run reads no clock** (invariant 1): `DeviceRun.Stopwatch` is injected by the host and only measures; a
  reading below the one before gives no sample. `sortPass()` times `SpriteOrder.sortCost` once per playback
  frame at 60 per second (`sortFrame(_:)`), off the frame path, before any loop exists. The paced sort (HE-186,
  E-BENCH-12): warm-up frame k of the loop, while k is below the pass's frame count, times the same sort of the
  pass's frame k once, on the loop's thread before the loop plans its own frame (`RunMeasurements.pacedSort`; a
  refused sort or a reading below the one before gives no sample); nothing else of the warm-up reads the stopwatch
  and no measured frame sorts. The report writes it beside the pass's samples of the same frames (`sort.paced`,
  no check, version 3), so a counted run says whether the sort costs more in the loop for its code or for the
  state of the thread. `attach(to:)` sets the loop's `onPresented`, `onDisplayed`, `onCompleted` and `onPhase`
  (`stop()` clears them). The run's `motion` is `.moving` until it has finished and `.still` after (HE-152), so
  D3's policy runs the display at 60 without a touch while it measures and the tick that ends it pauses the loop;
  the run never writes the host's flag `interacting`. `DeviceRun.start(layer:device:trace:stopwatch:configuration:loop:)` is the
  one entry point a host calls: placeholder sheets, the 2:1 diamond, the sort pass, a `FrameLoop` on the
  layer, every sheet loaded into the loop's library, attached; what the engine refuses is
  `DeviceRunFault.engine`. `DeviceRunReport` is the result: `encoded()` is `hearth.device-run` version 3
  (`docs/schema/device-run.md`; version 2 since HE-162, version 3 since HE-177's two D-HITCH-1 checks, which
  `scripts/device-run` requires) through the engine's `SceneJSON`, canonical, with no date; `lines` the same for
  a person; `consoleLines` (HE-158, E-BENCH-5) the console form: `consoleBegin`, every line of `encoded()` behind
  `consoleTag`, `consoleEnd`, which `scripts/device-run extract` turns back into `encoded()` from any log;
  `carrierMessage` (HE-176, E-BENCH-8) the one-line form, `consoleBegin`, the base64 of `encoded()` and
  `consoleEnd`, which the UI test's carrier test fails with and the script decodes from a JUnit report or a log.
  `DeviceIdentity` is `hw.machine`, the GPU's name and the system's version; `isFloor` is true for `iPad12,1` and
  `iPad12,2` only, and `evidence` only for a finished run on the floor, so a report from a Mac, the Simulator or
  another iPad is never the measurement. The Mac's profile of the same phases on the pinned trace is E-BENCH-10's
  PERF probe (`frame.peak_trace_cpu_p50`, `_p99`; the phases printed for the log); the sort of D-WAVE-2's frames
  four ways, from the sort pass's to the frame path's, is E-BENCH-12's (`bench.sort_isolated_p50`, `_p99`,
  `bench.sort_in_loop_p50`, `_p99`; on the Mac the two are within 5% of each other). **Not built:** GPU time per frame (the loop hands out
  no command-buffer times; #13), a reader of the report in the package (`scripts/device-run` reads one only to
  print its device, `evidence` and checks), any scene but a mover trace, and a run on the Mac.
- **`Footprint`**: the process's `phys_footprint` (`current()`), and `reading()`, a `FootprintReading` of it with
  the graphics ledger (`ledger_tag_graphics_footprint`) and `ledger_purgeable_nonvolatile` from the same
  `task_info(TASK_VM_INFO)` call (E-HAR-6, HE-84); `reading(from:)` is the mapping of a filled `task_vm_info`.
  It names no Metal type: the tests that print a reading add `MTLDevice.currentAllocatedSize` and the live page
  count themselves. Both `current()` and `reading()` ask the kernel through one internal query (`current(query:)`,
  `reading(query:)`), which the tests replace with a filled struct or a refusal. Nothing judges by the ledgers
  yet; E-TEX-11's and E-MEM-2's children print them, a control's lines each behind `<id> control: `.
- **`HarnessScene`**: a named scene, its textures and its frame as a function of `EngineTime`. `catalogue()` is the
  scene catalogue of D19; `postcard` is its smoke-test scene and stays opaque; `overlay` holds what is blended
  (alpha ramp, soft sprite, a moving half-transparent bar, a light, three sprites) over the swatch chart; `parts`
  (HE-5) holds what moves: a spinning and a swaying blade, a flipbook of the 8-cell numbered sheet and the same
  flipbook mirrored, each pose `PartMotion` (`partsSpin`, `partsSway`, `partsFlipbook`) at the injected time;
  `depth` (HE-6) holds what is ordered, every sprite keyed and submitted nearest first: a rear building whose
  glow a front one hides, a third at the front one's depth, a fence in two slices of one page with an animal
  between them, and a rig of two sheets; `grid(_:)` (HE-106) is what stands on a grid, one scene per test
  projection (`grid-diamond48x28`, `grid-diamond2to1`, `grid-orthogonal`): boxes of the corpus's shapes at the same grid
  points on each (`gridBoxes`: a 1x3 wall with a hut behind and in front, a 2x2 with a hut on both diagonals),
  every sprite on its grid point with a key that leaves its depth to the projection, submitted nearest first,
  and a marker walking a free row (`gridMarker(at:)`), a sprite at a fractional point. The points are chosen so
  that the depth of a box's ground corner orders every overlapping pair, and the sprites carry no sort box: the
  box sort (HE-24) is proved on frames of its own tests, so these scenes and their approved references stay.
  Each box is a page of its own, painted in its hue with two shaded sides and a darker edge (`GridBox.paint`,
  `BoxPaint.shaded`; six colours of the Okabe-Ito palette), and the lattice's lines lie on the ground
  (`SyntheticCorpus.latticeLines`, one sprite of the target's size in `gridGroundBand`, under band 0): a person
  must be able to tell which box covers which and how tall each is, which one colour for every box did not
  allow (the owner's review of the first references). No two colours of a scene are one, so a pixel of a
  render names what it shows.
  Their renders at time 0 are the engine's first stored references (E-GOLD-9).
  `tilesFlat()` and `tilesTerrace()` (HE-148) are the catalogue's tiles, `tiles-flat` and `tiles-terrace`, the
  two scenes of `catalogue()` before the layered twin: tiles only (no quad, sprite, bar or layer), on the 2:1 diamond
  (`tilesProjection`) at a whole-pixel origin, the map on the ground 16 pixels inside the target
  (`tilesLayout(side:)`), over the catalogue's usual clear colour. `tiles-flat` is a 4x4 ground of numbered
  tiles, tile (i, j) the frame's `tile:<j * 4 + i>` on a page of its own (`tiles/flat/<n>`): three tiles that
  do not touch carry a colour overlay at alpha 0.5 (`tilesFlatOverlaid`, `tilesFlatOverlay`), one is dimmed by
  a half (`tilesFlatDimmed`) and one is in a crossfade to numbered tile 16 (`tilesFlatFading`), its progress
  `tilesFlatProgress(at:)`: a triangle wave of four seconds, half way at time 0, at the target at 1, at the
  ground at 3. Sixteen ground pages are exactly one bound set, so the ground is one opaque draw and the
  fade's target with the overlays a second. `tiles-terrace` is the 6x6 map E-ELEV-2 judges, which lives here
  as `terraceLevels`, `terraceTopColor`, `terraceCliffColor` and `terraceTiles(cliffs:)` and is read by that
  test from here: steps of one to three levels, every top and every cliff in a colour of its own, tile
  (i, j) the frame's `tile:<j * 6 + i>`, 36 tops and 80 faces in one opaque draw. The map stands still; the
  `dim` of its nearest tile (`terraceLit`) follows the time (`terraceDim(at:)`) and is 0 at time 0, because
  every catalogue scene is a function of its time (*Extension points*, Scenes). Their renders at time 0 are
  stored references too (E-GOLD-11), candidates until the owner approves them; the terrace is also held
  exactly to a composite from the test's own view-ray scan, and the flat scene to a composite of its tiles
  in integers. Nothing blended stands behind a raised tile in either, so the picture *Elevation* lists as
  not built is in neither reference. A scene carries its `budget` (`HarnessScene.Budget`: draws, texture
  binds, pipeline binds; `holds(_:)` checks a frame's `GPUCounters`), which is what the scene costs today
  (E-BATCH-2), and its `intent` (HE-28): the `IntentStatement`s that hold at every time. `depth` says which
  building is in front of which, what stays visible and that it is one draw; `bars` says the colour of two bars
  above the slider's rows; `tiles-flat` says the colour of a region on each overlaid tile (the overlay over
  the tile's ground, within one step; `tilesFlatRegion(of:)`, above the tile's digits), that its sixteen tiles
  are visible and that it is two draws; `tiles-terrace` says which tile three levels up is in front of which
  tile behind it, and that it is one draw. A tile's statement names it by its place in the frame, and
  `inFront` reads the report's order, which for tiles is the order given: the scenes list their tiles row by
  row, so a nearer tile is a later one. `tilesFlatLayered()` (HE-146) is `tiles-flat-layered`, the last scene of
  `catalogue()`: `tiles-flat` drawn from retained layers, its fifteen still tiles a ground `TileLayer` without
  overlays, the three overlays an overlay layer of colour tiles, and the fading tile loose (`tile:0`, its
  crossfade from the time as in `tiles-flat`). It shares `tiles-flat`'s textures and target
  (`tilesFlatParts()`), renders its bytes at every time (E-LAYER-1, both pass layouts) and has no reference of
  its own. Its intent names layer tiles by their report ids: each uncovered ground tile `layer:0:<i>,<j>`
  visible, `tile:0` visible, each overlay tile `overlay:0:<i>,<j>` visible and in front of its ground tile
  (which it covers wholly, so that tile is not stated visible), the three regions of `tiles-flat`, and at most
  two draws.
- **`Report/`** (HE-27): the frame report of D22, `hearth.frame-report` version 4 (HE-22, version 2: a
  drawable's `grid` point, and an order key whose `depth` may be `null`; HE-24, version 3: a sprite's `sortBox`;
  HE-146, version 4: layer tiles, the layers' culling, each drawable's `hit` and `space`, the scene's `camera`
  and the source `live`; versions 1 to 3 still read and are written back as 4), described in
  `docs/schema/frame-report.md`. `FrameReport` is a `scene` (name, view, source, time as a `Double`, target, the
  hash of the frame as a scene file, its `camera` or `null`), an `IntendedReport` and an optional `ObservedReport`.
  The source `live` is the report of a running host's frame (HE-89, E-RPT-13), written only in debug builds by
  `LiveReport.swift`: `FrameReport(presented:name:view:)` takes the loop's `DebugFrame` and gives the intended half
  `IntendedReport(_:target:)` makes of its draw list, which is the plan that drew the frame on screen, so it is
  byte for byte the intended half `report` gives for the same frame and target; `time` is the frame's engine time,
  `sha256` the frame as a scene file of the view named, and there is no observed half (no id map on screen). A
  view name the scene file refuses (empty) throws `HarnessError.engine`, and so does a frame holding a bar whose
  ends are not `.square` (HE-154): scene file version 11 cannot hold them, so such a frame has no hash and no
  report, `invalidSceneFile` at `views[0].frame.bars[i].ends`, until a scene file version that holds a bar's
  ends (E-SHAPE-7). This holds for `FrameReport.scene` and every report built on it: the harness's of a
  scene, and a debug build's live report of a running host that opted into soft ends. The
  intended half is the engine's `DrawList` with each drawable named (`ReportID`: `tile:0`, `quad:3`, `sprite:5`,
  `bar:0`, and for a visible tile of a retained layer `layer:<n>:<i>,<j>`, of an overlay layer
  `overlay:<n>:<i>,<j>`, by the layer's place in the frame's list and the tile's lattice point, so one point in a
  ground and an overlay layer has two ids), numbered for the id map (`mapId`, its place
  in draw order plus 1, so the legend is complete by construction), bounded and marked culled (no area, nothing
  drawn, off the target: the engine culls no loose content, and lists only the layer tiles it walked). A layer
  tile has a tile's fields with the values the same tile loose would have. Per layer the intended half says
  `tiles` (the snapshot's count), `listed` (the tiles the engine walked, from `DrawList.tileLayers` and
  `overlayLayers`) and `culled` (their difference) in `tileLayers` and `overlayLayers`
  (`IntendedReport.LayerCulling`); the reader checks the three agree and that `listed` is the number of
  drawables that name the layer, and refuses an id naming a layer past the list. `hit` is the consumer's hit as
  the scene file spells it (`IntendedReport.Hit`: the `PickID` as a decimal string, the shape, the mask's size
  and never its bits), `null` without one; `space` is `world` or `screen` (`DrawList.Drawable.hit`, `.space`).
  `IntendedReport(_:target:)` no longer throws. `grid` is the sprite's grid point as the description
  holds it (`DrawList.Drawable.grid`), `null` for a quad and a sprite in world points; `rect` is the
  description's too, relative to that point, while `bounds` and each draw's quad are where it lands. `sortBox`
  is the sprite's box as the description holds it (`DrawList.Drawable.box`, relative to `grid`), `null` without
  one. `ObservedReport.measure` is pure CPU over an id image and a readback: visible pixels and their box per
  drawable, its footprint (pixel centres inside the quads of its drawn layers that are not glows) and the fraction
  of it where the map names a later drawable, with who (`hidden`, an upper bound for a sprite with transparent
  texels in its quad). `probe` and `region` read the framebuffer as it is; `ImageDifference` holds the near-exact
  numbers, FLIP and the worst regions (8-connected groups over the tier's typical delta, at most 8).
  `FrameReportCodec` writes and reads it through the engine's `SceneJSON` and `SceneSpelling`, so the bytes are
  canonical and a reader refusal names its path (`HarnessError.invalidReport`); the reader takes the format, then
  the version, then the body, refuses unknown, missing and duplicate keys, and holds the rules the shape cannot
  (`mapId`s in order, one observed entry per drawable). `intendedBytes()` is the report without its observed half:
  the thing that is byte-identical on any device and on none (E-RPT-2). `ReportSchema` is the published schema (a
  resource of the target per version, each the one copy; `data(version:)`) and a validator for the JSON Schema keywords it uses; a keyword it does
  not implement is an error. `ReportQuery` answers by id, point (a quad is hit where the rasteriser covers it) and
  region; `ReportSummary` (version 1 for every report version: no camera and no layer counts, HE-146) is a
  report in at most 64 KB by construction: every list capped at 16 with an `omitted` count, every string cut at 64 scalars. `HarnessError` is the typed error of all of it, each case with a `code`
  and an exit code.
- **`Tool/`** (HE-27): `HarnessTool.run(_:gpu:)`, the six commands of D22 (`render`, `report`, `pick`, `probe`,
  `diff`, `verify`) and, since HE-35, `vendor` (`--export DIR --tier DIR --views DIR`: `OracleTier.vendor`, its
  refusals `HarnessError.oracle` with exit 2) as one function from arguments to an exit code and one canonical JSON object
  (`ReportSchema.Definition.toolOutput`). Exit 0 done, 1 what was asked failed, 2 a usage error or input that
  cannot be read, 3 a GPU is needed and there is none. A scene is a view of a scene file (rendered as written, no
  time; textures from `--textures DIR` as `<name>.ktx2`, then from the catalogue's textures by name, a name
  neither holds left to the engine's `missingTexture`) or a catalogue scene at a time. What a scene file's view
  needs is `FrameDescription.textureIDs` (HE-167, E-RPT-14), each name loaded once: the quads', the sprites'
  layers and inserts', the loose tiles' ground, crossfade target, overlay and cliff, and the same four of every
  look in the palettes of the frame's `tileLayers` and `overlayLayers`. Without a device it describes the frame through `TextureLibrary.described` and gives
  the intended half; with one it captures through a renderer of its own, warmed per command. A caller in the
  process that runs several commands hands in one capturing renderer instead (the internal
  `run(_:gpu:renderer:)`, which the tests use; the scene's textures are installed into it under their names and
  stay). A reference image is read only through
  `ReferenceStore.read`, so evidence of a comparison is never taken for one, and with it the tool says what
  `ReferenceApproval.status` says of the file (`reference`: its hash, `approved`, and why not): a candidate is
  compared and reported as not approved, and with `--approved` it is refused (`referenceNotApproved`, E-PROOF-1).
  Any other PNG is read through `PNGDecoder`. `verify` has three subjects (HE-28). A frame report (`--from`): the
  checks above and, for a catalogue scene that carries statements, `intent`, which fails on a false statement and
  quotes it, and is listed as skipped when a statement needs an observed half the report lacks; rendering a
  catalogue scene measures the regions its statements name, so the report alone bears them out. A test run
  (`--results FILE --receipt OUT --commit SHA [--references DIR] [--ids LIST]`): the receipt is built from
  `{"tests": {name: outcome}}` and this process's GPU, written whatever it says, and the command fails
  (`receiptIncomplete`) when it is incomplete or an id of `--ids` did not pass; `--receipt FILE` alone checks a
  receipt that exists. A tree (`--references DIR`): the approval check, failing for every reference without a
  record of its hash and every record without its image. The gate calls the second on every run. `render` writes its three files or none: each is
  written beside its name (`<name>.writing`) and takes the name only when all are written, so a run that fails
  leaves the files of an earlier one as they were. The files a report names beside itself (`observed.image`,
  `observed.idMap`) are plain file names: the reader refuses a separator or `..`, so `pick --from` and `verify`
  open nothing outside the report's folder. `pick --at x,y` (HE-146) takes a point of the view: `pixel` is it
  times the camera's `pixelsPerPoint` (1 without a camera), refused outside the target; `entries`, `topmost` and
  `observed` read the report at that pixel; `hits` is `Picking.hits(at:)` of the frame's draw list front to back
  and `tile` `Picking.tile(at:)` (`at`, `level`, `layer` or `null` for a loose tile), both `null` with `--from`,
  which has a report and no frame. It reads no
  clock and writes no date, host or path. `ToolArguments` is its command line.
- **`SplitMix64`**: the seeded generator of every property test. **`PixelImage.sha256`**: size and pixels.

## Public surface

`HearthGrid` (a consumer's `Package.swift` names the product `HearthGrid` of this package and its sources write
`import HearthGrid`; `import HearthEngine` finds the same names):

- `GridPoint` (`i`, `j`, `h`) and `LatticePoint` (`i`, `j`, `init(staggeredColumn:row:)`, `staggered`,
  `neighbours`).
- `LevelMap` (`init(width:height:levels:)`, `width`, `height`, `levels`, `contains(_:)`, `level(at:)`,
  `maximumSide`, `maximumLevel`) with `LevelMapFault` (`sideOutOfRange`, `levelCount`, `levelOutOfRange`).
- `SightRule` (`init(subdivisions:eye:target:)`, `subdivisions`, `eye`, `target`, `isClear(from:to:on:)`,
  `maximumSubdivisions`, `maximumHeight`) with `SightFault` (`subdivisionsOutOfRange`, `eyeOutOfRange`,
  `targetOutOfRange`, `offMap`, `duplicateSource`).
- `SightTable` (`init(map:rule:sources:targets:)`, `targets`, `rows`, `row(at:)`, `digest`) with
  `SightTable.Row` (`source`, `level`, `sightings`) and `SightTable.Sighting` (`target`, `distanceSquared`,
  `levelsAbove`).

`HearthEngine`:

- `OffscreenRenderer`: the headless entry point. `init(device:restrictions:textureBudget:) async` (the warm-up),
  `textures`, `setTexture(_:image:)` (an sRGB, premultiplied, one-level page through the same upload as a
  container), `render(_:target:options:)`, `capabilities`, `counters`. No view, no display link, no clock.
- `TextureLibrary` (`Sendable`): `load(_:from:)`, `replace(_:with:)`, `unload(_:)`,
  `preload(_:onProgress:)`, `purge(_:)`, `usage`, `info(_:)`. With `TextureSource` (`.file(URL)`, `.bytes(Data)`),
  `TextureInfo`, `TextureUsage` (`bytes`, `layerBytes`, `budget`, `residentCount`, `pendingCount`), `TextureSet`,
  `PreloadResult`, `PurgeLevel`.
- `TileLayer` (`Sendable`; `init(bounds:accountedIn:)`, `chunkSide`, `bounds`, `edit(clearing:setting:)`,
  `snapshot()`, `bytes`, `rebuilds`) with `TileLayer.Snapshot` (`version`, `bounds`, `tileCount`, `maxLevel`,
  `chunks`, `tile(at:)`, `tiles(in:)`), `ChunkAddress` (`i`, `j`, `init(containing:)`, `origin`, row-by-row
  `Comparable`) and `TileLayerFault` (`tile(index:_:)`, `outsideBounds(index:)`).
- `TextureContainer` (`init(data:)`), `TextureRegion`, `TextureTrim`, `TextureEncoding`, `TextureColorSpace`,
  `TextureAlpha`, `ContainerFault`, `KTX2Layout` (the subset's numbers, shared with the harness writer).
- `GPURestrictions`, `GPUFeatures`, `GPUCapabilities`, `GPUCounters`.
- `FrameDescription`: clear colour and an ordered list of `Quad`. `Quad`: a `PixelRect` in target pixels (origin
  top-left, y down) filled with an `RGBA8`, a whole texture (nearest) or `.region(TextureID, name, Sampling)`, with
  a `Blend`: `.opaque` (blending off, the default) or `.premultipliedOver`. Opaque quads come first (E-PASS-3).
  A colour is sRGB-encoded and premultiplied in linear light; an opaque quad reads back the bytes it was given.
  `FrameDescription.sprites`: an ordered list of `Sprite`, drawn after every quad.
  `FrameDescription.projection` (`GridProjection?`): the grid its tiles lie on and its sprites may stand on.
  `FrameDescription.tiles`: the ground, a list of `Tile`, drawn under every quad and sprite.
  `FrameDescription.tileLayers` (`[TileLayer.Snapshot]`, HE-25): retained layers, culled and drawn as their tiles
  loose would be, layer by layer before the loose tiles.
  `FrameDescription.overlayLayers` (`[TileLayer.Snapshot]`, HE-42): tile layers blended over the ground in list
  order, each tile's fill a colour and an alpha or a texture on its outline; under every blended quad and sprite.
  `FrameDescription.bars` (`[Bar]`, HE-15): bars over the world, drawn in list order after every sprite in world
  space and before every sprite in screen space.
  `FrameDescription.textureIDs` (`[TextureID]`, HE-167): every texture the frame names, each once, in the order
  first named (quads, sprites' stack layers then inserts, loose tiles' four fills, then the palettes of
  `tileLayers` and `overlayLayers`, chunks row by row); what a replayer installs before a frame is drawn. Not on
  the frame path; a layer is read through its chunks' palettes, so a look an edit cleared is not named
  (`FrameTextures.swift`).
- `Bar` (`anchor`, `rect`, `fraction`, `fill`, `track`, `ends`; `init(anchor:rect:fraction:fill:track:ends:)`,
  `track` `.clear` and `ends` `.square` by default): a health or progress bar. `Bar.Anchor` is `.world(WorldPoint)`
  or `.grid(GridPoint)`, the second through the frame's projection; `rect` is a `PixelRect` in view points from
  where the anchor is in the view; `fraction` clamps to `0...1`; `fill` and `track` are `RGBA8`. `Bar.Ends`
  (`radius` in view points, `edgeWidth` in device pixels, `init(radius:edgeWidth:)`, `Bar.Ends.square`, HE-154):
  rounded corners and a soft outline; `.square` is HE-15's bar.
  `BarFault` (`rectNotFinite`, `valueNotFinite`, `gridWithoutProjection`) says what `EngineError.invalidBar`
  refused.
- `Tile` (`at`, `fill`, `crossfade` of `Tile.Crossfade` (`to`, `progress`), `overlay`, `desaturate`, `dim`,
  `level`, `cliff`; `Tile.maximumLevel`): one tile of the frame's projection, drawn as its outline, lifted by
  its level, with the facing sides of its prism in its cliff's art. `progress`, `desaturate` and `dim` clamp to
  `0...1`; a level outside `0...maximumLevel` is refused.
  `TileFault` (`withoutProjection`, `outlineNotQuadrilateral`, `outlineNotConvex`, `valueNotFinite`,
  `positionNotFinite`, `regionTrimmed`, `levelOutOfRange`) says what `EngineError.invalidTile` refused.
- `Sprite`: `rect`, `stack` (`Sprite.Element`: `.layer(SpriteLayer)` or `.slot(String)`, bottom first), `inserts`
  (`Sprite.Insert`: a slot's name and a layer; several into one slot keep their order), `tint` (default `.white`,
  a multiplier), `alpha` (default 1) and `mode` (`Sprite.FillMode`: `.plain`, `.silhouette(RGBA8)`: rgb replaced,
  alpha kept, or `.desaturated(amount:dim:)`). `SpriteLayer`: a `Quad.Fill`, a `Kind` (`.surface` or `.glow`:
  light with alpha 0, added), an `intensity` and a `pose` (`SpriteLayer.Pose`: `.rest`, `.turned(degrees:pivot:)`,
  `.cell(column:count:row:rows:)`). `alpha`, `intensity`, `amount` and `dim` clamp to `0...1`. `Sprite.canvas`
  (`CanvasSize?`) and `Sprite.mirrorAxis` (`Float?`, a canvas x) place the instance; `CanvasPoint` is a point of
  the canvas, in canvas pixels from the top-left, y down.
  `Sprite.order` (`SpriteOrder?`: `band`, `depth`, `id`, `part`) places it among the others; `depth` is a
  `Float?`, `nil` for the grid's. `Sprite.grid` (`GridPoint?`) stands it on the frame's grid, `rect` then being
  relative to that point. `Sprite.box` (`SortBox?`: `min`, `max`; `init(min:max:)`,
  `init(footprintI:footprintJ:height:)`) is the space it takes up there, relative to the same point, for the box
  sort (HE-24); `SortCycle` (`band`, `ids`) is a cycle of that sort's relation.
  `SpriteFault` (`rectNotFinite`, `valueNotFinite`, `duplicateSlot`, `unknownSlot`, `canvasNotPositive`,
  `cellOutOfRange`, `sheetNotDivisible`, `sheetTrimmed`, `positionNotFinite`, `duplicateOrder`, `rowOutOfRange`,
  `sheetRowsNotDivisible`, `gridWithoutProjection`, `depthWithoutGrid`, `gridInScreenSpace`, `boxWithoutOrder`,
  `boxWithoutGrid`, `boxInverted`) says what
  `EngineError.invalidSprite` refused. `Sprite.space` (`Sprite.Space`: `.world`, the default, or `.screen`)
  says which space `rect` is in under the frame's camera. `Sprite.hit` and `Quad.hit` (`Hit?`) make a drawable
  pickable.
- Picking (HE-26): `PickID` (`value`), `Hit` (`id`, `shape`, `mask`), `HitShape` (`.canvas`, `.rectangle`,
  `.ellipse`, `.diamond`, `.polygon`), `CanvasRect`, `HitMask` (`init(alphaOf:threshold:)`, `width`, `height`,
  `isOpaque(x:y:)`), `Picking` (`init()`, `hits(at:radius:)`, `ids(in:)`, `tile(at:)`) and `PickedTile` (`at`,
  `level`, `layer`).
- `Camera` (`scale`, `translation`, `pixelsPerPoint`; `init(scale:translation:pixelsPerPoint:)`,
  `init(fitScale:fitPosition:zoom:pan:pixelsPerPoint:)`; `viewPoint(of:)`, `worldPoint(at:)`,
  `visibleWorld(width:height:)`, `matrix`, `zoomed(by:about:)`, `settled()`, `snapped(_:)`) with `ViewPoint`
  and `CameraFault` (`valueNotFinite`, `notInvertible`). `FrameDescription.camera` (`Camera?`): `nil` is a
  frame in target pixels.
- `SpriteRig` (`rect`, `columns`, `rows`, `column`, `row`, `layers` of `SpriteRig.Layer` (`sheet`, `kind`,
  `alpha`), `canvas`, `mirrorAxis`, `tint`, `alpha`, `mode`, `order`) and its `sprite`.
- `PartMotion`: `.spin(degreesPerSecond:)`, `.sway(amplitudeDegrees:period:phase:)`, `.frames(count:period:)`;
  `angle(at:)`, `column(at:)`, `scaled(amplitude:)` and `pose(at:pivot:)`, which gives the `SpriteLayer.Pose` of a
  layer that moves this way at an `EngineTime`.
- `GridProjection` (`i`, `j`, `k`, `origin`, `outline`; `init(i:j:k:origin:outline:)`, `diamond`, `orthogonal`,
  `parallelogram`; `worldPoint(of:)` for a `GridPoint` and for a `LatticePoint`, `gridPoint(at:height:)`,
  `tileOutline(_:)`, `placed(_:at:)`, `depth(of:)`, `tileBounds(_:padding:)`, `visibleTiles(in:padding:within:)`,
  `minimumScale(visibleTileBudget:viewWidth:viewHeight:padding:)`)
  with `WorldPoint` (`WorldVector`), `HearthGrid`'s `GridPoint` and `LatticePoint` (above),
  `WorldRect` (`intersects`), `GridPadding`, `GridBounds`, `GridRange` (`rows`, `count`, `contains`) and
  `GridFault` (`valueNotFinite`, `axesParallel`, `outlineTooShort`, `budgetTooSmall`, `viewNotPositive`).
- `SRGB` (`linear(fromEncoded:)`, `encoded(fromLinear:)`, `linear(fromByte:)`, `byte(fromLinear:)`) and
  `RGBA8.premultiplied()`, which turns a straight colour into the form the engine composites.
- `RenderTarget` (size and `PixelFormat`), `RenderOptions` (`missingTexture`: throw, the default, or draw the
  fallback colour; `nonResident`: draw nothing, the default, or a placeholder colour; `visibleTileLimit` and
  `visibleOverlayTileLimit`, the ceilings of E-LAYER-7, defaults `defaultVisibleTileLimit` 16,000 and
  `defaultVisibleOverlayTileLimit` 32,000, HE-163).
- `FrameLoop`: the on-screen entry point, `@MainActor`. `init(layer:device:configuration:source:events:) async`;
  the host sets `lifecycle`, `interacting`, `isPaused` and calls `layoutChanged(size:scale:)`, `setNeedsFrame()`,
  `invalidate()`; it reads `contentRate`, `stats`, `textures` (its `TextureLibrary`, as `OffscreenRenderer`'s)
  and `presented` (`PresentedFrame?`: `time`, `camera`, `picking`), the frame last handed to the display, and sets
  `onPresented`, called with each one.
  `FrameLoopConfiguration` (link kind, high rate, start time, display maximum, restrictions, options, idiom,
  `textureBudget`, default `.max`). `FrameSource` (the host: `motion` and
  `frame(for: FrameContext)`), `FrameContext` (`clock`, `time`, `ambience`, `pixelsPerPoint`), `FrameClock`. `FramePolicy`, `FrameConditions`, `FrameRate`,
  `FrameRateRange`, `ContentMotion`, `ThermalLevel`, `Lifecycle`, `DisplayLinkKind`, `DeviceIdiom`.
  `EngineEvent` (`warning`, `commandBufferFailed`, `frameRefused`, `texturesPurged`, `texturesEvicted`),
  `EngineWarning`
  (`highRateWithoutPlistKey`, `sortCycle`), `CommandBufferFailure`,
  `FrameLoopStats` (since HE-162 with `framesDisplayed`, `presentsDropped`, `lastPresentedTime`).
  In debug builds only (`HEARTH_DEBUG_REPORT`, HE-89, E-DBG-4): `FrameLoop.debugRecording`, `debugFrame`
  (`DebugFrame?`, a public struct with package fields, for `FrameReport(presented:name:view:)`) and
  `captureNextFrame(_:)`.
- In debug builds only (`DEBUG`, HE-12, E-DBG-1..3): `DebugShape` (`form` of `DebugShape.Form`: `.line(from:to:)`,
  `.diamond(center:size:)`, `.ellipse(in:)`, `.rect(_:filled:)`; `color`, `width` in view points, `space`;
  `init(_:color:width:space:)` and the factories `line`, `diamond`, `ellipse`, `rect`; `segments(radiusX:radiusY:)`,
  `minimumSegments`, `maximumSegments`), `FrameDescription.debugShapes`, `DebugShapes.wireframe(of:boxes:hits:width:)`
  and `EngineError.invalidDebugShape(index:reason:)`.
- `SceneFile` (`layers`, `views`, `init(data:)`, `encoded()`, `view(named:)`, `format`, `version`,
  `supportedVersions`), `SceneView`, `SceneTileLayer` (`name`, `snapshot`).
- `PixelImage`: RGBA8, row-major, top row first; sides in `1...16384`. As a texture it is a page: 8192 at most
  (`texturePageTooLarge`, D18), less where the device allows less (`textureTooLarge`). `PixelFormat` is a
  target's format only; a page's is its `TextureEncoding`.
- `EngineTime`: absolute seconds as `Double`; `phase(period:)` wraps on the CPU, `gpuSeconds(period:)` is the
  wrapped `Float` a shader sees, `frameIndex(framesPerSecond:count:)` and `progress(since:duration:)`.
- `EngineError`: `noDevice`, `missingTexture`, `malformedAssetHeader`, `unsupportedFormat`, `invalidTargetSize`,
  `invalidQuad`, `opaqueAfterBlended`, `textureTooLarge`, `gpuFailure`, `malformedContainer`, `texturePageTooLarge`,
  `textureOverBudget`, `missingRegion`, `textureDescriptorRefused`, `unreadableAsset`, `unsupportedTextureEncoding`,
  `invalidSceneFile(path:reason:)`, `unsupportedSceneVersion`, `invalidSprite(index:_:)`,
  `idMapOverflow(drawables:limit:)`, `invalidGrid(_:)`, `framesInFlight(limit:)`, `invalidTile(index:_:)`,
  `invalidCamera(_:)`, `invalidLayerEdit(_:)`, `invalidLayerTile(layer:at:_:)`, `invalidOverlayTile(layer:at:_:)`,
  `invalidBar(index:_:)`, `tooManyVisibleTiles(count:limit:)`, `tooManyVisibleOverlayTiles(count:limit:)` (HE-163)
  (`layersNotDescribed` went with HE-146, when the report learned layer tiles). Every
  throwing function is `throws(EngineError)`.

At `package` access, for the harness and not for a consumer (HE-27): `DrawList`, `IDColor`, `FrameCapture` and
`OffscreenRenderer.capture(_:target:options:)` with `OffscreenRenderer.init(device:restrictions:textureBudget:idMap:)`,
`TextureLibrary.described(budget:)` and `install(_:image:)`, `SceneJSON`, `SceneValue`, `SceneMembers`,
`SceneSpelling`, and `FrameLoop.onDisplayed` with `DisplayedFrame` (HE-162, for the device run),
`FrameLoop.onPhase` with `FramePhase` and `FramePhaseMark` (HE-182, for the device run), and `FrameLoop.onCompleted`
with `CompletedFrame` (HE-187, for the device run).

`HearthHost` (macOS):

- `HostView` (`init(frame:)`, `metalLayer`, `attach(_ loop: FrameLoop)`, `onPresented`).

`HearthHarness`:

- `HarnessGPU` and its `Availability` (`current` is this process's probe).
- The proof rules (HE-28): `Receipt` (`record(_:_:)`, `record(test:_:)`, `ids(inTestName:)`, `isComplete`,
  `rejection(requiring:)`, `encoded()`, `init(data:)`, `init(results:gpu:commit:)`) with `Outcome`, `Counts` and
  `Reference`; `ReferenceApproval` (`status(of:)`, `status(of:named:record:)`, `audit(folder:as:)`,
  `record(for:)`, `schema`, `suffix`) with `Status`, `Audited` and `Audit`; `IntentStatement` (`text`,
  `evaluate(_:)`) with `Verdict`, `FrameReport.verdicts(of:)` and `HarnessScene.intent`;
  `GoldenCheck.control(_:against:tier:breaking:)`.
- Golden comparison: `GoldenCheck` with `GoldenTier`, `GoldenOutcome` and `GoldenError` (`sizeMismatch`,
  `artifactWriteFailed`, `invalidPixelsPerDegree`, `referenceMismatch`, `evidenceName`, `referenceReadFailed`,
  `unreadableReference`, `undeclaredControl`, `unknownGPUFamily`, `referenceFolderMissing`); `NearExact` with `NearExactTolerance` and `NearExactResult`;
  `FLIP` with `FLIPThreshold` and `FLIPResult`, for viewing conditions of 1 to 1024 pixels per degree;
  `DeltaE2000` with its `Lab` and `Result`; `PNGEncoder`, `PNGDecoder` (`decode`) with `PNGFault`; `ReferenceStore`
  (`record`, `read`, `writeBaseView`, `writeBaseDiff`, `viewFolder`) with `StoredReference` and `BaseDifference`, the
  entry point for a stored reference; `GPUFamily` (`init(deviceName:)`, `name`) with
  `ReferenceStore(repository:family:)` and `ReferenceStore.engineFolder`, where an engine reference lies;
  `RGBA8.unpremultiplied()` and
  `PixelImage.unpremultiplied()`, the straight-alpha view of a readback; `ReferenceView` (`write`, `schema`) with
  `ReferenceViewFiles` and `ReviewBackground`, `RGBA8.composited(over:)`, `PixelImage.composited(over:)` and
  `PixelImage.isOpaque`, the view of a stored reference for its review.
- The frame report: `FrameReport` (`scene`, `intended`, `observed`; `encoded()`, `init(data:)`, `intendedBytes()`,
  `disagreements()`, `entry(id:)`, `entries(atX:y:)`, `entries(in:)`, `observation(id:)`; `Scene.camera` and
  `Source.live` since HE-146; in debug builds `init(presented:name:view:)`, HE-89), `IntendedReport` (with `Hit`,
  `LayerCulling`, `tileLayers`, `overlayLayers` and a drawable's `hit` and `space` since HE-146),
  `ObservedReport` (`measure`, `files`, `probe`, `region`), `IDMap`, `PixelBox`, `QuadGeometry`, `ImageDifference`
  with `DifferenceTier`, `ReportSummary`, `ReportSchema` (`data()`, `validate(_:as:)`), `HarnessError`.
- The harness tool: `HarnessTool.run(_:gpu:)` and `HarnessResult`; `HarnessGPU.makeCapturingRenderer`.
- `SyntheticCorpus`, `CorpusProjection`, `CorpusEntry`, `CorpusBox`, `BoxPaint`, `HarnessScene` (`catalogue()`, the scenes,
  and for the grid scenes `grid(_:)`, `GridBox`, `gridBoxes`, `gridMarker(at:)`, `gridMarkerID`,
  `gridMarkerColor`, `gridGround`, `gridLine`, `gridGroundBand`; for the tile scenes (HE-148) `tilesFlat()`,
  `tilesTerrace()`, `tilesProjection`, `tilesGround`, `tilesFlatSide`, `tilesFlatOverlay`, `tilesFlatOverlaid`,
  `tilesFlatFading`, `tilesFlatFadeTo`, `tilesFlatDimmed`, `tilesFlatDim`, `tilesFlatProgress(at:)`,
  `tilesFlatPage(_:)`, `tilesFlatRegion(of:)`, `terraceLevels`, `terraceTopColor(_:_:)`,
  `terraceCliffColor(_:_:)`, `terraceTiles(cliffs:)`, `terraceLit`, `terraceDim(at:)`), `SplitMix64`,
  `PixelImage.sha256`.
- `KTX2File`, `ASTCBlock`, `MipChain`, `TextureFixtures`, `Footprint` (`current()`, `reading()`,
  `reading(from:)`) with `FootprintReading`.
- The device run (HE-133): `DeviceRun` (`start(layer:device:trace:stopwatch:configuration:loop:)`, `Configuration`,
  `Stopwatch`, `playback`, `measurements`, `onFinished`, `loop`, `sortPass()`, `attach(to:)`,
  `layoutChanged(size:scale:)`, `stop()`, `report(name:device:)`), `PeakWavePlayback` with `Position` and
  `PlaybackView`, `MoverLooks` and `MoverSheet`, `SampleSummary`, `BudgetCheck`, `DeviceBudgets`,
  `RunMeasurements` (since HE-182 `cpuPhases`, since HE-183 `glassFrames`, since HE-186 `pacedSort`, since HE-187
  `gpu`) with `CPUPhase` and `CPUBreakdown`
  (HE-182), `GlassFrame` (since HE-187 `gpu` and `gpuEnd`) and `LateFrames` with `Cause` and `Late` (HE-183; since
  HE-187 `LateFrames.gpu` and `Late.gpuEnd`), `DeviceRunReport`
  with `Scene` (and since HE-158 `consoleLines`, `consoleBegin`, `consoleTag`, `consoleEnd`; since HE-176
  `carrierMessage`), `DeviceIdentity`, `DeviceRunFault`.
- The oracle tier (HE-35): `OracleTier` (`vendor(export:tier:views:)`, `container(_:)`, `reference(_:pages:)`,
  `stampFile`, `listingFile`, `indexFile`) with `Vendored`; `OracleSources` (`init(data:)`) with `Container`,
  `Part` and `Reference`; `OracleFault`, carried by `HarnessError.oracle`; `ForeignPNG.decode`.

## Extension points

- **A second GPU back end** (Metal 4, D4): more than a second conformer of `GPUBackend`. `FramePlan` is its input
  and stays API-free; that part holds. The Simulator's two-pass path (D18) is not a back end but a `PassLayout` of
  the Metal one, selected by the probe; #29 proves it equivalent (E-PASS-4). The protocol
  (`GPU/GPUBackend.swift:6-14`) covers the offscreen submit, `submit(_:target:)`, beside `deviceName`,
  `capabilities` and `counters`, and nothing holds `any GPUBackend`: `OffscreenRenderer.swift:25` and
  `GPU/MetalFrameSubmitter.swift:16` hold `MetalBackend`, and `FrameLoop`'s public initialiser builds both Metal
  types by name (`Loop/FrameLoop.swift:268-273`). So a conformer alone draws no frame on screen. Off the
  protocol, as members of the two Metal types:
  - the **on-screen encode**: every frame on screen goes through `GPU/MetalFrameSubmitter.swift:94`,
    `backend.encode(_:into:format:commands:instances:)` (`GPU/MetalBackend.swift:360`), whose parameters are an
    `MTLTexture`, an `MTLCommandBuffer` and an `MTLBuffer`; the submitter makes the command buffer on its own
    `MTLCommandQueue` and presents a `CAMetalDrawable`;
  - the **instance ring** (HE-6, HE-72): `MetalFrameSubmitter`'s three `MTLBuffer`s and `instanceBuffer(for:slot:)`
    (`GPU/MetalFrameSubmitter.swift:70`, `:259`); `FrameSlots`, who holds which slot, and `RingGrowth`, how long
    a slot's buffer is, are pure and would carry over;
  - the **page binding**: `encode` casts each slot's page to `MetalPage` and binds its texture
    (`GPU/MetalBackend.swift:408`), and both holders make their `TextureLibrary` over a `MetalPageBackend` from
    the back end's `door`. `PageBackend` and `TexturePage` are protocols already; which one a library is made
    over is not behind `GPUBackend`;
  - **`capture`** (HE-27, `GPU/MetalBackend.swift:276`): the id pass. A second back end gets no id map, and so no
    observed half of the frame report, without it.

  The loop's own seam is one level up: `FrameLoop` holds `any FrameSubmitter` (`Loop/FrameLoop.swift:166`,
  `:229`), a protocol with no Metal type in it, whose one conformer outside the tests is `MetalFrameSubmitter`.
  The ticket that adds a back end moves the seam: the on-screen encode, the instance buffers, the page backend
  and `capture(_:ids:target:)` become requirements of `GPUBackend` (in terms of its own target and buffer types,
  not Metal's), and the submitter and the offscreen renderer get that protocol to hold in place of
  `MetalBackend`. Nothing is moved before then (HE-108): nobody owns a second back end.
- **A pipeline**: a `PipelineKey.Stage` and its functions; `precompiled` grows with it, so the warm-up builds it.
- **Texture loading**: `TextureLibrary` is shared by whatever renders; the frame loop's submitter owns one and the
  host reaches it as `FrameLoop.textures`. A host that drives a library without a `FrameLoop` and can be
  backgrounded has no way to close its upload gate: `setUploads(open:)` is internal until one needs it, and
  until then an upload that loses the GPU there throws `gpuFailure`. A host view outside this package whose
  `.background` keeps the GPU cannot say so either: `FrameLoop.uploadsWaitInBackground` is `package`, set by
  `HostView` alone. The
  viewer's hot reload (#30) calls `replace`. A reload-on-use policy
  would read `FramePlan.nonResident` (what a frame named and could not draw) inside the loop; today the host
  reloads. Array textures are
  refused (`arraysUnsupported`) until a ticket needs them; the instance's `layer` byte is where their index goes
  (D15).
- **Batching**: the capacity of the bound set is `FramePlan.textureSetCapacity` and `TEXTURE_SET_CAPACITY` in
  the shader, changed together (a test reads the array's length from the pipeline's reflection); D-BATCH-1's
  sweep lowers the limit per render through `RenderOptions.Controls.batchTextures`. Every fragment loads its
  128-byte instance from the instance buffer and indexes the texture array, a cost per covered pixel that K = 1
  pays as well: the sweep on the floor device measures that fill-rate cost (GPU time at full-screen overdraw
  against a build without the per-fragment load) alongside K. A per-instance value is a
  field of `FramePlan.Instance` and of the shader's struct, at the same offset (a test holds them together);
  `mask` and `reserved` are the room D24 left for a mask slot and a per-instance colour (#14, #42).
- **Sprites**: what a layer outputs is `FramePlan.shading(of:in:)` on the CPU and `shade` in the shader, and
  nowhere else. A new per-instance effect is a field of `Shading` and a line of `shade` whose identity value leaves
  the source untouched; a new layer kind is a `SpriteLayer.Kind` (and a spelling in the scene file). Tweens (#10)
  write `alpha`, `tint` and `intensity`; overshoot is clamped, not refused. Sprites draw after the quads: those
  without a `SpriteOrder` first, in the order given, then the keyed ones by their key (E-SORT-1); within a band
  boxed sprites follow the box sort's relation (HE-24), and a sprite's layers stay contiguous (E-SORT-7). An
  emitter (#10) or any other child of a sprite is a layer of it, or rides with it after its place is fixed: it
  is never a node of the sort. A sprite too large for one box (a fence around a yard) is slices, each a sprite
  with its own part and box (E-RIG-4), and the cure for a reported cycle: a reported cycle is one of occlusions
  among boxes that are apart (E-SORT-8), which smaller boxes open. Boxes that walk through each other are not
  sliced and need no cure: of one size they are ordered by their centres, and a ring they close is not
  reported (E-SORT-12).
- **Tiles** (HE-7): where a tile is drawn is `FramePlan.corners(of:on:)` and nowhere else, and what its layers
  output is `FramePlan.shading(of:)`. A retained layer (HE-25) gives the pixels of the same tiles submitted
  loose (E-LAYER-1) because its visible tiles are places of the one tile walk, through those two; culling hands
  it `eachVisibleRow`, padded by its highest level (`GridPadding.maxHeight`). A tile's height (HE-23) is a field
  of `Tile` and a term of the corner function, with each cliff face a draw of its own; a layer of raised tiles is
  ordered by `tileOrder` and its faces drawn as `appendCliff` walks them. Leaving out the faces a neighbour of
  the same or a greater level hides (the pixels are the same: they are painted over) is open: per chunk it
  would tie an edit to the next chunk (E-LAYER-2), per frame it would read the snapshot's neighbours. A chunk
  provider (streaming) fills chunks by `ChunkAddress` behind the same `Snapshot`; a level of detail takes over
  below `GridProjection.minimumScale`; a highlight is a layer of its own in `FrameDescription.overlayLayers`
  (HE-42), its colour the tile's fill; a colour that multiplies a textured overlay would be a field of `Tile`,
  of `TileLook` and of the scene file, and a factor of `shading(of:)`. Picking (HE-26, E-PICK-3, D17) reads the plan's own tile walk
  (`layerTiles`, `tileOrder`) and answers with the last tile drawn whose top or faces hold the point; its test
  holds it to the draw list's own quads, which lists a frame's visible layer tiles as `.layerTile(layer:at:)`.
  Since HE-147 the walk is one far-to-near order across the layers and the loose tiles once one is raised (D2,
  *Elevation*), so the query answers the nearer tile of an earlier group, and what a tile blends is hidden
  where the query answers a nearer one (the depth attachment, D1). Since HE-155 a sprite with a grid point is
  hidden where a nearer raised tile covers its model (E-ELEV-5, *Elevation*); quads, bars and sprites without a
  grid point are the open end, drawn over terraces. Picking is the other: the sprite query (D17) knows no
  ground depth and still answers a sprite the render hides behind a raised tile (E-PICK-1's limit); it would
  read `SpriteDepth.z(at:in:)` and the ground's walk to skip it. Of several faulty tiles a raised frame names the first drawn, not
  the lowest index (`EngineError.invalidTile`). Per-corner heights (D13's slopes) are further fields of `Tile`
  and a level per vertex in the corner function, which then no longer shares one level across the outline.
  An outline that is not four vertices needs a draw of its own (a fan per tile), not this
  instance. Under a camera (HE-8) the corner function maps each vertex; the shared vertices are held bit for
  bit across seeded cameras on the plan (E-CAM-3), and E-TILE-2's sweep of rendered offsets and zooms through
  a camera is still to run. The scene catalogue holds tiles in two scenes of their own (HE-148): `tiles-flat`
  (overlays, a dim, a crossfade that follows the time) and `tiles-terrace` (levels and colour cliffs), both
  loose tiles and nothing else, each with a stored reference (E-GOLD-11). The postcard still draws its
  numbered tiles as quads, and the grid scenes (HE-106) stand their boxes on the clear colour with the
  lattice's lines as one sprite over it: tiles under them are a change of their stored references (E-GOLD-9).
  Retained layers are in the catalogue as `tiles-flat-layered` (HE-146), the layered twin of `tiles-flat`, held
  byte-identical to it. Textured cliff art in the terrace and a camera over either are not built.
- **The grid** (HE-22): whatever needs the lattice reads `GridProjection` and nothing else. Elevation (HE-23) is
  the `k` vector, `cliffEdges` and `GridPadding.maxHeight`; the box sort (HE-24) reads `Sprite.grid` and the
  projection's three vectors (`BoxSort.View`: the view direction of `depth(of:)` and the screen functionals) inside
  `SpriteOrder.sorted`, and orders boxes among boxes: a box stands on a raised tile through `GridPoint.h`, and a
  nearer raised tile hides it by the ground's depth, not by the sort (*Elevation*, HE-155). Screen-space bucketing (D14, deferred) partitions
  the boxes by their `BoxSort.Rect` before the pair loop and changes nothing else; retained tile layers (HE-25)
  walk `eachVisibleRow` of a camera's `WorldRect` and a host's minimum zoom is `minimumScale`; picking (HE-26) is
  `gridPoint(at:height:)` on two height planes and the outline. A tile that is not a
  parallelogram is another `outline` (and, for hex, a finer lattice); the camera (HE-8) hands `visibleTiles`
  its rectangle as `visibleWorld(width:height:)`. The three test projections are the harness's
  `CorpusProjection.grid`, half a tile height per height unit.
  Where a layer is drawn is `SpriteTransform` and nowhere else: whatever must follow a sprite's parts (a rig's
  mirror, a hit shape, an emitter in canvas coordinates) maps its points through it, and a new kind of placement is
  a term of that map. The transform is applied on the CPU, per corner, and an instance carries the four corners
  it produced, so the shader computes no position (HE-6); `isFinite(over:)` is asked on the CPU.
- **The camera** (HE-8): where a position becomes target pixels is `Camera.pixel(of:)` and `Camera.pixelRect`,
  called from `FramePlan` and nowhere else; a rotation or a second axis scale would be a term of those two and
  of `matrix`. A zoom range, a pan clamp, inertia and an eased recentre are the host's, which writes the camera
  it wants into each frame; `settled()` is what it eases to. A rule that must round is a caller of
  `Camera.whole`, so the camera and the sprites cannot come to disagree. Retained layers (HE-25) cull against
  `visibleWorld` of the target in points; chunk-relative storage (E-LAYER-6) keeps a tile's point an `Int`
  until the one sum and the map in `Double`, narrowed once, so a tile at (4095, 4095) lands where it would at
  (0, 0), as a grid sprite does. A host clamps its zoom to `GridProjection.minimumScale` (E-LAYER-7); a frame
  far below it is refused by the plan's ceiling (`RenderOptions.visibleTileLimit`, HE-163). A screen-space layer that is not a sprite (a full-screen grade, a vignette in the final
  stage) belongs to the final stage (#11), which no camera reaches. No catalogue scene has a camera yet, and
  the frame report does not say a frame's camera or a sprite's space: its `rect` is the description's and its
  draws are where things land.
- **Time**: on screen, time enters through `FrameContext.clock`, from the link's target timestamps; offscreen,
  through `HarnessScene.frame`. `render` takes no time while the engine has no animated value of its own. Part
  motion (HE-5) keeps it that way: `PartMotion` is evaluated by whoever builds the frame, at the frame's time, and
  the description holds the resulting pose. A new kind of motion is a case of `PartMotion` and, when it draws
  differently, of `SpriteLayer.Pose`; a calm variant (E-ANIM-7) or a gust is `scaled(amplitude:)`. Tweens
  and particles (#10) reset cosmetic state on `FrameClock.discontinuity`.
- **Frame-rate policy**: `FramePolicy.rate(for:)` is the whole table; a new input is a `FrameConditions` field,
  and a new kind of content a `ContentMotion` case (E-RATE-1 iterates `allCases`, so a case without a row fails).
- **Device measurements** (HE-133): another scene on the device is another `FrameSource` that records into
  `RunMeasurements`, or `DeviceRun` over another playback; a new measure is a field there, a check in
  `DeviceBudgets.checks(for:)` and a key of the report, which is then a new `DeviceRunReport.version`; a key no
  check reads (`cpuPhases`, HE-182; `lateFrames`, HE-183; `sort.paced`, HE-186; `gpuMs` and the late frames'
  `gpuMs` and `gpuEndMs`, HE-187) leaves the version, and the schema names the ticket a
  report without it predates. A finer cause of a late frame is a field of `GlassFrame` and a `LateFrames.Cause`. The shell
  stays a shell: what a test can hold belongs in `HearthHarness/Device`.
- **Scenes**: a new subsystem adds a `HarnessScene` to `catalogue()` and its parts to `postcard`, or to `overlay`
  when they are blended (blended quads come last, and tests add opaque quads to the postcard). `overlay` holds
  three sprites since HE-4. Moving parts are a scene of their own, `parts` (HE-5), and not in `overlay`: that
  scene's sprites are held to a CPU composite that knows no turn (E-BLEND-1), and a part that turns is checked
  against `TurnedReference` in its own tests. Ordered sprites are `depth` (HE-6). What stands on a grid is
  `grid(_:)` (HE-106), the same points on each test projection. The box sort (HE-24) left them as they were:
  their sprites carry no box and their order is the ground corner's depth, so their references did not change;
  E-SORT-3's named cases are frames of `BoxSortGPUTests`, held to a composite computed in the test and stored
  nowhere. Elevation (HE-23) left these scenes as they were, every box on the ground: its three ids are analytic,
  and the references were candidates in the owner's review. Tiles are scenes of their own (HE-148),
  `tiles-flat` and `tiles-terrace`, added after the grid scenes so that no stored reference changed; both
  hold tiles only. A terrace with boxes raised through `GridPoint.h` on its tiles is a further scene and a
  stored reference of its own when a ticket needs a person to look at one; a box behind a raised tile in it
  shows the picture *Elevation* lists as not built. A scene whose reference a person must
  read tells its parts apart in what the engine draws (a hue and an edge per box, lines on the ground) and
  leaves numbers, legends and second views to the reference's companion (*Engine references*). A catalogue scene is a function of time
  (E-HAR-2 renders every one at two times), so a scene of things that stand still carries something that
  moves, as the grid scenes' marker, or a value that follows the time and is neutral at time 0, as the
  terrace's one dimmed tile (so its reference is the still picture). E-ELEV-3's walk of the flat scenes
  leaves out a scene with a raised tile, by name. A new scene states its
  `Budget`; a scene that comes to cost more changes the number in the same diff. It also states its `intent`:
  what it shows at every time, in statements `verify` and E-PROOF-4's test hold every rendered report to.
- **Engine references** (HE-106): a golden test whose expectation cannot be computed (grade, particles, fog)
  holds its render to `ReferenceStore(repository:family:).read(name: "<id> <scene>")`, through the test
  target's `EngineReference` (`Support/EngineReferences.swift`): `store(deviceName:)` of the renderer's
  `deviceName`, and `resolve`, which records a missing reference as a candidate from the single-pass render,
  writes the view of a stored one again and never replaces a file. Where the expectation can be computed, the
  test computes it as well (test rule 4), as E-GOLD-9 does. A changed reference is deleted and recorded again
  by the next gate run, which fails (`git rm` takes the emptied family folder with it: make it again). Its
  difference from the base is written by every run after that: `EngineReference.baseDifference` hands
  `writeBaseDiff` the bytes the file had where the branch left `main` (`Repo.bytesAtBase`, two `git` calls from
  the test), on the tier the test compares on, and leaves the `old_view` and `diff` a gallery manifest names;
  a new or unchanged reference gets none, and on `main` itself nothing has changed. What a person needs
  beside a reference to read it is a companion, not a change of the scene for its own sake: `GridSceneSheet`
  (`Golden/`, with the 5 by 7 face `ReviewText`) makes the grid scenes' from the stored reference's pixels and
  the scene's data (a number on what shows of each box's top, found by the box's colour; the orthogonal
  reference beside a diamond view; a legend), `EngineReference.writeGridSheets` writes it as
  `<stem>.annotated.png` in the view folder on every passing run, and the gallery shows it as the row's render
  under `render_label` "annotated for review". A companion is never stored under `Tests/` and never compared;
  the owner approves the stored file (E-GOLD-7). A second GPU family is
  a folder made by hand beside `apple-m1` and the candidates the first run on that GPU records. Whether two
  generations may share references is a measurement nobody has made: a table in `GPUFamily` would say so.
- **The final stage**: grade and dither (#11) are fields of `FinalStage` and lines of `final_color`, set from the
  frame plan; both pass layouts get them at once.
- **The compositing space**: `ColorPipeline` and `TexturePolicy.sampling`. D1 is decided (linear light, 2026-12-04), and
  the engine has one space. The other is drawn for a measurement only, by the test target (`Support/OracleRender.swift`, HE-49):
  `CompositingOption` wraps straight texels as linear-flagged pages and turns `RenderOptions.Controls.outputEncode`
  off, so the scene holds display values. Under it every colour must come from a page: a solid colour and a
  clear colour are decoded on their way in. E-COL-5 draws the oracle scenes under both, compares each with
  Blender's pixels premultiplied by that space's rule (`OracleTier.layout` is their straight form) and leaves
  the numbers and a sheet per scene in `.build/oracle/`. The display-values case stays while the pinned kit's layers
  are split in display values, because that is the space E-COL-5 holds until then; it is deleted by the ticket
  that vendors a kit split in linear light (D1 consequences 2 and 3). Overruling D1 for display values would be a
  ticket that changes the two places above, `RGBA8.premultiplied()`, the harness's composite and un-premultiply,
  `MipChain`, and the goldens and stored references that pin them.
- **The frame report**: a field is a version. What the engine does not have yet is absent (tween state, #10): the ticket
  that puts a value in the report adds the next
  `FrameReport.version`, a schema file beside the others, and a reader that still reads the earlier ones, as
  HE-22 did for `grid` (version 2), HE-24 for `sortBox` (version 3, which version 2 held as `null`) and HE-146 for
  layer tiles, hits, spaces and the camera (version 4):
  `FrameReportCodec.decode(_:version:)` branches where the versions differ, and `ReportSchema.data(version:)`
  returns each schema. The sort's relation and its cycles are not in the report: E-DBG-2's wireframe of the
  boxes reads `sortBox` and the frame's projection. Intent statements and the receipt joined at `verify` (HE-28): a new kind of statement is a case of
  `IntentStatement` with its sentence and its rule, read from the report alone; statements in a scene file are a
  later scene-file version that spells those cases, and until then only catalogue scenes carry them. A receipt
  field is a `Receipt.version`. Retained layers (HE-25, HE-42) are in the report since version 4 (HE-146): a
  visible layer tile is `layer:<n>:<i>,<j>` or `overlay:<n>:<i>,<j>` and each layer says its tiles, listed and
  culled; the consumer's hit, a drawable's space and the camera came in the same version. Picking (HE-26) is the
  plan's `Picking`, held to the id image as its oracle (E-PICK-1); the harness's `pick` command answers `hits`
  and `tile` from it and the report's entries from the report's draws; the Simulator's draw-list comparison
  (E-SIM-1) compares `intendedBytes()`. A
  new harness command is a case of `ToolArguments.Command` and of `HarnessTool.perform`, as `vendor` is (HE-35).
- **The art tier**: a new kit version is a new `KIT_VERSION` and new hashes in `sources.json`, then
  `hearth-harness vendor` against that export, run as `python3 -I scripts/harness.py vendor ...` (the gate's
  build of the checkout's sources, E-GATE-5; `docs/process/README.md` *The gate*); a fourth oracle scene is a scene file, its containers and its
  reference in the listing. When the consumer's adapter exports the art tier (K-CORPUS-1, C-EXPORT-1), its scene
  files and containers replace this folder and `OracleTier` goes with it.
- **A new place that names a texture** (a fill on a value a frame holds) is added to `FrameDescription.textureIDs`
  (a tile's or a look's to `TileLook.eachFill`) in the same change, or the harness tool replays a scene file
  without it and the engine refuses the frame with `missingTexture` (E-RPT-14).
- **Serialisation**: a field of `FrameDescription` or `Quad` is a field of the scene file. Adding one, or the tile
  layers' content, is a new version: `SceneFile.version` and `supportedVersions` grow, `SceneFileCodec` decodes each
  supported version, and a `Fixtures/scene-v<N>.json` is added and never edited, so every earlier file keeps
  decoding (E-SER-2). A new version does not change what an earlier file's colour bytes mean: they are read as
  written and mean what an `RGBA8` means today (D18 amendment), and `Fixtures/scene-v1-blend.json` pins that
  rendering (E-SER-4). The harness tool, the viewer and hot reload (D19, D20, D22) open scenes with
  `SceneFile(data:)`. Version 11 (HE-145) is the example: it added `FrameDescription.tileLayers` and
  `overlayLayers` (the layers' content in `SceneFileLayers.swift`), `bars`, and `Quad.hit` and `Sprite.hit` with the
  file's `masks` (`SceneFileHits.swift`), each a key that an earlier version refuses as unknown and version 11
  refuses when missing. A field no version spells yet is refused on encode at its path, never dropped; since
  version 11 no field of a frame is. What cannot be written is a value JSON cannot hold (a number that is not
  finite, by name) and a frame layer the scene does not list.
