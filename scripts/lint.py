#!/usr/bin/env python3
"""Static rules the catalogue and CLAUDE.md state as "a lint fails on ...". No build needed.

  scripts/lint.py [--root DIR]      check the tree; prints `path:line: [rule] text`, exits 1 on any hit
  scripts/lint.py --rules           the rules, with the catalogue id or decision each one enforces
  scripts/lint.py --self-test

A deliberate exception carries a marker on the same line or the line above:
    // lint:allow <rule> - <why>
The reviewer reads every new marker; a marker without a reason is a finding. A line carries one marker; a line that
needs two (a clock read in a test outside the probes' helper: `clock` and `time-probe`) has the second on the line
above.

A ticket whose S-kind catalogue id calls for a new lint adds a rule here, with a self-test case.
"""
import os
import re
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

# An import of a module outside the listed ones: attributes (`@testable`), a declaration kind
# (`import struct Foundation.URL`) and a submodule (`import os.log`) are read through to the module's name.
IMPORT = (r"^\s*(?:@\w+(?:\([^)]*\))?\s+)*import\s+(?:(?:typealias|struct|class|enum|protocol|let|var|func)\s+)?"
          r"(?!(?:typealias|struct|class|enum|protocol|let|var|func|%s)\b)\w")

# The two pass layouts as a list literal on one line, wherever it stands (iterated, bound, passed, returned) except
# as the right side of `==` or `!=`: one layout first and the other after it, in either order, bare or in tuples.
# Or the one list, `bothPassLayouts`, bound to another name, whole or through a member that yields a list; one
# element or a number of it (`.first`, `.last`, `.count`, `.isEmpty`, a subscript) is no list.
PASS_LIST = (r"(?:^|(?<=\S)(?<![=!]=))\s*\[\s*\(?\s*(?:GPURestrictions)?\."
             r"(?:none\b[^\]]*[(,]\s*(?:GPURestrictions)?\.floor|floor\b[^\]]*[(,]\s*(?:GPURestrictions)?\.none)\b"
             r"|(?<![=!])=\s*bothPassLayouts\b(?!\s*(?:\.(?:first|last|count|isEmpty)\b|\[))")

# (rule, enforces, path regex, exempt path regex or None, pattern, message)
RULES = [
    ("clock", "E-HAR-2", r"^(Sources|Tests)/.*\.swift$", r"DisplayLink",
     r"\bDate\(\)|\bDate\.now\b|\bCACurrentMediaTime\b|\bmach_absolute_time\b|\bmach_continuous_time\b"
     r"|\bCFAbsoluteTimeGetCurrent\b|\bDispatchTime\.now\b|\bContinuousClock\b|\bSuspendingClock\b"
     r"|\bsystemUptime\b|\bclock_gettime\b",
     "clock read outside the display-link adapter; time is injected"),
    ("sleep", "E-HAR-3", r"^(Sources|Tests)/.*\.swift$", None,
     r"\bsleep\(|\busleep\(|\bTask\.sleep\b|\bThread\.sleep\b",
     "a sleep makes the result depend on the machine"),
    ("loader", "E-TEX-1", r"^Sources/.*\.swift$", None,
     r"\bUIImage\(|\bNSImage\(|\bCGImageSourceCreate\w*|\bMTKTextureLoader\b",
     "image-framework loader; textures load through the engine's container"),
    ("mips", "E-TEX-2", r"^Sources/.*\.swift$", None, r"\bgenerateMipmaps\b",
     "mips are shipped, never generated at run time"),
    ("texture-create", "E-TEX-7, E-TEX-9", r"^Sources/.*\.swift$", r"GPU/TextureDoor\.swift$",
     r"\bmakeTexture\(\s*descriptor\s*:",
     "a texture created outside TextureDoor; every texture is audited there"),
    ("texture-usage", "E-TEX-7", r"^Sources/.*\.swift$", r"GPU/TexturePolicy\.swift$",
     r"\.(shaderWrite|pixelFormatView)\b|MTLTextureUsage\.unknown\b|\busage\s*[=:]\s*\.unknown\b",
     "a usage flag that costs lossless compression"),
    ("texture-replace", "E-TEX-6", r"^Sources/.*\.swift$", None, r"\.replace\(\s*region\s*:",
     "replace(region:) writes uncompressed; upload through a staging buffer and a blit"),
    ("metal4", "D4, E-API-3", r"^Sources/.*\.(swift|metal|h)$", None, r"\bMTL4\w+",
     "Metal 4 API; the engine stays on the Metal 3-era API"),
    ("family", "E-API-3", r"^Sources/.*\.swift$", None, r"\bsupportsFamily\(",
     "probe the capability, not the GPU family"),
    ("half-time", "E-TIME-1", r"^Sources/.*\.(metal|h)$", None, r"\bhalf[234]?\s+\w*[Tt]ime\w*|\bhalf[234]?\s*\(\s*[\w.]*[Tt]ime",
     "time in half precision; shader time is float, wrapped on the CPU"),
    ("astc-hdr", "E-API-3", r"^Sources/.*\.(swift|metal|h)$", None, r"\bastc_\w+_hdr\b|\bASTC_\w*HDR\b",
     "HDR ASTC is above the Apple5 floor"),
    ("argbuf-tier2", "E-API-3", r"^Sources/.*\.swift$", None,
     r"\bargumentBuffersSupport\b.*\.tier2\b|\bMTLArgumentBuffersTier\.tier2\b",
     "argument buffers tier 2 are above the Apple5 floor"),
    ("wide-colour", "E-COL-4", r"^Sources/.*\.(swift|metal|h)$", None,
     r"\bwantsExtendedDynamicRangeContent\s*=\s*true\b|\bextendedSRGB\b|\bextendedLinear\w*|\bextendedDisplayP3\b"
     r"|\bdisplayP3\b|\bbgra?10_xr\w*|\bCAEDRMetadata\b|\bitur_2100_\w+",
     "extended range or wide colour; v1 output is 8-bit, tagged sRGB (D11)"),
    ("shader-source", "B-METALLIB-1", r"^Sources/.*\.swift$", None, r"\bmakeLibrary\(\s*source\s*:",
     "shader source compiled at run time; shaders ship as a metallib"),
    ("crash", "E-HAR-4", r"^Sources/.*\.swift$", None,
     r"\btry!|\bfatalError\(|\bpreconditionFailure\(|\bassertionFailure\(|\bas!|\bunsafeBitCast\(",
     "a crash path; the engine throws typed errors"),
    ("concurrency", "E-API-1", r"^Sources/.*\.swift$", None,
     r"@unchecked\s+Sendable|\bnonisolated\(unsafe\)|@preconcurrency\b|\buncheckedState\b|\bwithLockUnchecked\b",
     "an escape from strict concurrency"),
    ("agnostic", "CLAUDE.md", r"^(Sources/.*|Package\.swift)$", None,
     r"IdleVillage|\bGameState\b|village_kit|\bIV-\d+",
     "a consumer's name in the engine; the engine is game-agnostic"),
    ("deps", "E-API-1", r"^Package\.swift$", None, r"\.package\(",
     "a package dependency; the engine has none"),
    ("manifest", "E-CORPUS-2", r"^(Sources|Tests)/.*\.swift$", None, r"\b(layers|tile|sheet)\.json\b",
     "a kit manifest name; the engine never reads a kit manifest (D21)"),
    ("engine-imports", "E-HOST-1", r"^Sources/HearthEngine/.*\.swift$", None,
     IMPORT % "Foundation|Metal|QuartzCore|os|Dispatch|HearthGrid",
     "HearthEngine imports Foundation, Metal, QuartzCore, os, Dispatch and HearthGrid only (Architecture, module map)"),
    # No module is allowed: the alternative that stands for the allowed ones can match nothing.
    ("grid-imports", "E-API-5", r"^Sources/HearthGrid/.*\.swift$", None, IMPORT % r"(?!)",
     "HearthGrid imports nothing: the standard library only (D26)"),
    ("host-imports", "E-HOST-1", r"^Sources/HearthHost/.*\.swift$", None, IMPORT % "AppKit|HearthEngine",
     "HearthHost imports AppKit and HearthEngine only (Architecture, module map)"),
    ("pass-count", "E-PASS-5", r"^Tests/.*\.swift$", None, PASS_LIST,
     "the two pass layouts as a list of the test's own; iterate bothPassLayouts, which carries the pass count of each"),
    # Swift Testing writes a raw test name into the xunit file's `name` attribute unescaped (HE-148), so `<`, `&` or
    # `"` in it leaves a file no parser reads; `>` parses, and is refused with them all the same.
    ("test-name", "E-GATE-10", r"^Tests/.*\.swift$", None, r"\bfunc\s+`[^`]*[<>&\"][^`]*`",
     "a raw test name holding <, >, & or \"; the xunit file then does not parse and its tests read as none"),
]
# The other half of pass-count: the one list iterated, by a `for ... in` loop, by a `forEach` closure or as the
# `arguments:` of a parameterized test. The body of the loop, the closure or the test function must name the counter.
PASS_LOOP = re.compile(r"\bfor\b.*\bin\s+bothPassLayouts\b(.*)")
PASS_EACH = re.compile(r"\bbothPassLayouts\b.*\.forEach\b(.*)")
PASS_ARGUMENTS = re.compile(r"\barguments\s*:\s*bothPassLayouts\b")
PASS_LOOP_PATHS = re.compile(r"^Tests/.*\.swift$")
PASS_LOOP_MESSAGE = "bothPassLayouts iterated with no pass count asserted; the body names renderPasses"
# How far below its `arguments:` line a parameterized test's `func` is looked for (the rest of the attribute).
PASS_ARGUMENTS_REACH = 4
# time-probe (E-GATE-6): the other side of a `clock` marker in a test. A test that reads the machine's clock does it
# to time a PERF probe, and a time probe of one number reads it in the probes' helper alone. So a clock read the
# `clock` marker lets through, in a Swift file under `Tests/` that is not the helper, is a hit unless the line or
# the line above also carries this rule's marker (one marker a line, so the two stand on two lines). The rule reads
# the marker, not the arithmetic: what a marked probe does with its readings is the reviewer's to read.
TIME_PROBE_PATHS = re.compile(r"^Tests/.*\.swift$")
TIME_PROBE_HOME = re.compile(r"^Tests/.*/Support/TimeProbe\.swift$")
TIME_PROBE_MESSAGE = ("a clock read in a test outside Support/TimeProbe.swift; a time probe prints the least of N "
                      "passes through TimeProbe.milliseconds")
# debug-report (E-DBG-4, HE-89): the debug report and capture of a running host exist in debug builds only
# (`HEARTH_DEBUG_REPORT`, defined `.when(configuration: .debug)`). A use of their names outside an `#if` whose condition
# holds the define is a hit: the release build would not compile, and the perf step builds the tests in release, so
# `Tests/` is read as well as `Sources/`. A condition holds the define when the name is one of its `&&` terms, not
# negated, and it has no `||`; an `#elseif` is read by its own condition and an `#else` holds nothing. Comments are
# not read, string literals are: a test's fixture text assembles the names from pieces.
DEBUG_REPORT = re.compile(r"\b(?:debugRecording|debugFrame|DebugFrame|captureNextFrame)\b|\b(?:init|FrameReport)\(\s*presented\s*:")
DEBUG_REPORT_PATHS = re.compile(r"^(Sources|Tests)/.*\.swift$")
DEBUG_REPORT_MESSAGE = "a debug-only name outside #if HEARTH_DEBUG_REPORT; a release build does not have it"
# debug-gated (E-DBG-1, -2, HE-12): debug drawing exists in debug builds only (`DEBUG`, which SwiftPM defines in the
# debug configuration). Every Swift file of the engine's debug folder is inside `#if DEBUG` from its first to its last
# code line: a code line there outside such a branch is a hit. Everywhere else in `Sources/` and `Tests/` a use of the
# folder's names outside an `#if` that holds `DEBUG` is a hit: the release build, and the perf step's release build of
# the tests, would not compile. A condition holds `DEBUG` as it holds `HEARTH_DEBUG_REPORT` for `debug-report`.
DEBUG_GATED = re.compile(r"\b(?:DebugShapes?|debugShapes)\b")
DEBUG_GATED_HOME = re.compile(r"^Sources/HearthEngine/Debug/.*\.swift$")
DEBUG_GATED_PATHS = re.compile(r"^(Sources|Tests)/.*\.swift$")
DEBUG_GATED_MESSAGE = "a debug drawing name outside #if DEBUG; a release build does not have it"
DEBUG_GATED_HOME_MESSAGE = "a line of the debug folder outside #if DEBUG; the whole file is debug-only"
DIRECTIVE = re.compile(r"^\s*#(if|elseif|else|endif)\b(.*)$")
EMOJI = re.compile("[%s-%s%s-%s%s%s%s]" % tuple(chr(c) for c in (0x1F000, 0x1FAFF, 0x2600, 0x27BF, 0x2B50, 0x2B55, 0xFE0F)))
EMOJI_PATHS = re.compile(r"\.(swift|metal|h|md|py|sh|json|yml|yaml|txt)$|^scripts/[^/.]+$|^Package\.swift$")
ALLOW = re.compile(r"lint:allow\s+([a-z0-9-]+)\s*(?:-\s*(\S.*))?")


def tracked(root):
    r = subprocess.run(["git", "-C", root, "ls-files", "-co", "--exclude-standard"], capture_output=True, text=True)
    if r.returncode == 0:
        return [p for p in r.stdout.splitlines() if p]
    out = []
    for d, dirs, files in os.walk(root):
        dirs[:] = [x for x in dirs if x not in (".build", ".git", ".swiftpm")]
        out += [os.path.relpath(os.path.join(d, f), root) for f in files]
    return out


def code_part(line):
    """The line without its trailing // comment (naive about // inside strings, which only loses a check)."""
    i = line.find("//")
    return line if i < 0 else line[:i]


def loop_names(lines, n, rest, word):
    """Whether the loop whose header is line `n` (1-based) names `word` in its body: in `rest`, what the header has
    after the list, or in the code of a line below that is indented deeper than the header. The body ends at the
    first line that is not (blank lines aside), so a mention after the closing brace is none."""
    if word in rest:
        return True
    header = lines[n - 1]
    indent = len(header) - len(header.lstrip())
    for line in lines[n:]:
        if not line.strip():
            continue
        if len(line) - len(line.lstrip()) <= indent:
            return False
        if word in code_part(line):
            return True
    return False


def test_names(lines, n, word):
    """Whether the parameterized test whose `arguments:` is on line `n` (1-based) names `word` in its function's
    body: the `func` is on that line or one of the few below it, and its body is what follows its opening brace,
    read as a loop's is. The function's own name is no body, and an attribute no `func` follows has none."""
    for k in range(n, min(n + PASS_ARGUMENTS_REACH, len(lines)) + 1):
        code = code_part(lines[k - 1])
        at = re.search(r"\bfunc\b", code)
        if at:
            brace = code.find("{", at.end())
            return loop_names(lines, k, code[brace + 1:] if brace >= 0 else "", word)
    return False


def iterates_unheld(lines, n, code):
    """Whether line `n` (1-based) iterates the one list of pass layouts without `renderPasses` in the body."""
    loop = PASS_LOOP.search(code) or PASS_EACH.search(code)
    if loop:
        return not loop_names(lines, n, loop.group(1), "renderPasses")
    return bool(PASS_ARGUMENTS.search(code)) and not test_names(lines, n, "renderPasses")


def guards(condition, define="HEARTH_DEBUG_REPORT"):
    """Whether an `#if` or `#elseif` condition holds `define` whenever it is true (debug-report, debug-gated)."""
    if "||" in condition:
        return False
    return any(term.strip().strip("()").strip() == define for term in condition.split("&&"))


def directive(stack, code, define="HEARTH_DEBUG_REPORT"):
    """Applies a compilation directive on `code` to `stack`, one entry per open `#if`: whether the branch being read
    holds the define. -> whether `code` was a directive."""
    d = DIRECTIVE.match(code)
    if not d:
        return False
    kind, condition = d.group(1), d.group(2)
    if kind == "if":
        stack.append(guards(condition, define))
    elif stack and kind == "elseif":
        stack[-1] = guards(condition, define)
    elif stack and kind == "else":
        stack[-1] = False
    elif stack and kind == "endif":
        stack.pop()
    return True


def lint(root, paths=None):
    hits = []
    for rel in sorted(paths if paths is not None else tracked(root)):
        full = os.path.join(root, rel)
        rules = [r for r in RULES if re.search(r[2], rel) and not (r[3] and re.search(r[3], rel))]
        loops = bool(PASS_LOOP_PATHS.search(rel))
        probes = bool(TIME_PROBE_PATHS.search(rel)) and not TIME_PROBE_HOME.search(rel)
        debug = bool(DEBUG_REPORT_PATHS.search(rel))
        guarded = []
        gate = bool(DEBUG_GATED_PATHS.search(rel))
        home = bool(DEBUG_GATED_HOME.search(rel))
        gated = []
        emoji = bool(EMOJI_PATHS.search(rel)) or bool(EMOJI.search(rel))
        if not rules and not emoji:
            continue
        try:
            with open(full, encoding="utf-8") as f:
                lines = f.read().split("\n")
        except (OSError, UnicodeDecodeError):
            continue
        if EMOJI.search(rel):
            hits.append((rel, 0, "emoji", "an emoji in a filename"))
        block = False
        for n, line in enumerate(lines, 1):
            if emoji and EMOJI.search(line):
                hits.append((rel, n, "emoji", "no emojis in code, docs or filenames"))
            if not rules:
                continue
            stripped = line.strip()
            if block:
                block = "*/" not in stripped
                continue
            if stripped.startswith("/*"):
                block = "*/" not in stripped
                continue
            code = code_part(line)
            if not code.strip():
                continue
            allowed = {}
            for src in (line, lines[n - 2] if n > 1 else ""):
                m = ALLOW.search(src)
                if m:
                    allowed[m.group(1)] = m.group(2)
            for rule, _, _, _, pattern, message in rules:
                if re.search(pattern, code):
                    if rule in allowed:
                        if not allowed[rule]:
                            hits.append((rel, n, rule, "lint:allow without a reason"))
                        elif rule == "clock" and probes:
                            if "time-probe" not in allowed:
                                hits.append((rel, n, "time-probe", TIME_PROBE_MESSAGE))
                            elif not allowed["time-probe"]:
                                hits.append((rel, n, "time-probe", "lint:allow without a reason"))
                        continue
                    hits.append((rel, n, rule, message))
            if loops and iterates_unheld(lines, n, code):
                if "pass-count" not in allowed:
                    hits.append((rel, n, "pass-count", PASS_LOOP_MESSAGE))
                elif not allowed["pass-count"]:
                    hits.append((rel, n, "pass-count", "lint:allow without a reason"))
            if debug and not directive(guarded, code) and not any(guarded) and DEBUG_REPORT.search(code):
                if "debug-report" not in allowed:
                    hits.append((rel, n, "debug-report", DEBUG_REPORT_MESSAGE))
                elif not allowed["debug-report"]:
                    hits.append((rel, n, "debug-report", "lint:allow without a reason"))
            # A directive is read for the stack; in the folder the opening `#if DEBUG` and its `#endif` are the
            # first and last code lines, and any other code line outside such a branch is a hit.
            if gate and not directive(gated, code, "DEBUG") and not any(gated):
                message = DEBUG_GATED_HOME_MESSAGE if home else DEBUG_GATED_MESSAGE if DEBUG_GATED.search(code) else None
                if message and "debug-gated" not in allowed:
                    hits.append((rel, n, "debug-gated", message))
                elif message and not allowed["debug-gated"]:
                    hits.append((rel, n, "debug-gated", "lint:allow without a reason"))
    return hits


def self_test():
    import tempfile
    cases = {
        "Sources/Engine/A.swift": [
            ("let t = CACurrentMediaTime()", ["clock"]),
            ("let t = Date()", ["clock"]),
            ("// Date() in a comment", []),
            ("let d = Date(timeIntervalSince1970: 0)", []),
            ("let x = try! f()", ["crash"]),
            ("let y = a as! B // lint:allow crash - checked one line up", []),
            ("// lint:allow crash - unreachable by construction", []),
            ("fatalError(\"x\")", []),
            ("fatalError(\"y\") // lint:allow crash", ["crash"]),
            ("final class C: @unchecked Sendable {}", ["concurrency"]),
            ("let l = OSAllocatedUnfairLock(uncheckedState: x)", ["concurrency"]),
            ("let v = l.withLockUnchecked { $0 }", ["concurrency"]),
            ("let v = l.withLock { $0 }", []),
            ("let l = MTKTextureLoader(device: d)", ["loader"]),
            ("blit.generateMipmaps(for: t)", ["mips"]),
            ("let t = device.makeTexture(descriptor: d)", ["texture-create"]),
            ("let t = buffer.makeTexture(descriptor: d, offset: 0, bytesPerRow: 4)", ["texture-create"]),
            ("let t = door.make(spec, label: l)", []),
            ("d.usage = [.shaderRead, .shaderWrite]", ["texture-usage"]),
            ("d.usage = .pixelFormatView", ["texture-usage"]),
            ("d.usage = .unknown", ["texture-usage"]),
            ("let u = MTLTextureUsage.unknown", ["texture-usage"]),
            ("d.usage = .shaderRead", []),
            ("t.replace(region: r, mipmapLevel: 0, withBytes: p, bytesPerRow: 4)", ["texture-replace"]),
            ("s.replace(\"a\", with: \"b\")", []),
            ("let q: MTL4CommandQueue", ["metal4"]),
            ("if d.supportsFamily(.apple5) {}", ["family"]),
            ("try d.makeLibrary(source: s, options: nil)", ["shader-source"]),
            ("layer.wantsExtendedDynamicRangeContent = true", ["wide-colour"]),
            ("layer.wantsExtendedDynamicRangeContent = configuration.wantsExtendedDynamicRange", []),
            ("layer.wantsExtendedDynamicRangeContent = false", []),
            ("layer.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)", ["wide-colour"]),
            ("layer.colorspace = CGColorSpace(name: CGColorSpace.displayP3)", ["wide-colour"]),
            ("layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)", []),
            ("layer.pixelFormat = .bgr10_xr", ["wide-colour"]),
            ("layer.pixelFormat = .bgra10_xr_srgb", ["wide-colour"]),
            ("layer.edrMetadata = CAEDRMetadata.hlg", ["wide-colour"]),
            ("// displayP3 is for a later version", []),
            ("// for IdleVillage", []),
            ("struct GameStateAdapter {}", []),
            ("let s: GameState", ["agnostic"]),
            ("let ok = !done", []),
            ("let url = dir.appendingPathComponent(\"layers.json\")", ["manifest"]),
            ("let names = [\"tile.json\", \"scene.json\"]", ["manifest"]),
            ("// sheet.json is the kit's business", []),
            ("let scene = \"scene.json\"", []),
        ],
        "Sources/Engine/DisplayLinkAdapter.swift": [("let t = CACurrentMediaTime()", [])],
        "Sources/Engine/S.metal": [("half time = u.time;", ["half-time"]),
                                   ("half4 timeScale = 1;", ["half-time"]),
                                   ("float x = half(u.time) * 2;", ["half-time"]),
                                   ("half4 c = half4(color);", []),
                                   ("float time = u.time;", []),
                                   ("half alpha = 1; // half time in a comment", []),
                                   ("constexpr auto f = astc_4x4_hdr;", ["astc-hdr"]),
                                   ("constexpr auto g = astc_4x4_ldr;", [])],
        "Sources/Engine/F.swift": [("let f = MTLPixelFormat.astc_4x4_hdr", ["astc-hdr"]),
                                   ("if d.argumentBuffersSupport == .tier2 {}", ["argbuf-tier2"]),
                                   ("if d.argumentBuffersSupport == .tier1 {}", [])],
        "Sources/Engine/GPU/TextureDoor.swift": [("let t = device.makeTexture(descriptor: d)", [])],
        "Sources/Engine/GPU/TexturePolicy.swift": [("static let shaderWrite = TextureUsageFlags(rawValue: 4)", [])],
        "Sources/HearthEngine/I.swift": [("import Foundation", []),
                                         ("import os.log", []),
                                         ("import struct Foundation.URL", []),
                                         ("import Dispatch", []),
                                         ("// import AppKit", []),
                                         ("let importer = 1", []),
                                         ("import AppKit", ["engine-imports"]),
                                         ("  import UIKit", ["engine-imports"]),
                                         ("@testable import HearthHarness", ["engine-imports"]),
                                         ("import class AppKit.NSView", ["engine-imports"]),
                                         ("import Metal4Shim", ["engine-imports"]),
                                         ("@_exported import HearthGrid", []),
                                         ("import HearthGrid", []),
                                         ("import HearthGridExtras", ["engine-imports"])],
        "Sources/HearthGrid/G.swift": [("import Foundation", ["grid-imports"]),
                                       ("import Metal", ["grid-imports"]),
                                       ("@_exported import HearthEngine", ["grid-imports"]),
                                       ("import struct Foundation.URL", ["grid-imports"]),
                                       ("  import Swift", ["grid-imports"]),
                                       ("// import Metal", []),
                                       ("let importer = 1", []),
                                       ("public struct GridPoint: Sendable {}", [])],
        "Sources/HearthHost/H.swift": [("import AppKit", []),
                                       ("import HearthEngine", []),
                                       ("import Metal", ["host-imports"]),
                                       ("import HearthHarness", ["host-imports"]),
                                       ("import HearthGrid", ["host-imports"]),
                                       ("@_exported import Foundation", ["host-imports"])],
        "Sources/HearthHarness/X.swift": [("import CryptoKit", []), ("import AppKit", [])],
        "Tests/EngineTests/T.swift": [("try await Task.sleep(for: .seconds(1))", ["sleep"]),
                                      ("let x = try! f()", []),
                                      ("let s = load(\"sheet.json\")", ["manifest"]),
                                      ("@Test func `E-X-1 tile:<index> reads back`() {}", ["test-name"]),
                                      ("@Test func `E-X-2 a -> b`() {}", ["test-name"]),
                                      ("    @Test(.requiresGPU) func `E-X-3 this & that`() async throws {", ["test-name"]),
                                      ("@Test func `E-X-4 the \"quoted\" one`() {}", ["test-name"]),
                                      ("@Test func `E-X-5 a plain name: with (parentheses) - and a dash`() {}", []),
                                      ("@Test(\"display <name> & more\") func plain() {}", []),
                                      ("let r = `tile:<index>`()", []),
                                      ("// @Test func `tile:<index>`() {}", []),
                                      ("@Test func `E-X-6 <`() {} // lint:allow test-name - a fixture", [])],
        "Sources/Engine/N.swift": [("func `tile:<index>`() {}", [])],
        "Tests/EngineTests/P.swift": [
            ("for restrictions in [GPURestrictions.none, .floor] {", ["pass-count"]),
            ("static let layouts: [GPURestrictions] = [.none, .floor]", ["pass-count"]),
            ("let pairs = [(GPURestrictions.none, PassLayout.singlePass), (.floor, .twoPass)]", ["pass-count"]),
            ("#expect(list.map(\\.restrictions) == [.none, .floor])", []),
            ("let one = [GPURestrictions.none]", []),
            ("static let layouts = bothPassLayouts", ["pass-count"]),
            ("let single = try #require(bothPassLayouts.first)", []),
            ("let list = [.none, .floor] // lint:allow pass-count - the one definition", []),
            ("for layout in bothPassLayouts {", []),
            ("    #expect(renderer.counters.renderPasses == layout.passes)", []),
            ("}", []),
            ("for layout in bothPassLayouts {", ["pass-count"]),
            ("    // renderPasses in a comment", []),
            ("    render(layout)", []),
            ("}", []),
            ("#expect(renderer.counters.renderPasses == 1)", []),
            ("for (restrictions, passes) in bothPassLayouts {", []),
            ("", []),
            ("    for format in formats {", []),
            ("        #expect(renderer.counters.renderPasses == passes)", []),
            ("    }", []),
            ("}", []),
            ("for layout in bothPassLayouts { #expect(counters.renderPasses == layout.passes) }", []),
            ("for layout in bothPassLayouts {}", ["pass-count"]),
            ("// lint:allow pass-count - no frame is rendered", []),
            ("for layout in bothPassLayouts {", []),
            ("}", []),
            ("for layout in bothPassLayouts { // lint:allow pass-count", ["pass-count"]),
            ("}", []),
            ("for layout in bothPassLayouts {", ["pass-count"]),
        ],
        "Tests/EngineTests/Q.swift": [
            ("@Test(.requiresGPU, arguments: bothPassLayouts)", ["pass-count"]),
            ("func a(layout: Layout) async throws {", []),
            ("    render(layout.restrictions)", []),
            ("}", []),
            ("@Test(.requiresGPU, arguments: bothPassLayouts)", []),
            ("func b(layout: Layout) async throws {", []),
            ("    #expect(render(layout.restrictions).counters.renderPasses == layout.passes)", []),
            ("}", []),
            ("@Test(arguments: bothPassLayouts) func c(layout: Layout) throws { #expect(counters.renderPasses == layout.passes) }", []),
            ("@Test(arguments: bothPassLayouts) func `renderPasses in a name`(layout: Layout) throws {", ["pass-count"]),
            ("}", []),
            ("@Test(", []),
            ("    arguments: bothPassLayouts", []),
            (")", []),
            ("func d(layout: Layout) throws {", []),
            ("    #expect(counters.renderPasses == layout.passes)", []),
            ("}", []),
            ("@Test(.requiresGPU, arguments: [GPURestrictions.none, .floor])", ["pass-count"]),
            ("func e(restrictions: GPURestrictions) {}", []),
            ("bothPassLayouts.forEach { layout in", ["pass-count"]),
            ("    render(layout.restrictions)", []),
            ("}", []),
            ("bothPassLayouts.forEach { layout in", []),
            ("    #expect(render(layout.restrictions).counters.renderPasses == layout.passes)", []),
            ("}", []),
            ("bothPassLayouts.reversed().forEach { render($0.restrictions) }", ["pass-count"]),
            ("[.none, .floor].forEach { render($0) }", ["pass-count"]),
            ("for restrictions in [GPURestrictions.floor, .none] {}", ["pass-count"]),
            ("let layouts = [(GPURestrictions.floor, 2), (.none, 1)]", ["pass-count"]),
            ("#expect(layouts != [.none, .floor])", []),
            ("#expect(layouts == [.floor, .none])", []),
            ("#expect(layouts == bothPassLayouts)", []),
            ("#expect(layouts != bothPassLayouts)", []),
            ("let layouts = bothPassLayouts.reversed()", ["pass-count"]),
            ("let kept = bothPassLayouts.filter { $0.passes == 1 }", ["pass-count"]),
            ("let single = bothPassLayouts.first", []),
            ("let count = bothPassLayouts.count", []),
            ("let two = bothPassLayouts[1]", []),
            ("// lint:allow pass-count - no frame is rendered", []),
            ("@Test(arguments: bothPassLayouts) func f(layout: Layout) {}", []),
            ("@Test(arguments: bothPassLayouts)", []),
            ("@MainActor", []),
            ("@available(macOS 14, *)", []),
            ("nonisolated", []),
            ("func g(layout: Layout) { #expect(counters.renderPasses == layout.passes) }", []),
            ("@Test(arguments: bothPassLayouts)", ["pass-count"]),
            ("@MainActor", []),
            ("@available(macOS 14, *)", []),
            ("nonisolated", []),
            ("// the function is out of reach", []),
            ("func h(layout: Layout) { #expect(counters.renderPasses == layout.passes) }", []),
            ("@Test(arguments: bothPassLayouts)", ["pass-count"]),
        ],
        "Sources/Engine/P.swift": [("for restrictions in [GPURestrictions.none, .floor] {}", [])],
        "Sources/HearthEngine/D.swift": [
            ("public var debugRecording = false", ["debug-report"]),
            ("#if HEARTH_DEBUG_REPORT", []),
            ("public var debugRecording = false", []),
            ("#if os(iOS)", []),
            ("let f: DebugFrame? = nil", []),
            ("#endif", []),
            ("#else", []),
            ("func captureNextFrame() {}", ["debug-report"]),
            ("#endif", []),
            ("// debugFrame in a comment", []),
            ("let d = loop.debugFrame /// the frame", ["debug-report"]),
            ("#if !HEARTH_DEBUG_REPORT", []),
            ("let d = loop.debugFrame", ["debug-report"]),
            ("#elseif HEARTH_DEBUG_REPORT", []),
            ("let d = loop.debugFrame", []),
            ("#endif", []),
            ("#if HEARTH_DEBUG_REPORT && os(macOS)", []),
            ("let r = try FrameReport(presented: f, name: n, view: v)", []),
            ("#endif", []),
            ("#if HEARTH_DEBUG_REPORT || DEBUG", []),
            ("public init(presented: DebugFrame, name: String, view: String) {}", ["debug-report"]),
            ("#endif", []),
            ("#if DEBUG", []),
            ("loop.debugRecording = true", ["debug-report"]),
            ("#endif", []),
            ("let debugRecordings = 1", []),
            ("let shown = PresentedFrame(time: t, camera: nil, picking: p)", []),
            ("loop.debugRecording = true // lint:allow debug-report - a fixture", []),
            ("let z = 1", []),
            ("loop.debugRecording = true // lint:allow debug-report", ["debug-report"]),
            ("#endif", []),
            ("loop.captureNextFrame { _ in }", ["debug-report"]),
        ],
        "Tests/EngineTests/D.swift": [("loop.captureNextFrame { _ in }", ["debug-report"]),
                                      ("#if (HEARTH_DEBUG_REPORT)", []),
                                      ("loop.captureNextFrame { _ in }", []),
                                      ("#endif", [])],
        "scripts/d.py": [("loop.debugRecording = True", []), ("shapes = DebugShape()", [])],
        "Sources/HearthEngine/Debug/A.swift": [
            ("import Foundation", ["debug-gated"]),
            ("#if DEBUG", []),
            ("public struct DebugShape {}", []),
            ("#else", []),
            ("let x = 1", ["debug-gated"]),
            ("#endif", []),
            ("// a comment after the guard", []),
            ("let y = 2", ["debug-gated"]),
        ],
        "Sources/HearthEngine/Debug/B.swift": [
            ("/// a header", []),
            ("#if DEBUG && os(macOS)", []),
            ("struct DebugShapes {}", []),
            ("#if os(iOS)", []),
            ("let z = 3", []),
            ("#endif", []),
            ("#endif", []),
        ],
        "Sources/HearthEngine/Debug/C.swift": [
            ("#if !DEBUG", []),
            ("struct X {}", ["debug-gated"]),
            ("#endif", []),
            ("#if DEBUG || os(iOS)", []),
            ("struct Y {}", ["debug-gated"]),
            ("#endif", []),
            ("struct W {} // lint:allow debug-gated - a fixture", []),
        ],
        "Sources/HearthEngine/E.swift": [
            ("public var debugShapes: [DebugShape] = []", ["debug-gated"]),
            ("#if DEBUG", []),
            ("public var debugShapes: [DebugShape] = []", []),
            ("#endif", []),
            ("// DebugShape in a comment", []),
            ("let s = \"DebugShape\"", ["debug-gated"]),
            ("let DebugShaped = 1, invalidDebugShape = 2", []),
            ("let w = DebugShapes.wireframe(of: f) // lint:allow debug-gated - a fixture", []),
            ("let u = 1", []),
            ("let v =DebugShapes.wireframe(of: f) // lint:allow debug-gated", ["debug-gated"]),
        ],
        "Tests/EngineTests/G.swift": [
            ("let s = DebugShape.line(from: a, to: b)", ["debug-gated"]),
            ("#if DEBUG", []),
            ("let t = DebugShape.line(from: a, to: b)", []),
            ("#endif", []),
        ],
        "Tests/EngineTests/R.swift": [
            ("let a = ContinuousClock()", ["clock"]),
            ("let b = ContinuousClock() // lint:allow clock", ["clock"]),
            ("let z = 1", []),
            ("let c = ContinuousClock() // lint:allow clock - a PERF time probe", ["time-probe"]),
            ("// lint:allow time-probe - a least per frame, not one number", []),
            ("let d = ContinuousClock() // lint:allow clock - a PERF time probe", []),
            ("let e = d.now", []),
            ("// lint:allow time-probe", []),
            ("let f = ContinuousClock() // lint:allow clock - a PERF time probe", ["time-probe"]),
            ("// lint:allow clock - a PERF time probe", []),
            ("let g = ContinuousClock() // lint:allow time-probe - a ratio of two leasts", []),
            ("// lint:allow clock - a PERF time probe", []),
            ("let h = ContinuousClock()", ["time-probe"]),
            ("// ContinuousClock() // lint:allow clock - in a comment", []),
        ],
        "Tests/EngineTests/Support/TimeProbe.swift": [
            ("let bare = ContinuousClock()", ["clock"]),
            ("let clock = ContinuousClock() // lint:allow clock - the one read of the probes", []),
        ],
        "Tests/EngineTests/TimeProbe.swift": [
            ("let clock = ContinuousClock() // lint:allow clock - a PERF time probe", ["time-probe"]),
        ],
        "Sources/Engine/T.swift": [("let clock = ContinuousClock() // lint:allow clock - a stopwatch", [])],
        "Package.swift": [(".package(url: \"x\", from: \"1.0.0\"),", ["deps"])],
        "docs/x.md": [("fine", []), ("party \U0001F389", ["emoji"])],
    }
    bad = 0
    with tempfile.TemporaryDirectory() as tmp:
        for rel, rows in cases.items():
            os.makedirs(os.path.dirname(os.path.join(tmp, rel)), exist_ok=True)
            with open(os.path.join(tmp, rel), "w", encoding="utf-8") as f:
                f.write("\n".join(r[0] for r in rows) + "\n")
        hits = lint(tmp, list(cases))
        total = 0
        for rel, rows in cases.items():
            for n, (text, want) in enumerate(rows, 1):
                total += 1
                got = sorted(h[2] for h in hits if h[0] == rel and h[1] == n)
                if got != sorted(want):
                    bad += 1
                    print("FAIL %s:%d %r: want %s, got %s" % (rel, n, text, want, got))
    print("lint self-test: %d/%d" % (total - bad, total))
    return 1 if bad else 0


def main():
    args = sys.argv[1:]
    if "--self-test" in args:
        sys.exit(self_test())
    if "--rules" in args:
        for rule, enforces, paths, exempt, _, message in RULES:
            print("%-14s %-12s %s%s: %s" % (rule, enforces, paths, " except " + exempt if exempt else "", message))
        print("%-14s %-12s %s except %s: %s" % ("time-probe", "E-GATE-6", TIME_PROBE_PATHS.pattern,
                                                TIME_PROBE_HOME.pattern, TIME_PROBE_MESSAGE))
        print("%-14s %-12s %s: %s" % ("debug-report", "E-DBG-4", DEBUG_REPORT_PATHS.pattern, DEBUG_REPORT_MESSAGE))
        print("%-14s %-12s %s: %s" % ("debug-gated", "E-DBG-1, -2", DEBUG_GATED_PATHS.pattern, DEBUG_GATED_MESSAGE))
        print("%-14s %-12s %s: %s" % ("debug-gated", "E-DBG-1, -2", DEBUG_GATED_HOME.pattern, DEBUG_GATED_HOME_MESSAGE))
        print("%-14s %-12s %s" % ("emoji", "CLAUDE.md", "no emojis in code, docs or filenames"))
        return
    root = args[args.index("--root") + 1] if "--root" in args else ROOT
    hits = lint(root)
    for rel, n, rule, message in hits:
        print("%s:%d: [%s] %s" % (rel, n, rule, message))
    print("lint: %d hit(s)" % len(hits))
    sys.exit(1 if hits else 0)


if __name__ == "__main__":
    main()
