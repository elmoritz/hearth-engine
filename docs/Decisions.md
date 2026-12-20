# Decisions

Decided items carry the date and who decided. Open items carry a recommendation. When an item is decided, move it
up and say why; larger ones become an ADR under `docs/adr/` once code exists.

## Decided

**D1. Compositing happens in linear light (supervisor under the owner's grant of 2026-12-02, 2026-12-04; HE-115;
the owner can overrule).** Sprites are rendered with Blender's Standard view and no look (the pinned kit, 1.9.1,
still bakes "Medium Contrast" and splits its layers in display values); the look moves into the in-game LUT;
textures `_srgb`, premultiplied in linear; an `rgba16Float` scene attachment (memoryless, read in the same pass by
the final grade-encode-dither stage through programmable blending, so still one render pass); `bgr10a2Unorm` or
`bgra8Unorm` drawable tagged sRGB. The Simulator cannot read the scene attachment in the same pass and runs the
two-pass fallback of D18. See `research/image-quality.md` section 0.
Why: it matches Blender's own full render on soft edges and glow, which the art is judged against. It is what the
engine has done provisionally since HE-2 and HE-3 (owner, 2026-11-26), so it costs no engine change. It settles
the colour contract before further references go to the owner's gallery, and the grade (#11) needs it. Two
independent reviews of the brief agreed.
Rejected: compositing in sRGB display values, the pinned kit's convention. It needs no kit change, but it deviates
from Blender on partial alpha and glow, and it is an engine ticket of size L: `ColorPipeline.sceneColor` and
`output`, `TexturePolicy.sampling`, `RGBA8.premultiplied()`, the harness's composite, un-premultiply and
`MipChain`, the expected values of E-COL-1 and E-COL-2, E-GOLD-7's numbers, E-SER-4's pinned rendering, and the
three stored oracle references, which the owner would approve again.
What E-COL-5 measured (HE-49) and what it does not show: on the pinned kit the glow scene reads FLIP mean 0.0208,
p99 0.521 in linear light and 0.0037, 0.041 in display values, against limits of 0.02 and 0.15. That is the kit's
split, not a ranking: its layers were split in display values and the export holds no Blender render of a composed
layout, so it cannot rank the two spaces on merit. The decision rests on the reason above, not on those numbers.
Consequences, in order:
1. The kit changes in IdleVillage (K-VIEW-1): Standard view, no look, layers split in linear light, the look
   exported as the LUT's base key for #11. The kit's layers gate changes with it.
2. A new pinned export is vendored (`hearth-harness vendor`): new containers, and new oracle references that are
   candidates until the owner approves them (D22 rule 1).
3. E-COL-5 then holds linear light alone, and the display-values case the test target draws for the measurement
   (`CompositingOption.displayValues`) is deleted.
Until 2 lands, the engine and the pinned kit hold two conventions: E-COL-5 holds the space the pinned kit's layers
were split in and only measures the product's path, and a kit sprite with a glow is drawn measurably off its own
Blender render.

**D2. Device floor (owner, 2026-11-25).** The oldest devices are whatever iOS 27 supports: iPhone 11 family and
iPhone SE (2nd gen) (A13, Apple6), and on iPad the A12Z iPad Pros (Apple5) and iPad (9th gen) (A13, 3 GB). Test
devices: iPad (9th gen) as the performance and battery floor, iPhone SE (2nd gen) for the small screen, iPad Pro
12.9" (4th gen) as the feature and fill-rate floor, the newest iPhone Pro for ProMotion. See
`research/device-floor.md`.

**D3. Idle frame pacing (owner, 2026-11-25).** The engine may skip frames whenever the skip is not visible: render
on demand when nothing on screen changes, and lower the rate while only slow ambience moves. Proposed policy in
`research/performance-and-power.md` section 2; tests E-RATE-1..4.
Amended 2026-12-19 (supervisor under the owner's grant of 2026-12-02; HE-152): content that changes on every
display frame with nobody touching (`ContentMotion.moving`, a walking crowd) runs at the interaction range, 30 to
60, preferred 60, and takes that range's caps: at most 30 under Low Power Mode or thermal `.serious`, at most 15
under `.critical`, where it keeps running and ambient effects stop. Above 60 Hz stays tied to a touch. A host
states what its content does; `interacting` means a touch is happening.

**D4. Metal API level (owner, 2026-11-25: "stay up to date, but if there is no improvement, stick with Metal 3").**
The engine uses the Metal 3-era API and Apple5 features only, behind one small internal GPU protocol. The seam
covers the offscreen render today; a Metal 4 back end moves the on-screen path behind it first. Why Metal 4 brings
no improvement here:
- Its gains are lower CPU encode overhead (command allocators, argument tables, residency sets, explicit barriers)
  and faster, controllable pipeline compilation (`MTL4Compiler`, flexible pipelines). This engine plans 8 or fewer
  draws per frame (E-BATCH-1) with a CPU encode budget of 2 ms or less (D-GPU-1), and fewer than 10 pipelines, all
  built asynchronously at launch within 50 ms (E-PSO-3). There is nothing measurable to win, and in exchange
  resource lifetimes and synchronisation become manual.
- WWDC26's Metal additions (ML and tensors, MetalFX) do not apply to a 2D sprite renderer.
- Metal 4 needs Apple7 (A14/M1). The D2 floor (iPhone 11 family, SE 2nd gen, iPad 9th gen, A12Z iPad Pros) cannot
  run it, so adopting it means dropping those devices or maintaining two back ends and two GPU test surfaces.
- The Metal 3 API is not deprecated; Apple designed Metal 4 to coexist with it.

Staying current: OS features that are not Metal 4-only (for example iOS 27's `MetalFrameRateMetric` and
`StateReporting`) are adopted as they come. Revisit Metal 4 when (a) every supported device is Apple7 or later
(the iOS release that drops the A13 and A12Z), or (b) device measurement shows CPU encode or pipeline compilation
is a real cost.

**D5. Repos (owner, 2026-11-25).** The engine lives in this repo (`hearth-engine`), game-agnostic. IdleVillage
keeps the adapter (manifests to engine calls, `GameState` to frame description, hit testing, SwiftUI bridge) and
the village kit's corpus export (`make asset-corpus`, owner yes 2026-11-25). The engine vendors a pinned corpus
version as a test resource. Amended by D21: the vendored export is the art tier only and arrives in engine formats.

### D12-D22: any isometric or tile game, and how the engine is seen and verified

Decided by the owner on 2026-11-25 from `research/isometric-landscape.md`, which holds the options that were
weighed. Each entry lists the catalogue changes it implied; they were made in `TestCatalogue.md` the same day, and
the work is ticketed as #21-#30 (tickets #1-#13 updated to match).

**D12. The engine owns the grid projection.** A `GridProjection` is a pure `Sendable` value: screen vectors for
grid axes i and j, a vector k for one height unit, and the tile outline as a polygon in lattice coordinates. Tile
layers, the default depth key, picking and culling read it. Sprites may be placed in grid coordinates or in raw
world points with a caller-supplied depth, as before; a game that never creates a projection never touches grid
code. v1 covers parallelogram tiles (diamond at any ratio, staggered, orthogonal); hex is not precluded. Why:
without it elevation, box sorting, tile picking and range culling cannot live in the engine, and every consumer
re-solves them. Catalogue: E-TILE-1's fixed (48, 28)-pt lattice becomes a parameter; E-TILE-1/-2 run over at
least three projections (IdleVillage's, a 2:1 diamond, orthogonal); new pure tests for projection round trips; D7's
shared-vertex seam guarantee is restated for any parallelogram.

**D13. Elevation is a third coordinate, with flat-topped terraces.** Positions are (i, j, h): h is continuous for
sprites and an integer level per tile for ground. The depth key, picking and culling account for h; with h = 0
everything is today's behaviour. Tile height is stored per tile so per-corner heights (slopes) can be added later
without changing the coordinate model. Consequences: a higher tile needs cliff-face art, D7's seam guarantee holds
only within a run of equal height, and screen-to-world is ambiguous so picking returns the topmost hit.
Catalogue: elevation cases for sorting, picking and culling padding.

**D14. Box sort, with the scalar key as tie-break.** A sortable may carry a 3D box in grid units (footprint plus
height range). The engine derives "behind" only for pairs whose screen rectangles overlap and orders them
topologically; unrelated pairs fall back to (depth key, stable id); bands stay the outermost key. Layers, glow,
parts and emitters ride with their parent and skip the sort. Sprites without a box keep the plain key. The order
is cached and re-sorted only when something moves; larger scenes need screen-space bucketing. Cycles are detected,
broken deterministically and reported; the art fix is slicing (E-RIG-4), for a cycle of occlusions among boxes
that are apart, which is the only kind reported since HE-144 (below). Why: no single depth number satisfies
E-SORT-3 (worked example in the research file, section 4). Per-pixel depth was rejected for v1 because soft edges
and glow still need back-to-front blending. Catalogue: E-SORT-3 extended to boxes with heights; deterministic
cycle handling; a debug view of the sort boxes (E-DBG); a sort-time budget on the floor device (D10).

**D14 measurement (HE-132, 2026-12-06): the order is cached; screen-space bucketing is not built.** Recorded by
the ticket that measured it, as its *Must pass* and D25 consequence 3 ask, from the numbers below; the supervisor's
to overrule. The measured case is the tower defence's peak wave, the pinned trace of E-TRACE-3: 90 ticks, 220
movers at its fullest, one band, each mover boxed a third of a tile wide and half a level tall (the test's
box: a trace carries none), sorted frame after frame as the frame loop sorts them (E-SORT-11). On the
development Mac in a release build one frame's sort takes 0.18 ms at the 50th percentile and 0.19 ms at the
99th (0.184 and 0.195 in `docs/perf/baseline.json`; per frame the least of five passes), against a budget of
1 ms a frame, which no frame exceeds, and a 16.7 ms frame at 60 Hz. What that says:
1. **The cache (E-SORT-9) does nothing for this consumer's peak.** Every mover moves on every tick, so all
   19,724 boxes of the 90 frames are sorted again and the pair tests through the cache are the pair tests without
   it (89,344). The cache is for the other load, a standing scene with few movers: among 300 standing boxes one
   mover stepping costs 2 pair tests where the full sort makes 368, and a frame in which nothing moved costs none.
2. **Bucketing would cut what is already cheap.** A frame of 220 boxes has 24,090 pairs; the screen rectangles
   leave at most 1,049 of them to the relation. Bucketing replaces the rectangle tests of the other 23,000,
   four comparisons each, and leaves the relation, the key sort and the topological pass as they are, so it
   could take a part of 0.2 ms off a frame that has 16. It is not built in engine-03, and the pair loop
   (`BoxSort.order`'s `eachOverlap`) stays the one place it would go, behind the same result and cache.
3. **What reopens it.** The Mac is no evidence for the floor device (D19 amendment): D-SORT-1 on the iPad
   (9th gen) decides, and the trace's scene files are measured there when the game first renders (D25
   consequence 4). By the Mac's own numbers the pair loop grows with the square of the boxes in a band (300
   boxes: 0.28 ms for a full sort, `sort.time_300_boxes`), so D-SORT-1's one full re-sort of 2,000 boxes in
   1 ms is not expected to hold without bucketing, and its steady state with one mover in 0.2 ms asks more
   than the cache gives: the key sort and the topological pass still run over every box when one moved (300
   boxes and one mover stepping: 0.065 ms, `sort.time_300_boxes_one_mover_cached`). A consumer with a few thousand
   boxes in one band, or D-SORT-1 red on the device, is the case to build it for.
4. **Seen on the way.** Among the trace's movers the relation holds cycles in 54 of the 90 frames, up to 12
   movers in the cycles of one frame: movers standing in each other intersect, and the rule for intersecting
   boxes (E-SORT-10) is not transitive. The sort breaks them by the keys as E-SORT-8 says and the loop reports
   each; whether a crowd of movers should be ordered, or reported, differently is not decided here. Decided by
   HE-144, next.

**D14 crowds (HE-144, 2026-12-07): boxes of one size that intersect are ordered by their centres, and only a
cycle of occlusions is reported.** Chosen by the ticket that built it, under its *Decision* (the direction was
the implementer's to propose against the *Must pass*: no cycle on the pinned trace); the supervisor's to
overrule. Measured on the trace's 90 frames, the frames that report a cycle and the most movers in the cycles
of one frame: 54 and 12 with the rule as it was; 29 and 11 with the first rule below alone, which was the
ticket's recommendation; 0 and 0 with both (E-SORT-12).
1. **Boxes of one size that intersect: the depth of the centres alone**, equal centres by the key. One size is
   the size the sprite gave (`SortBox.max - SortBox.min`), equal as numbers. Among such boxes this is one order,
   so they cannot ring among themselves. Boxes of two sizes keep E-SORT-10's rule: the stair and the mover on
   it differ in size, and the stair needs the axes.
2. **A cycle is reported only when it is a cycle of occlusions**: among pairs of boxes that are apart, where
   one box hides the other and the order has a right answer. A ring that needs a pair of boxes standing in
   each other to close is broken by the keys and not reported: neither order of that pair is wrong, the host
   can fix nothing, and a warning per frame of a crowd says nothing. Breaking it never draws a box before one
   that hides it, unless the two share a cycle of occlusions.
3. **Why the first rule is not enough, and no rule for a pair is.** The view has three components on every
   diamond, and the centre's depth then is not the occlusion order of two boxes of one size that are apart: on
   the test diamonds a cube one cube behind another along `i` and 0.8 of a cube higher is hidden by it and has
   the deeper centre. A third standing in both closes a ring (E-SORT-12's constructed case; the trace holds
   such rings in some of its frames). A function of two boxes and the
   view, which is what the cache keeps (E-SORT-9), cannot remove these rings: three cubes of one size that
   touch in a spiral are a cycle of occlusions outright, and near that arrangement one intersecting pair is
   asked for one order by a chain of occlusions through a third box and for the other order by a chain
   through two others.
4. **Not chosen.** A flag on the sprite that opts out of the intersecting rule (the ticket's direction 2): the
   engine would ask the consumer which sprites are movers, and the rings of point 3 stay. Reporting a cycle
   when one of its boxes does not intersect another (direction 3 as written): that is every ring left on the
   trace after rule 1.
5. **What it costs.** A ring through boxes standing in each other is drawn in an order the keys pick, with no
   warning: among boxes of two sizes (E-SORT-10's rule can still ring) and in the arrangement of point 3. The
   slicing fix of D14 is for a reported cycle only; movers that walk through each other need none. The plainest
   case, held by a test: a mover standing in a stair, behind a pillar that is behind the stair. The two
   occlusions are kept, so the mover is drawn before its stair, where the rule as it was reported a cycle.
6. **Touching is taken with the rounding of the sums** (the review of HE-144; the implementer's choice, the
   supervisor's to overrule). The centre rule made the last bit matter: a box 0.4 wide at 1.28 ends at
   1.6800000000000002, past a box of the same size at 1.68, and the pair, which touches, was taken as standing
   in each other and ordered by its centres, against the occlusion wherever the rear box is the higher. The
   rule as it was hid this, because its axes gave the occlusion's order for such a pair. So "separated" on an
   axis is `a.max - b.min <= 4 ulp(1) x the largest coordinate of the two boxes on that axis`: the most two
   ends can be off by when each is the sum of a grid point and a corner and the box holds its grid point. It
   holds for boxes of any size. Not chosen: an allowance for boxes of one size only (the sums are the same
   for all), and comparing the boxes as given (the grid points differ, and their difference is rounded too).
   Left as it is: the outlines on screen, whose sums have no allowance; two that only touch can be related by
   the last bit (follow-up draft of HE-144).

**D15. Batching across textures: a bound texture set with a per-instance slot index.** Up to K textures are bound
at once and each instance selects its slot, so textures of different size and format (ASTC bases, uncompressed
glow) share a draw. A batch splits only when a frame needs more than K textures. Plain texture slots, not argument
buffers tier 2 (Apple6+). The instance format carries the slot index from day one and reserves one byte for an
array-layer index, so texture arrays can be combined later. K is fixed by measurement on the iPad (9th gen). Why:
with D6 as recommended and E-SORT-5, base and glow alternate in depth order and "one draw per atlas" gives about
two draws per lit building. Catalogue: E-BATCH-1 reworded to "one draw per blend group while the frame uses at
most K textures"; sprites alternating between two textures in depth order give exactly one draw; K+1 textures
give a deterministic split into two.

**D16. Retained tile layers; 256x256 tested, 4096x4096 not precluded.** A tile layer is a resource the consumer
creates and edits by region. The engine keeps it in chunks, rebuilds only dirty chunks, and culls chunks against
the camera, padded for elevation. A frame description refers to a layer by handle and version and pins an
immutable snapshot, so an edit during a frame cannot change it. Loose per-frame tiles and sprites stay allowed.
IdleVillage uses the layer, so the path is exercised by the first consumer. Baked chunk textures are out (memory,
magnified art, elevation, permanent crossfades), except possibly later for far zoom. Target: 256x256 tiles tested,
with a visible-tile budget (proposed: about 4,000 visible ground tiles at 60 Hz on the iPad (9th gen), with
overlay layers counted beside them and not in them: at most 2 overlay layers at full coverage, 8,000 overlay
instances; wording of 2026-12-08 for "plus overlays", from HE-42's Decision point 2 of 2026-12-06, as E-LAYER-7
states it; the engine refuses neither number, only a frame far past them: since HE-163 (2026-12-21, supervisor's
grant) a ceiling in `RenderOptions` of 16,000 visible ground tiles and, apart, 32,000 overlay tiles, four times each,
refuses a camera far below the minimum zoom with a typed error before the plan allocates, since a full 4096x4096
layer in view is 16.7 M tiles and over 2 GB of instances, past the per-app memory limit of pitfall 2.15; the host
may change both; confirm under D10). To keep 4096x4096 possible: chunk-relative coordinates with `Double` camera maths; a chunk-addressed
layer API with sparse storage, so a chunk provider can be added without breaking it; a declared minimum zoom that
enforces the visible-tile budget, so level of detail is an addition. Streaming, level of detail and retained
object layers are not v1. Catalogue: only dirty chunks are rebuilt; snapshot isolation; culling equals a
draw-everything reference; layer memory in E-MEM-1; the retained path and the per-frame path give identical
pixels; pan smoothness at tile (4095, 4095); an empty 4096x4096 layer costs almost no memory.

**D17. Picking is a CPU query on the engine's draw list.** Every drawable carries an opaque consumer id and a hit
shape. Three queries against the frame being presented: everything under a point with a slop radius, front to
back; the tile under a point, scanning for elevation; all ids inside a rectangle. Policy (what is tappable, what
wins, how much slop) stays in the consumer. A GPU id buffer is a test oracle only, never on the frame path. Hit
shapes: declared shapes (rectangle, ellipse, diamond, polygon in sprite space) by default, alpha masks optional
per asset (recommendation; the owner chose the query model and did not object to this default). Why: after D14 the
consumer cannot reproduce the draw order, so C-MAP-3's shared depth function no longer covers boxed sprites.
Catalogue: an engine version of C-HIT-2 (pick result equals the id buffer at 1,000 random points on a synthetic
scene); C-MAP-3 reworded; the consumer keeps its policy tests.

**D18. The Simulator runs a two-pass fallback; the frame description is serialisable.** The Simulator rejects
programmable blending, so D1's single-pass design cannot run there or in iOS Previews, and IdleVillage's test loop
runs in the Simulator. Behind the GPU protocol a second path renders the scene into a stored float texture and
grades, encodes and dithers it in a second pass. Contract: (1) the reference is the single-pass path on a real
Apple GPU (Mac harness and devices); (2) the fallback is proven pixel-equivalent to the reference on the Mac, on
every commit; (3) the Simulator runs the fallback and is only smoke-tested (not blank, validation clean, same draw
list as the Mac for the same description) and is never a source of golden references. The frame description is
serialisable in a stable, versioned format, so a frame built anywhere can be replayed on the Mac. IdleVillage's
golden tests (C-COMP-1) are judged on the Mac path through replay. Two passes everywhere was rejected for its
bandwidth cost on device. Catalogue: E-PASS-2 gains a Simulator carve-out; a single-pass against two-pass
equivalence test; Simulator smoke tests; a serialisation round trip; texture pages at most 8192 px.

**D18 amendment (supervisor under the owner's grant of 2026-12-02, 2026-12-02): scene files written before HE-3.**
Scene file versions 1 and 2 keep decoding (E-SER-2), and their colour bytes mean what they mean today: a
premultiplied colour composited in the engine's one compositing space (D1: linear light, provisional when this was
written and decided on 2026-12-04). Pixels rendered from such a file before HE-3 are not reproduced. No consumer had
stored a scene file when HE-3 changed the compositing. A golden test pins one version-1 file's current rendering,
with a negative control. D1 was decided as that rendering has it, so the amendment stands as written.

**D19. The primary viewing surface is a native macOS viewer in this repo, controllable by agents and tests.**
macOS is a development host only, not a product platform. It needs an AppKit host view and a display-link adapter
for macOS; the package already builds for macOS because of `swift test`. One scene catalogue feeds the tests,
Previews, the viewer and the benchmark app (#13), which doubles as the on-device viewer. Control and verification
go through the harness of D22, not through UI automation of the window.

**D19 amendment (owner, 2026-12-01): a game may ship on macOS.** The tower defence (D25) is built and playtested on
macOS first and ported to iPadOS after its slice. A game's macOS shell uses the same AppKit host view and display-link
adapter as the viewer. Neither becomes a product surface of the engine, and no engine feature exists for macOS alone.
The host view is `HearthHost` (HE-131, supervisor 2026-12-05): a small AppKit library beside the engine, an
optional convenience for a macOS shell, whose loop the existing `CAMetalDisplayLink` driver paces; `HearthEngine`
imports no AppKit and still owns no view.
The floor device for D10's budgets stays the iPad (9th gen): a game's performance on the Mac is no evidence; its
peak-wave scene files are measured on the device (D25 consequence 4).

**D20. Hot reload: assets and scene files in the macOS viewer.** The viewer watches a directory and reloads
changed texture containers and scene files; a debug build in the Simulator can read the same host directory. The
engine gains one operation: replace a resource behind its handle at a frame boundary, keeping the old one until
in-flight frames finish; a failed reload keeps the old resource and reports a typed error. File watching lives in
the viewer, not the engine. Shader reload in debug builds is ticket #20, pushing assets to a device is #19. No
Swift code hot reload. Catalogue: replace during a frame in flight leaves that frame unchanged; no leak across 100
reloads.

**D21. Two-tier conformance corpus; the game's adapter produces scene files.** Synthetic tier: owned by this repo
and generated by code (flat colours, ramps, numbered tiles, boxes of known height, several projections), for every
analytic test and every feature of D12-D17. Art tier: the pinned kit export, used only where Blender must be the
judge (E-COL-5, E-QUAL-1, -2, -4), delivered in engine formats (texture containers, scene files, Blender
references). The engine never reads a kit manifest. Scene files for kit assets are exported by IdleVillage's
adapter as the frame descriptions it builds (D18), not written by the kit, so the real mapping is tested and
nothing is duplicated; the viewer shows kit art by opening those scenes. Amends D5. Catalogue: the corpus section
is rewritten; kit-specific rules (E-XF-5, the woodlot numbers of E-XF-3, kit names in E-BLEND-4 and E-XF-4) move
to the consumer suite or the art tier.

**D21 amendment (owner, 2026-12-02): the oracle tier before the consumer's adapter exists.** Until IdleVillage has
an engine adapter that exports scene files (C-EXPORT-1), the art tier's oracle part is built here from the kit's
pinned corpus export: the kit's rendered PNGs (each asset's `sprite.png`, layer PNGs where an oracle scene needs
them) are converted into engine texture containers by the harness's own container writer, and the three oracle
scenes (two buildings, three tiles, one glow) are written by hand as scene files; Blender's own render in the
export is the reference. No engine source or test reads a kit manifest (E-CORPUS-2 holds): positions, layer order
and blend modes are read once by the person or agent authoring the scenes and written into them. The full art tier
of K-CORPUS-1 follows when the adapter exists, and replaces these scenes.

**D22. Agents work through a headless harness, and proof has rules.** A command-line harness on the engine library
renders a scene file at a given time, answers pick queries, reads back pixels and regions, diffs images and runs
catalogue ids. Each run emits: a PNG; a frame report in JSON; an id map (the topmost drawable per pixel); a
receipt. The frame report has an *intended* section (one entry per drawable in draw order: id, texture and
sub-rectangle, screen quad, grid position and height, sort box, band, batch index, tint, animation state, culled
or not; needs no GPU) and an *observed* section derived from the id map and the image (visible pixel count and
bounding box per sprite, fraction hidden and by whom, region colours, difference metrics and the worst regions).
Each sprite's intended quad must agree with its observed bounding box. The report has a published, versioned
schema, deterministic output and a queryable, summarised form. It is not a second source of truth: the catalogue
states per test which evidence it needs, and the PNG stays the only thing a human approves. Rules:
1. Reference images are human-approved only. An agent proposes a candidate with a diff; the owner approves in the
   review gallery, which records the hash of the image the owner saw; `scripts/references.py decide` writes the
   approval record (`<image>.approval.json`, schema `hearth.reference-approval/1`) from that row and from nothing
   else; a reference without a record whose hash matches the image is not approved: the approval check
   (`hearth-harness verify --references`) fails for such a reference, and a ticket with one is not shipped.
2. Skipped is not passed. Every run writes a receipt (commit, GPU, ids run, passed and skipped, image hashes); a
   ticket is done only with a receipt showing zero skips on a real GPU.
3. Every golden test has a negative control: with the feature broken the test must fail.
4. Scenes carry their intent as checkable statements (A in front of B, this region has this colour, at most one
   draw).
A model looking at an image is triage, never a gate. Limits: the device suite needs real devices; cloud agent
sessions have no GPU and can run only pure tests and the intended half of the report. Relates to D8. Catalogue: a
harness suite (report schema and determinism, intended against observed, receipts, negative controls); E-HAR-5
gains the receipt rule; a new evidence kind for report-based tests.

**D22 amendment (2026-12-03): who writes the approval record.** Rule 1 named the viewer's review mode as the place
the owner approves and the writer of the record. The viewer has no review mode: since the owner's decision of
2026-12-01 (HE-50) the owner approves in the review gallery, and `scripts/references.py decide` is the one writer
of the record. Rule 1 is reworded to say so (HE-52), and E-PROOF-1's pass column with it; the harness reads the
record and never writes it (HE-28). Reworded again on 2026-12-03 (HE-90, decided by the supervisor under the
owner's grant of 2026-12-02): the rule's last clause said that a commit changing a reference without a matching
record fails. Nothing fails a commit: the check that exists is `hearth-harness verify --references` over the tree,
and the gate lists an unapproved reference as a warning and stays green, because a candidate lands before the
owner decides. The clause now names that check and what it guards, that a ticket with such a reference is not
shipped, and E-PROOF-1's pass column says the same.

### D24: which games the engine is for

**D24. Scope: tile and isometric games like the first consumer; an RTS is not a goal (owner, 2026-11-26).** v1
serves IdleVillage. The generalisation of D12-D22, "any isometric or tile game", stands: a city builder, a farming
game or a turn-based tactics game are the likely second consumers, and they need the same grid, elevation, sort,
picking and layers. A real-time strategy game is not a goal and is not precluded. Why: there is no RTS consumer,
so its features would be designed against an imagined game and tested only on synthetic scenes; its targets oppose
the idle game's (hundreds of movers and continuous 60 Hz against render on demand, readability against mood); the
renderer is the small part of an RTS (pathfinding, simulation, AI, netcode and controls are outside this engine);
and the work is about a fifth milestone. The evidence is `research/isometric-landscape.md` section 8.
Consequences:
1. No RTS feature enters engine-01 to engine-04. Tickets #14 (team colours), #16 (minimap), #17 (fog of war) and
   #18 (terrain transitions) stay in the inbox as a record until a concrete game needs them.
2. Building placement is shared by city builders and tactics games: #15 (shapes in release builds), #41 (footprint
   outline) and #42 (per-tile colour, highlight layer) are pulled forward when a game needs it, not before.
3. Three protections are cheap now and a format break later, whatever the second game is. Each belongs to the
   ticket that fixes the format: spare room in the instance format for a per-instance colour and a mask slot,
   beyond D15's one reserved byte (#6); a list of tile layers and more than one view in the first scene-file
   version (#21) and in the layer API (#25); the box sort measured with a few hundred movers, not only static
   boxes, so D14's deferred bucketing is known to fit behind the same interface (#24).
A feature added for a second consumer follows E-GRID-6's pattern: a scene that does not use it renders
byte-identically and pays nothing.

### D25: the second consumer

**D25. The second consumer is a small isometric tower defence (owner, 2026-11-26).** Repository
`elmoritz/tower-defence-game` (`../tower-defence-game`), a vertical slice: one hand-built map of 24x24 to 32x32
tiles with two or three levels, 4 to 5 tower types, 4 to 5 enemy types, 200 to 300 movers on screen at the peak,
15 to 20 waves, single player. Why this and not D24's city builder or tactics game: it is the load IdleVillage
never produces (every sprite moving, continuous 60 Hz) without an RTS's scope (creeps follow fixed paths; no unit
selection, opponent AI, netcode, fog of war or minimap), and its placement, range and health-bar needs are the
ones a tactics game or city builder would bring. D24 stands: no RTS feature enters the engine for it.
Consequences:
1. The engine stays game-agnostic. What the game needs is filed as an issue here and built against the catalogue;
   the game never works around a missing feature. Its consumer tests live in its own repository under their own
   id prefix, which the catalogue gains when the first one is written.
2. #15 (shapes in release builds), #41 (footprint outline) and #42 (per-tile colour, highlight layer) now have a
   concrete game. They are pulled forward when the game's adapter is started, not before (D24, consequence 2).
3. #24 measures the box sort with a few hundred movers (D24, consequence 3). Once the game's simulation exists it
   exports its peak wave as scene files (D18, D21's pattern), and that replaces the invented mover scene as the
   measured case. Whether D14's deferred bucketing is built is decided by that number.
4. D3's frame policy and D10's budgets are checked against continuous full-screen motion on the floor device when
   the game first renders, and a budget that only fits the idle case becomes a decision here.
5. The game starts without a renderer: rules, content data and a deterministic fixed-step simulation, which need
   nothing from the engine. The engine's milestones are not reordered for it.

### D26: HearthGrid, grid logic a simulation imports without the renderer

**D26. `HearthGrid` is a second library product of this package (owner, 2026-12-05; HE-138).** The owner decided
three points: there is a `HearthGrid`; it is a target in hearth-engine, not a repository of its own; and the tower
defence's simulation may import it. It holds game-agnostic, deterministic grid logic: no Metal, no UI, no time, no
randomness of its own. Why: the second consumer's simulation and the renderer need one vocabulary for cells,
levels and height (D12, D13), and a simulation must not link a renderer to get it; grid logic that decides a
game's outcomes (what sees what) is the same for any tile game and is proven once, here. Consequences:

1. **What may enter** is D24's rule: a feature only with a consumer that needs it, with that consumer as the
   evidence on the ticket. v1 is what the tower defence's simulation had built: cells and the four-neighbourhood,
   the level model of D13 as a value (`LevelMap`: integer levels per cell, 0...255 as a tile's, sides 1...4096 as
   D16's), exact line of sight over flat-topped terraces, and a sight table per source cell with a stable digest.
   Eight neighbours, path finding, ranges and anything else wait for the consumer that needs them. A game's
   rules stay in the game: its reach and range bonuses, what is buildable, what a target is.
2. **Determinism rules**, for everything in it: integer or otherwise exact arithmetic wherever a result decides
   an outcome (a square root, where a game wants one, is the game's to take); stable iteration (results in the
   order of the input, never in the order of a `Set`, a `Dictionary` or of visiting); digests that are the same
   in every process (FNV-1a, never `Hasher`); `Sendable` values only; no globals, no clock, no generator of its
   own. Refusals are typed errors, as in the engine.
3. **It imports nothing**, not Foundation either, and has no dependency (E-API-5, lint `grid-imports`). On a Mac
   a build without Metal cannot be shown by building, since Metal is always there; the lint and the manifest
   check are the proof.
4. **The engine re-exports it**: `HearthEngine` depends on `HearthGrid` and one file holds
   `@_exported import HearthGrid`, so `import HearthEngine` finds `GridPoint` and `LatticePoint` as before and no
   consumer source changed when they moved. Public typealiases were the alternative; they give one type two
   names, and a file that imports both modules then risks an ambiguous lookup. This changes when Swift ships a
   re-export that is not underscored. `GridProjection` (grid to screen), `Tile` and everything drawn stay in the
   engine. A conformance of a moved type is added in `HearthGrid`, never retroactively in the engine.

Catalogue: E-API-5, E-CELL-1, E-SIGHT-1..3; E-HOST-1's import list gains `HearthGrid`.

## Open

**D6. Asset delivery format (owner; kit changes in IdleVillage).** Recommendation: pre-sized outputs per scale
(@2x and @3x, re-rendered by Blender where affordable), offline mips (linear, premultiplied, Lanczos/Mitchell,
clamped), ground tiles rendered at native resolution and painted 1-2 px past the diamond, our own container
(KTX2 with premultiplied and colour-space flags), ASTC 4x4 gated by FLIP/PSNR/alpha checks with an uncompressed
fallback for glow, fog and gradients. Replaces today's single 512 px PNG per asset and 1 px/pt tiles.
Container part decided (owner, 2026-11-26): the engine reads a strict KTX2 subset (2D, one face, no supercompression,
RGBA8 and ASTC 4x4, colour-space and premultiplied flags in the DFD, regions in the key/value block), built in HE-2.
Atlas part decided (supervisor, under the owner's grant of 2026-12-02; HE-43, 2026-12-03; the owner can overrule):
the kit's side of the contract behind E-TEX-3 and E-TEX-4. The engine builds no mips (E-TEX-2) and reads a page's
region table but never its texels, so what the mips hold is the packer's to get right. A *region* below is whatever
the engine draws as a region of its own: a named region, and each cell of a sheet drawn by column and row.

1. **Mips are built per region.** A texel of level L inside a region takes light only from that region's level-0
   texels: each level is filtered from the region's own level 0, premultiplied and in linear light, with the
   region's edge as the filter's edge, never over the whole page. No filter wider than 2x2 crosses a region border.
   A whole-page Lanczos or Mitchell puts the neighbours' colour into a region's border texels at every level below
   0, and the engine's clamp, which only keeps the sampling footprint inside the region, cannot take it out again.
   The "Lanczos/Mitchell" of the recommendation above therefore applies inside a region only. "Clamped" includes
   E-ALPHA-3's rule: no colour channel of a mip texel brighter than its quantised coverage allows.
2. **A region is aligned to 2^L for every level L it should use, on a page whose sides are multiples of 2^L too**
   (x, y, width and height; levels floor, so on any other page level L's grid does not line up with the region).
   Otherwise the engine stops that region at the deepest level it is aligned to, level 0 for an odd rectangle, and
   it loses its shipped mips below that: it shimmers when minified. A region that is the whole page may use every
   level.
3. **A trimmed region's rectangle and offset, and its page's sides, are multiples of 2^(levelCount - 1), and the
   trimmed rectangle includes a transparent margin of that width around the content** (inside the rectangle: the
   clamp never samples outside it, so a gutter between rectangles does nothing). The reader refuses an unaligned
   trim (`trimNotAligned`). A page with trimmed regions therefore ships no more levels than its alignment pays for.
4. **A region drawn by column and row ships untrimmed, with its width divisible by its columns and its height by
   its rows.** The engine refuses the others at draw time (`FramePlan.cell`): `sheetTrimmed`, `sheetNotDivisible`,
   `sheetRowsNotDivisible`. A sheet whose cells are trimmed is packed as one named region per cell, each with its
   own trim under rule 3 (E-TEX-4's trimmed sheet is that), and is not drawn by column and row.

What the engine holds and what it cannot: rule 2 is computed per region at draw time (`TextureContainer.maxLevel`)
and degrades silently, by design; rule 3's alignment is refused at load and rule 4 at draw time; rule 1 and rule
3's margin are mip and texel content, which nothing in the engine checks. A page that breaks them loads and draws,
with bleed at the borders. The kit tests them on its own output.
Why: E-TEX-3 (foreign contribution at most 1/255 at every zoom) and E-TEX-4 (a trimmed sheet renders as its full
canvas) hold only on pages built this way; the engine's tests prove its half on synthetic pages and show the other
half failing (a whole-page wide-filter chain bleeds). Left open, the mip-content half would surface late, as
image-quality defects on real assets with every engine test green. Building mips in the engine at load instead
contradicts E-TEX-2 (use the shipped mips, never generate them on art) and the recommendation above (offline mips),
and costs load time; the reader refuses a `levelCount` of 0.
Cost: alignment padding costs atlas area, and page sides are constrained with it (a page that is not a multiple of
the alignment needs padding).
Output sizes and the ASTC gate stay open with the kit, and with them: how many levels a page ships and which level
each region should reach (it sets the alignment), and whether two regions that share an ASTC 4x4 block of a level
(a block of level L spans 4 * 2^L level-0 texels) stay within E-TEX-3's 1/255 or need that alignment.
Per-cell trim of a region drawn by column and row also stays open: it needs the kit's word on how a sheet's regions
are written (one strip region, or one region per cell) and then either nothing from the engine but a way to name a
column's region, or a per-cell trim in the region table and in `FramePlan.cell`. Until then rule 4 holds.

**D7. Ground drawing.** Recommendation: opaque quads clipped by diamond geometry with shared integer-derived
vertices (no alpha on internal edges); a baked ground layer per chunk as the fallback if overdraw or seams fail.

**D8. Golden-image convention in IdleVillage.** The game repo has no snapshot tests today. Before its first
consumer golden test (C-COMP-1) it needs a Conventions entry or ADR: offscreen render, frozen dither, references per
GPU family, two tolerance tiers, human-approved baselines.

**D9. Display link.** Recommendation: `CAMetalLayer` + `CAMetalDisplayLink` (Apple's recommended pacing path) with a
`CADisplayLink` fallback behind a switch, because Unity saw `CAMetalDisplayLink` hang on older iOS after a
command-buffer timeout.

**D10. Budgets.** Proposed numbers in `TestCatalogue.md` *Device suite*; confirm them once the first benchmark
scene runs on the iPad (9th gen).

**D11. Wide colour and EDR.** Recommendation: not in v1. Output tagged sRGB; revisit P3 or EDR for glow later
(the iPad (9th gen) has no P3 at all).

**D23. Will this repository be public? (owner).** Asked on 2026-11-25, not answered. If yes, the vendored art tier
of D21 needs a licence decision, which is a reason to keep that tier small.
