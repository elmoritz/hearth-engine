#!/usr/bin/env python3
"""Mutation check over a branch's changed lines: would a test notice if this line were wrong?

  scripts/mutate.py --base REV [--max 24] [--seconds 600] [--case-factor 2] [--case-floor 60]
                    [--baseline-seconds 900] [--filter REGEX] [--out FILE] [--baseline-out FILE]
  scripts/mutate.py --self-test

For each line the branch added or changed under Sources/ (Swift and Metal), it makes one small
change at a time (a comparison, an operator, a blend factor, a constant), rebuilds, and runs the
tests. A mutant the tests fail on is killed. One they pass on SURVIVED: either no test asserts
that line's behaviour, or the change is equivalent. The reviewer decides which; this script only
reports. A mutant that does not compile is discarded (invalid), and so is one whose build was
stopped by --baseline-seconds: `invalid` counts both.

A mutant whose test run is stopped by the case limit is a TIMEOUT (E-GATE-7): no test judged it, so
it is neither killed nor survived, and it is counted and listed apart. The limit is not a constant:
the unmutated test run this script makes first is timed, and a mutant's run, which is the same
command with the same --filter, gets --case-factor times that, and --case-floor seconds at least.
--baseline-seconds (above 0) limits the unmutated test run and each mutant's build; an unmutated run
it stops ends the script like a red one, with a line that says it was stopped. A run that planned
mutants and in which none was killed or survived says so in a line after its TIMEOUT lines, whatever
its exit code.

The mutants are taken across the diff, not from its start (E-GATE-7): the changed mutable lines, in
file and line order, are visited middle first, then the middles of the two halves, and so on, each
with its first operator, then again with its second. --seconds is checked before each mutant, so
whatever the budget buys lies over the whole diff, and a shorter plan is the start of a longer one.

It edits the working tree and restores every file, also on an interrupt. It refuses a tree with
tracked changes, and nothing else may build in this checkout while it runs.

Every build and test runs in a session of its own through scripts/proctree.py, beside this script (HE-157,
E-GATE-8): a limit stops the command with its process group and everything that descends from it, SIGTERM then
SIGKILL after 5 seconds, so a `swift test` takes its `swiftpm-testing-helper` with it. A SIGINT or SIGTERM to this
script stops the command in flight the same way before it restores the tree and exits 130.

Before the first mutant it builds and runs the tests unmutated. When that baseline is red (E-GATE-2)
it prints one line per test that failed, with the test's first issue (the first eight tests, then a
count of the rest), and writes every baseline command with its whole output to --baseline-out; a
build that fails prints its error lines. A green baseline writes nothing there.

Exit codes: 0 ran (survivors or not; also a run whose mutants were all invalid, which says that it
judged nothing), 1 could not run (dirty tree, no package, a limit that is no limit, the unmutated
tests fail or do not end within --baseline-seconds), 2 ran and judged nothing: at least one mutant
was stopped by the case limit and none was killed or survived, 3 the tree was not restored (never
seen; the file names are printed). 2 is also what argparse exits with on an option it cannot read
(`--case-factor abc`), with its usage and no `mutation:` line; the gate fails the step on either.
"""
import argparse
import json
import math
import os
import re
import signal
import subprocess
import sys
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
# HE-157: every command runs through scripts/proctree.py, beside this script, so a limit stops its whole tree.
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
sys.dont_write_bytecode = True
import proctree  # noqa: E402

# (name, pattern, replacement). Spaces around binary operators keep generics, arrows and ranges out.
OPERATORS = [
    ("<= to <", r" <= ", " < "), (">= to >", r" >= ", " > "),
    ("< to <=", r" < ", " <= "), ("> to >=", r" > ", " >= "),
    ("== to !=", r" == ", " != "), ("!= to ==", r" != ", " == "),
    ("&& to ||", r" && ", " || "), ("|| to &&", r" \|\| ", " && "),
    ("+ to -", r" \+ ", " - "), ("- to +", r" - ", " + "),
    ("* to /", r" \* ", " / "), ("/ to *", r" / ", " * "),
    ("+= to -=", r" \+= ", " -= "), ("-= to +=", r" -= ", " += "),
    ("true to false", r"\btrue\b", "false"), ("false to true", r"\bfalse\b", "true"),
    ("min to max", r"\bmin\(", "max("), ("max to min", r"\bmax\(", "min("),
    ("floor to ceil", r"\bfloor\(", "ceil("), ("ceil to floor", r"\bceil\(", "floor("),
    (".one to .zero", r"\.one\b(?!Minus)", ".zero"), (".zero to .one", r"\.zero\b", ".one"),
    ("sourceAlpha to oneMinusSourceAlpha", r"\.sourceAlpha\b", ".oneMinusSourceAlpha"),
    ("oneMinusSourceAlpha to sourceAlpha", r"\.oneMinusSourceAlpha\b", ".sourceAlpha"),
    (".less to .greater", r"\.less\b", ".greater"), (".lessEqual to .less", r"\.lessEqual\b", ".less"),
    (".linear to .nearest", r"\.linear\b", ".nearest"), (".clampToEdge to .repeat", r"\.clampToEdge\b", ".repeat"),
    ("sin to cos", r"\bsin\(", "cos("), ("cos to sin", r"\bcos\(", "sin("),
    ("drop negation", r"(?<=[\s(])!(?=[A-Za-z_(])", ""),
    ("float literal doubled", r"(?<![\w.])(\d+\.\d+)(?![\w.])", lambda m: repr(float(m.group(1)) * 2 + 1)),
    ("int literal plus one", r"(?<![\w.])(\d+)(?![\w.]|\s*\.\.)", lambda m: str(int(m.group(1)) + 1)),
]
SKIP_LINE = re.compile(r"^\s*(//|/\*|\*|import |@|#|case \w+\s*$|\}|\{)|\b(let|var)\s+\w+\s*:\s*[\w.<>\[\]?]+\s*$")


# What `sh` returns as the exit code of a command its time limit stopped.
TIMED_OUT = 124


def sh(cmd, cwd=ROOT, timeout=None):
    """(exit code, output) of `cmd`, run in a session of its own (HE-157, E-GATE-8): at `timeout` the command, its
    process group and everything that descends from it are stopped, SIGTERM then SIGKILL, before this returns
    `TIMED_OUT`. A `swift test` stopped here takes its `swiftpm-testing-helper` with it."""
    code, out, timed_out = proctree.run(cmd, cwd=cwd, timeout=timeout)
    return (TIMED_OUT, "timeout") if timed_out else (code, out)


def outcome(code):
    """The state of a mutant that built, from its test run's exit code (E-GATE-7). A run the limit stopped was
    judged by no test: it is a timeout, never a kill."""
    if code == 0:
        return "survived"
    return "timeout" if code == TIMED_OUT else "killed"


def limits_error(factor, floor, baseline_limit):
    """Why these three are no limits, or None. A factor below 1 would stop an unmutated run, and so would a
    baseline limit of no seconds, which would then read as a red baseline."""
    if not (math.isfinite(factor) and factor >= 1):
        return "mutate: --case-factor must be a number of at least 1 (the case limit is that many times the unmutated run)"
    if not (math.isfinite(floor) and floor >= 0):
        return "mutate: --case-floor must be a number of seconds, 0 or more"
    if not baseline_limit > 0:
        return "mutate: --baseline-seconds must be a number of seconds above 0 (it limits the unmutated test run and each mutant's build)"
    return None


def case_limit(baseline_seconds, factor, floor):
    """Seconds one mutant's test run may take: `factor` times what the unmutated run of the same command took,
    and `floor` at least (E-GATE-7)."""
    return max(floor, factor * baseline_seconds)


def spread(n):
    """0..<n in the order the mutants are taken (E-GATE-7): the middle, then the middles of the two halves, and so
    on, breadth first. Every index once; the first k of it lie across the whole range for any k."""
    order, queue = [], [(0, n)]
    while queue:
        lo, hi = queue.pop(0)
        if lo < hi:
            mid = (lo + hi) // 2
            order.append(mid)
            queue += [(lo, mid), (mid + 1, hi)]
    return order


def changed_lines(base, root=ROOT):
    """{path: [line numbers]} added or changed since base under Sources/, Swift and Metal only."""
    code, out = sh(["git", "diff", "-U0", "--no-color", base, "HEAD", "--", "Sources"], cwd=root)
    if code != 0:
        raise SystemExit("mutate: git diff failed: " + out.strip())
    return parse_diff(out)


def parse_diff(out):
    files, path = {}, None
    for line in out.splitlines():
        if line.startswith("+++ "):
            p = line[4:].strip()
            path = p[2:] if p.startswith("b/") else None
            if path and not re.search(r"\.(swift|metal)$", path):
                path = None
        elif line.startswith("@@") and path:
            m = re.search(r"\+(\d+)(?:,(\d+))?", line)
            start, count = int(m.group(1)), int(m.group(2) or 1)
            files.setdefault(path, []).extend(range(start, start + count))
    return files


def strip_strings(code):
    """Blank out string literals so an operator inside one is never mutated; keeps column positions."""
    return re.sub(r'"(?:\\.|[^"\\])*"', lambda m: '"' + " " * (len(m.group(0)) - 2) + '"', code)


def mutants_for_line(text):
    """[(operator name, mutated line)] for one source line; at most one site per operator."""
    if SKIP_LINE.search(text):
        return []
    cut = text.find("//")
    code, tail = (text, "") if cut < 0 else (text[:cut], text[cut:])
    masked = strip_strings(code)
    out = []
    for name, pattern, repl in OPERATORS:
        m = re.search(pattern, masked)
        if not m:
            continue
        new = repl(m) if callable(repl) else repl
        mutated = code[:m.start()] + new + code[m.end():] + tail
        if mutated != text:
            out.append((name, mutated))
    return out


def ordered(per_line, limit):
    """The first `limit` mutants of `per_line` (one list of mutants per line, in file and line order) in the order
    they are run: every line's first mutant in `spread` order, then every line's second, and so on."""
    picked, depth, order = [], 0, spread(len(per_line))
    deepest = max([len(group) for group in per_line] + [0])
    while len(picked) < limit and depth < deepest:
        picked += [per_line[i][depth] for i in order if depth < len(per_line[i])]
        depth += 1
    return picked[:max(0, limit)]


def plan(files, limit, root=ROOT):
    """([(path, line, operator, mutated line)] in run order, the number of possible mutants). The order is
    `ordered`'s: across the whole diff, so a budget that ends the run early has still sampled all of it."""
    per_line = []
    for path in sorted(files):
        try:
            with open(os.path.join(root, path), encoding="utf-8") as f:
                lines = f.read().split("\n")
        except OSError:
            continue
        for n in sorted(set(files[path])):
            if n <= len(lines):
                ms = mutants_for_line(lines[n - 1])
                if ms:
                    per_line.append([(path, n, name, new) for name, new in ms])
    return ordered(per_line, limit), sum(len(x) for x in per_line)


# Swift Testing: `Test "<name>" recorded an issue [with 1 argument value ...] at <file>:<line>:<col>: <message>`
# and `Test "<name>" failed after <seconds> seconds with <n> issue(s).` The run's closing line starts `Test run`.
# A line is one of these only from its start, after the one symbol Swift Testing may put first: a suite's line
# (`Suite "Golden Test Suite" failed after ...`) and a detail line that quotes the phrase name no test.
NAMED = re.compile(r'\s*(?:\S\s+)?Test (".*?"|\S+) (recorded an issue|failed after)\b(.*)$')
LISTED = 8


def failed_tests(out):
    """[(name, issues, first issue)] for every test the output names as failed, in order of first appearance."""
    found = {}
    for line in out.splitlines():
        m = NAMED.match(line)
        if not m:
            continue
        entry = found.setdefault(m.group(1), [0, ""])
        if m.group(2) == "recorded an issue":
            entry[0] += 1
            entry[1] = entry[1] or m.group(3).strip()
    return [(name, n, first) for name, (n, first) in found.items()]


def baseline_report(stage, out, kept):
    """What a red baseline prints: the head line the gate's step line quotes, `kept` (where the whole output is),
    then one line per failed test (the first eight, then a count of the rest) and the run's closing line. A run
    that has no closing line died before its end: its last `error:` line, or else its last line, stands there
    instead, so it does not read as an ordinary failure. An output that names no test (a build failure, a crash)
    gives its `error:` lines, and without those its last eight lines. At most 13 lines. A test run the baseline
    limit stopped (stage `limit`, E-GATE-7) is not said to have failed: its head line says it did not end."""
    verb = {"build": "build", "limit": "end within --baseline-seconds"}.get(stage, "pass")
    lines = ["mutate: the unmutated tests do not %s; fix that first" % verb, kept]
    tests = failed_tests(out)
    if not tests:
        errors = list(dict.fromkeys(l.strip() for l in out.splitlines() if re.search(r"\berror:", l)))
        return lines + (errors[:LISTED] or out.splitlines()[-8:])
    lines.append("mutate: %d test%s failed:" % (len(tests), "" if len(tests) == 1 else "s"))
    for name, n, first in tests[:LISTED]:
        issues = "%d issue%s, first %s" % (n, "" if n == 1 else "s", first[:240]) if n else "failed, no issue line"
        lines.append("  Test %s: %s" % (name, issues))
    if len(tests) > LISTED:
        lines.append("  ... and %d more" % (len(tests) - LISTED))
    closing = [l for l in out.splitlines() if re.search(r"Test run with .* failed after", l)]
    if closing:
        lines.append(closing[-1][closing[-1].index("Test run with"):])
    else:
        said = [l.strip() for l in out.splitlines() if l.strip()]
        errors = [l for l in said if re.search(r"\berror:", l)]
        lines.append("mutate: the run did not end; its output ends: " + (errors or said)[-1][:240])
    return lines


def keep_baseline(path, runs):
    """Writes every baseline command with its exit code and whole output to `path`; returns the line saying so."""
    if not path:
        return "mutate: the whole output was not kept; pass --baseline-out FILE to keep it"
    try:
        os.makedirs(os.path.dirname(os.path.abspath(path)), exist_ok=True)
        with open(path, "w", encoding="utf-8") as f:
            for cmd, code, out in runs:
                f.write("$ %s\n%s\n[exit %s]\n" % (" ".join(cmd), out, code))
    except OSError as x:
        return "mutate: the whole output could not be kept in %s: %s" % (path, type(x).__name__)
    return "mutate: the whole output is in %s" % path


BUILD = ["swift", "build", "--build-tests", "--enable-code-coverage"]


def run_mutants(picked, originals, test, limit, budget, build_limit, root=ROOT, shell=sh, clock=time.monotonic):
    """Builds and tests each mutant of `picked` in turn and returns their results. A mutant is started while no
    more than `budget` seconds have passed since the first; its test run may take `limit` seconds. Every file is
    put back after its mutant; `originals` holds the text of each file touched, for the caller's restore. A
    build that fails and a build `build_limit` stopped are both `invalid`: the mutant's tests are not run."""
    results, started = [], clock()
    for path, n, name, new in picked:
        if clock() - started > budget:
            break
        full = os.path.join(root, path)
        if path not in originals:
            with open(full, encoding="utf-8") as f:
                originals[path] = f.read()
        lines = originals[path].split("\n")
        old = lines[n - 1]
        lines[n - 1] = new
        with open(full, "w", encoding="utf-8") as f:
            f.write("\n".join(lines))
        code, out = shell(BUILD, timeout=build_limit)
        state = "invalid" if code != 0 else outcome(shell(test, timeout=limit)[0])
        with open(full, "w", encoding="utf-8") as f:
            f.write(originals[path])
        results.append({"file": path, "line": n, "operator": name, "state": state,
                        "was": old.strip(), "became": new.strip()})
    return results


NOTHING_JUDGED = ("mutate: no mutant was judged: every one that built was stopped by the case limit, "
                  "so this run shows nothing about the changed lines")
NONE_TESTED = ("mutate: no mutant was judged: none got as far as its tests, "
               "so this run shows nothing about the changed lines")
BASELINE_STOPPED = "mutate: the unmutated test run was stopped after %s s"


def closing(results):
    """The last line of a run in which no mutant was killed or survived, or None (E-GATE-7): one wording when the
    case limit stopped mutants, which is the run `verdict` fails, another when none was tested at all (every one
    invalid, or none started)."""
    states = {r["state"] for r in results}
    if states & {"killed", "survived"}:
        return None
    return NOTHING_JUDGED if "timeout" in states else NONE_TESTED


def verdict(results):
    """The exit code of a run that restored its tree (E-GATE-7): 2 when a mutant was stopped by the case limit
    and none was killed or survived, 0 otherwise."""
    states = {r["state"] for r in results}
    return 2 if "timeout" in states and not states & {"killed", "survived"} else 0


def summary(results, total, planned, elapsed, limit, factor, baseline):
    """What a run prints: the head line with the four states counted apart and the case limit beside the time it
    was derived from, one SURVIVED line per survivor, one TIMEOUT line per mutant the limit stopped, and the
    closing line of a run that judged nothing (`closing`)."""
    count = lambda s: sum(1 for r in results if r["state"] == s)
    lines = ["mutation: %d of %d possible mutants run (%d planned, %ds): %d killed, %d survived, %d timed out, %d invalid; "
             "case limit %.1fs (%g x the unmutated run's %.1fs)" % (
                 len(results), total, planned, int(elapsed), count("killed"), count("survived"), count("timeout"),
                 count("invalid"), limit, factor, baseline)]
    for label, state in (("SURVIVED", "survived"), ("TIMEOUT", "timeout")):
        lines += ["%s %s:%d [%s] `%s` -> `%s`" % (label, r["file"], r["line"], r["operator"], r["was"], r["became"])
                  for r in results if r["state"] == state]
    last = closing(results)
    return lines + ([last] if last else [])


def restore(originals, root=ROOT):
    """Writes every file `originals` holds back as it was."""
    for path, text in originals.items():
        with open(os.path.join(root, path), "w", encoding="utf-8") as f:
            f.write(text)


def on_signal(originals, root=ROOT):
    """From the first build on, SIGINT and SIGTERM stop the command in flight with its tree (it is in a session of
    its own, which the signal did not reach; HE-157), put back the files of `originals` and exit 130."""
    def interrupted(*_):
        proctree.stop_live()
        restore(originals, root)
        print("mutate: interrupted; tree restored")
        sys.exit(130)
    signal.signal(signal.SIGINT, interrupted)
    signal.signal(signal.SIGTERM, interrupted)


def run(a):
    refused = limits_error(a.case_factor, a.case_floor, a.baseline_seconds)
    if refused:
        print(refused)
        return 1
    if not os.path.isfile(os.path.join(ROOT, "Package.swift")):
        print("mutate: no Package.swift; nothing to mutate")
        return 1
    code, out = sh(["git", "status", "--porcelain", "--untracked-files=no"])
    if out.strip():
        print("mutate: tracked changes in the tree; commit first\n" + out.rstrip())
        return 1
    files = changed_lines(a.base)
    picked, total = plan(files, a.max)
    if not picked:
        print("mutate: 0 mutants (no mutable changed line under Sources/)")
        return 0
    test = ["swift", "test", "--skip-build"] + (["--filter", a.filter] if a.filter else [])
    originals = {}
    on_signal(originals)
    runs, baseline, stage = [(BUILD,) + sh(BUILD)], 0.0, "build"
    if runs[-1][1] == 0:
        # E-GATE-7: the unmutated run of the command every mutant gets is timed; the case limit follows it.
        before = time.monotonic()
        code, out = sh(test, timeout=a.baseline_seconds)
        baseline, stage = time.monotonic() - before, "test"
        if code == TIMED_OUT:
            # Stopped, not failed: said as that, so the report does not claim a test went red.
            out, stage = BASELINE_STOPPED % a.baseline_seconds, "limit"
        runs.append((test, code, out))
    if runs[-1][1] != 0:
        kept = keep_baseline(a.baseline_out, runs)
        print("\n".join(baseline_report(stage, runs[-1][2], kept)))
        return 1
    limit = case_limit(baseline, a.case_factor, a.case_floor)
    results, started = [], time.monotonic()
    try:
        results = run_mutants(picked, originals, test, limit, a.seconds, a.baseline_seconds)
    finally:
        restore(originals)
    sh(BUILD)
    code, out = sh(["git", "status", "--porcelain", "--untracked-files=no"])
    print("\n".join(summary(results, total, len(picked), time.monotonic() - started, limit, a.case_factor, baseline)))
    if a.out:
        os.makedirs(os.path.dirname(os.path.abspath(a.out)), exist_ok=True)
        with open(a.out, "w") as f:
            json.dump({"base": a.base, "possible": total, "results": results}, f, indent=1)
    if out.strip():
        print("mutate: TREE NOT RESTORED:\n" + out.rstrip())
        return 3
    return verdict(results)


def baseline_checks():
    """E-GATE-2: the pure half of a red baseline. The wording is Swift Testing's, from a red run of this suite."""
    import tempfile
    sym = chr(0x100884) + "  "
    issue = lambda name, where="T.swift:12:9", what="Expectation failed: a == b": (
        '%sTest "%s" recorded an issue at %s: %s' % (sym, name, where, what))
    passed = ['%sTest "p %d" passed after 0.001 seconds.' % (sym, i) for i in range(18)]
    end = "Test run with 19 tests in 2 suites failed after 0.500 seconds with 1 issue."
    # The HE-66 shape: the one issue is 20 lines from the end, so the old print (the last eight) named nothing.
    red = "\n".join([sym + "Test run started.", issue("a stand-in that fails")] + passed + [sym + end]) + "\n"
    old_print = "\n".join(red.splitlines()[-8:])
    report = baseline_report("test", red, "KEPT")
    nine = "\n".join([issue("t%d" % i) for i in range(9)] + [sym + end])
    eight = "\n".join([issue("t%d" % i) for i in range(8)] + [sym + end])
    errors = "\n".join(["a.swift:%d:1: error: no" % (i // 2) for i in range(20)] + ["tail"])
    plain = "\n".join("line %d" % i for i in range(1, 13))
    checks = [
        ("no test named in nothing", failed_tests("") == []),
        ("no test named in a green run", failed_tests(
            '%sTest "p" passed after 0.1 seconds.\n%sTest run with 1 test in 1 suite passed after 0.1 seconds.' % (sym, sym)) == []),
        ("one issue names its test", failed_tests(red) == [('"a stand-in that fails"', 1, "at T.swift:12:9: Expectation failed: a == b")]),
        ("issues of one test are counted, the first is kept", failed_tests(
            issue("a", "A.swift:1:1", "one") + "\n" + issue("b") + "\n    " + issue("a", "A.swift:2:2", "two"))
         == [('"a"', 2, "at A.swift:1:1: one"), ('"b"', 1, "at T.swift:12:9: Expectation failed: a == b")]),
        ("a test that only failed is named with no issue", failed_tests(
            'Test "q" failed after 60.000 seconds with 1 issue.') == [('"q"', 0, "")]),
        ("an argument value and an unquoted name", failed_tests(
            'Test "s" recorded an issue with 1 argument value 3 at S.swift:4:5: no\nTest redQuad() recorded an issue at Q.swift:9:9: no')
         == [('"s"', 1, "with 1 argument value 3 at S.swift:4:5: no"), ("redQuad()", 1, "at Q.swift:9:9: no")]),
        ("the closing line is not a test", failed_tests(sym + end) == []),
        ("a red run's report", report == [
            "mutate: the unmutated tests do not pass; fix that first", "KEPT", "mutate: 1 test failed:",
            '  Test "a stand-in that fails": 1 issue, first at T.swift:12:9: Expectation failed: a == b', end]),
        ("negative control: the failing line is 20 from the end and the old print lacks it",
         "a stand-in that fails" in red.splitlines()[-20] and "a stand-in that fails" not in old_print
         and any("a stand-in that fails" in l for l in report)),
        ("eight tests are all listed", len(baseline_report("test", eight, "K")) == 12
         and not any("more" in l for l in baseline_report("test", eight, "K"))),
        ("the ninth is counted", baseline_report("test", nine, "K")[10:] == ['  Test "t7": 1 issue, first at T.swift:12:9: '
                                                                              "Expectation failed: a == b", "  ... and 1 more", end]
         and len(baseline_report("test", nine, "K")) == 13),
        ("a long first issue is cut at 240", baseline_report("test", issue("w", what="x" * 400), "K")[3]
         == '  Test "w": 1 issue, first ' + ("at T.swift:12:9: " + "x" * 400)[:240]),
        ("a run that died ends at its last error line", baseline_report(
            "test", issue("w") + "\nerror: one\n  error: Exited with unexpected signal code 11  \nlast\n\n", "K")[2:]
         == ["mutate: 1 test failed:", '  Test "w": 1 issue, first at T.swift:12:9: Expectation failed: a == b',
             "mutate: the run did not end; its output ends: error: Exited with unexpected signal code 11"]),
        ("a run that died with no error line ends at its last line", baseline_report("test", issue("w") + "\n" + "y" * 300 + "\n", "K")[-1]
         == "mutate: the run did not end; its output ends: " + "y" * 240),
        ("a closing line leaves an error line out", baseline_report("test", issue("w") + "\nerror: one\n" + end, "K")[4:] == [end]),
        ("a suite's line names no test", failed_tests(sym + 'Suite "Golden Test Suite" failed after 0.2 seconds with 1 issue.') == []
         and failed_tests('Suite "Unit Test Suite" recorded an issue at S.swift:1:1: no') == []),
        ("a detail line that quotes the phrase names no test", failed_tests(
            chr(0x100135) + '  line → "Test "x" recorded an issue at X.swift:1:1: no"\n'
            + chr(0x100135) + '    said → Test "y" failed after 1 second') == []),
        ("an indented line with its symbol and a line without one are tests", failed_tests(
            "    " + issue("a") + '\nTest "b" failed after 1 second with 1 issue.')
         == [('"a"', 1, "at T.swift:12:9: Expectation failed: a == b"), ('"b"', 0, "")]),
        ("a build failure prints its error lines once, eight at most", baseline_report("build", errors, "K")
         == ["mutate: the unmutated tests do not build; fix that first", "K"] + ["a.swift:%d:1: error: no" % i for i in range(8)]),
        ("no test and no error: the last eight lines", baseline_report("test", plain, "K")
         == ["mutate: the unmutated tests do not pass; fix that first", "K"] + ["line %d" % i for i in range(5, 13)]),
        ("a timeout keeps what there is", baseline_report("test", "timeout", "K")[2:] == ["timeout"]),
        ("E-GATE-7 an unmutated run the baseline limit stopped is said to be stopped, not red",
         baseline_report("limit", BASELINE_STOPPED % 900, "K")
         == ["mutate: the unmutated tests do not end within --baseline-seconds; fix that first", "K",
             "mutate: the unmutated test run was stopped after 900 s"]),
        ("no path, nothing kept", keep_baseline(None, [(["x"], 1, "o")])
         == "mutate: the whole output was not kept; pass --baseline-out FILE to keep it"),
    ]
    with tempfile.TemporaryDirectory() as tmp:
        path = os.path.join(tmp, "run", "baseline.log")
        said = keep_baseline(path, [(["swift", "build"], 0, "built\n"), (["swift", "test"], 1, red)])
        with open(path, encoding="utf-8") as f:
            text = f.read()
        checks.append(("every command is kept with its code and whole output", said == "mutate: the whole output is in " + path
                       and text == "$ swift build\nbuilt\n\n[exit 0]\n$ swift test\n" + red + "\n[exit 1]\n"))
        under_a_file = os.path.join(path, "below", "baseline.log")
        checks.append(("a path that cannot be written is said, not raised", keep_baseline(under_a_file, [(["x"], 1, "o")])
                       == "mutate: the whole output could not be kept in %s: NotADirectoryError" % under_a_file))
    return checks


def timeout_checks():
    """E-GATE-7: a stopped mutant is no kill, the limit follows the unmutated run, the mutants lie across the diff.
    The loop runs here on a recorded shell and a stand-in clock, over files of its own."""
    import random
    import tempfile
    nan, inf = float("nan"), float("inf")
    factor_said = "mutate: --case-factor must be a number of at least 1 (the case limit is that many times the unmutated run)"
    floor_said = "mutate: --case-floor must be a number of seconds, 0 or more"
    baseline_said = ("mutate: --baseline-seconds must be a number of seconds above 0 "
                     "(it limits the unmutated test run and each mutant's build)")
    result = lambda state, line=2: {"file": "Sources/E/A.swift", "line": line, "operator": "< to <=", "state": state,
                                    "was": "a < b", "became": "a <= b"}
    said = lambda states: summary([result(s, i + 2) for i, s in enumerate(states)], 9, 4, 607.9, 380.4, 2.0, 190.2)
    head = lambda counts: ("mutation: %d of 9 possible mutants run (4 planned, 607s): %s; case limit 380.4s "
                           "(2 x the unmutated run's 190.2s)" % counts)
    row = lambda label, line: "%s Sources/E/A.swift:%d [< to <=] `a < b` -> `a <= b`" % (label, line)
    # The rule the script had until HE-156: every non-zero code counted as a kill in the head line.
    old_rule = lambda code: "survived" if code == 0 else "killed"
    rng = random.Random(156)
    gaps_hold = True
    for _ in range(1000):
        n = rng.randint(1, 400)
        k = rng.randint(1, n)
        first = sorted(spread(n)[:k])
        gaps = [first[0]] + [b - a - 1 for a, b in zip(first, first[1:])] + [n - 1 - first[-1]]
        gaps_hold = gaps_hold and max(gaps) <= 2 * -(-n // k)
    prefixes_hold = True
    for _ in range(1000):
        per_line = [["%d.%d" % (i, d) for d in range(rng.randint(1, 4))] for i in range(rng.randint(0, 30))]
        whole = ordered(per_line, 10 ** 6)
        k = rng.randint(0, len(whole) + 2)
        prefixes_hold = (prefixes_hold and ordered(per_line, k) == whole[:k]
                         and sorted(whole) == sorted(m for group in per_line for m in group))
    three = [["a1", "a2"], ["b1"], ["c1", "c2", "c3"]]
    checks = [
        ("a run that passes survives, one that fails is killed, one the limit stopped is a timeout",
         [outcome(c) for c in (0, 1, 2, -9, TIMED_OUT)] == ["survived", "killed", "killed", "killed", "timeout"]),
        ("negative control: the old rule counts the stopped run as killed", old_rule(TIMED_OUT) == "killed"
         and outcome(TIMED_OUT) != "killed"),
        ("the case limit is the factor times the unmutated run", case_limit(190.0, 2.0, 60.0) == 380.0),
        ("the floor holds below it, and for an unmutated run of no time", case_limit(10.0, 2.0, 60.0) == 60.0
         and case_limit(0.0, 2.0, 60.0) == 60.0),
        ("at the tie the limit is both, just over it the factor's", case_limit(30.0, 2.0, 60.0) == 60.0
         and case_limit(30.5, 2.0, 60.0) == 61.0),
        ("a factor of one and no floor is the unmutated time", case_limit(190.0, 1.0, 0.0) == 190.0
         and case_limit(0.0, 1.0, 0.0) == 0.0),
        ("the defaults and the least of each are limits", limits_error(2.0, 60.0, 900) is None and limits_error(1.0, 0.0, 1) is None),
        ("a factor below one, or none, is refused", [limits_error(f, 60.0, 900) for f in (0.99, 0.0, -2.0, nan, inf)] == [factor_said] * 5),
        ("a floor below zero, or none, is refused", [limits_error(2.0, f, 900) for f in (-0.01, nan, inf)] == [floor_said] * 3),
        ("a baseline limit of no seconds, below none, or no number is refused",
         [limits_error(2.0, 60.0, s) for s in (0, -1, -900, nan)] == [baseline_said] * 4),
        ("the factor is said before the floor, the floor before the baseline limit",
         limits_error(0.5, -1.0, 0) == factor_said and limits_error(2.0, -1.0, 0) == floor_said),
        ("nothing and one line spread to themselves", spread(0) == [] and spread(1) == [0] and spread(2) == [1, 0]),
        ("twelve lines: the middle, the middles of the halves, and on", spread(12) == [6, 3, 9, 1, 5, 8, 11, 0, 2, 4, 7, 10]),
        ("the spread is every index once", all(sorted(spread(n)) == list(range(n)) for n in range(201))),
        ("the first k of the spread leave no gap longer than twice n / k (1000 seeded cases)", gaps_hold),
        ("every line's first mutant in spread order, then the second ones", ordered(three, 99)
         == ["b1", "a1", "c1", "a2", "c2", "c3"]),
        ("a plan of no mutants, of fewer than none, and of no lines is empty", ordered(three, 0) == []
         and ordered(three, -1) == [] and ordered([], 5) == []),
        ("the limit cuts inside a pass", ordered(three, 4) == ["b1", "a1", "c1", "a2"] and ordered(three, 6) == ordered(three, 7)),
        ("a shorter plan is the start of a longer one, and the whole plan is every mutant once (1000 seeded cases)", prefixes_hold),
        ("the head line counts the four states apart and names the limit", said(["killed", "survived", "timeout", "invalid"])
         == [head((4, "1 killed, 1 survived, 1 timed out, 1 invalid")), row("SURVIVED", 3), row("TIMEOUT", 4)]),
        ("survivors are listed before timeouts", said(["timeout", "survived", "timeout", "survived"])
         == [head((4, "0 killed, 2 survived, 2 timed out, 0 invalid")), row("SURVIVED", 3), row("SURVIVED", 5),
             row("TIMEOUT", 2), row("TIMEOUT", 4)]),
        ("a run of only timeouts says that it judged nothing", said(["timeout", "timeout"])
         == [head((2, "0 killed, 0 survived, 2 timed out, 0 invalid")), row("TIMEOUT", 2), row("TIMEOUT", 3), NOTHING_JUDGED]),
        ("a run with no result says that none was tested", said([])
         == [head((0, "0 killed, 0 survived, 0 timed out, 0 invalid")), NONE_TESTED]),
        ("a run of only invalid mutants says that none was tested", said(["invalid", "invalid"])
         == [head((2, "0 killed, 0 survived, 0 timed out, 2 invalid")), NONE_TESTED]),
        ("a kill or a survivor leaves the closing line out, beside whatever else",
         [closing([result(s), result("invalid"), result("timeout")]) for s in ("killed", "survived")] == [None, None]
         and closing([result("timeout"), result("invalid")]) == NOTHING_JUDGED and NONE_TESTED != NOTHING_JUDGED),
        ("only timeouts, or timeouts and invalid mutants, judged nothing: exit 2",
         verdict([result("timeout")]) == 2 and verdict([result("timeout"), result("invalid")]) == 2),
        ("a kill or a survivor beside a timeout is a run: exit 0", verdict([result("timeout"), result("killed")]) == 0
         and verdict([result("survived"), result("timeout")]) == 0),
        ("no timeout is a run whatever else: exit 0", [verdict([result(s)]) for s in ("killed", "survived", "invalid")] == [0, 0, 0]
         and verdict([]) == 0),
    ]
    with tempfile.TemporaryDirectory() as tmp:
        # A fixture diff: lines 2 to 7 of A.swift and 1 to 6 of B.swift are new, twelve mutable lines, two mutants each.
        diff = ("+++ b/Sources/E/A.swift\n@@ -1,0 +2,6 @@\n" + "+x\n" * 6 + "+++ b/Sources/E/B.swift\n@@ -0,0 +1,6 @@\n" + "+x\n" * 6)
        texts = {"Sources/E/A.swift": "func a(_ x: Int) -> Int {\n" + "".join("    if x < %d { return %d }\n" % (i, i) for i in range(10, 16)) + "    return x\n}\n",
                 "Sources/E/B.swift": "".join("let b%d = c < %d\n" % (i, i) for i in range(20, 26))}
        os.makedirs(os.path.join(tmp, "Sources", "E"))
        for path, text in texts.items():
            with open(os.path.join(tmp, path), "w", encoding="utf-8") as f:
                f.write(text)
        def on_disk():
            found = {}
            for path in texts:
                with open(os.path.join(tmp, path), encoding="utf-8") as f:
                    found[path] = f.read()
            return found

        files = parse_diff(diff)
        picked, total = plan(files, 3, tmp)
        whole, _ = plan(files, 24, tmp)
        a, b = "Sources/E/A.swift", "Sources/E/B.swift"
        checks += [
            ("three mutants of a twelve-line fixture diff are its middle and the middles of its halves, not its first lines",
             [(p, n, name) for p, n, name, _ in picked] == [(b, 1, "< to <="), (a, 5, "< to <="), (b, 4, "< to <=")] and total == 24),
            ("the first twelve of the whole plan are the twelve lines, the rest their second mutants",
             sorted((p, n) for p, n, _, _ in whole[:12]) == [(a, n) for n in range(2, 8)] + [(b, n) for n in range(1, 7)]
             and {name for _, _, name, _ in whole[:12]} == {"< to <="} and {name for _, _, name, _ in whole[12:]} == {"int literal plus one"}
             and whole[:3] == picked and len(whole) == 24),
            ("a line past the end of its file and a file that is gone give no mutant",
             plan({a: [2, 99], "Sources/E/Gone.swift": [1]}, 5, tmp)[1] == 2),
        ]

        def loop(codes, clock, budget=600):
            """Runs the three mutants on a shell that answers `codes` in turn; -> (states, what the shell saw)."""
            seen, answers, readings, originals = [], list(codes), list(clock), {}

            def shell(cmd, timeout=None):
                mutated = [path for path, text in on_disk().items() if text != texts[path]]
                seen.append((cmd[1], timeout, mutated))
                return answers.pop(0), ""

            results = run_mutants(picked, originals, ["swift", "test", "--skip-build"], 380.5, budget, 900,
                                  root=tmp, shell=shell, clock=lambda: readings.pop(0))
            return [r["state"] for r in results], seen, results, originals

        states, seen, results, originals = loop([0, 1, 0, TIMED_OUT, 1, 0, 0], [0, 0, 0, 0])
        checks += [
            ("the loop: a failing run is killed, a stopped one a timeout, a mutant that does not build invalid",
             states == ["killed", "timeout", "invalid"]),
            ("each mutant is built and tested with one file changed, the build under its limit and the tests under the case limit",
             seen == [("build", 900, [b]), ("test", 380.5, [b]), ("build", 900, [a]), ("test", 380.5, [a]), ("build", 900, [b])]),
            ("every file is as it was after its mutant, and the originals are kept for the restore",
             on_disk() == texts and originals == texts),
            ("a result names the line as it was and as it became", results[0] == {
                "file": b, "line": 1, "operator": "< to <=", "state": "killed", "was": "let b20 = c < 20", "became": "let b20 = c <= 20"}),
            ("a build the build limit stopped is invalid like one that fails, and its tests are not run",
             loop([TIMED_OUT, 0, 0, 0, 0], [0, 0, 0, 0])[:2]
             == (["invalid", "survived", "survived"],
                 [("build", 900, [b]), ("build", 900, [a]), ("test", 380.5, [a]), ("build", 900, [b]), ("test", 380.5, [b])])),
            ("a mutant is started at the budget and not after it",
             loop([0, 0, 0, 0, 0, 0], [0, 0, 10, 10.5], budget=10)[0] == ["survived", "survived"]
             and loop([0, 0, 0, 0, 0, 0], [0, 0, 0, 0], budget=0)[0] == ["survived"] * 3
             and loop([], [5, 5.001], budget=0)[0] == []),
        ]
    return checks


def process_checks():
    """E-GATE-8 (HE-157): a command this script stops at its limit takes its whole tree with it. The fixture is
    proctree's: a parent whose child ignores SIGTERM and allocates in a loop."""
    import tempfile
    checks = []
    with tempfile.TemporaryDirectory() as tmp:
        pids_file = os.path.join(tmp, "limit.pids")
        said = sh(proctree.fixture_command(pids_file), cwd=tmp, timeout=2)
        pids = proctree.fixture_pids(pids_file, 0)
        checks.append(("E-GATE-8 a command whose child ignores SIGTERM and allocates is stopped at its limit through "
                       "mutate.sh, both pids gone", said == (TIMED_OUT, "timeout") and pids is not None and proctree.gone(pids)))
        proctree.kill_quietly(pids or ())

        # What `sh` was until HE-157: the limit kills the direct child alone.
        old_file = os.path.join(tmp, "old.pids")
        try:
            subprocess.run(proctree.fixture_command(old_file), cwd=tmp, capture_output=True, text=True, timeout=2)
            old_stopped = False
        except subprocess.TimeoutExpired:
            old_stopped = True
        old = proctree.fixture_pids(old_file, 0)
        rows = proctree.table()
        checks.append(("E-GATE-8 negative control: subprocess.run with a timeout leaves the child alive",
                       old_stopped and old is not None and not proctree.alive(old[0], rows) and proctree.alive(old[1], rows)))
        proctree.kill_quietly(old or ())

        # A signal to the script stops the command in flight with its tree and puts the files back.
        here = os.path.dirname(os.path.abspath(__file__))
        with open(os.path.join(tmp, "a.txt"), "w") as f:
            f.write("mutated")
        signalled_file = os.path.join(tmp, "signalled.pids")
        body = ("import sys\nsys.path.insert(0, sys.argv[1])\nsys.dont_write_bytecode = True\nimport mutate, proctree\n"
                "mutate.on_signal({'a.txt': 'before'}, root=sys.argv[2])\n"
                "mutate.sh(proctree.fixture_command(sys.argv[3]), cwd=sys.argv[2])\n")
        p = subprocess.Popen([sys.executable, "-I", "-c", body, here, tmp, signalled_file], stdout=subprocess.PIPE,
                             stderr=subprocess.STDOUT, text=True)
        signalled = proctree.fixture_pids(signalled_file)
        p.send_signal(signal.SIGTERM)
        out = p.communicate(timeout=60)[0]
        with open(os.path.join(tmp, "a.txt")) as f:
            text = f.read()
        checks.append(("E-GATE-8 a SIGTERM to the script stops the command in flight with its tree, restores and exits 130",
                       p.returncode == 130 and out == "mutate: interrupted; tree restored\n" and text == "before"
                       and signalled is not None and proctree.gone(signalled)))
        proctree.kill_quietly(signalled or ())
    return checks


def self_test():
    names = lambda text: [n for n, _ in mutants_for_line(text)]
    one = lambda text, name: dict(mutants_for_line(text)).get(name)
    checks = [
        ("comparison", one("    if x < lo { return lo }", "< to <=") == "    if x <= lo { return lo }"),
        ("generic untouched", names("    let a: Array<Int> = f()") == []),
        ("arrow untouched", "> to >=" not in names("    func f() -> Int { g() }")),
        ("comment skipped", names("    // a < b") == []),
        ("trailing comment kept", one("    a + b // sum", "+ to -") == "    a - b // sum"),
        ("string untouched", names('    log("a < b && c")') == []),
        ("blend factor", one("    d.sourceRGBBlendFactor = .one", ".one to .zero") == "    d.sourceRGBBlendFactor = .zero"),
        ("oneMinus is not .one", ".one to .zero" not in names("    d.destinationRGBBlendFactor = .oneMinusSourceAlpha")),
        ("oneMinus flips", one("    f = .oneMinusSourceAlpha", "oneMinusSourceAlpha to sourceAlpha") == "    f = .sourceAlpha"),
        ("float literal", one("    return a * 0.5", "float literal doubled") == "    return a * 2.0"),
        ("int literal", one("    let n = count / 2", "int literal plus one") == "    let n = count / 3"),
        ("range bound untouched", "int literal plus one" not in names("    for i in 0..<n {")),
        ("member digits untouched", "int literal plus one" not in names("    let v = p.x0")),
        ("negation", one("    if !ready { return }", "drop negation") == "    if ready { return }"),
        ("import skipped", names("import Metal") == []),
        ("diff parsed", parse_diff("+++ b/Sources/E/A.swift\n@@ -3,0 +4,2 @@\n+a\n+b\n+++ b/Sources/E/x.png\n@@ -1 +1 @@\n"
                                   "+++ b/Sources/E/s.metal\n@@ -9 +9 @@\n") == {"Sources/E/A.swift": [4, 5], "Sources/E/s.metal": [9]}),
    ]
    checks += baseline_checks()
    checks += timeout_checks()
    checks += process_checks()
    failed = [n for n, ok in checks if not ok]
    for n in failed:
        print("FAIL " + n)
    print("mutate self-test: %d/%d" % (len(checks) - len(failed), len(checks)))
    return 1 if failed else 0


def main():
    if "--self-test" in sys.argv[1:]:
        sys.exit(self_test())
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--base", required=True)
    p.add_argument("--max", type=int, default=24)
    p.add_argument("--seconds", type=int, default=600)
    p.add_argument("--case-factor", type=float, default=2.0)
    p.add_argument("--case-floor", type=float, default=60.0)
    p.add_argument("--baseline-seconds", type=int, default=900)
    p.add_argument("--filter")
    p.add_argument("--out")
    p.add_argument("--baseline-out")
    sys.exit(run(p.parse_args()))


if __name__ == "__main__":
    main()
