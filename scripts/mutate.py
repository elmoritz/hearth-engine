#!/usr/bin/env python3
"""Mutation check over a branch's changed lines: would a test notice if this line were wrong?

  scripts/mutate.py --base REV [--max 24] [--seconds 600] [--case-seconds 180] [--filter REGEX] [--out FILE]
                    [--baseline-out FILE]
  scripts/mutate.py --self-test

For each line the branch added or changed under Sources/ (Swift and Metal), it makes one small
change at a time (a comparison, an operator, a blend factor, a constant), rebuilds, and runs the
tests. A mutant the tests fail on is killed. One they pass on SURVIVED: either no test asserts
that line's behaviour, or the change is equivalent. The reviewer decides which; this script only
reports. A mutant that does not compile is discarded.

It edits the working tree and restores every file, also on an interrupt. It refuses a tree with
tracked changes, and nothing else may build in this checkout while it runs.

Before the first mutant it builds and runs the tests unmutated. When that baseline is red (E-GATE-2)
it prints one line per test that failed, with the test's first issue (the first eight tests, then a
count of the rest), and writes every baseline command with its whole output to --baseline-out; a
build that fails prints its error lines. A green baseline writes nothing there.

Exit codes: 0 ran (survivors or not), 1 could not run (dirty tree, no package, the unmutated
tests fail), 3 the tree was not restored (never seen; the file names are printed).
"""
import argparse
import json
import os
import re
import signal
import subprocess
import sys
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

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


def sh(cmd, cwd=ROOT, timeout=None):
    try:
        r = subprocess.run(cmd, cwd=cwd, capture_output=True, text=True, timeout=timeout)
        return r.returncode, r.stdout + r.stderr
    except subprocess.TimeoutExpired:
        return 124, "timeout"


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


def plan(files, limit, root=ROOT):
    """Round-robin over lines so a long diff is sampled across its whole length, not its first file."""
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
    picked, depth = [], 0
    total = sum(len(x) for x in per_line)
    while len(picked) < limit and len(picked) < total:
        step = max(1, len(per_line) // max(1, limit))
        for group in (per_line[i] for i in list(range(0, len(per_line), step)) + list(range(len(per_line)))):
            if depth < len(group) and group[depth] not in picked and len(picked) < limit:
                picked.append(group[depth])
        depth += 1
    return picked, total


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
    gives its `error:` lines, and without those its last eight lines. At most 13 lines."""
    lines = ["mutate: the unmutated tests do not %s; fix that first" % ("build" if stage == "build" else "pass"), kept]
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


def run(a):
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
    build = ["swift", "build", "--build-tests", "--enable-code-coverage"]
    runs = [(build,) + sh(build)]
    if runs[-1][1] == 0:
        runs.append((test,) + sh(test, timeout=a.case_seconds * 4))
    if runs[-1][1] != 0:
        kept = keep_baseline(a.baseline_out, runs)
        print("\n".join(baseline_report("build" if len(runs) == 1 else "test", runs[-1][2], kept)))
        return 1
    originals, results, started = {}, [], time.time()

    def restore(*_):
        for path, text in originals.items():
            with open(os.path.join(ROOT, path), "w", encoding="utf-8") as f:
                f.write(text)
        if _:
            print("mutate: interrupted; tree restored")
            sys.exit(130)

    signal.signal(signal.SIGINT, restore)
    signal.signal(signal.SIGTERM, restore)
    try:
        for path, n, name, new in picked:
            if time.time() - started > a.seconds:
                break
            full = os.path.join(ROOT, path)
            if path not in originals:
                with open(full, encoding="utf-8") as f:
                    originals[path] = f.read()
            lines = originals[path].split("\n")
            old = lines[n - 1]
            lines[n - 1] = new
            with open(full, "w", encoding="utf-8") as f:
                f.write("\n".join(lines))
            code, out = sh(["swift", "build", "--build-tests", "--enable-code-coverage"], timeout=a.case_seconds * 4)
            if code != 0:
                state = "invalid"
            else:
                code, out = sh(test, timeout=a.case_seconds)
                state = "survived" if code == 0 else ("killed-timeout" if code == 124 else "killed")
            with open(full, "w", encoding="utf-8") as f:
                f.write(originals[path])
            results.append({"file": path, "line": n, "operator": name, "state": state,
                            "was": old.strip(), "became": new.strip()})
    finally:
        restore()
    sh(["swift", "build", "--build-tests", "--enable-code-coverage"])
    code, out = sh(["git", "status", "--porcelain", "--untracked-files=no"])
    count = lambda s: sum(1 for r in results if r["state"].startswith(s))
    print("mutation: %d of %d possible mutants run (%d planned, %ds): %d killed, %d survived, %d invalid" % (
        len(results), total, len(picked), int(time.time() - started), count("killed"), count("survived"), count("invalid")))
    for r in results:
        if r["state"] == "survived":
            print("SURVIVED %s:%d [%s] `%s` -> `%s`" % (r["file"], r["line"], r["operator"], r["was"], r["became"]))
    if a.out:
        os.makedirs(os.path.dirname(os.path.abspath(a.out)), exist_ok=True)
        with open(a.out, "w") as f:
            json.dump({"base": a.base, "possible": total, "results": results}, f, indent=1)
    if out.strip():
        print("mutate: TREE NOT RESTORED:\n" + out.rstrip())
        return 3
    return 0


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
    p.add_argument("--case-seconds", type=int, default=180)
    p.add_argument("--filter")
    p.add_argument("--out")
    p.add_argument("--baseline-out")
    sys.exit(run(p.parse_args()))


if __name__ == "__main__":
    main()
