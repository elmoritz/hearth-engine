# Retro engine-01

Report only (written by `/ticket:auto --unattended` on 2026-12-02). The milestone is not finished: 9 tickets
shipped, 4 are parked (HE-50, HE-35, HE-59, HE-55) and HE-49 waits on HE-35. The numbers cover the whole span,
2026-11-25 to 2026-12-02: 17 sessions, 60 agents, 29 of them known only from the hook's record (their transcripts
are gone), no ticket shipped without a record. No lead was sent to a transcript-reading agent: every finding below
rests on the metrics, `run.log` and the tickets. Run `/milestone:retro engine-01` to discuss and apply.

## Numbers

First retro: there is no previous milestone to set beside it.

| | engine-01 |
|---|---|
| Tickets worked | 13: 9 shipped, 3 parked by the loop, 1 blocked (HE-35, parked by the supervisor) |
| Review rounds to approval | 1 round: HE-36, HE-47, HE-60. 2 rounds: HE-1, HE-2, HE-3, HE-9, HE-21. 3 rounds: HE-54 |
| Cost, `tok_eq` | 37.4 M: agents 33.2 M (89%), orchestrator 2.9 M (8%), overhead 1.1 M (3%), attended 0.1 M |
| Agent cost per shipped ticket | 3.7 M mean; HE-3 9.6 M and HE-2 8.3 M are 54% of all agent cost |
| Implementers | 25, 26.3 M; median 0.46 M, largest 8.7 M (HE-3, peak context 392 k, 141 min) |
| Reviewers | 19, 4.9 M; median 0.18 M, largest 1.1 M (HE-2) |
| Other agents | followup-filer 12 (0.95 M), design-challenger 3 (0.60 M, all three OBJECT), engine-auditor 1 (0.52 M) |
| Full gate, wall | 1301 s on the last code ticket (HE-60): tsan 495, mutation 410, validation 157, test 78, repeat 78, perf 66, ios 4 |
| Surviving mutants, diff coverage | 0 open survivors and 100% on the last three full runs (HE-54 and HE-55 had no mutable line) |
| Flaky | 2 sightings: `E-TEX-11 100 replaces leave the footprint at baseline` (HE-54, filed as HE-62; also 1 in 7 on HE-2) and the perf probe `loop.jump-frame-ratio` (HE-55, noted) |
| Tool errors in agents | implementer 16, filer 5, reviewer 3, auditor 2, challenger 1; most are dontAsk refusals |
| Loop runs | 15 windows, 22.1 h; 5 of the 8 windows on 2026-12-02 ended in a halt or a block within 30 minutes |

Reading limits: the two runs of 2026-11-25 are logged twice (HE-1's rounds appear doubled, so `review_rounds` shows
a ticket with 4 rounds that had 2), and `full_runs` per ticket is empty for the early tickets.

## Last retro's actions

None: this is the first retro.

## Keep

- **The reviewer as the only judge.** Round 1 requested changes on 8 of 11 reviewed tickets, and on HE-54 round 2 found
  a major in the very failure class the fix commit claimed closed. HE-55's reviewer stopped a catalogue change the
  implementer had scoped on its own. Nothing landed without APPROVE on a covering run.
- **`gate --covers` and reuse.** This run reused the baseline and every proof the implementers named; the loop
  session started no full run of its own, and a rebase onto a docs-only `main` kept its proof (HE-54).
- **The detached gate (HE-54, landed 2026-12-02).** HE-60's foreground call was cut off at its limit and the run
  carried on; `--wait` returned its result. No run was lost to the harness after it landed.
- **Parking instead of halting for one ticket's problem** (3e04260). This run parked three tickets and still
  shipped two; the three runs before that rule each ended on the first denial.
- **Tests first with a recorded red run.** Every code ticket of this run names the run in which its new tests
  failed for the right reason, and the reviewers checked those runs from the run directories.

## Findings

### F1: tickets that only the owner or an interactive session can finish are eligible for the unattended loop (process)

**Evidence.** Four of the five tickets the loop picked on 2026-12-02 after HE-54 could not be finished by it:
HE-50 (parked twice, 2.5 M `tok_eq`, two review rounds, every open finding is an edit under `.claude/`), HE-55 (a
decision brief: implemented, two full gate runs of 872 s and 811 s, one review, then parked on the question the
ticket itself asked; 0.59 M), HE-59 (blocked before the claim on a `Decisions.md` entry; 0.12 M), HE-35 (blocked
twice on corpus access; 0.22 M, and two halted runs). Together 3.4 M, 9% of the milestone, and four parked tickets.

**Cause.** `scripts/tickets queue` decides eligibility from stage and dependencies only. Nothing marks a ticket as
waiting for an owner decision or for a session that may write `.claude/`, and `auto.md` step 1.1 takes the first
eligible ticket. The implementer's rule ("ambiguous in a way that changes the design": BLOCKED) caught HE-59 and
missed HE-55.

**Change.** `.claude/commands/ticket/auto.md`, step 1.1, add after "Take the first.":

```diff
+   Skip, without touching it, a ticket whose body asks the owner to choose (a `Needs owner:` line or an options
+   list under *Decisions*) and has no `## Owner decision` section, and one whose *Remaining work* or *Text owed*
+   names a path under `.claude/`: list it in the report under *Needs a human* and take the next.
```

It replaces nothing; the alternative that adds no text to the loop is a `waiting_on_owner` group in
`scripts/tickets queue` (the tool lives in the game repository, so that is a ticket there).

**Metric.** Parked tickets per loop run that were never claimable; `tok_eq` on tickets that end parked.

### F2: two loops ran in one checkout and voided two full gate runs and a review (process, filed as HE-63)

**Evidence.** Sessions started at 08:22Z and 08:38Z on 2026-12-02 with the same command. One switched the tree
under the other's gate: runs `20261202-093838` (read exit 0, tested `main`'s tree) and `20261202-095208` (exit 1)
were void, HE-50's review round 1 was given a false GATE, its Evidence had to be rewritten and re-proven (a fix
round and a third full run), and one run halted.

**Cause.** `auto.md` step 0 has no lock: `caffeinate.pid` is overwritten, `STOP` is shared, and `scripts/gate`
records `head=` once at the start and `--covers` compares only that sha.

**Change.** Filed by the follow-ups step as HE-63 (a loop lock checked by `scripts/loop-doctor`, and a gate check
that the tree did not move during a run, row E-GATE-2). The retro adds nothing to it; the owner decides whether it
is applied here or built as the ticket.

**Metric.** Full runs with a head that does not match the tree they tested: 2 in engine-01, 0 wanted.

### F3: a review round's findings live only in the loop session (process, filed as HE-64)

**Evidence.** HE-54's round 1 (6 findings) was lost when the session ended during the fix. The resumed fix could
only finish what the cut-off agent's commit message claimed, round 2 reviewed the whole diff as a first round and
found a major in the same failure class, and the ticket needed three rounds; its agents cost 3.3 M, of which
the resumed fix and the two later rounds are this run's share. The record of what round 1 asked for is gone.

**Cause.** `auto.md` step 1.4.2 logs `review <n> <verdict> <k findings>`, a count. The findings are written to
disk only at *Close* or *Park*.

**Change.** `.claude/commands/ticket/auto.md`, step 1.4.2, after "Log `review <n> <verdict> <k findings>`.":

```diff
+      Write the reviewer's FINDINGS block verbatim to `.build/tickets/HE-N-review-<n>.md` before deciding. A
+      resumed fix reads the newest such file; *Close* step 1 and *Park* step 2 are built from these files.
```

It replaces the re-typing of findings in *Close* step 1 and *Park* step 2.

**Metric.** Review rounds on tickets that were resumed; HE-54 is the baseline (3).

### F4: two implementers cost a third of the milestone (process, already acted on)

**Evidence.** The HE-3 implementer used 8.7 M (23% of the milestone; peak context 392 k, 3 turns, 141 minutes,
three full gate starts and three waits on one run) and the HE-2 implementer 4.8 M (13%; peak 318 k). The median
implementer is 0.46 M.

**Cause.** For HE-3: the full run died with the tool call that started it (the cause HE-54 measured and fixed),
and the implementer was continued with `SendMessage` across three turns, carrying its whole context each time.
HE-2's transcript is gone; its ticket was parked twice for owner decisions and resumed in the same agent.

**Change.** None new. Already applied on 2026-12-02: HE-54 (the gate detaches itself), 6025995 (detached start,
`--wait`), ff8774a and 601c932 (fresh foreground agents, never `SendMessage`). On this run the largest implementer
was 0.89 M (HE-60) and no agent had more than one turn.

**Metric.** Largest implementer `tok_eq` and peak context: 8.7 M and 392 k in engine-01; under 1.5 M and 200 k
wanted in engine-02.

### F5: dontAsk refusals stop work that every command in them would have been allowed to do (process, filed as HE-65)

**Evidence.** Three loop runs on 2026-12-02 ended on a refusal: two within six minutes on a compound command of
an implementer (07:09Z, 08:11Z) and one after 28 minutes on HE-50's edit under `.claude/` (01:52Z). On this run: the auditor could not write its report or
drafts and returned them through the orchestrator, its per-id test check did not run (a backtick in a grep
pattern), the reviewer wrote no draft, and one `loop-log` line of this session was refused for its parentheses.

**Cause.** The agents' definitions give the auditor and the reviewer `Read, Bash` only while their instructions
ask for files; the permission paragraph in `auto.md` lists refused forms but not parentheses, quotes or backticks
in arguments; `scripts/catalogue.py` has no tests-per-id subcommand.

**Change.** Filed by the follow-ups step as HE-65 (with HE-39, HE-57 and HE-58 open on the same family). The part
that is the owner's interactive session: `tools: Read, Bash, Write` for `engine-auditor` and `ticket-reviewer`,
and one sentence in the permission paragraph of `auto.md`:

```diff
-no `>` or `>>` (files are written with the Write or Edit tool, run-log lines with `bash scripts/loop-log`);
+no `>` or `>>` (files are written with the Write or Edit tool, run-log lines with `bash scripts/loop-log`, whose
+detail carries no parentheses, quotes or backticks);
```

**Metric.** Loop runs ended by `halt permission-denied` (3 in engine-01) and `denied` lines per run.

## Below the bar

- A one-line catalogue change (HE-55) paid two full gate runs, 872 s red on the perf probe
  `loop.jump-frame-ratio` and 811 s green. First sighting of the probe failing; noted by the follow-ups step.
- The two runs of 2026-11-25 are logged twice in `run.log`, which doubles HE-1's rounds in the metrics.
- `full_runs` per ticket is empty for HE-1 and HE-2 in the metrics although both had full runs.
- The follow-up filer wrote no body file for its `fold` lines (three folds on this run); the loop session wrote
  them from the manifest's reason column.
- The gate's `tsan` step is 38% of a full run (495 of 1301 s) and has reported 0 lines in every full run of this
  run; it leaves out the 6 child-process tests (HE-48). Not a proposal to remove it: one milestone is too short to
  tell.
- `scripts/tickets show` prints no comments, so an owner answer given as a comment is invisible to the agents
  (HE-53 open; it mattered on HE-50 and HE-55).
- New tickets the follow-ups step put into engine-01 (HE-62, HE-66) do not appear in `scripts/tickets queue
  engine-01`.

## Decisions

| Finding | Decision |
|---|---|
| F1 | |
| F2 | |
| F3 | |
| F4 | |
| F5 | |
