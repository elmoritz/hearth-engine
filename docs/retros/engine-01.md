# Retro engine-01

Report only (first written by `/ticket:auto --unattended` on 2026-12-02; numbers and evidence refreshed by the
same on 2026-12-04, last at 10:52Z after HE-116 and HE-113 shipped; findings F1 to F5 kept under their numbers and
still undecided). The milestone is not finished: 25 tickets shipped and HE-35 is landed and waits for the owner on
three reference images; nothing else is open. The metrics cover the span 2026-11-25 to 2026-12-04: 27 sessions,
183 agents, 29 of them known
only from the hook's record (their transcripts are gone), no ticket shipped without a record. No lead was sent to
a transcript-reading agent: every finding rests on the metrics, `run.log` and the tickets, and F4's cause is
therefore open. Run `/milestone:retro engine-01` to discuss and apply.

## Numbers

First retro: there is no previous milestone to set beside it (engine-02 was built inside the same span, see the
reading limits). The right-hand column is this report as it stood on 2026-12-02.

| | engine-01, 2026-12-04 | on 2026-12-02 |
|---|---|---|
| Tickets worked | 26: 25 shipped, 1 landed and waiting for the owner (HE-35), none parked | 13: 9 shipped |
| Review rounds to approval | 1 round: 11 tickets. 2 rounds: 13. 3 rounds: 2 (HE-50, HE-54) | 3, 5 and 1 |
| Cost of the span, `tok_eq` | 160.2 M: agents 144.2 M (90%), orchestrator 9.1 M (6%), overhead 6.7 M (4%), attended 0.1 M | 37.4 M |
| Agent cost on this milestone's tickets | 68.2 M of the 140.1 M; 65.9 M went to tickets outside its list (HE-27 17.9 M, HE-6 9.3 M, HE-28 8.9 M, HE-22 7.7 M, HE-5 6.2 M, HE-4 5.1 M, eight smaller), 6.0 M to agents with no ticket (auditors, filers) | 33.2 M |
| Agent cost per shipped or landed ticket | 2.8 M mean over 24; HE-3 9.6 M, HE-2 8.3 M, HE-35 7.6 M and HE-49 6.4 M are 47% | 3.7 M mean |
| Implementers (span) | 73, 117.9 M; median 0.73 M; largest on this milestone 8.7 M (HE-3, peak context 392 k, 3 turns) and 7.0 M (HE-35, peak 408 k, 1 turn, 88 min) | 25, 26.3 M; median 0.46 M |
| Reviewers (span) | 61, 14.4 M; median 0.18 M, largest 1.1 M (HE-2) | 19, 4.9 M |
| Other agents (span) | followup-filer 26 (3.0 M), engine-auditor 6 (2.9 M, median 0.43 M), design-challenger 6 (1.4 M, every one OBJECT), general-purpose 3 (0.6 M) | 16 agents, 2.1 M |
| Gate runs | 77 full runs on this milestone's tickets or `main`, 17.6 h: 64 green, 12 red, 1 without an exit; 153 fast runs, 2.4 h | not counted |
| Full gate, wall | 928 s on the last code ticket (HE-86): tsan 258, validation 225, perf 195, repeat 97, mutation 67, test 61, ios 4. HE-49: 1868 s, mutation 768 | 1301 s (HE-60) |
| Surviving mutants, diff coverage | no survivor recorded since HE-3 (2026-12-02); 100% on the last five full runs | 0 open, 100% |
| Flaky | none recorded by the gate since 2026-12-02; the doctor's tickets-tool self-test failed once and passed on the second run (2026-12-04, filed as HE-122). Earlier: `E-TEX-11` footprint (HE-62, shipped) and `loop.jump-frame-ratio` (noted) | 2 sightings |
| Tool errors in agents (span) | implementer 50, reviewer 21, filer 7, auditor 5, challenger 1, general-purpose 1; most are dontAsk refusals | 27 |
| Loop runs | 23 windows, 37.6 h | 15 windows, 22.1 h |

Reading limits:

- The extractor's totals are by span, not by milestone: engine-02's tickets ran inside the same days, so
  `tok_eq_totals`, `agent_types` and `test_runs` hold both. Only `tickets` and the per-ticket sums are engine-01's
  alone. The table says which is which.
- The two runs of 2026-11-25 are logged twice (HE-1's rounds appear doubled, so `review_rounds` shows a ticket with
  4 rounds that had 2), HE-54's lost round 1 makes it count as 2, and `full_runs` per ticket is empty for the early
  tickets.
- The 2026-12-04 refresh re-ran the extractor and re-read the metrics, `run.log` and the outliers list. It did not
  re-investigate F1 to F5 from scratch; what changed since 2026-12-02 is added to each under "Since".
- The last refresh of 2026-12-04 (10:52Z, after HE-116 and HE-113) updated only the first three rows of the table
  and the header from the new metrics (span totals now: 76 implementers 121.2 M, 64 reviewers 14.8 M, 7 auditor
  runs 3.2 M, 27 filers 3.1 M). The other rows, among them the per-ticket sums and the gate times, stand as they
  were at the refresh before it.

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

**Since 2026-12-02.** Two more tickets were built and then parked on a decision their own body left open, and
each was resumed after the supervisor decided: HE-66 (which form the stored reference takes) and HE-86 (the
writer's form: parked after round 1 with a green gate and no other major, decided "as built", then a second
implementer for the rebase and a second review; 2.7 M and two rounds for a ticket whose code did not change).
HE-81 was parked before its claim because point 6 waited on HE-79's `.claude/` edits. The follow-ups step filed the question as HE-123 (inbox). Since
2026-12-02 design and technical decisions are the supervisor's, so the cheaper form of the change is that the
supervisor takes a ticket's open *Decisions* before the ticket is eligible.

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

**Since 2026-12-02.** Built as the ticket: HE-63 shipped on 2026-12-04 (fbe3923), and `scripts/loop-doctor` now
reports the loop lock. No second sighting. Nothing is left to decide here but the row.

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

**Since 2026-12-02: not held, and the cause above does not explain it.** With detached gates and fresh
single-turn agents in place, the HE-35 implementer of 2026-12-04 used 7.0 M at a peak context of 408 k in one turn
of 88 minutes (10% of this milestone's agent cost), and HE-49's two implementers 6.4 M together. Outside this
milestone's list, in the same span and under the same rules: HE-27 14.1 M (peak 639 k, one turn, 178 min), HE-28
7.2 M (475 k), HE-22 6.8 M (489 k), HE-6 6.6 M (466 k). The median implementer rose from 0.46 M to 0.73 M. Six
single-turn implementers above 400 k of context say the cost is inside one agent's run, not in its continuation.
What fills the context (the brief, whole-file reads, gate output, the catalogue) was not read from the
transcripts in a report-only run, so no diff is proposed. This is the lead to send to a transcript reader first in
the attended run: the pointers are under "Agents far above their type" in `.build/retro/engine-01/outliers.md`.
By cost it is now the first finding.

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

**Since 2026-12-02.** No run halted on a refusal (a denial inside an agent now parks its ticket), but the family
is still paid for. On 2026-12-04:

- HE-113 was parked with everything built but one step: its implementer may not run the gate-built
  `hearth-harness vendor`. This is the second sighting of HE-35's need; it is folded into HE-116 (a wrapper under
  `scripts/`), which now blocks HE-113.
- HE-125's reviewer and the follow-up filer each had a grep outside the repository refused (the gallery page),
  so one README claim went unverified twice.
- The auditor still has no Write tool: its report section and three drafts came back through the loop session,
  which wrote them (about 2,500 words in the second run of the day).
- One `loop-log` line of the loop session was refused, a `parked` line with parentheses in its detail, so
  `run.log` has HE-113's `denied` line and no `parked` line. The one-sentence diff above would have prevented it.

Later on 2026-12-04: HE-116 shipped the wrapper (`python3 -I scripts/harness.py`, two review rounds; round 1's
major was that the build record did not cover the resource bundles beside the binary), and HE-113 was resumed on
its rebased branch, ran `vendor` through the wrapper and shipped in one round. No call was denied in that run. The
agents' texts still do not name the wrapper's form (filed as HE-129), and the auditor, still without a Write tool,
again returned its report and one draft through the loop session.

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

Added on 2026-12-04:

- `scripts/retro/extract.py <M>` sums `tok_eq_totals`, `agent_types` and `test_runs` over the span, not over the
  milestone's tickets: 65.9 M of the 140.1 M agent cost in `engine-01.metrics.json` is other tickets' (see
  *Numbers*). Two milestones built in the same days cannot be told apart from the totals.
- HE-86's code and tests arrived in one commit and were never seen red; mutation had one mutant, which did not
  compile. The reviewer accepted it by reading. One sighting.
- An existing report with an empty *Decisions* table makes `/milestone:retro --report-only` re-extract and then
  skip to the attended discussion (Step 0.3), so an unattended run has no defined way to refresh a report. This
  refresh edited the numbers and added "Since" paragraphs.
- Six auditor runs in the span cost 2.9 M, five of them passes over engine-01; the last was told to read only
  the delta since the pass before.
- A ticket that waits on one landed and awaiting the owner (HE-113 on HE-35) is listed as `waiting` by
  `scripts/tickets queue`; the loop's own `landed` set made it eligible. It worked, by a rule that lives only in
  `auto.md`.
- A full gate run on `main` now takes about 18 minutes (validation 388 s, tsan 302 s, perf 214 s on the baseline
  of the 10:52Z run), so one `scripts/gate --wait` call of 600 s is always cut off and moved to the background by
  the harness. The loop session and the HE-113 implementer each waited a second time and lost nothing; the
  implementer bridged with an `until test -f` loop its own definition forbids and the launch paragraph allows.
- HE-116's implementer chose a staleness rule the ticket did not offer (a content record instead of mtime or an
  embedded commit). Reviewer and implementer recorded it on the ticket as open to the supervisor's overruling;
  second sighting of F1's family, at no cost this time.

## Decisions

| Finding | Decision |
|---|---|
| F1 | |
| F2 | |
| F3 | |
| F4 | |
| F5 | |
