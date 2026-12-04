# Retro engine-02

Report only (written by `/ticket:auto --unattended` on 2026-12-04). The milestone is finished: 14 tickets shipped,
none parked, none waiting for the owner. The numbers cover the whole span, 2026-12-03T04:25Z to 2026-12-04T01:56Z:
3 loop sessions, 55 agents, every one with its transcript, no ticket shipped without a record. Two leads went to
transcript-reading agents; one of them was refused its extractor and the loop session ran a numbers-only extraction
(cache writes per call) itself. Run `/milestone:retro engine-02` to discuss and apply.

## Numbers

| | engine-02 | engine-01 |
|---|---|---|
| Tickets worked | 14: 14 shipped. Parked on the way and resumed: HE-22, HE-27, HE-52 | 13: 9 shipped, 3 parked, 1 blocked |
| Review rounds to approval | 1 round: 7 (HE-22, HE-52, HE-61, HE-72, HE-82, HE-87, HE-90). 2 rounds: 7 (HE-4, HE-5, HE-6, HE-27, HE-28, HE-43, HE-83) | 1 round: 3. 2 rounds: 5. 3 rounds: 1 |
| Cost, `tok_eq` | 72.3 M: agents 68.2 M (94%), orchestrator 3.8 M (5%), overhead 0.2 M | 37.4 M: agents 33.2 M (89%), orchestrator 2.9 M (8%), overhead 1.1 M |
| Agent cost per shipped ticket | 4.7 M mean; HE-27 17.9 M and HE-6 9.3 M are 41% of all ticket agent cost | 3.7 M mean; HE-3 and HE-2 were 54% |
| Implementers | 25, 59.7 M; median 0.98 M, largest 14.1 M (HE-27, peak context 639 k, one turn, 178 min) | 25, 26.3 M; median 0.46 M, largest 8.7 M (392 k) |
| Reviewers | 21, 5.8 M; median 0.18 M, largest 0.76 M (HE-27) | 19, 4.9 M; median 0.18 M, largest 1.1 M |
| Other agents | followup-filer 5 (0.97 M), engine-auditor 1 (0.89 M), design-challenger 2 (0.52 M, both OBJECT), harvest 1 (0.37 M) | filer 12 (0.95 M), challenger 3 (0.60 M), auditor 1 (0.52 M) |
| Full gate, wall | 25 runs, 12.2 h. Last code ticket (HE-72): 2489 s: mutation 930, tsan 735, validation 300, test 136. Over all full runs: tsan 14,372 s (33%), mutation 11,797 s in 15 runs (27%) | 1301 s on the last code ticket: tsan 495, mutation 410, validation 157 |
| Fast gate | 74 runs, 2.2 h, 46 red (tests first) | not recorded |
| Surviving mutants, diff coverage | 3 full runs with 1 survivor each (HE-4, HE-27, HE-61), all answered; 100% diff coverage on every ticket run; 1 red full run (HE-27, step diffcov) | 0 open survivors, 100% on the last three |
| Flaky | 0 across 25 full runs (`repeat` step); 1 sighting in a fast run (E-MEM-2 footprint on HE-6, now HE-99) | 2 sightings |
| Tool errors in agents | implementer 19, reviewer 11, filer 1; 7 `denied` lines in `run.log` | implementer 16, filer 5, reviewer 3, auditor 2, challenger 1 |
| Loop runs | 3 windows, 21.5 h, no halt | 15 windows, 22.1 h; 5 of 8 on the last day halted or blocked |

Reading limit: the retro's own two reading agents ran after the extraction and are not in these numbers.

## Last retro's actions

The engine-01 report was written report-only and its *Decisions* table is still empty, so no action is marked
applied. The metrics it named, read anyway:

| engine-01 finding | Metric | engine-02 |
|---|---|---|
| F1 owner-only tickets are eligible | parked tickets that were never claimable | 1: HE-52 (an open question, parked before a claim, 0.56 M in all). HE-27 parked mid-review on a `Needs owner`. Both were answered by the supervisor under the grant of 2026-12-02 and shipped. Cannot tell whether the proposed skip would have been right for HE-52: the answer came within hours |
| F2 two loops in one checkout (HE-63) | full runs whose head does not match the tree | none seen; no second loop ran. Cannot tell whether the lock exists |
| F3 review findings live only in the session (HE-64) | review rounds on resumed tickets | HE-27 was resumed after its park and took 2 rounds. Findings were still written to disk only at *Close*; nothing was lost because no session ended mid-fix |
| F4 two implementers cost a third of the milestone | largest implementer under 1.5 M and 200 k | did not work: 14.1 M and 639 k (HE-27); six implementers above 4 M. All ran in one turn, so `SendMessage` was not the cause this time: see F1 |
| F5 dontAsk refusals (HE-65) | loop runs ended by `halt permission-denied`; `denied` lines per run | 0 halts (3 before); 7 `denied` lines; one park (HE-22, a grep with a backtick, filed as HE-93) |

## Keep

- **One fresh foreground agent per step.** 55 agents, each one turn; no agent was continued, no session ended with
  an agent mid-work, and the orchestrator's peak context stayed under 180 k with no compaction in any of the three
  sessions.
- **`gate --covers`.** The loop session started three full runs of its own in the whole milestone (the baselines);
  every review round reused the implementer's run, including two fix rounds whose head moved by docs only.
- **Parking one ticket and carrying on.** HE-22, HE-27 and HE-52 were parked for their own reasons and the runs went
  on; all three shipped on the next run after the supervisor's answer. No run halted.
- **The reviewer finds what the gate cannot.** Every round-1 `CHANGES_REQUESTED` carried exactly one major and none
  was on minors alone. Two of the seven were real defects no test reached (HE-5 a finite value narrowed to an infinite
  vertex, HE-83 a tracker outage reported as the code's fault).
- **The supervisor's answers in the launch prompt.** This run's five tickets needed no question back: the decisions
  (HE-90's wording, what a non-blocking `Needs owner` means) arrived with the command.

## Findings

### F1: a ten-minute wait on the gate rewrites the agent's whole context to the cache (process)

**Evidence.** Over all 55 agents, 16.8 M of 25.2 M cache-write tokens fall in 65 calls that follow a gap of more
than five minutes since the agent's previous call. At 1.25 that is 21.1 M `tok_eq`, 29% of the milestone. The HE-27
implementer made nine such calls, each after a gap of 602 to 608 s, each with a cache read of 0 and a cache write of
590 k to 622 k (its whole context): 5.48 M of its 6.10 M cache-write tokens. The same shows on HE-28 (4 calls,
1.85 M of 2.32 M), HE-22 (3, 1.43 M of 1.90 M) and HE-6 (3, 1.35 M of 1.81 M). Every implementer of the last run
reported "the first wait was stopped at its time limit".

**Cause.** `.claude/agents/ticket-implementer.md` line 50 tells the agent to wait for a full run in one foreground
call with `timeout: 600000` and warns that a polling call "re-reads your whole context". A re-read is a cache read at
0.1; a call that blocks past the cache's five minutes costs a full write at 1.25 instead, twelve times as much. A
full run takes 23 to 41 minutes, so every run costs two to four rewrites of a context that by then holds 300 k to
600 k. `auto.md` *Gate runs* step 3 gives the loop session the same instruction; its context is smaller (about
100 k) and its loss small.

**Change.** `.claude/agents/ticket-implementer.md` line 50 (the owner's session, the file is under `.claude/`):

```diff
-One foreground Bash call per run, `timeout: 600000`, output through `| tail -40`. Never `run_in_background`, never a `sleep` or polling loop, never `tail` on a log in flight: each such call re-reads your whole context. If the call is cut off at ten minutes the run carries on: `scripts/gate --wait <run_dir> 2>&1 | tail -40`, foreground, again if needed.
+One foreground Bash call per fast run, output through `| tail -40`. A call that blocks for more than five minutes lets the prompt cache expire, and the next call writes your whole context again at full price. So a full run is waited for with `scripts/gate --wait <run_dir> 2>&1 | tail -40`, `timeout: 240000`, repeated until its `gate: exit` line, with nothing between the waits. Never `run_in_background`, never `tail` on a log in flight.
```

and the same number in `.claude/commands/ticket/auto.md` *Gate runs* step 3 (`timeout: 600000` becomes `240000`).
It replaces the sentence it corrects. Not checked: whether a call cut off at 240 s is ended or moved to the
background by the harness in every mode (in this run a cut-off wait was moved, then stopped ten minutes later, and
the gate was unaffected), and whether the five-minute lifetime is a setting that could be raised for agents instead.

**Metric.** Cache-write tokens in calls after a gap over five minutes: 16.8 M in engine-02, under 2 M wanted.
Largest implementer: 14.1 M, under 5 M wanted.

### F2: half the tickets come back from round 1, and the commonest finding is prose that does not match the build (process)

**Evidence.** 7 of 14 tickets needed a second round (6 of 9 in engine-01). Each cost a fix agent, a second review
and, on five of them, a second full run of 23 to 35 minutes. The seven majors: a doc or record that did not match
what was built (HE-27 a catalogue row, HE-43 a Decisions rule), a test that could not fail or a missing probe (HE-6,
HE-28), a defect no test reached (HE-5, HE-83), a per-frame allocation (HE-4). Counting the minors, a mismatch
between prose and build (`docs/Architecture.md`, a Decisions entry, a catalogue row, a doc comment, the ticket's own
Plan or Evidence) was a finding on 7 of the 7 tickets. The harvest found the same pattern in the open minors of
HE-72, HE-82 and HE-83.

**Cause.** `.claude/agents/ticket-implementer.md` step 6 has the implementer read its diff for code paths only
(`guard`, `if`, `switch`, thrown error, clamp, boundary) and ends "This is the commonest reason a ticket comes
back", which was true of 2 of 7 majors here. Step 5 says to update Architecture in the commit that changes what it
describes; nothing asks whether an older sentence now contradicts the code, and nothing names Decisions, catalogue
rows or the ticket's sections.

**Change.** `.claude/agents/ticket-implementer.md` step 6, the last sentence (the owner's session):

```diff
-This is the commonest reason a ticket comes back.
+Then read it once more for claims: every sentence of `docs/Architecture.md`, `docs/Decisions.md`, a catalogue row, a doc comment and your own Plan, Test matrix and Evidence that the diff touches or now contradicts says what the code does as built; each number a row states has its PERF probe; each arithmetic on a public value that can narrow or overflow has a test at the edge.
```

**Metric.** Share of tickets with a second round: 50% in engine-02, under a third wanted. Round-1 findings of the
prose class per ticket.

### F3: a mutation step that runs a handful of its mutants reports `ok` (process, open as HE-38)

**Evidence.** The step took 703 to 930 s in each of 15 full runs, 3.3 h in all, 27% of full-gate time. It ran 7 of
76 mutants on HE-4, 8 of 98 on HE-5, 9 of 247 on HE-6, 4 of 24 on HE-28 and 5 of 9 on HE-72, and reported `ok` each
time. On HE-28 the round-1 major was an unpinned side of a comparison among the mutants that did not run; the
reviewer found it by reading. On HE-72 the reviewer judged the four unrun mutants by hand.

**Cause.** The step's time budget binds long before the mutant list ends, and its result does not distinguish
"none survived" from "few ran". The implementer's step 7 acts only on `SURVIVED`.

**Change.** None new from the retro: HE-38 is open and this milestone's five sightings were folded into it today,
with the proposal that the pass names mutants run against planned. The owner decides whether HE-38 moves ahead of
engine-03. This loosens nothing.

**Metric.** Mutants run over mutants possible per full run: 4% to 56% in engine-02.

### F4: docs-only tickets pay a full gate run (process)

**Evidence.** HE-52 (1342 s), HE-43 (1769 s) and HE-90 (1615 s) changed only files under `docs/` and each ran the
full gate on its branch: 79 minutes of wall time on code the base's own full run had already proven. `scripts/gate
--covers` already knows the case: after HE-43's fix it answered "covered: 2 docs-only path(s) changed since" and no
second run was needed. In engine-01 the same was noted below the bar (HE-55, two full runs for a one-line catalogue
change), so this is a repeat.

**Cause.** The implementer's proof step asks for a full run on the branch head whatever the diff holds; `--covers`
is used only by the loop, after the fact.

**Change.** `.claude/agents/ticket-implementer.md`, the proof step (the owner's session), one sentence in place of
the unconditional run: "If `git diff --name-only <base>..HEAD` lists only paths under `docs/`, the proof is
`scripts/gate --covers <the newest full run on the base> HEAD --ticket N`; start a full run only when it does not
cover." Not checked: whether `--covers` with `--ticket N` accepts a run made without that ticket (the done-check
may need the ticket's ids in the run); if it does not, the change belongs in `scripts/gate` and is a ticket.

**Metric.** Full runs on a head that differs from a proven one by docs only: 3 in engine-02, 0 wanted.

### F5: the thread-sanitizer step is a third of every full run and has reported nothing in two milestones (process)

**Evidence.** Promoted from engine-01's *Below the bar*. 25 full runs, 364 to 751 s each, 14,372 s (4.0 h), 33% of
full-gate time; 0 report lines in every run of engine-01 and engine-02; 6 child-process tests left out (HE-48).
Seven of the runs were on diffs that changed no Swift source (HE-52, HE-43, HE-90, HE-83 twice, HE-87, and HE-82,
which changed tests only).

**Cause.** `scripts/gate full` runs every step on every diff.

**Change.** Not a proposal to remove it: what the step caught in this milestone is nothing, and what would catch a
data race instead is nothing. The narrow change the evidence supports is to skip it when the diff from `--base`
holds no path under `Sources/` or `Tests/`, with the baseline run on `main` keeping it. That is an edit of
`scripts/gate` with a catalogue row (E-GATE), so it is a ticket, not a retro edit. The evidence for anything wider
is thin; recommended: file the narrow ticket or drop.

**Metric.** Seconds of `tsan` on diffs without Swift changes: about 4,200 s in engine-02.

## Below the bar

- Over the bar, cut by the cap: a refused read-only grep parked HE-22 for a run (a backtick in the pattern). Filed
  today as HE-93; the engine-01 F5 diff for the permission paragraph is still unapplied.
- Over the bar, cut by the cap: HE-52 and HE-27 parked on questions the supervisor then answered within hours
  (engine-01 F1, repeat). With the grant of 2026-12-02 the cheaper fix is the supervisor's answer on the ticket
  before the run, as happened on the third run; `docs/process/README.md` still says such a ticket returns BLOCKED
  (HE-95).
- What fills an implementer's context to 330 k to 640 k was not measured: the reading agent's extractor was refused.
  The extractor saw `SceneFileTests.swift` read whole up to 6 times in one agent, `FramePlan.swift` 5 times and
  `docs/Architecture.md` 3 to 4 times; line 21 of the implementer makes Architecture a whole read on every run.
- The reviewer and the auditor still cannot write files (HE-65): this run the loop session wrote the audit report,
  three audit drafts and one reviewer draft from their returned text.
- A `loop-log` detail with a semicolon and parentheses was refused once in the loop session (second sighting; the
  first was parentheses in engine-01).
- The `validation` step took 173 s to 536 s on unchanged code across full runs, three times apart; not looked into.
- The loop session logs `shipped` after `scripts/loop-close.sh` has logged it, so the line appears twice for the
  tickets of the second run.
- 30 of the orchestrator's 33 tool errors in the extractor's list are `ls` existence checks (`STOP`,
  `HE-N-awaiting.md`) that are meant to miss; they hide the three real ones.
- The retro command has its reading agents use `sed -n ... | cut`, a pipe dontAsk refuses; a one-line Python
  extractor works until it grows long.
- Checked from engine-01's list and not repeated: the filer now writes a body for its `fold` lines; no run was logged
  twice. Not checked: whether follow-up tickets filed into a milestone appear in its queue (none was filed into
  engine-02), and `scripts/tickets show` without comments (HE-53).

## Decisions

| Finding | Decision |
|---|---|
| F1 | |
| F2 | |
| F3 | |
| F4 | |
| F5 | |
