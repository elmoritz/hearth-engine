# The frame report

`hearth.frame-report`, version 4 (D22, E-RPT-1). The schema is
[`Sources/HearthHarness/Report/frame-report-4.schema.json`](../../Sources/HearthHarness/Report/frame-report-4.schema.json),
a resource of the `HearthHarness` target and the one copy: `ReportSchema.data()` returns it and
`ReportSchema.validate` holds a document to it. This page says what the fields mean; the schema says what is
allowed. The schemas of versions 1 to 3, which the reader still reads, are
[`frame-report-1.schema.json`](../../Sources/HearthHarness/Report/frame-report-1.schema.json),
[`frame-report-2.schema.json`](../../Sources/HearthHarness/Report/frame-report-2.schema.json) and
[`frame-report-3.schema.json`](../../Sources/HearthHarness/Report/frame-report-3.schema.json) beside it
(`ReportSchema.data(version:)`).

A report is a function of a scene and a time. It holds no date, commit, host name or path (those are the
receipt's), every list has a stated order, and the bytes are the scene file's JSON spelling: keys sorted by their
UTF-8 bytes, two-space indent, shortest round-trip numbers. Two runs of one scene at one time give the same
bytes: the intended half anywhere, the observed half on one GPU (E-RPT-2).

It is evidence a test reads. It is not a second source of truth and nothing a person approves: the PNG stays that.

## `scene`

`name`, `view`, `source` (`catalogue` or `file`; since version 4 `live`, a frame a running host's frame loop
presented, written by `FrameReport(presented:name:view:)` in debug builds only, #89: its `time` is the frame's
engine time and it has no observed half), `time` (seconds as a `Double`; `null` for a scene file, which holds one
frame and no time), `target`, `sha256`: the hash of the frame as a scene file of one view, canonically encoded,
and since version 4 `camera`: the frame's camera as a scene file writes it (`pixelsPerPoint`, `scale`,
`translation` `[x, y]`, `Double`s), `null` for a frame in target pixels.

## `intended`: what the frame is meant to draw

Needs no GPU. One entry of `drawables` per drawable of the frame, in draw order: the visible tiles of the
retained layers (layer by layer, each in walk order), then the loose tiles in the order given, then the visible
tiles of the overlay layers (layer by layer, in walk order), then quads, then sprites without an order key in the
order given, then keyed sprites by their key, then bars:

| Field | Meaning |
|---|---|
| `id` | `tile:<index>`, `quad:<index>`, `sprite:<index>` or `bar:<index>`: the place in the description, stable when the draw order changes. Since version 4, `layer:<n>:<i>,<j>` or `overlay:<n>:<i>,<j>` for a tile of the layer at place `n` of the frame's `tileLayers` or `overlayLayers`, at lattice point (`i`, `j`); the numbers are decimals, `i` and `j` signed. The consumer's own id is `hit.id` |
| `mapId` | Its id in the id map: its place in draw order plus 1. 0 is "nothing here". The legend is complete by construction: every drawable has one, visible or not |
| `order` | The sort key (`band`, `depth`, `id`, `part`), or `null`. Since version 2 `depth` is `null` for a key that leaves its depth to the grid: the projection's depth of the grid point |
| `rect`, `canvas`, `mirrorAxis`, `tint`, `alpha`, `mode` | As the description holds them. The `rect` of a sprite with a grid point is relative to that point; `bounds` and each draw's `quad` are where it is drawn |
| `grid` | Since version 2 (HE-22): where the sprite stands on the frame's grid, `i` and `j` in tiles and `h` in height units, as `Double`s; `null` for a quad and for a sprite placed in world points. A tile's lattice point, its `h` its level (HE-23). Always `null` in version 1 |
| `sortBox` | Since version 3 (HE-24): the sprite's sort box as the description holds it, `max` and `min` each `h`, `i`, `j` as `Double`s, relative to `grid` as `rect` is; `null` for a sprite without one, a quad and a tile. Always `null` in versions 1 and 2 |
| `hit` | Since version 4 (HE-146): the consumer's hit of a quad or a sprite, `id` (the `PickID` as a decimal string, as a scene file of version 11 writes it), `shape` (spelled as that scene file spells it: `canvas`, `rectangle`, `ellipse`, `diamond` or `polygon`) and `mask` (`width` and `height`, or `null`; never the mask's bits); `null` for a drawable without one, a tile of any kind and a bar. The harness writes the id and never compares or orders it (E-PICK-7) |
| `space` | Since version 4: a sprite's space, `world` or `screen`; `world` for every other drawable |
| `bounds` | The box of the corners of its draws, in target pixels; `null` without a draw |
| `culled`, `culledReason` | Whether it leaves nothing on the target, and why: `noArea`, `nothingDrawn`, `offTarget`: what the description and the geometry say, for every drawable. The engine culls the tiles of a layer it does not walk (HE-25); those are not drawables, and `tileLayers` and `overlayLayers` count them. A listed layer tile was walked, so only the geometry can say it leaves nothing; loose tiles, quads, sprites and bars are not culled by the engine |
| `layers` | One per layer the sprite walks, bottom first, inserts at their slots; a quad is one surface layer |

A tile (HE-7) is a drawable in the fields a sprite has, and adds none: `grid` is its lattice point with its level
as `h` (HE-23; 0 on the ground), `rect` the box of the projection's tile outline relative to that point (what its
ground's fills are laid over), `mode` its dim and desaturation (`plain` with neither), `tint` white and `alpha` 1.
Its `layers` are its ground, then the faces of its cliff (HE-23: one per level step and outline edge that faces
the viewer, from the top down, each with the cliff's fill; none for a tile on the ground or without cliff art),
then its crossfade target with the progress as `intensity`, then its overlay, each a surface at rest; a target at
progress 0 is `absent`, `faded`. A draw's `quad` holds the tile's four vertices where a sprite's holds its
corners: the first, the second, the fourth and the third vertex of the outline, the order the two triangles are
drawn in; a face's holds the edge's two vertices at the upper level, then the same two at the lower.
Tiles are listed in the order given, and `mapId` follows the list: once a tile is raised the engine draws the
tiles far to near (E-ELEV-2), which each layer's `draw.index` shows.

A tile of a retained layer (HE-25) or of an overlay layer (HE-42) is listed since version 4 in a tile's fields,
named `layer:<n>:<i>,<j>` or `overlay:<n>:<i>,<j>`. Only the tiles the engine walked are listed: those whose box,
padded by the layer's highest level, meets the target (E-LAYER-4); with layer culling off, every tile. Per layer
the intended half holds `tileLayers` and `overlayLayers`, one entry per place in the frame's list:
`tiles` (the snapshot's tile count), `listed` (the drawables of that layer) and `culled` (`tiles - listed`). The
reader refuses an entry whose `listed` is not the number of drawables that name the layer, a `listed` past
`tiles`, a `culled` that is not the difference and a drawable that names a layer past the list. A chunk is no
unit of the report: the plan walks tile by tile (HE-146).

A layer has `kind`, `intensity`, `fill` and `pose` (its animation state: `rest`, `turned` with degrees and pivot,
or `cell` with column, count, row and rows), spelled as a scene file of version 5 spells them, and what became of
it: `state` is `drawn` with a `draw`, or `absent` with a `reason` (`noArea`, `faded`, `glowUnderSilhouette`,
`notResident`). `substitute` (`placeholder`, `fallback`) says a colour was drawn in place of a texture. A `draw`
has its `index` in the frame's draw order, its `batch`, its `quad` (the four corners that are rasterised:
top-left, top-right, bottom-left, bottom-right), its `blend`, and either `texture` (the name, the rectangle of the
page it samples in texels, and the page's size) or `color`.

`batches` lists the instanced draws (`first`, `count`, `blend`, `stage`, `textures` in the order first used) and
`sceneDraws` their number: the draw calls the scene costs, the final stage not counted.

## `observed`: what the frame drew

`null` where there was no device. Otherwise measured on the CPU from the id map and the image of one frame:

- `gpu`, and `image` and `idMap`: the files written beside the report, by name, with their SHA-256.
- `counters`: render passes, draws, instances, pipeline binds and texture binds of the frame.
- `drawables`, one per intended drawable, in its order: `visiblePixels` and their `bounds` (whole pixels, both
  ends included; `null` when nothing of it is visible), `footprintPixels`, `hidden` and `hiddenBy`.
- `probes`, `regions` and `difference`, when they were asked for.

**The id map** holds per pixel the `mapId` of the topmost drawable. An opaque draw owns its whole quad. A blended
draw owns a pixel where the frame's own shading gives it an alpha of at least half a framebuffer step (0.5/255):
below that the target's alpha byte does not change. So a half-transparent sprite in front of another owns the
pixel, a glow owns none, and a fade too faint to show hides nothing.

**`hidden`** is measured over the drawable's footprint: the pixel centres on the target inside the quads of its
drawn layers that are not glows. It is the fraction of those where the id map names a later drawable, and
`hiddenBy` says which, the most pixels first. For a sprite with transparent texels inside its quad this is an
upper bound: a transparent corner under a later sprite counts as hidden. `null` without a footprint.

**Agreement** (E-RPT-4): a drawable's observed `bounds` lie inside its intended `bounds` rounded outward to whole
pixels. `FrameReport.disagreements()` lists those that do not, and `verify` fails on any.

A **probe** is one pixel of the framebuffer exactly as read back (premultiplied, sRGB-encoded) and the drawable
the id map names there. A **region** reports the least and greatest value and the mean of each channel over a
rectangle clipped to the target. A **difference** holds the near-exact numbers, FLIP's mean and 99th percentile,
and the worst regions: the 8-connected groups of pixels over the tier's typical delta, ranked by largest
difference, then size, then top-left, at most 8, with the number left out.

## The summary and the tool's output

The schema's definition `summary` is a report in at most 64 KB whatever the scene (E-RPT-7): counts, and lists
(bands, textures, batches, most hidden) of at most 16 entries that say how many they left out; a name is cut at
64 scalars and marked. The summary has a version of its own, 1, for every report version: its scene is the
report's without the `camera` (`summaryScene`), and it holds no layer counts, so a version 4 report sums up in
the bytes a version 3 one did (HE-146). Nothing reads a summary back. `toolOutput` is the one object every `hearth-harness` command
prints: `command`, `ok`, `error` (`null`, or `code` and `message`), `outputs` and `result` (E-RPT-9).

`pick --at x,y` takes the point in the frame's view space, as the engine's `Picking` does: view points under a
camera, target pixels without one. Its result holds `pixel` (the target pixel, the point times the camera's
`pixelsPerPoint`), `entries` (every drawable whose draws hold that pixel, by id, front first: tiles, bars and
drawables without a hit included) and `topmost` (the id map's, where there is a map), read from the report; and
`hits` (`Picking.hits(at:)`: the consumer ids as decimal strings, front to back) and `tile`
(`Picking.tile(at:)`: `at` `[i, j]`, `level`, `layer` or `null` for a loose tile; `null` where no tile is
there) for a frame described or drawn now. A report read with `--from` holds no `Picking`, and both are `null`:
the harness does not pick again over a report's geometry. `report --at` and `--in` query the report's draws in
target pixels.

## Versions

The reader reads `format`, then `version`, then the body of that version; a version outside
`FrameReport.supportedVersions` is refused whatever the body. A new field is a new version, as in a scene file.

| Version | Since | Adds |
|---|---|---|
| 1 | HE-27 | The report |
| 2 | HE-22 | A drawable's `grid` point; an order key's `depth` may be `null` |
| 3 | HE-24 | A sprite's `sortBox` |
| 4 | HE-146 | The tiles of retained and overlay layers (`layer:<n>:<i>,<j>`, `overlay:<n>:<i>,<j>`) with `intended.tileLayers` and `overlayLayers`; a drawable's `hit` and `space`; `scene.camera`; the source `live` |

The writer writes the current version. A report of version 1 reads as it did (no drawable on the grid, every
key with a depth; a grid point or a `null` depth in it is refused) and is written back as version 4; one of
version 2 reads with every `sortBox` `null` (a box in it is refused); one of version 3 reads with no camera, every
`hit` `null`, every `space` `world` and no layer counts, and refuses what only version 4 holds: the keys `camera`,
`hit`, `space`, `tileLayers` and `overlayLayers` (unknown there), a `layer:` or `overlay:` id and `source: live`.

Tiles (HE-7) added the id form `tile:<index>` and no field, so no version: a frame without tiles lists
the drawables it did (`scene.sha256` follows the scene file's version, as it always has), and a tile's entry is
read by the reader of version 2 as it stands. Elevation (HE-23) added none either: a tile's level is the `h` of
its `grid` point and a cliff's faces are layers. The schema file of version 2 said a tile stood at height 0 until
HE-168 corrected the description in place, as every later file says it: at the height of its level.

Bars (HE-15) added the id form `bar:<index>` and no field, so no version either. A bar is listed after the
sprites as one surface layer of its fill colour, with its `rect` in points from its anchor and its `grid` point
when it is anchored on one; its draw's `color` is the fill. Its track, its fraction and a world anchor are not in
the report; the schema file's description of `id` names the form, as it did `tile:<index>` (a description is no
rule, so the file's version stands). A scene file holds bars since its version 11 (HE-145), so a report built
from a scene file has them as one built from a frame in memory does. A hit (`Quad.hit`, `Sprite.hit`), which a
scene file holds since the same version, is in the report since version 4.

Retained tile layers (HE-25) and overlay layers (HE-42) are reported since version 4 (HE-146), which added their
id forms and the per-layer counts; before it, building the intended half of a frame with one was refused. Every
frame the engine draws now has a report.
