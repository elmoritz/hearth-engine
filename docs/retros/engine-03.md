# Retro engine-03

Report only, written by a grooming session on 2026-12-07 on the branch `docs/engine-03-retro`, not landed (landing
runs the gate; the next engine loop lands it). No gate, build or test command was run for it. The milestone is
complete except HE-133, which is landed and waits on a device measurement (the floor device question is open with
the owner; not a finding against the loop). The numbers cover the whole span, 2026-12-04T11:14Z to
2026-12-07T17:12Z: 8 loop sessions, 81 agents, every one with its transcript, no ticket shipped without a record.
Two leads went to reading agents, which read `.build/tickets/` review files and `.build/gate/` run output, no
transcript. Nothing under `.claude/` was changed: every change below is a draft. Still owed by the next loop: the
milestone audit (no `loop audit` line in the span and no `engine-auditor` agent) and this report's discussion
(`/milestone:retro engine-03`).

## Numbers

| | engine-03 | engine-02 |
|---|---|---|
| Tickets worked | 19: 18 done (HE-106 after the owner approved its reference), 1 landed and waiting on a device (HE-133). Parked on the way and resumed: HE-8, HE-51, HE-106 (twice), HE-131, HE-132, HE-133; blocked and resumed: HE-108 | 14: 14 shipped; 3 parked on the way |
| Review rounds to approval | 1 round: 9 (HE-8, HE-26, HE-51, HE-108, HE-115, HE-131, HE-133, HE-137, HE-151). 2 rounds: 9 (HE-7, HE-15, HE-24, HE-25, HE-42, HE-104, HE-132, HE-144; HE-106 approved twice, the second after the owner's change request). 3 rounds: 1 (HE-23). Round 1 `CHANGES_REQUESTED`: 9 of 19 | 1 round: 7. 2 rounds: 7 |
| Cost, `tok_eq` | 143.8 M: agents 133.1 M (93%), orchestrator 9.8 M (7%), overhead 0.6 M, attended 0.3 M | 72.3 M: agents 68.2 M (94%), orchestrator 3.8 M (5%) |
| Cost, USD (headless sessions' `total_cost_usd`) | 610.49 over 8 sessions; 33.92 per ticket done, 32.13 per ticket done or landed | not recorded |
| Agent cost per ticket | 6.5 M mean over 19; HE-25 18.9 M, HE-24 17.8 M and HE-106 12.9 M are 40% | 4.7 M mean; two tickets were 41% |
| Implementers | 39 in the span, 116.0 M; largest 15.0 M twice (HE-24 at 583 k context, HE-25 at 537 k). Before the bounded waits took effect (to 2026-12-06T05:48Z): 23, 86.4 M, cache writes 34.7 M tokens. After: 16, 29.6 M, cache writes 3.8 M, largest 4.3 M | 25, 59.7 M; median 0.98 M, largest 14.1 M (639 k) |
| Reviewers | 30 in the span, 7.7 M; median 0.24 M, largest 0.69 M (HE-24) | 21, 5.8 M; median 0.18 M, largest 0.76 M |
| Other agents | followup-filer 6 (1.48 M), design-challenger 2 (0.35 M, both OBJECT: HE-24, HE-25), no auditor yet | filer 5, auditor 1, challenger 2, harvest 1 |
| Full gate, wall | 62 runs, 38.4 h, 20 red. Last ticket with a mutation step (HE-15): 3025 s: mutation 904, tsan 750, validation 598, perf 349, test 176. Over all full runs: tsan 38,046 s (27%), mutation 35,060 s in 43 runs (25%), validation 31,556 s (23%), perf 13,273 s (9%) | 25 runs, 12.2 h, 1 red. 2489 s on the last code ticket; tsan 33%, mutation 27% |
| Fast gate | 114 runs, 4.8 h, 67 red (tests first) | 74 runs, 2.2 h, 46 red |
| Surviving mutants, diff coverage | 13 full runs with 1 to 3 survivors (HE-8, HE-24, HE-25, HE-26, HE-42, HE-106, HE-132), each answered in Evidence; 100% diff coverage on every ticket run | 3 runs with 1 survivor; 100% |
| Flaky | 1 by the `repeat` step (E-TEX-11 on the first baseline, fixed by HE-137). Not seen by `repeat`: E-MEM-2 footprint red in 2 runs, the E-MEM-3 purge tests in 3 | 0 in full runs, 1 sighting in a fast run |
| Tool errors in agents | implementer 52, reviewer 11, filer 1, challenger 1; 3 `denied` lines in `run.log` | implementer 19, reviewer 11, filer 1; 7 `denied` |
| Loop runs | 8 windows, 53.5 h: 2 halts (`main is red` on the E-TEX-11 flake, `infra` on a gate red under another loop's load), 1 killed by a machine interruption, 2 ended at the six-ticket limit | 3 windows, 21.5 h, no halt |

Reading limits: `agent_types` in the metrics file counts three HE-35 implementers (7.6 M, an engine-01 ticket whose
approval fell inside the span); the rows above leave them out. The metrics file shows HE-106 as `landed`; the log
has its approval and close on 2026-12-05. The two reading agents of this retro are not in the numbers.

## Last retro's actions

The engine-02 *Decisions* table is still empty, but commit 72bf190 (2026-12-05T21:42Z, the owner's session) applied
engine-02 F1 and F2 and engine-01 F3 and F5. Agent definitions are read when a session starts, so they were in
effect from the session of 2026-12-06T05:48Z: nine of the nineteen tickets.

| engine-02 finding | Metric | engine-03 |
|---|---|---|
| F1 waits bounded at 240 s | cache-write tokens after a long gap; largest implementer under 5 M | worked. Implementer cache writes fell from 34.7 M tokens over 23 agents (50% of their `tok_eq`) to 3.8 M over 16 (16%); the largest implementer after the change is 4.3 M against 15.0 M before. The waits now show as 8 to 15 `gate --wait` calls per run, at cache-read price |
| F2 the implementer reads its diff for claims | share of tickets with a second round, under a third wanted | did not work on that metric: 4 of 10 before, 5 of 9 after. The class moved: prose that does not match the build is a major on 1 of the 5 later tickets (HE-15) and is otherwise a minor (on at least 9 of 19 tickets). The majors are now tests that cannot fail: see F3 |
| F3 mutation samples thinly (HE-38) | mutants run over mutants possible | no change, HE-38 is open: reviewers note 4 of 24 to 62 mutants run on HE-8, HE-15, HE-51, HE-106, HE-132, HE-133 and HE-144. Third retro |
| F4 docs-only tickets pay a full run | full runs on a docs-only head, 0 wanted | not applied. HE-115 (898 s) and HE-108 (three runs: two red on tests the branch cannot touch, one green of 1464 s; blocked for a night) |
| F5 tsan reports nothing | seconds of tsan | not applied. 38,046 s in 60 runs, 0 ThreadSanitizer reports for the third milestone; its 3 red steps were tests failing under it (a resource lookup, a count compared with `==`, E-MEM-3), not races |
| engine-01 F1 tickets with open questions are claimed | parks for a question | worked after 72bf190: before it HE-8, HE-51, HE-106 (twice) and HE-131 were claimed and parked; after it HE-15 and HE-42 were skipped with one log line each and no agent, and shipped once answered |
| engine-01 F3 findings on disk per round | review rounds on resumed tickets | worked: HE-132 was resumed twice across three sessions and its round 2 needed no rework; `HE-N-review-<round>.md` exists for every round since 2026-12-06 |

## Keep

- **Bounded gate waits** (above). The single largest saving of the milestone.
- **Halting instead of landing on a red gate.** On 2026-12-06 the loop shipped nothing in nine hours rather than
  wave through a red it believed was the host's; the reading of the runs confirms it was.
- **Resume at the step reached.** HE-108 resumed "at its proof step" and HE-132 at its round-2 proof, each with one
  full run and no second implementation; an interrupted tree was committed as `wip` and carried on.
- **The supervisor's Decision on the ticket.** Every park for a question ended with a Decision section and the
  ticket shipped on the next run with one round (HE-8, HE-51, HE-131) or none lost (HE-106).
- **Orchestrator context.** No compaction in 8 sessions; the peak is 202 k after 14 hours and six tickets.
- **The reviewer.** 12 round-1 majors on 9 tickets; three were defects or gaps no gate step could see (HE-7 a
  non-convex outline triangulated, HE-144 touching boxes mis-ordered at decimal coordinates, HE-24 and HE-132
  baselines of untouched probes raised).

## Findings

### F1: time and memory checks fail on code the branch did not touch (product, tickets exist for two of three)

**Evidence.** 13 of the 20 red full runs, 8.4 h of gate time, are of this kind (the reading of each run's
`out.txt`): the time probes `sort.time_300_movers` (7 runs), `layer.plan_time_256_terraced_min_zoom` (5) and
`sort.time_300_boxes` (3), over their limit by 10% to 140%; the footprint tests E-TEX-11 and E-MEM-2 (3 runs); the
E-MEM-3 purge tests (3 runs). The same head went green on the next run three times (HE-25, HE-51, HE-133), and a
docs-only branch (HE-108) failed twice. Cost: the session of 2026-12-06T10:42Z shipped nothing in 9.0 h and 36.89
USD (HE-132 took six red runs and was parked, HE-108 was blocked, `halt infra`); the first session of the milestone
halted on `main is red` after one run. Most of it fell while another repository's loop loaded the Mac, but not all:
20261207-091725 failed `sort.time_300_movers` at 0.327 ms against 0.286 with no other loop running.

**Cause.** `scripts/perf.py` line 15: a time probe is the median of three runs held to 1.25 times the baseline,
on a machine whose baseline was taken idle. The footprint tests read a process-wide number. Nothing in
`.claude/commands/ticket/auto.md` tells a loaded host from a slow branch until two runs have failed (line 91, exit
`3` only), and `scripts/loop-doctor` does not look at the host's load.

**Change.** Three existing tickets, ahead of engine-04's feature tickets: HE-140 (time probes print the least of N
passes; backlog, no milestone), HE-99 (E-MEM-2; in engine-04 at P2) and HE-141 (the E-MEM-3 loop tests build a
`MemoryWarnings` without the host's memory-pressure source; backlog, no milestone). The grooming of HE-99 on the
night of this report read both red E-MEM-2 series as whole cycles of pages released late, not a driver step, and
proposes the median rule of HE-137 plus a settle before the reading. This loosens nothing: the limits stay. For the load itself the cheaper rule is the supervisor's,
outside this repository: one loop on the Mac at a time, as on the night of this report.

**Metric.** Red full runs whose failure is a time probe or a footprint test on a head that later passes unchanged:
13 in engine-03, under 2 wanted. Sessions halted on infra: 2, 0 wanted.

### F2: half the tickets come back from round 1, now for tests that cannot fail (process, HE-38 open)

**Evidence.** 9 of 19 tickets needed a second round (7 of 14 in engine-02), each a fix agent, a second review and
a full run of 40 to 50 minutes. Of the 12 round-1 majors, 6 are a test that could not fail or a missing probe:
HE-7 (E-TILE-2 judged one window at the map's first corner), HE-23 (a stated cost with no probe), HE-25 (a pan test
that crossed no cull boundary), HE-42 (a subtraction no refusal test observes), HE-104 twice (lint forms missed; a
renderer never held to its pass count). Two are defects no test reached, two are prose, two are F4 below. On seven
tickets the reviewer notes that the mutation step ran about 4 of 24 to 62 mutants and judged the rest by hand.

**Cause.** A test that cannot fail is what a mutant on the line it claims would show. The mutation step's time
budget binds after a handful of mutants and its `ok` does not say how many ran (engine-02 F3). The implementer's
step 6 asks for a test beside each path, not whether that test's inputs reach the path.

**Change.** HE-38 (backlog, P3, no milestone) at the front of engine-04, with the pass naming mutants run against
planned. Third retro to ask.
No edit of the implementer is proposed: engine-02 F2 added a sentence to step 6 and the share did not move.

**Metric.** Round-1 majors of the class "test cannot fail": 6 of 12. Share of tickets with a second round: 47%,
under a third wanted.

### F3: a new probe fails the full run at its perf step, and the answer rewrites probes the branch never touched (process, HE-98 open)

**Evidence.** Four full runs went red only because a new PERF probe had no baseline (HE-106, HE-24, HE-25, HE-26:
11,040 s, 3.1 h, each found 35 to 50 minutes into the run). The instructed answer, `perf.py update`, rewrites every
probe: on HE-24 and HE-132 the round-1 major was a baseline of an untouched time probe raised by that update, a
review round each; the reviewers' notes name the same on HE-6 and HE-27 before.

**Cause.** `.claude/agents/ticket-implementer.md` line 41 gives `python3 -I scripts/perf.py update` as the whole
answer, and the perf step runs only in the full tier, after tsan and mutation.

**Change.** HE-98 (update adds or ratchets only the keys asked for; backlog, P3, no milestone) into engine-04.
Until it lands, line 41 (the
owner's session; drafted, not applied), replacing its first clause:

```diff
-   - `perf` asking for a baseline: `python3 -I scripts/perf.py update` and commit `docs/perf/baseline.json` with the change; a number that went up needs its reason in Evidence;
+   - a test that prints a new `PERF` line needs its baseline before the first full run: `python3 -I scripts/perf.py update`, then `git diff docs/perf/baseline.json` and put back every key the branch did not add or mean to move (a time probe that moved by itself is the host, not the branch); commit the file with the change; a number that went up needs its reason in Evidence;
```

**Metric.** Full runs red on "not in the baseline": 4, 0 wanted. Round-1 majors on a baseline moved by `update`:
2, 0 wanted.

### F4: a refused read-only command parked the device ticket for a night (process)

**Evidence.** HE-133 was parked on 2026-12-06T18:41Z, "permission-denied plutil -lint on the runner project,
branch unbuilt", after a 24-minute implementer (2.5 M), and shipped its code only in the next day's session.
HE-131 was parked partly on a refused `grep` of a file outside the repository; a reviewer's `grep` with a backtick
(HE-42) and a `git log --format=%h\ %s` (HE-132) were refused without a park. engine-01 F5 and engine-02 HE-22 are
the same lead: third milestone.

**Cause.** `.claude/settings.json` allows by command prefix and `plutil` is not among them; the implementer treats
a refusal of a check it chose itself as blocking.

**Change.** Two drafts for the owner's session, neither applied. `.claude/settings.json`, in `permissions.allow`:

```diff
+      "Bash(plutil -lint:*)",
```

and in `.claude/agents/ticket-implementer.md`, the sentence on refusals becomes: "A refused command that only
checks something (a lint, a listing, a search) is not a blocker: do the check another way (Read, Grep, the gate)
or note it in Evidence, and carry on; `BLOCKED: permission-denied` is for a command a step of this file names."
The line it replaces was not read for this report; the session that applies it reads the file first. HE-93
(backlog, no milestone) asks for the same rule and the grep forms that pass; this finding is its third sighting.

**Metric.** Parks whose reason is `permission-denied`: 1, 0 wanted.

### F5: every diff pays every step; a docs-only branch was blocked by time probes (process, a ticket)

**Evidence.** Promoted: engine-02 F4 and F5, neither decided. HE-108 changed only `docs/` and paid three full
runs, two of them red on tests and probes it cannot touch, and was blocked overnight. HE-115 paid 898 s. The full
run grew from 2489 s to 3025 s on a code ticket; tsan (27%) has reported no race in three milestones, and
validation (23%) doubled from about 300 s to about 600 s per run with nobody having looked at why (below the bar
in engine-02, a repeat).

**Cause.** `scripts/gate full` runs every step on every diff, and the implementer's proof step asks for a full run
whatever the diff holds; `gate --covers` knows a docs-only difference but is used only after the fact.

**Change.** One ticket (an edit of `scripts/gate` with an E-GATE row, so not a retro edit): a branch whose diff
from `--base` holds no path under `Sources/`, `Tests/`, `Apps/`, `Package.swift` or `scripts/` is proven by
`--covers` against the newest green full run on the base; the baseline on `main` keeps every step. What tsan caught
in this milestone: nothing that was a race. What catches a race instead: nothing, which is why the step stays for
code diffs. Separately, one hour of someone reading why validation doubled.

**Metric.** Full runs on a docs-only head: 4 in engine-03, 0 wanted.

## Below the bar

- Over the bar, cut by the cap (repeat from engine-02): 13 of 39 implementers passed 300 k of context. One agent
  read `docs/Architecture.md` whole up to 8 times (HE-25; 7 on HE-42, 6 on HE-24) and `SceneFileTests.swift` 9
  times (HE-8). With bounded waits a large context is paid at cache-read price, so the cost is smaller than it was.
- The milestone audit has not run; the wrap-up filed follow-ups twice (12 and 2) with no `loop audit` line.
- `python3 -I scripts/perf.py --help` exits 64 with the usage (three agents took it for a failure).
- `git commit` with the pathspec of a new, unadded test file failed on HE-24, HE-26 and HE-131; the retry worked.
- About 25 tool errors are a `grep` on a path guessed from a type's name; harmless, but they hide the real ones.
- HE-51's Decision needed a folder outside the run's access and was skipped for one run (2026-12-05T22:25Z).
- The gallery export was unreachable at the start of two runs (stale export); no review was owed either time.
- `shipped` and `landed-unapproved` are still logged twice per ticket (repeat from engine-02; cosmetic).
- The extractor counts an engine-01 ticket approved inside the span (HE-35) as an open engine-03 ticket, keeps
  HE-106 as `landed` after its approval, and reads `implement_s` as 0 where `claim` and `implement-done` are logged
  in the same second (every ticket of 2026-12-07).
- The retro command's reading agents are told to use `sed -n ... | cut`, a pipe that is refused (repeat).
- HE-64 (findings written per round) is still open in the backlog though 72bf190 did what it asks; HE-142 (the
  tsan step and a stale resource bundle) may be what failed HE-51's first full run and was not checked against it.
- The one design-challenger pair (HE-24, HE-25, both OBJECT) sat on the two costliest tickets, each with one major
  in round 1; no unchallenged ticket of the same size exists to compare with.

## Fable and Opus

Costs are the supervisor's: each headless session's `total_cost_usd`, subagents included, checked here against the
result line of each run record. Every agent definition but the filer's says `model: inherit`, so implementers,
reviewers and the challenger ran on the session's model.

| Session (UTC start) | Model | USD | Hours | Done in it | Round 1 (findings) | Full runs, red | Red because the branch was wrong |
|---|---|---|---|---|---|---|---|
| 12-04 11:32 | Fable 5.2 | 107.13 | 5.0 | HE-137, HE-115, HE-7; HE-106 landed | A(3), A(5), CR(7), A(5) | 7, 1 | 1 (HE-106 probe without baseline) |
| 12-04 20:46 | Fable 5.2 | 158.90 | 6.7 | HE-8; HE-106's change request landed; HE-23 built and reviewed once | A(12), A(8), CR(6) | 9, 2 | 1 (HE-8 a test that did not compile) |
| 12-05 15:27 | Opus 5.5 | 168.56 | 14.4 | HE-131, HE-24, HE-25, HE-26; HE-23's rounds 2 and 3; HE-106 closed | A(3), CR(5), CR(5), A(5) | 14, 4 | 3 (HE-24, HE-25, HE-26 probes without baseline) |
| 12-06 05:48 | Fable 5.2 | 31.98 | 4.5 | HE-51, then killed by a machine interruption inside HE-132 | A(4) | 4, 2 | 1 (HE-51 a resource not found under tsan) |
| 12-06 10:42 | Fable 5.2 | 36.89 | 9.0 | none: halted, the gate was red under another loop's load | CR(4) on HE-132 | 11, 9 | 0 to 1 (HE-132 a count compared with `==` under tsan) |
| 12-07 02:07 | Fable 5.2 | 28.01 | 5.2 | HE-108, HE-132, HE-144 | A(2), CR(4) | 6, 0 | 0 |
| 12-07 07:21 | Fable 5.2 | 77.70 | 9.9 | HE-42, HE-15, HE-151, HE-104; HE-133 landed | A(6), CR(6), CR(4), A(0), CR(4) | 10, 1 | 0 |

A run of 1.32 USD (Fable, 12-04 11:14, halted on `main is red`) is left out of the table and included in the sums.

| | Fable 5.2 | Opus 5.5 |
|---|---|---|
| USD | 441.93 in 7 sessions | 168.56 in 1 |
| Tickets done | 12, plus 2 landed (HE-106, HE-133) and the building of HE-23 | 5 (HE-23 counted here; Fable built it) |
| USD per ticket done | 36.83; per done or landed 31.57 | 33.71 |
| The same, before the bounded waits | 267.35 for 4 done and 1 landed (and the building of HE-23): 53 per ticket | 33.71 (the whole session ran before them) |
| The same, after | 174.58 for 8 done and 1 landed: 19.40 per ticket, the halted session included | no session |
| Ticket sizes built | 4 S, 11 M | 2 M, 2 L (HE-24 the only high-risk ticket) |
| Round 1 `CHANGES_REQUESTED` on tickets it built | 7 of 15 | 2 of 4 |
| Round-1 findings per ticket it built | 4.8 | 4.5 |
| Round-1 majors | 10 on 7 tickets: 5 tests that cannot fail, 2 defects, 2 prose, 1 baseline | 2 on 2 tickets: 1 test that cannot fail, 1 baseline |
| Red full runs because the branch was wrong | 3 or 4 in 15 tickets | 3 in 4 tickets, all the F3 instruction gap |
| USD per M `tok_eq` (session cost over its agents and orchestrator) | 4.1 to 6.1; under the old waits 5.8 and 6.1 | 3.2, under the old waits |

**What the numbers say.** Per unit of work done, Opus was the cheaper model: 3.2 USD per million `tok_eq` against
5.8 and 6.1 for the two Fable sessions under the same wait instruction, about 0.55 of Fable's price for the same
reading and writing (`tok_eq` weighs cache writes, reads and output the same way for both models, so this is a
ratio of prices, not of skill). The review outcomes do not
separate them: the same share of tickets came back, with the same number of findings, and Opus carried the two
largest tickets of the milestone, each to approval in two rounds with one major. Fable's low 19.40 USD per ticket
is the bounded waits and smaller tickets, not the model: the Opus session ran entirely under the old ten-minute
wait, which cost its implementers 18.7 M cache-write tokens, about 45% of the session's `tok_eq`. Scaled by that,
the same Opus session under the new waits is near 100 USD for five tickets, two of them L.

**What the comparison cannot tell.**
- Load. Both Fable sessions of 2026-12-06 ran while another repository's loop held the Mac; the Opus session ran
  into the same load in its last hours (one red run). Red runs and hours are not comparable across days.
- Ticket size. No L ticket was built by Fable and no S ticket by Opus. Fable's largest tickets (HE-8, HE-106,
  HE-23) cost 9 to 13 M `tok_eq` each under the old waits; Opus's two L tickets 18 and 19 M.
- The instruction change. It falls between the Opus session and most of Fable's tickets, on the same day.
- The reviewer is the same model as the implementer, so "round 1 came back" measures the strictness of the reviewer
  as much as the quality of the build. No ticket was built by one model and reviewed by the other, except HE-23's
  rounds 2 and 3.
- One Opus session. Its four built tickets are too few for a rate.

**Recommendation.** Run the engine's loops on Opus 5.5, with the bounded waits, as the default: the evidence is
one session, but it is the session with the hardest tickets, its review record is level with Fable's, and its price
per unit of work is a third or more lower. Treat engine-04's first six tickets as the test, on a Mac with no other
loop: if round 1 comes back on more than 60% of them, or a ticket takes a third round, or a branch-caused red full
run happens on more than one ticket in three, go back to Fable for tickets of effort L or risk high and keep Opus
for the rest. A mixed setup worth one trial, because the comparison cannot separate builder from reviewer: Opus
implementer, Fable reviewer (`model:` in `.claude/agents/ticket-reviewer.md`; the owner's session), since the
reviewer is 6% of agent cost and is where a stronger model would show.

## Decisions

| Finding | Decision |
|---|---|
| F1 | |
| F2 | |
| F3 | |
| F4 | |
| F5 | |
