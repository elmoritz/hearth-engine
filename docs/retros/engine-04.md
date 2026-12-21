# Retro: engine-04 (Motion, polish and devices)

Report only (written by the unattended loop on 2026-12-21, `/milestone:retro engine-04 --report-only`). The
findings are for the owner to discuss with `/milestone:retro engine-04`. No transcript was read for this report: the
findings rest on the metrics, `outliers.md`, the run log and the review files; the investigation step (Step 3's
transcript agents) is left to the discussion run. The extractor found every shipped ticket's agents (21 sessions,
148 agents, none from the hook only).

## Numbers

| | engine-03 | engine-04 |
|---|---|---|
| Span | 2026-12-04 to 2026-12-17 | 2026-12-08 to 2026-12-21 |
| Tickets (shipped / landed, waiting) | 21 / 5 (+1 open) | 29 / 6 |
| Review rounds (1 / 2 / 3) | 12 / 13 / 1 | 23 / 10 / 2 |
| `tok_eq` agents | 199.9 M | 174.1 M |
| `tok_eq` orchestrator | 14.2 M | 16.7 M |
| `tok_eq` overhead (+ attended) | 9.6 M | 7.4 M |
| `tok_eq` per ticket (shipped + landed) | 8.6 M | 5.7 M |
| Implementers: n, median, total | 76, 1.14 M, 175.4 M | 69, 1.44 M, 155.0 M |
| Reviewers: n, median, total | 59, 210 k, 13.4 M | 60, 178 k, 11.7 M |
| Design challenger: n, median | 4, 334 k | 4, 441 k |
| Gate runs (all / full / red) | 304 / 110 / 132 | 258 / 92 / 102 |
| Gate wall time | 297 ks | 383 ks |
| Implementer tool errors | 91 | 108 |

Cost per ticket fell by a third and one-round tickets went from 46% to 66%. The implementer is still 78% of all
`tok_eq`, and its median rose by a quarter.

## Last retro's actions

- **F5, docs-only and scripts-only branches pay no full gate (HE-184).** Landed 2026-12-20 (e187d32). Can't tell
  yet: no docs-only ticket has run since, and HE-184's own proof ran every step (review round 2's open minor asks for
  the first live docs-scope run to be checked).
- **F6, BLOCKED: no contract.** No ticket of this window needed a vendor contract. Can't tell yet.
- **F7, the baseline reuses a run `--covers` accepts.** Worked: every loop start of this window reused its baseline
  (`full-reuse` at preflight), no full run on an unchanged `main`.
- **F9, the allow list is checked before a brief names a command; HE-179's allow rule.** Worked as far as parks go:
  the two denial parks of the milestone (HE-145 backtick grep, HE-146 dollar grep) are from 2026-12-10/11, before
  9c960f7; no ticket parked on a denial since. Refusals still happen and are reported (one reviewer grep of the
  consumer repository on HE-12, folded into HE-93).
- **F2, F3, F8 (HE-38, HE-98, HE-185 moved or filed).** HE-98 is still open (folded again this run, F3 below the
  bar).

## Keep

- Fresh implementer and reviewer per round, foreground only: no agent was lost mid-work this milestone.
- Reviewer findings with a concrete *Done when*: HE-163's two blockers (a control that could not place the guard,
  a NaN that a refactor let through) were each fixed in one round with a test that fails on the old code.
- The supervisor's `## Decision` / `## Owner decision` sections: HE-184 and HE-71 resumed after a park with no
  re-litigation.
- `--covers` reuse between implementer and loop: no ticket of the last session needed a second full run except
  after a rebase.

## Findings

### F1. Gate waits are moved to the background and repeated up to 19 times per run (process)

**Evidence.** `outliers.md`, *Repeated work inside one agent*: `scripts/gate --wait` repeated 19x (HE-183), 17x and
16x (HE-147, two runs), 16x (HE-89), 11x (HE-157); `until test -f ... exit.txt` 8x (HE-181), 5x (HE-177); polling
on `out.txt` 16x reads (HE-182). The implementers of HE-163, HE-105 and HE-168 and this loop session all report the
same: every 240 s wait call "was moved to the background" by the harness and then stopped at its time limit; the
loop session made 17 wait calls for one post-rebase full run of HE-184 (about 75 minutes). Each repeat re-reads the
agent's whole context (implementers peak at 240 k to 367 k), so a 16-call wait at 300 k costs about 0.5 M `tok_eq`
of cache reads; over the dozen agents listed that is roughly 6 M, about 3% of the milestone, plus the loop's own.

**Cause.** `.claude/agents/ticket-implementer.md:50` and `auto.md` *Gate runs* step 3 assume a call cut off at its
timeout returns; the harness instead backgrounds it, so the call never returns its tail and the agent issues the
next wait on top. HE-196 (filed this run) gives `scripts/gate --wait` a `--max` bound so the call returns by itself.

**Change.** Product half is HE-196. Process half, once HE-196 lands, in `.claude/agents/ticket-implementer.md:50`
and `.claude/commands/ticket/auto.md` *Gate runs* step 3:

```diff
-it is waited for with `scripts/gate --wait <run_dir> 2>&1 | tail -40`, `timeout: 240000`, repeated until its `gate: exit` line
+it is waited for with `scripts/gate --wait <run_dir> --max 220 2>&1 | tail -40`, `timeout: 240000`, repeated until its `gate: exit` line (exit 4 with a `still running` line: wait again)
```

It replaces the sentence; nothing is added.

**Metric.** Repeated `--wait` calls per full run (outliers), target at most 1 per 220 s of gate time with no
background notifications; orchestrator `tok_eq` per ticket.

### F2. Implementers above 300 k context, again (process; promoted from engine-03 *Below the bar*)

**Evidence.** engine-03 listed "13 of 39 implementers passed 300 k" under *Below the bar*, marked over the bar and
cut by the cap, as a repeat from engine-02. This milestone: at least 15 implementers peaked above 300 k (HE-186
313 k, HE-147 365 k, HE-182 339 k, HE-146 367 k, HE-89 367 k, HE-154 315 k, HE-155 367 k, HE-138 359 k, HE-12 366 k,
HE-145 316 k, HE-148 361 k, ...), and the top three implementers alone cost 26 M `tok_eq` (13% of the milestone).
`docs/Architecture.md` is read whole 3 to 6 times by one agent (HE-147 6x, HE-182 4x, HE-89, HE-183, HE-146, HE-177
3x). The implementer median rose from 1.14 M to 1.44 M.

**Cause.** `.claude/agents/ticket-implementer.md:21` asks for `docs/Architecture.md` whole at the start; step 6
then sends the agent back through it for claims; nothing tells it to read the section by name. Architecture is now
over 2,100 lines (the auditor quotes lines 2106-2135).

**Change.** `.claude/agents/ticket-implementer.md:21`:

```diff
-`.build/tickets/HE-N-brief.md` (...), `docs/Architecture.md`, `docs/process/README.md` *Test rules*.
+`.build/tickets/HE-N-brief.md` (...), `docs/Architecture.md`'s module map and the sections of the modules the ticket touches (found with `grep -n '^#' docs/Architecture.md`, read by offset, never whole), `docs/process/README.md` *Test rules*.
```

and in step 6, "every sentence of `docs/Architecture.md` ... that the diff touches" stays, read through
`git diff` of that file rather than the file. It replaces a whole-file read with a section read.

**Metric.** Implementers above 300 k peak context (target under a third), Architecture reads per agent (target 1
per section), implementer median `tok_eq`.

### F3. Round 1 finds controls that cannot fail (process)

**Evidence.** 12 of 35 tickets needed a second round. Among the round-1 findings this run alone: HE-163 r1 blocker,
the "refused before it allocates" test compared two refusals of the same path, so moving the guard could not fail
it (`.build/tickets/HE-163-review-1.md`); HE-167 r1 minor, the "control" passes by construction and never runs the
old walk; HE-184 r1 blocker, a scripts scope that never checked its other paths, which no self-test could catch
because the stand-in diff never mixed the classes. HE-157 (3 rounds, 16 findings) and HE-156 (7 findings in
round 1) are of the same kind in the outliers list. Each extra round costs a fix implementer (median 1.4 M) and a
full gate run (about 40 minutes).

**Cause.** `.claude/agents/ticket-implementer.md` step 6 asks that every branch has "the test that reaches it and
asserts its value", and step 4 asks for a negative control per golden test, but nothing asks the implementer to
show that a control fails when the guarded code is moved or removed. The reviewer does exactly that, so it is
found one round late.

**Change.** `.claude/agents/ticket-implementer.md` step 6, after "A path without one gets one now.":

```diff
+For each negative control and each "before" or "never" claim (refused before it allocates, never reads), move or
+remove the line it guards once by hand, run the one test, and record in Evidence that it failed; then restore it.
```

It adds two lines; it replaces the reviewer's round-1 check, which stays as a check.

**Metric.** Share of tickets approved in round 1 (66% now), round-1 blockers per ticket.

## Below the bar

- Red gate runs: 102 of 258 (40%), about the share of engine-03 (43%). Most are fast runs in the implementer's
  tests-first step; not investigated here.
- A new probe's baseline is left at its first value when its own ticket makes it faster
  (`layer.plan_time_refused_4096_tenth_min_zoom`, 0.33 ms baseline, 0.08 ms measured; seen in five tickets' perf
  lines). Folded into HE-98, which engine-03 F3 already moved to engine-04; HE-98 is still open.
- The perf step cannot read a probe of a debug-only feature (E-DBG-3); the test asserts the counts exactly. Noted.
- The loop's skip-draft rule (`auto.md:38`, `:63`) does not name `scripts-only diff` and `docs-only diff` yet; the
  supervisor drafts that `.claude/` edit (HE-184's owner decision). No spurious draft arose this run.
- Read-only probes refused under dontAsk (nm, lsof, Traces listing, cp, a consumer grep): five drafts this
  milestone, none parked a ticket since 9c960f7; inbox brief HE-201 asks the owner.

## Decisions

| Finding | Decision |
|---|---|
| F1 | Accepted (owner, 2026-12-21): the script half is HE-196 (engine-05); the `.claude/` half follows once HE-196 lands. |
| F2 | Accepted (owner, 2026-12-21): applied in af6f802 (Architecture read by section, by offset with the Read tool). |
| F3 | Accepted (owner, 2026-12-21): applied in af6f802 (each negative control broken once by hand, its failure recorded in Evidence). |
