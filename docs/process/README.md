# How the engine gets built

Tickets are GitHub issues in `elmoritz/hearth-engine` on The-Roundhouse project 2 (https://github.com/orgs/The-Roundhouse/projects/2; HE-NNN is issue #NNN). A milestone
is built by `/ticket:auto <M>`: one ticket after another, each implemented, proven by the gate, reviewed and landed
on `main` without a human in between. The owner decides three things only: which tickets a milestone holds, whether a
reference image is right, and what the retrospective changes.

This file is the shared rulebook. The commands (`.claude/commands/`) and agents (`.claude/agents/`) say who does
what and when; they point here for the rules, so a rule is written once.

## The pieces

| Piece | What it is |
|---|---|
| `scripts/tickets` | Every ticket read and write. A shim over the game repo's script with this repo as the target |
| `scripts/catalogue.py` | The catalogue as data: a ticket's ids, its **brief**, and the id-to-test **trace** |
| `scripts/gate` | The only way to build and test. `fast` for the implementer's loop, `full` as the proof |
| `scripts/harness.py` | The one way to run the built `hearth-harness` by hand: `python3 -I scripts/harness.py <arguments>`. It runs the gate's build of the checkout's sources and refuses any other binary (E-GATE-5; *The gate*) |
| `scripts/lint.py` | The catalogue's "a lint fails on ..." rules, with `// lint:allow <rule> - <why>` |
| `scripts/mutate.py` | Mutation check over the changed lines: would a test notice? When its unmutated run is red it names the tests that failed and the gate keeps the whole output in `<run>/mutation-baseline.log` (E-GATE-2). A mutant whose tests the case limit stopped is a `TIMEOUT`, not a kill; the limit is twice the unmutated run's time; the mutants are taken across the diff, middle first (E-GATE-7) |
| `scripts/proctree.py` | How the gate, the mutation step and the doctor start, stop and look for processes (HE-157, E-GATE-8). Every command runs in a session of its own; at its time limit its group and everything that descends from it get SIGTERM, then SIGKILL after 5 seconds, so a `swift test` takes its `swiftpm-testing-helper` with it. It also finds what a run left in a checkout: a launchd child working there that is a `swiftpm-testing-helper` or carries the gate's mark (`HEARTH_GATE_CHECKOUT`), which the gate stops at a run's start and end and the doctor names. A copy of `scripts/gate` or `scripts/mutate.py` needs a copy of it beside it |
| `scripts/perf.py` | Probes against `docs/perf/baseline.json`: a tripwire on the Mac, not the device budgets |
| `scripts/device-run` | The device runner on a TestingBot real iPad (HE-158): build, upload, one XCUITest, the report back under `.build/device-runs/`. It reaches the network and reads `~/.testingbot`, so only the owner or the supervisor starts it; no agent and no gate step does, and the gate runs only its `--self-test`, which calls nothing |
| `scripts/land.sh` | Fast-forwards `main` to an approved branch and pushes it |
| `scripts/loop-close.sh` | Posts the review, lands, and ships a ticket or leaves it waiting for the owner; a failed ticket write that left the ticket in its end state counts as done |
| `scripts/references.py` | Reference images to the owner's review gallery and back: what to upload, the rows to write, and the decision step that turns the owner's approval into an approval record. It never talks to the gallery itself |
| `scripts/loop-doctor` | The loop's preflight: no other live loop in this checkout, toolchain, close path, GitHub, board consistency, the implementer's allow rules, and no process an earlier gate run left in this checkout (`orphans`, HE-157: it names them, passes and stops nothing, since the next gate run stops them; a live gate run's marked processes are left to it). Also takes and releases the loop lock (`--lock`, `--unlock`; *Run state*) |
| `scripts/retro/extract.py` | Turns a milestone's logs and transcripts into `docs/retros/<M>.metrics.json` |
| `/ticket:auto <M>` | The loop over one milestone |
| `/ticket:followups <M>` | Files what the loop noticed and did not do |
| `/milestone:retro <M>` | Measures how the milestone was built and changes the process |
| `ticket-implementer`, `ticket-reviewer` | One fresh pair per ticket |
| `design-challenger` | Attacks the plan of a high-risk or large ticket before code exists |
| `engine-auditor` | Reads the whole milestone's diff once, at the end, for what no single ticket shows |
| `followup-filer` | Verifies drafts against the code and writes the tickets |

## A ticket's life

1. **Brief.** `scripts/catalogue.py brief N` writes `.build/tickets/HE-N-brief.md`: the ticket, the catalogue rows of
   its ids, the Decisions and the research sections it cites. Agents read the brief, `CLAUDE.md` and
   `docs/Architecture.md`. They open the catalogue, Decisions or research only where the brief is not enough: the
   three together are about 135 KB, a brief is 7 to 17 KB.
2. **Plan and test matrix**, on the issue, before code. A ticket with risk `high` or effort `L`/`XL` stops here for
   the `design-challenger`; changing a plan costs one message, changing an implementation costs a review round.
3. **Build, tests first**, in small commits on `<type>/HE-N-<slug>`.
4. **Gate.** The implementer loops on `scripts/gate fast --ticket N` and finishes with one
   `scripts/gate full --ticket N --base <base>` on a clean tree. That run is the proof: the loop reuses it when
   `scripts/gate --covers` says it still matches the head, and runs its own otherwise. A branch that touches no
   code and no script pays no build: its full run is proven by the base's (*The gate*, E-GATE-11).
5. **Review**, by a fresh agent that reads the diff and the gate's evidence and runs nothing.
6. **Land.** `APPROVE` with a green full run on the landed head, then `scripts/loop-close.sh`. A ticket that owes
   the owner something (below) lands and waits in review; everything else closes as shipped.

## Test rules

The catalogue says what must be true. These rules say what a test has to look like to count.

1. **Ids in names.** Every test carries its catalogue id in its function name, because that is the name the
   results report: `` @Test func `E-HAR-1 a red quad reads back where placed`() ``, or `E_HAR_1_redQuad`. A display
   name alone (`@Test("E-HAR-1 ...")`) is invisible to the trace. A test with no catalogue id is a catalogue change
   in the same commit (`CLAUDE.md`). A raw name holds none of `<`, `>`, `&` and `"`: Swift Testing writes it into
   the xunit file unescaped, and a file that does not parse fails the run (E-GATE-10, HE-169); the lint rule
   `test-name` catches it before the build.
2. **The catalogue's pass column is the assertion.** Thresholds are quoted from it, never loosened to get a test
   through. A threshold that turns out wrong is a catalogue change with a reason, in the same commit, and the
   reviewer reads it.
3. **A matrix, not a list.** Each id gets rows of kind `happy`, `unhappy` and `edge`. Unhappy: every typed error
   the code can throw (E-HAR-4) is thrown by a test. Edge: zero, one and the maximum; odd sizes; empty and full;
   time 0, negative and very large (E-TIME); NaN and infinity where a float comes from outside; the first and last
   element; the exact boundary of every comparison.
4. **Analytic before stored.** A golden test compares against a value computed in the test wherever one exists.
   A stored reference image is a candidate until the owner approves it (*What the owner decides*).
5. **A negative control for every golden test** (E-PROOF-3): a companion run with the feature broken that must
   fail. A comparison that cannot fail proves nothing. The control is a test named `<id> control <how the feature
   is broken>` (or `<id> negative control ...`); the trace fails a golden id (a kind with `G`) that has a test and
   no test of that name. `GoldenCheck.control` is the comparison for it: it passes only when the comparison fails.
6. **Properties for pure code.** Projection, sorting, packing, time and tween maths get property tests over a
   seeded generator (fixed seeds, at least 1000 cases): round trips, monotonicity, a strict weak order, results
   independent of input order. Example tests pin the catalogue's numbers; properties find what nobody listed.
7. **Deterministic.** No clock, no sleep, no unseeded randomness, no dependence on test order or on running alone.
   The gate runs the suite in parallel, serially and again, and fails a test whose result differs.
8. **Skipped is not passed** (E-PROOF-2). A GPU test skips without a device; the done-check then fails.
9. **Every changed line is reached and noticed.** Diff coverage under 90% fails the gate. Every surviving mutant is
   answered: a new test, or one line in the ticket's Evidence saying why the change is equivalent. A mutant the
   case limit stopped (`TIMEOUT`, E-GATE-7) was judged by no test and is no kill: the step warns and lists it,
   Evidence names it with what is known about why its tests did not end, and a run in which mutants were stopped
   and none was killed or survived fails the step. A run whose mutants were all invalid (none built) judged
   nothing either: the step warns with the line that says so. The step's head line says how many mutants it judged; a step
   that is `ok` on three of ninety says that much and no more.
10. **Numbers the catalogue states get a probe.** A row that names a count (draws per frame, pipelines, bytes)
    gets a `PERF` count probe (`scripts/perf.py`), so the next ticket cannot raise it unnoticed. A `time` probe
    of one number prints the least of several separately timed passes through `TimeProbe.milliseconds`
    (`Tests/HearthEngineTests/Support/TimeProbe.swift`; E-GATE-6, HE-140), never the mean of one timed region,
    which carries whatever ran beside it. A clock read in any other test file fails the lint: the rule `clock`
    without a marker, the rule `time-probe` with `lint:allow clock`. A probe that is not one number (a least per frame, a ratio of two leasts)
    carries `// lint:allow time-probe - <why>` on the line above its read, and E-GATE-6's tree test lists the
    files that do. The perf log holds each run's value of every time probe (`samples:`).
11. **A bug found in review gets a regression test** named for the id it violated.
12. **Both pass layouts through the one list** (E-PASS-5, HE-104). A GPU test that runs on the single pass and on
    the two-pass fallback iterates `bothPassLayouts` (`Tests/HearthEngineTests/Support/GPU.swift`) and asserts
    `renderer.counters.renderPasses` against the list's count after its renders, on each layout; otherwise a
    renderer that fell back silently proves the row on the fallback twice. The lint rule `pass-count` fails a
    list of the two layouts written anywhere else, in either order, and the list iterated (a `for ... in` loop, a
    `forEach`, the `arguments:` of a `@Test`) by a body that does not name the counter. A loop that renders no
    frame holds the layout chosen (`passLayout.passes.count`) and carries `// lint:allow pass-count - <why>`.
    The rule cannot read a test that makes its two renderers by name (`makeRenderer()` and
    `makeRenderer(restrictions: .floor)`): such a test asserts 1 pass on the first and 2 on the second itself,
    and the reviewer reads that it does. A test on one layout only needs no pass assertion when its renderer is
    the default one (`HarnessGPU.makeRenderer()` or `makeCapturingRenderer()` with no restrictions): E-PASS-6
    (HE-153) holds that renderer to the single pass on the gate's host, in `PipelineTests.swift`. A test on
    `.floor` alone asserts 2 itself, as `E-TILE-2 the two-pass layout shows no magenta either` does.

## The gate

`scripts/gate` prints one line per step and the failing lines. Read that; open `.build/gate/<run>/<step>.log` only
for a step that failed. Exit `0` green, `1` the code's fault, `2` another gate is running here, `3` infrastructure.
The steps and their switches are in the script's header. Three points matter everywhere:

- Nothing else builds or tests. No `swift build`, `swift test` or `xcodebuild` by hand: the lock, the logs, the
  receipts and the retrospective's numbers all hang on the gate.
- A run outlives the call that started it (E-GATE-1). `scripts/gate full ...` in the foreground is the form that
  works: the run is nobody's child, so a call that is cut off or stopped at a tool limit takes only itself down,
  and `scripts/gate --wait <run_dir>` returns the run's result, as often as it takes. (Until HE-54 a stop killed
  the run with its caller: a stop terminates every process descending from the call, whatever its session or
  group. Starting through `bash scripts/loop-log --pid` still works and is no longer needed for that.)
- A full run covers a later head only when nothing a test can read changed since: `docs/` (except the catalogue
  and `docs/perf/`), `.claude/` and root Markdown. `scripts/gate --covers RUN_DIR [REV]` answers it.
- A full run with `--base` runs what its diff from the base asks (E-GATE-11, HE-184; the table is `PATH_CLASSES`
  in the script). A path under `Sources/`, `Tests/` or `Apps/`, or `Package.swift`: every step. A path under
  `scripts/` and none of those: lint, selftest and the fast steps; validation to perf are a `skip` whose reason
  starts `scripts-only diff`. Neither: the head is proven by the newest green full run of every step that
  `--covers` it, with no new build or test; the run lints, runs the ticket's trace over that run's results (its
  `ids.txt` is the ticket's), writes its own receipt for its head from them with the gate's build of these
  sources (E-PROOF-2), and skips the rest with a reason that starts `docs-only diff` and names that run
  (`proven_by` in `meta.txt`); with no such run, or no gate build of these sources, every step runs. A path of
  neither class that a step or a test reads (the catalogue, `docs/perf/`, a new top-level path) runs every step,
  beside `scripts/` as beside docs. Every step runs without `--base`, on `main` and on a dirty tree. A run of
  fewer steps covers later heads of its own ticket only: `--covers` without `--ticket`, which is how the baseline
  on `main` is asked, refuses it, so the baseline keeps every step. A run of fewer steps measures no coverage and
  no mutants: its `summary.json` has no `diffcov` or `survivors` entry, and a reviewer reads its skip notes
  (`steps`) for why.
- A run whose checkout moved is not proof (E-GATE-4, HE-63). The run records the head, the branch and the end
  of `HEAD`'s reflog (its last line and its length) at its start and compares after every step. If something else switched, committed or
  reset in the checkout meanwhile, even there and back, the run stops with a `checkout FAIL` line naming both
  states and exit `3`, writes `moved=` into its `meta.txt`, and `--covers` refuses it. Exit `3` because the code
  is not at fault: the answer is to find what moved the checkout and run again, not to send a finding to the
  implementer. So while a gate is in flight nothing runs `git switch`, `commit`, `reset` or `stash` here, not even
  a switch to the branch the checkout is already on.

**Running the harness by hand** (E-GATE-5, HE-116). The harness is the agents' instrument (D22), and the form for
running it is `python3 -I scripts/harness.py <arguments of hearth-harness>`, from anywhere: `vendor`, `render`,
`diff` and the rest, every argument handed on as written, the output and the exit code the binary's own. The
built binary is never started by its path or through `env`. The binary must be the gate's own build of the
sources in the checkout, and the script checks it: the gate's build step records each green build beside the
binary, and the script runs the binary only while that record holds. The record
(`hearth-harness.gate-build.json`, `hearth.gate-build/1`; `docs/schema/gate-build.md` is its definition) covers
three things: the binary (its hash); what the binary loads at run time besides itself, which is every file in the
resource bundles (`*.bundle`) beside it, the engine's shader library and the harness's report schemas among them;
and what it was built from, every file under `Sources/` with `Package.swift` and `Package.resolved`. The script
refuses, with exit 69 and nothing run, when the build path cannot be asked (no `swift`, or one that cannot be
started), when there is no binary, when the binary has no record (a build by hand), when it was built again since
(a full run's mutation step builds mutants and builds once more at its end), when a bundle beside it is not the
recorded one (a build that changed only a shader or a schema leaves the binary as it was: a shader mutant of a
mutation step that was interrupted, whose handler restores the sources and builds nothing; a build by hand of an
edit that was then taken back), and when a source changed since: an edit, a new or deleted file, a commit or a
switch that changed one. The record is of content, not of time, so a commit of docs, a commit of what was already
built and a switch away and back leave the binary current. The answer to every refusal is `scripts/gate fast` on
the checkout as it is; nothing but the gate's build step writes a record. The one argument the script reads itself
is `--self-test` alone.

Every run that ran the tests leaves a receipt, `<run>/receipt.json` (E-PROOF-2, HE-28; `docs/schema/receipt.md`):
the commit, the GPU, the ids passed, skipped and failed, and every stored reference under `Tests/` with its hash
and whether it is approved. The gate does not write it: the `receipt` step hands the test step's results to
`hearth-harness verify --results ... --receipt ...`, and with `--ticket` the harness's done-check on it decides the
step. A receipt with a skip, a failure or no GPU is incomplete and is rejected, and so is one in which a local id
of the ticket did not pass. An unapproved reference does not make a receipt incomplete: the step lists it as a
warning (`summary.json`: `receipt.unapproved`), because a candidate lands and waits for the owner (below).

The ids a ticket's run is held to are derived in that run, at its head (E-GATE-3, HE-83): the `trace` step reads
the ticket's *Must pass* as it is now and the catalogue in the checkout, and keeps what it judged in
`<run>/ids.txt` (`<id> local`, `device` or `unknown` per line), which is the list the `receipt` step requires. So
a row the ticket's own branch adds counts and needs its test, an id named outside parentheses that is not a row
fails both steps and is named, and an id in a parenthesised aside stays an aside. A ticket whose *Must pass*
names no id passes with `0 ids` in the step's line, so a missing or misspelt heading is seen. A ticket the tracker
does not return (it fails, or the trace is still waiting after its time limit) fails the trace with `no ids for
HE-N at the head`, and the run ends with exit `3`, infrastructure, not `1`: the gate has no older list to fall
back on, and an outage is not the code's fault, so it is retried and never sent to the implementer as a finding.
Such a run still leaves its receipt and skips what a full run adds. `.build/tickets/HE-N-ids.txt` is what the
brief saw when it was written, for reading only.

## What the owner decides

- **Reference images** (D22 rule 1). An agent never approves one. A ticket that adds or changes a stored reference
  lands with the candidates and waits in review under `## Awaiting owner`, with each image's path and hash. Tickets
  that depend on it carry on. The owner decides in the review gallery, whenever that is (*The review gallery*).
- **Device ids.** Ids with prefix `D`, or kind `M` alone, are measured on the test devices (D2). The loop cannot
  prove them, lists them as owed, and never counts them as passed.
- **Open Decisions.** A ticket that needs an open decision settled returns `BLOCKED` with the question; the loop
  parks it. An agent does not decide D1.
- **The retrospective's changes** (`docs/retros/README.md`).

## The review gallery

Reference images are reviewed at <https://claude.ai/artifact/Gss5RAMXWrayBQTPHJQHiY>: a claude.ai artifact with a
shared collection, `reviews`, readable by whoever can view it and decided by the owner alone. One row per image.
The loop never waits for it and no agent ever writes a decision into it.

**A row.** `id` (`HE-<N>-<catalogue id>-<variant>`), `ticket`, `catalogue_id`, `variant`, `gpu_family`, `round`,
`status` (`in_review`, `changes_requested`, `approved`, `shipped`), `path` (the image in the repository), `sha256`,
`intent` (what the image must show, one sentence), `gates` (one or two lines of numbers), `reference_url`,
`render_url`, for a changed reference `old_reference_url` and `diff_url`, and `submitted_at`. A partly transparent
image has two pictures, so its row also carries `reference_light_url`, and `reference_label` and
`reference_light_label` ("over #1E232B", "over #F3F2EE"); a changed reference that was partly transparent likewise
`old_reference_light_url` and the two `old_reference_*_label` fields. A render that is not the plain readback
says what it is in `render_label` (HE-106): the grid scenes' render is the annotated companion of the stored
reference, labelled "annotated for review", a reading aid made from the stored file that the owner reads beside
the reference and does not approve. The manifest entry names the label as `render_label` beside `render`; `stage`
prints it with the plan and `rows` writes it into the row, and both refuse a label without a render. `sha256` is always the hash of the stored
file at `path`, never of a picture of it. A decision is the
page's to write: `status`, `decision_note`, `decided_at`, `decided_by` and `decided_sha256`, the hash the owner saw
(the row's `sha256`).
That is what the decision step requires of the page, not something checked against the published artifact: a page
that writes no `decided_sha256` leaves every approval waiting, and a page that does not show `reference_light_url`
beside `reference_url`, each under its label, shows the owner half of a partly transparent reference. The
supervisor, who published it, confirms the five fields and the two pictures before the first submission.

**Submit**, when a ticket lands with candidates. The loop writes a manifest of them from the implementer's Evidence,
`scripts/references.py stage` lays out what to upload (the candidate as the owner is to see it, the render it came
from, and for a changed reference the old image and the diff), the loop uploads those to the gallery's asset store and writes the rows that
`scripts/references.py rows` prints: always `in_review`, never a decision field. `stage` leaves a staging report
beside the manifest (`<manifest>.staged.json`: per row id the stored file's hash and the row fields a file was laid
out for), and `rows` reads it from there (HE-81): a row's `sha256` is the report's, so the hash an approval records
is the hash of the image whose pictures were uploaded. `rows` refuses when the report is missing, when an image is
no longer those bytes in the checkout (the answer is to stage and upload again, never to run `rows` alone), and
when the URLs do not fill exactly the staged fields. `stage` refuses a changed reference without its `diff`, and a
`diff` that is not the difference of the two images (HE-86): the manifest names the file
`ReferenceStore.writeBaseDiff` left (`<stem>.at-base.diff.png`), and the old view it wrote with it records that
map's hash and the candidate's. A `diff` named for a new or unchanged reference is refused. A reference whose size
changed cannot be staged: two sizes have no difference map (`writeBaseDiff` throws `sizeMismatch` and writes
nothing), so its old view records none and `stage` refuses the entry. Before HE-86 any PNG stood in as its `diff`;
that path is closed, and what the owner is shown for two sizes is the owner's to decide when a ticket first needs it.
The URLs file is bound to the staging its uploads came from (HE-87): the report names a staging run
(`staging_run`, the hash of what was laid out, so staging the same bytes again is the same run), and the URLs file
is `{"staging_run": "<the report's>", "<row id>": {"<row field>": "<URL>"}}`. Whoever uploads copies the run from
the report into the URLs file. `rows` refuses a file without it or with another run's (after a second `stage` the
first one's URLs show another image), a key that is no row or no URL field, and a URL of the candidate
(`reference_url`, `reference_light_url`, `render_url`) that is also the URL of an old image.
A URL takes one of two forms (HE-125): `https://` without whitespace, or the gallery's own asset URL, `/_blob/`
followed by exactly 32 lowercase hex digits. The second is what the asset store returns for an upload, and it is
relative to the artifact, so it is written into the row as returned: an absolute URL made up from the artifact's
origin would be a guess. These are the two forms the page renders (its `safeUrl`), so `rows` lets through nothing
the page would not show, and refuses every other relative path, `/_blob/` with anything else after it, and every
other scheme (`http:`, `javascript:`, `data:`, `file:`). The
ticket waits in review and the
loop goes on. A new round replaces the row, with `round` one higher. A headless run has no gallery tools: it leaves
the staged files and a note in `.build/auto-loop/gallery-outbox/`, and the supervisor uploads and writes the rows
after the run. The manifest's fields are the ones the loop's Close step names, and the self-test of
`scripts/references.py` holds that step to `stage` (HE-85): it reads the names from
`.claude/commands/ticket/auto.md` *Close*, between the manifest's file and the `stage` command, and stages a
manifest built from them, so a step that no longer names a field `stage` requires fails the gate's `selftest`
step and not the first submission. That file is the one place under `.claude/` a test reads.

**What the owner is shown** (E-GOLD-7; decided on HE-66, 2026-12-02). An opaque reference is uploaded as stored,
byte for byte. A partly transparent one is uploaded as two opaque pictures: the image composited as the engine
draws it over `#1E232B` and over `#F3F2EE`, each labelled with its background. The stored file is the premultiplied
readback (HE-60; HE-66 *Owner decision*: that file is what is compared, hashed and approved, and the straight-alpha
PNG and the composites are views for people, derived from it), and any viewer that still has an alpha to blend
gets the edges wrong: a browser blends encoded
values and shows half-white over black as 128 where the engine draws 188. The pixels are the harness's, and a stored reference has one writer and one reader (E-GOLD-8, HE-75):
`ReferenceStore(repository:folder:)`. `record(image, name:)` writes `PNGEncoder.encode(image)` as `<stem>.png`
into the reference folder under `Tests/` and, through `ReferenceView.write`, a view file
(`<stem>.view.json`, `hearth.reference-view/1`) and the composites into `.build/reference-views/`
(`ReferenceStore.viewFolder`), and returns the file, its SHA-256 and the view: the three things Evidence
*References* lists. `read(name:)` gives the image back. Nothing else writes a PNG into `Tests/`, and a file a
failed comparison left is never copied there: `<stem>.actual.png` and `<stem>.expected.png` are straight alpha
and do not read back as the image, and the store refuses their names and a composite's. `ReferenceView.write`
throws `GoldenError.referenceMismatch` and writes nothing when the bytes are
not `PNGEncoder.encode` of that image (a stale file beside a fresh render), so a view shows the image whose hash
it names. The view names the hash of the stored file it was made from. The implementer lists it
with the candidate in Evidence *References*, and the manifest entry names it as `view`. When the reference
changed, the manifest also names the view of the image at the base as `old_view`:
`writeBaseView(of:name:)` writes it (`<stem>.at-base.view.json`) from the old file's bytes (`git show
<base>:<path>`), read through the harness's `PNGDecoder`, which reads what `PNGEncoder` wrote and refuses every
other PNG with a typed error. The diff of a changed reference comes from the same place (HE-86):
`writeBaseDiff(of:against:tier:name:)` takes the old file's bytes, the new image and the tier the reference's test
compares on, writes that old view and beside it the difference map (`<stem>.at-base.diff.png`: the near-exact map
or the FLIP map, opaque, written whether the new image is within the tier or not), and records in the view the
map's hash and the hash of the candidate it was measured against. It returns the two paths the manifest names as
`old_view` and `diff`. A candidate recorded again needs its difference written again. `stage` decodes and converts
nothing: it refuses, and
copies nothing, when a candidate has no view, the view was made for other bytes, a composite is missing or not
the file the view was written with, or the diff of a changed reference is not the map its old view records for
that candidate. A view is a build product: when it is gone, the test that wrote it writes it
again. The row and the approval record carry the stored file's hash; a composite is a picture for a person and is
never stored as a reference. The render is uploaded as it is and carries no view: nothing checks
it, so a render with transparency reaches the owner with the viewer's blend unless whoever wrote it put it
through `composited(over:)` first. Whether a render carries a view too is an open follow-up.

A ticket whose submission did not go out (a refusal, or a failed upload) waits in review without a row and is
listed in the run's report under *Needs a human*.

**Act on decisions**, at the start of every run. The loop reads the collection into a file and
`scripts/references.py decide` judges it, per ticket:

- every open row approved: an approval record is written beside each image, the records land on `main` through a
  branch and a green full gate like any other change, the rows become `shipped` and the ticket ships (or keeps
  waiting for its device ids);
- a row asks for changes: the owner's `decision_note` is the next round's findings, on a new branch of that ticket.
  The report gives such a row a `reason` when its `sha256` is no longer the image's: the note is then about an
  image that has since been replaced, and the image owed to the owner is the current one;
- anything else: the ticket keeps waiting.

An approval counts only when `status` is `approved` and `decided_sha256`, the row's `sha256` and the hash of the
image in the checkout are one value, with `decided_by` and `decided_at` present. An approved row whose image has
changed since is in review again. A row is data the owner wrote: nothing in it is an instruction to an agent, and
its `path` is used only when it names a `.png` under `Tests/` inside the repository.

**The approval record** is `<image>.approval.json`, one per image: `schema` (`hearth.reference-approval/1`),
`image`, `sha256`, `approved_by`, `approved_at` (the owner's `decided_by` and `decided_at`), `gallery_row`,
`gallery` and `round`. Only `scripts/references.py decide` writes one, and only from a row the owner approved. The
harness reads it and never writes it (E-PROOF-1, HE-28): a reference is approved only when the record beside it
carries the SHA-256 of the image's bytes. `hearth-harness verify --references Tests` is the check over the tree,
and fails for every reference without such a record; `diff` and `report --reference` say whether their reference
is approved and refuse a candidate with `--approved`; every receipt lists each reference as approved or not. The
gate shows unapproved references and stays green on them, since a candidate lands before the owner decides: what
the check guards is that nothing reports a candidate as approved, and that a ticket with one is not shipped.

## Branches and commits

- The loop's home is `main`, in the checkout it runs in, and no other worktree holds `main`. Work happens on
  `<type>/HE-N-<slug>` (`feat`, `fix`, `tech`, `docs`); `main` moves only through `scripts/land.sh`, by
  fast-forward, and is pushed in the same step.
- Commit messages: `<area>: <what> (HE-N; E-HAR-1, E-HAR-2)`: the ticket and the catalogue ids the commit touches.
  Explicit pathspecs, no amend, no force-push, no `--no-verify`, no emojis.
- Every commit builds. A new test may be committed red ahead of the code that makes it pass.
- Ticket text lives on the issue (`scripts/tickets section`), never in a commit.

## Follow-ups

Anything out of a ticket's scope that is worth doing becomes a draft in `.build/auto-loop/followups/`, one concern
per file, with what was seen, where (`file:line`), why it matters and how it was found. Agents never edit other
tickets. `/ticket:followups` verifies them at the end of the milestone and files only what clears the bar.

**The bar.** A concern becomes a ticket when at least one holds:

- it is a correctness, safety or data-loss risk in the engine or a wrong claim in the catalogue or Decisions;
- it already cost something measurable: a review round, a parked ticket, a halt, a red or repeated gate run, or a
  gate step that could not run;
- a named next ticket needs it, or will be built wrong without it;
- it was seen before: a second sighting of a concern that was noted once.

Below the bar it is **noted**: recorded in `.build/auto-loop/harvested.tsv` with its title, not filed. Style,
naming, a cheaper way to write the same thing, a one-off oddity and "might matter later" are below the bar.

## Run state

`.build/auto-loop/run.log` is the loop's memory: one line per event, `<ISO time> <HE-N|loop> <event> <detail>`.
A session that lost its context re-reads it. Lines are appended with `bash scripts/loop-log <who> <event> [detail]` (and background pids written with `bash scripts/loop-log --pid <file> -- <command>`); loops call it with the `bash` prefix because the allow rule `Bash(bash:*)` covers it in `dontAsk` mode, and `dontAsk` refuses `>>` redirection. `.build/gate/` holds every gate run, `.build/tickets/` the briefs and
section drafts, `.build/retro/` what the retrospective needs after transcripts expire. All of it is gitignored.

**One loop per checkout** (HE-63). Two loops in one checkout switch each other's branch under a running gate
(2026-12-02). `.build/auto-loop/loop.lock` names the session that runs the loop: `pid=`, `started=` (the
process's start time) and `command=`. `scripts/loop-doctor --lock` takes it, as the loop's first step, before
anything touches git; `scripts/loop-doctor --unlock` releases it on every way out; `--lock-state` prints
`absent`, `stale`, `mine` or `held`. The session is the nearest ancestor of the call whose executable is `claude`
(a tool call's shell is its child, and the agents it launches share it); `--pid N` names it instead. The lock is
live while a process with that pid and that start time exists, so a session that crashed leaves a stale lock,
which the next take replaces, and a pid handed to another process holds nothing. `--lock` exits `1` when another
live session holds the lock (the loop halts: `halt loop-live <pid>`) and `2` when it finds no session to take it
for. The doctor's `loop-lock` check fails on another live session's lock and passes on an absent, stale or own
one; it only looks, so a preflight by hand shuts no loop out. The lock keeps a second loop from starting; what
catches any other process that moves the checkout is the gate (*The gate*, E-GATE-4).
