#!/usr/bin/env python3
"""Static rules the catalogue and CLAUDE.md state as "a lint fails on ...". No build needed.

  scripts/lint.py [--root DIR]      check the tree; prints `path:line: [rule] text`, exits 1 on any hit
  scripts/lint.py --rules           the rules, with the catalogue id or decision each one enforces
  scripts/lint.py --self-test

A deliberate exception carries a marker on the same line or the line above:
    // lint:allow <rule> - <why>
The reviewer reads every new marker; a marker without a reason is a finding.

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

# The two pass layouts as a list literal that is iterated (`in [`) or bound (`= [`, not a comparison): `.none` first,
# `.floor` after it, bare or in tuples. Or the one list, `bothPassLayouts`, bound to another name.
PASS_LIST = (r"(?:\bin|(?<![=!<>])=)\s*\[\s*\(?\s*(?:GPURestrictions)?\.none\b[^\]]*[(,]\s*(?:GPURestrictions)?\.floor\b"
             r"|(?<![=!<>])=\s*bothPassLayouts\b(?!\s*\.)")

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
     IMPORT % "Foundation|Metal|QuartzCore|os|Dispatch",
     "HearthEngine imports Foundation, Metal, QuartzCore, os and Dispatch only (Architecture, module map)"),
    ("host-imports", "E-HOST-1", r"^Sources/HearthHost/.*\.swift$", None, IMPORT % "AppKit|HearthEngine",
     "HearthHost imports AppKit and HearthEngine only (Architecture, module map)"),
    ("pass-count", "E-PASS-5", r"^Tests/.*\.swift$", None, PASS_LIST,
     "the two pass layouts as a list of the test's own; iterate bothPassLayouts, which carries the pass count of each"),
]
# The other half of pass-count: a loop over the one list, whose body must name the counter.
PASS_LOOP = re.compile(r"\bfor\b.*\bin\s+bothPassLayouts\b(.*)")
PASS_LOOP_PATHS = re.compile(r"^Tests/.*\.swift$")
PASS_LOOP_MESSAGE = "a loop over bothPassLayouts that asserts no pass count; its body names renderPasses"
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


def lint(root, paths=None):
    hits = []
    for rel in sorted(paths if paths is not None else tracked(root)):
        full = os.path.join(root, rel)
        rules = [r for r in RULES if re.search(r[2], rel) and not (r[3] and re.search(r[3], rel))]
        loops = bool(PASS_LOOP_PATHS.search(rel))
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
                        continue
                    hits.append((rel, n, rule, message))
            loop = PASS_LOOP.search(code) if loops else None
            if loop and not loop_names(lines, n, loop.group(1), "renderPasses"):
                if "pass-count" not in allowed:
                    hits.append((rel, n, "pass-count", PASS_LOOP_MESSAGE))
                elif not allowed["pass-count"]:
                    hits.append((rel, n, "pass-count", "lint:allow without a reason"))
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
                                         ("import Metal4Shim", ["engine-imports"])],
        "Sources/HearthHost/H.swift": [("import AppKit", []),
                                       ("import HearthEngine", []),
                                       ("import Metal", ["host-imports"]),
                                       ("import HearthHarness", ["host-imports"]),
                                       ("@_exported import Foundation", ["host-imports"])],
        "Sources/HearthHarness/X.swift": [("import CryptoKit", []), ("import AppKit", [])],
        "Tests/EngineTests/T.swift": [("try await Task.sleep(for: .seconds(1))", ["sleep"]),
                                      ("let x = try! f()", []),
                                      ("let s = load(\"sheet.json\")", ["manifest"])],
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
        "Sources/Engine/P.swift": [("for restrictions in [GPURestrictions.none, .floor] {}", [])],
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
