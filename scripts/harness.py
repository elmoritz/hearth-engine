#!/usr/bin/env python3
"""Run the `hearth-harness` the gate built, by hand (E-GATE-5).

  python3 -I scripts/harness.py <arguments of hearth-harness>
  python3 -I scripts/harness.py --self-test

Every argument goes to the binary as it is written: nothing is read, reordered or completed here, and the binary
runs in the caller's folder with the caller's streams, so its output and its exit code are the wrapper's. The one
form the wrapper reads itself is `--self-test` as the only argument.

The binary is the one `swift build --show-bin-path` names, and it runs only while it is the gate's build of the
sources in this checkout. The gate's build step records every green build beside the binary
(`hearth-harness.gate-build.json`, `hearth.gate-build/1`, docs/schema/gate-build.md): the SHA-256 of the binary; a
digest of what the binary loads at run time besides itself, which is every file in the resource bundles
(`*.bundle`: the shader library, the report schemas) beside it; and a digest of what it was built from, which is
every file under Sources/ with Package.swift and Package.resolved. Both digests are by path and content, files and
folders whose name starts with a dot left out. The wrapper refuses, runs nothing and exits 69 when

  the build path cannot be asked (no swift toolchain, or one that cannot be started or does not answer);
  there is no binary;
  the binary has no such record (somebody built it by hand);
  the binary is not the file that was recorded (something built it again: a mutant of the mutation step);
  a bundle beside it is not what was recorded (a build of a changed shader or schema, which leaves the binary as
    it was: a shader mutant of an interrupted mutation step, a build by hand of an edit that was then taken back);
  the sources are not the ones recorded (an edit, a new or deleted file, a commit or a switch that changed one).

The record is of content, not of time. A commit that touches no source, a commit of what was already built and a
switch away and back leave the binary current. The answer to every refusal is `scripts/gate fast`, whose build
step builds and records. Nothing on this command line writes a record: `recorded_build` is the gate's to call.

The binary is built with coverage and would leave `default.profraw` where the caller stands; unless the caller
set LLVM_PROFILE_FILE, the counters go to .build/harness.profraw in this checkout.

Exit codes: the binary's own (0 done, 1 what was asked failed, 2 usage or unreadable input, 3 no GPU), or 69 when
the wrapper refused.
"""
import hashlib
import json
import os
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
NAME = "hearth-harness"
SCHEMA = "hearth.gate-build/1"
REFUSED = 69
# What the binary is built from besides Sources/.
PACKAGE_FILES = ("Package.swift", "Package.resolved")
ANSWER = "run scripts/gate fast: its build step builds %s and records the build. Nothing was run." % NAME


def file_digest(path):
    """The SHA-256 of a file's bytes, or `unreadable` for one that cannot be read: a digest no file has, so a
    source that cannot be read never compares equal to one that could."""
    h = hashlib.sha256()
    try:
        with open(path, "rb") as f:
            for chunk in iter(lambda: f.read(1 << 20), b""):
                h.update(chunk)
    except OSError:
        return "unreadable"
    return h.hexdigest()


def entry_digest(path):
    """What stands for one entry of a tree in a digest: a file's `file_digest`, and for a link to a folder, which
    is an entry and is not walked, the place it points to."""
    if os.path.islink(path) and os.path.isdir(path):
        return "-> " + os.readlink(path)
    return file_digest(path)


def tree_files(root, top):
    """Every file under root/top, and every link to a folder there, as paths relative to the root. A name that
    starts with a dot is left out, file or folder (.DS_Store, an editor's folder). No such folder: nothing."""
    out = []
    for folder, dirs, files in os.walk(os.path.join(root, top)):
        links = [d for d in dirs if os.path.islink(os.path.join(folder, d))]
        dirs[:] = [d for d in dirs if not d.startswith(".")]
        rel = os.path.relpath(folder, root)
        out += [os.path.join(rel, f) for f in files + links if not f.startswith(".")]
    return out


def digest_of(root, files):
    """One digest over the paths and the contents of `files` (relative to the root, in the order given): it
    changes with an edit, a new file, a deleted one and a rename, and with nothing else. No time is in it."""
    h = hashlib.sha256()
    for rel in files:
        h.update(("%s\0%s\n" % (rel, entry_digest(os.path.join(root, rel)))).encode("utf-8", "surrogateescape"))
    return h.hexdigest()


def source_files(root):
    """What the binary is built from, as sorted paths relative to the root: the package files that exist and
    every file under Sources/."""
    return sorted([p for p in PACKAGE_FILES if os.path.isfile(os.path.join(root, p))] + tree_files(root, "Sources"))


def sources_digest(root):
    """The digest of `source_files`. No commit is in it."""
    return digest_of(root, source_files(root))


def bundle_files(folder):
    """What a binary in `folder` loads at run time besides itself, as sorted paths relative to the folder: every
    file in the resource bundles (`*.bundle`) the build put there. `Bundle.module` of each target with resources
    is one of them: the engine's holds the shader library, the harness's the report schemas. Every bundle counts,
    not a list of names, so a target that gains resources is covered the day it does. Nothing else in the folder
    is loaded by the binary (it links its libraries statically), and nothing else is read here."""
    bundles = [d for d in next(os.walk(folder), (folder, [], []))[1] if d.endswith(".bundle") and not d.startswith(".")]
    return sorted(p for b in bundles for p in tree_files(folder, b))


def bundles_digest(binary):
    """The digest of `bundle_files` beside a binary."""
    folder = os.path.dirname(binary)
    return digest_of(folder, bundle_files(folder))


def build_path(root, swift="swift", seconds=300):
    """-> (the folder the build puts its products in, None), or (None, why it could not be asked). The query is
    the package manager's own, so no path is guessed here."""
    asked = "swift build --show-bin-path"
    try:
        r = subprocess.run([swift, "build", "--show-bin-path"], cwd=root, capture_output=True, text=True, timeout=seconds)
    except FileNotFoundError:
        return None, "%s could not be asked: no swift toolchain" % asked
    except subprocess.TimeoutExpired:
        return None, "%s gave no answer in %g seconds" % (asked, seconds)
    except OSError as x:
        # A `swift` that is there and cannot be started (first on PATH and not executable): refused like the rest.
        return None, "%s could not be asked: swift could not be started (%s)" % (asked, type(x).__name__)
    lines = r.stdout.strip().splitlines()
    if r.returncode != 0 or not lines:
        return None, "%s gave no build path (exit %d)" % (asked, r.returncode)
    return lines[-1].strip(), None


def built_binary(root=ROOT, swift="swift"):
    """The `hearth-harness` the build left beside the tests, or None. The gate's receipt step runs this one."""
    folder, _ = build_path(root, swift)
    path = os.path.join(folder, NAME) if folder else ""
    return path if os.path.isfile(path) else None


def record_path(binary):
    return binary + ".gate-build.json"


def read_record(binary):
    """The build record beside a binary as its three digests, {"binary", "bundles", "sources"}, or None when
    there is none that reads: no file, no JSON object, another schema, or a digest that is not a string."""
    try:
        with open(record_path(binary), encoding="utf-8") as f:
            said = json.load(f)
    except (OSError, ValueError):
        return None
    if not isinstance(said, dict) or said.get("schema") != SCHEMA:
        return None
    record = {k: said.get(k) for k in ("binary", "bundles", "sources")}
    return record if all(isinstance(v, str) for v in record.values()) else None


def record_build(root, sources, swift="swift"):
    """Write the record of the binary that is there now, with the bundles beside it as they are now, as the build
    of `sources` (a `sources_digest` taken before the build started). -> the record's path, or None when there is
    no binary or the record could not be written; a binary without a record is refused, so a failure here is on
    the safe side, and it leaves no half-written file behind."""
    binary = built_binary(root, swift)
    if not binary:
        return None
    path = record_path(binary)
    record = {"schema": SCHEMA, "binary": file_digest(binary), "bundles": bundles_digest(binary), "sources": sources}
    try:
        with open(path + ".writing", "w", encoding="utf-8") as f:
            json.dump(record, f, indent=1, sort_keys=True)
            f.write("\n")
        os.replace(path + ".writing", path)
    except OSError:
        try:
            os.remove(path + ".writing")
        except OSError:
            pass
        return None
    return path


def recorded_build(build, root=ROOT, swift="swift"):
    """The gate's build step: run `build`, a call that returns (exit code, output), and record the binary when
    it is green. The sources are read before the build, so one that changes while the build runs leaves a record
    of the sources before it, and the binary is then refused as older. A red build records nothing: the record
    of an earlier build stays, and holds only while that binary and its sources are still there.
    -> what `build` returned."""
    sources = sources_digest(root)
    result = build()
    if result[0] == 0:
        record_build(root, sources, swift)
    return result


def check(root=ROOT, swift="swift"):
    """-> (the binary, None) when it is the gate's build of the sources in the checkout, else (None, why)."""
    folder, why = build_path(root, swift)
    if why:
        return None, why
    binary = os.path.join(folder, NAME)
    shown = os.path.relpath(binary, root)
    if not os.path.isfile(binary):
        return None, "there is no %s" % shown
    record = read_record(binary)
    if record is None:
        return None, "%s has no build record of the gate's" % shown
    if record["binary"] != file_digest(binary):
        return None, "%s was built again since the gate's build step recorded it" % shown
    if record["bundles"] != bundles_digest(binary):
        return None, ("a resource bundle beside %s (its shaders, its schemas) is not the one the gate's build step "
                      "recorded: something built it again" % shown)
    if record["sources"] != sources_digest(root):
        return None, ("%s is older than the checkout: Sources/, Package.swift or Package.resolved changed since "
                      "the gate's build step built it" % shown)
    return binary, None


def refuse(why):
    sys.stderr.write("harness: %s; %s\n" % (why, ANSWER))
    return REFUSED


def run(arguments, root=ROOT):
    """Become the binary with `arguments`, or refuse. Returns only when it refused."""
    binary, why = check(root)
    if why:
        return refuse(why)
    os.environ.setdefault("LLVM_PROFILE_FILE", os.path.join(root, ".build", "harness.profraw"))
    sys.stdout.flush()
    sys.stderr.flush()
    try:
        os.execv(binary, [binary] + list(arguments))
    except OSError as x:
        return refuse("%s could not be started (%s)" % (os.path.relpath(binary, root), type(x).__name__))


def self_test():
    import tempfile
    checks = []
    with tempfile.TemporaryDirectory() as tmp:
        tmp = os.path.realpath(tmp)
        root = os.path.join(tmp, "checkout")
        products = os.path.join(root, ".build", "out", "Products", "Debug")
        binary = os.path.join(products, NAME)
        shown = os.path.relpath(binary, root)
        stand_in = os.path.join(tmp, "stand-in")
        for d in (os.path.join(root, "Sources", "E"), os.path.join(root, "scripts"), products, stand_in):
            os.makedirs(d)

        def put(path, text, mode=None):
            with open(path, "w", encoding="utf-8") as f:
                f.write(text)
            if mode:
                os.chmod(path, mode)

        def source(rel, text):
            put(os.path.join(root, rel), text)

        # A stand-in `swift`: it answers the build-path query from bin.txt and bin.code, and nothing else.
        swift = os.path.join(stand_in, "swift")
        put(swift, '#!/bin/sh\nhere="$(dirname "$0")"\n[ "$1 $2" = "build --show-bin-path" ] || exit 64\n'
                   'cat "$here/bin.txt"\nexit "$(cat "$here/bin.code")"\n', 0o755)

        def answer(text, code=0):
            put(os.path.join(stand_in, "bin.txt"), text)
            put(os.path.join(stand_in, "bin.code"), "%d\n" % code)

        # A stand-in binary: its arguments one per line into called.txt, then the exit code in exit.code.
        harness = ('#!/bin/sh\nhere="$(dirname "$0")"\nprintf \'%s\\n\' "$@" > "$here/called.txt"\n'
                   'echo "$LLVM_PROFILE_FILE" > "$here/profile.txt"\necho ran\nexit "$(cat "$here/exit.code")"\n')
        put(os.path.join(products, "exit.code"), "0\n")
        source("Package.swift", "// swift-tools-version: 6.0\n")
        source("Sources/E/A.swift", "let a = 1\n")
        source("Sources/E/B.swift", "let b = 1\n")

        # The digest.
        empty = hashlib.sha256(b"").hexdigest()
        first = sources_digest(root)
        checks += [
            ("a file's digest is the SHA-256 of its bytes, and a file that cannot be read has none",
             file_digest(os.path.join(root, "Sources", "E", "A.swift")) == hashlib.sha256(b"let a = 1\n").hexdigest()
             and file_digest(os.path.join(root, "absent")) == "unreadable" and file_digest(root) == "unreadable"),
            ("the sources are the package files that exist and every file under Sources/, sorted",
             source_files(root) == ["Package.swift", "Sources/E/A.swift", "Sources/E/B.swift"]),
            ("a checkout without sources has the digest of nothing, and no file is made up for it",
             source_files(os.path.join(tmp, "nowhere")) == [] and sources_digest(os.path.join(tmp, "nowhere")) == empty),
            ("the digest is over each path and its content",
             first == hashlib.sha256(b"".join(
                 ("%s\0%s\n" % (p, hashlib.sha256(t).hexdigest())).encode() for p, t in (
                     ("Package.swift", b"// swift-tools-version: 6.0\n"), ("Sources/E/A.swift", b"let a = 1\n"),
                     ("Sources/E/B.swift", b"let b = 1\n")))).hexdigest()),
            ("the same sources read again have the same digest", sources_digest(root) == first),
        ]
        source("Sources/E/.DS_Store", "finder")
        os.makedirs(os.path.join(root, "Sources", ".cache"))
        source("Sources/.cache/H.swift", "let h = 1\n")
        os.makedirs(os.path.join(root, "Tests"))
        source("Tests/T.swift", "// a test\n")
        source("README.md", "words\n")
        checks.append(("a dotfile, a folder whose name starts with a dot, a test and a document are no sources",
                       sources_digest(root) == first))
        source("Sources/E/A.swift", "let a = 2\n")
        edited = sources_digest(root)
        source("Sources/E/A.swift", "let a = 1\n")
        os.rename(os.path.join(root, "Sources", "E", "B.swift"), os.path.join(root, "Sources", "E", "C.swift"))
        renamed = sources_digest(root)
        os.rename(os.path.join(root, "Sources", "E", "C.swift"), os.path.join(root, "Sources", "E", "B.swift"))
        source("Package.resolved", "{}\n")
        resolved = sources_digest(root)
        os.remove(os.path.join(root, "Package.resolved"))
        os.symlink(os.path.join(root, "absent"), os.path.join(root, "Sources", "E", "D.swift"))
        dangling = sources_digest(root)
        os.remove(os.path.join(root, "Sources", "E", "D.swift"))
        link = os.path.join(root, "Sources", "E", "L")
        os.symlink(stand_in, link)
        linked = (sources_digest(root), tree_files(root, "Sources"))
        os.remove(link)
        os.symlink(root, link)
        relinked = sources_digest(root)
        os.remove(link)
        checks += [
            ("an edit, a rename, a resolved file and a source that cannot be read each change the digest",
             len({first, edited, renamed, resolved, dangling}) == 5),
            ("a link to a folder is an entry that stands for where it points, and is not walked",
             len({first, linked[0], relinked}) == 3
             and sorted(linked[1]) == ["Sources/E/A.swift", "Sources/E/B.swift", "Sources/E/L"]
             and entry_digest(stand_in) == "unreadable"),
            ("the sources put back have the digest they had", sources_digest(root) == first),
        ]

        # The build-path query.
        answer(products + "\n")
        no_path = "swift build --show-bin-path gave no build path (exit %d)"
        found = build_path(root, swift)
        answer("warning: x\n" + products + "  \n")
        last_line = build_path(root, swift)
        answer(products + "\n", 1)
        failed = build_path(root, swift)
        answer("\n")
        silent = build_path(root, swift)
        put(os.path.join(stand_in, "slow"), "#!/bin/sh\nexec sleep 30\n", 0o755)
        put(os.path.join(stand_in, "locked"), "#!/bin/sh\necho " + products + "\n", 0o644)
        checks += [
            ("a swift that is there and cannot be started is said as that, and is no error of this script",
             build_path(root, os.path.join(stand_in, "locked"))
             == (None, "swift build --show-bin-path could not be asked: swift could not be started (PermissionError)")
             and check(root, os.path.join(stand_in, "locked"))[0] is None),
            ("the build path is the last line the query printed", found == (products, None) and last_line == (products, None)),
            ("a query that failed or printed nothing gives no path and says its exit code",
             failed == (None, no_path % 1) and silent == (None, no_path % 0)),
            ("no toolchain and no answer in time are said as they are",
             build_path(root, os.path.join(stand_in, "absent")) == (None, "swift build --show-bin-path could not be asked: no swift toolchain")
             and build_path(root, os.path.join(stand_in, "slow"), 0.2) == (None, "swift build --show-bin-path gave no answer in 0.2 seconds")),
        ]

        # check, refusal by refusal, in the order it asks.
        tail = lambda said: (None, shown + said)
        answer(products + "\n", 1)
        unasked = check(root, swift)
        answer(products + "\n")
        absent = (check(root, swift), built_binary(root, swift), record_build(root, first, swift),
                  os.listdir(products))
        put(binary, harness, 0o755)
        unrecorded = (check(root, swift), built_binary(root, swift))
        records = []
        for text in ("not json", "[1]", '{"schema": "hearth.gate-build/2", "binary": "a", "bundles": "c", "sources": "b"}',
                     '{"schema": "%s", "binary": 1, "bundles": "c", "sources": "b"}' % SCHEMA,
                     '{"schema": "%s", "bundles": "c", "sources": "b"}' % SCHEMA,
                     '{"schema": "%s", "binary": "a", "sources": "b"}' % SCHEMA,
                     '{"schema": "%s", "binary": "a", "bundles": null, "sources": "b"}' % SCHEMA):
            put(record_path(binary), text)
            records.append((read_record(binary), check(root, swift)))
        put(record_path(binary), '{"schema": "%s", "binary": "a", "bundles": "c", "sources": "b", "more": 1}' % SCHEMA)
        read = read_record(binary)
        other_binary = check(root, swift)
        put(record_path(binary), json.dumps({"schema": SCHEMA, "binary": file_digest(binary), "bundles": "c", "sources": "b"}))
        other_bundles = check(root, swift)
        put(record_path(binary), json.dumps({"schema": SCHEMA, "binary": file_digest(binary), "bundles": empty, "sources": "b"}))
        other_sources = check(root, swift)
        written = record_build(root, first, swift)
        with open(record_path(binary), encoding="utf-8") as f:
            text = f.read()
        current = check(root, swift)
        no_record = tail(" has no build record of the gate's")
        older = tail(" is older than the checkout: Sources/, Package.swift or Package.resolved changed since the gate's build step built it")
        again = tail(" was built again since the gate's build step recorded it")
        rebundled = (None, "a resource bundle beside %s (its shaders, its schemas) is not the one the gate's build "
                           "step recorded: something built it again" % shown)

        # The bundles beside the binary: what it loads at run time. The engine's holds the shader library.
        resources = os.path.join(products, "P_E.bundle", "Contents", "Resources")
        library = os.path.join(resources, "default.metallib")
        in_bundle = "P_E.bundle/Contents/Resources/default.metallib"
        os.makedirs(resources)
        put(library, "shaders\n")
        new_bundle = check(root, swift)
        record_build(root, first, swift)
        with_bundle = (check(root, swift), bundle_files(products), bundles_digest(binary), read_record(binary)["bundles"])
        put(library, "a mutant's shaders\n")
        mutant = check(root, swift)
        put(library, "shaders\n")
        taken_back = check(root, swift)
        put(os.path.join(resources, "more.json"), "{}\n")
        added = check(root, swift)
        os.remove(os.path.join(resources, "more.json"))
        os.rename(library, library + "x")
        renamed_resource = check(root, swift)
        os.rename(library + "x", library)
        os.makedirs(os.path.join(products, "P_H.bundle"))
        empty_bundle = check(root, swift)
        put(os.path.join(products, "P_H.bundle", "schema.json"), "{}\n")
        second_bundle = (check(root, swift), bundle_files(products))
        os.remove(os.path.join(products, "P_H.bundle", "schema.json"))
        # What the binary does not load: a dotfile in a bundle, a bundle whose name starts with a dot, the objects
        # and the coverage data beside it, and a folder that only ends like a bundle's name inside another folder.
        put(os.path.join(resources, ".DS_Store"), "finder")
        for folder, name in ((".hidden.bundle", "x.json"), ("codecov", "default.profdata"), ("codecov/in.bundle", "y.json")):
            os.makedirs(os.path.join(products, folder))
            put(os.path.join(products, folder, name), "{}\n")
        put(os.path.join(products, "HearthEngine.o"), "object\n")
        put(os.path.join(products, "loose.bundle.txt"), "no folder\n")
        beside = (check(root, swift), bundle_files(products))
        os.symlink(stand_in, os.path.join(resources, "Linked"))
        linked_resource = check(root, swift)
        os.remove(os.path.join(resources, "Linked"))
        checks += [
            ("a bundle that appeared beside a recorded binary is refused: the record is of the bundles as they were",
             new_bundle == rebundled),
            ("the bundles are every file in the folders named *.bundle beside the binary, and the record holds their digest",
             with_bundle == ((binary, None), [in_bundle], hashlib.sha256(
                 ("%s\0%s\n" % (in_bundle, hashlib.sha256(b"shaders\n").hexdigest())).encode()).hexdigest(),
                 bundles_digest(binary))
             and with_bundle[2] != empty),
            ("a shader library that changed while the binary and the sources did not is refused, and current again once it is the recorded one",
             mutant == rebundled and taken_back == (binary, None)),
            ("a new file in a bundle, a renamed one and a second bundle with a file are each refused",
             added == rebundled and renamed_resource == rebundled
             and second_bundle == (rebundled, [in_bundle, "P_H.bundle/schema.json"])),
            ("an empty bundle holds nothing the binary could load", empty_bundle == (binary, None)),
            ("a dotfile in a bundle, a bundle named with a dot, and what else lies beside the binary are no part of the record",
             beside == ((binary, None), [in_bundle])),
            ("a link to a folder in a bundle is refused", linked_resource == rebundled),
            ("a folder that is not there has no bundles, and the digest of none is the digest of nothing",
             bundle_files(os.path.join(tmp, "nowhere")) == []
             and bundles_digest(os.path.join(tmp, "nowhere", NAME)) == empty),
        ]
        checks += [
            ("a build path that cannot be asked is the first refusal", unasked == (None, no_path % 1)),
            ("no binary is refused, is nothing the gate can run, and gets no record",
             absent == ((None, "there is no " + shown), None, None, ["exit.code"])
             and built_binary(root, os.path.join(stand_in, "absent")) is None),
            ("a binary nobody recorded is refused though it is there", unrecorded == (no_record, binary)),
            ("a record that is no object of this schema with two digests does not read, and is refused as none",
             records == [(None, no_record)] * 7),
            ("a record reads as its three digests", read == {"binary": "a", "bundles": "c", "sources": "b"}),
            ("a binary that is not the recorded file is refused before its bundles and its sources are asked", other_binary == again),
            ("a recorded binary beside other bundles is refused before its sources are asked", other_bundles == rebundled),
            ("a recorded binary of other sources is older than the checkout", other_sources == older),
            ("the record is written beside the binary, whole, and nothing is left of the writing",
             written == binary + ".gate-build.json"
             and json.loads(text) == {"schema": SCHEMA, "binary": file_digest(binary), "bundles": empty, "sources": first}
             and text.endswith("}\n") and not os.path.exists(written + ".writing")),
            ("the recorded build of the checkout's sources is the binary to run", current == (binary, None)),
        ]

        # recorded_build: what the gate's build step does around its build.
        os.remove(record_path(binary))
        calls = []

        def build(code, during=lambda: None):
            def go():
                calls.append(code)
                during()
                return code, "built\n"
            return go
        green = recorded_build(build(0), root, swift)
        after_green = check(root, swift)
        os.remove(record_path(binary))
        red = recorded_build(build(1), root, swift)
        after_red = (check(root, swift), os.path.exists(record_path(binary)))
        recorded_build(build(0), root, swift)
        put(binary, harness + "# a mutant\n", 0o755)
        kept = recorded_build(build(1), root, swift)
        after_kept = check(root, swift)
        racing = recorded_build(build(0, lambda: source("Sources/E/A.swift", "let a = 3\n")), root, swift)
        after_race = check(root, swift)
        again_green = recorded_build(build(0), root, swift)
        after_again = check(root, swift)
        os.remove(record_path(binary))
        os.makedirs(record_path(binary))
        blocked = (recorded_build(build(0), root, swift), record_build(root, first, swift), check(root, swift),
                   os.path.exists(record_path(binary) + ".writing"))
        os.rmdir(record_path(binary))
        # The half-written file cannot be made either: the record that could not be written is still no error.
        os.makedirs(record_path(binary) + ".writing")
        unwritable = (record_build(root, first, swift), os.path.exists(record_path(binary)))
        os.rmdir(record_path(binary) + ".writing")
        os.remove(binary)
        gone = recorded_build(build(0), root, swift)
        put(binary, harness, 0o755)
        checks += [
            ("a green build is recorded and returns what the build returned",
             green == (0, "built\n") and after_green == (binary, None)),
            ("a red build records nothing and returns what the build returned",
             red == (1, "built\n") and after_red == (no_record, False)),
            ("a red build leaves an earlier record, which no longer holds once the binary is another file",
             kept == (1, "built\n") and after_kept == again),
            ("a source that changed while the build ran leaves a record of the sources before it",
             racing == (0, "built\n") and after_race == older),
            ("the next green build of those sources is current again", again_green[0] == 0 and after_again == (binary, None)),
            ("a record that cannot be written is no record, the build's result is still returned, and the half-written file is removed",
             blocked == ((0, "built\n"), None, no_record, False)),
            ("a record whose writing cannot start is no record either", unwritable == (None, False)),
            ("a green build that left no binary records nothing",
             gone == (0, "built\n") and not os.path.exists(record_path(binary))),
            ("the build ran once per call", calls == [0, 1, 0, 1, 0, 0, 0, 0]),
        ]

        # The command itself, through a copy of this script whose checkout is the stand-in one.
        copy = os.path.join(root, "scripts", "harness.py")
        with open(os.path.abspath(__file__), encoding="utf-8") as f:
            put(copy, f.read())
        env = dict(os.environ)
        env["PATH"] = stand_in + os.pathsep + env.get("PATH", "/usr/bin:/bin")
        env.pop("LLVM_PROFILE_FILE", None)
        called = os.path.join(products, "called.txt")

        def wrapped(arguments, code=0, extra=None):
            if os.path.exists(called):
                os.remove(called)
            put(os.path.join(products, "exit.code"), "%d\n" % code)
            e = dict(env)
            e.update(extra or {})
            r = subprocess.run([sys.executable, "-I", copy] + arguments, cwd=tmp, env=e, capture_output=True, text=True, timeout=120)
            args = None
            if os.path.exists(called):
                with open(called, encoding="utf-8") as f:
                    args = f.read().split("\n")[:-1]
            with open(os.path.join(products, "profile.txt") if args is not None else os.devnull, encoding="utf-8") as f:
                profile = f.read().strip()
            return r.returncode, r.stdout, r.stderr, args, profile
        stale = wrapped(["vendor"])
        recorded_build(build(0), root, swift)
        # HE-113's call: the export is outside the checkout, the tier and the views under its .build/.
        vendor = ["vendor", "--export", os.path.join(tmp, "sibling", ".build", "corpus", "1.9.1"),
                  "--tier", ".build/tickets/HE-113-vendor/tier", "--views", ".build/tickets/HE-113-vendor/views"]
        went = wrapped(vendor)
        codes = [wrapped(["verify"], c)[0] for c in (0, 1, 2, 3)]
        odd = [wrapped(a)[3] for a in (["--self-test", "x"], ["-h"], ["a b", "*", "--"])]
        own = wrapped(["render"], 0, {"LLVM_PROFILE_FILE": "/tmp/mine.profraw"})
        # What a shader mutant leaves when the mutation step is interrupted: the sources restored, the binary
        # untouched, the mutant's shader library in the bundle.
        put(library, "a mutant's shaders\n")
        mutated = wrapped(["render"])
        put(library, "shaders\n")
        gate_built = wrapped(["render"])
        # No swift on PATH, and one that is there and is not executable: each refused, neither a traceback.
        no_swift = wrapped(["render"], 0, {"PATH": os.path.join(tmp, "nowhere")})
        os.makedirs(os.path.join(tmp, "locked"))
        put(os.path.join(tmp, "locked", "swift"), "#!/bin/sh\n", 0o644)
        locked_swift = wrapped(["render"], 0, {"PATH": os.path.join(tmp, "locked")})
        os.chmod(binary, 0o644)
        unstartable = wrapped(["vendor"])
        said = "harness: %s; run scripts/gate fast: its build step builds hearth-harness and records the build. Nothing was run.\n"
        checks += [
            ("a binary without a record is refused with exit 69, one line that names the gate's build step, and no call",
             stale == (REFUSED, "", said % (shown + " has no build record of the gate's"), None, "") and REFUSED == 69),
            ("a recorded build is run with vendor's arguments as written, and its output and exit code are the wrapper's",
             went == (0, "ran\n", "", vendor, os.path.join(root, ".build", "harness.profraw"))),
            ("the binary's exit code is the wrapper's", codes == [0, 1, 2, 3]),
            ("arguments that are no subcommand are passed through, the self-test's name among others too",
             odd == [["--self-test", "x"], ["-h"], ["a b", "*", "--"]]),
            ("a caller's own place for the coverage counters is kept", own[0] == 0 and own[4] == "/tmp/mine.profraw"),
            ("a bundle file changed after the gate's record is refused with exit 69 and no call, and runs once it is the recorded one again",
             mutated == (REFUSED, "", said % ("a resource bundle beside %s (its shaders, its schemas) is not the one "
                                              "the gate's build step recorded: something built it again" % shown), None, "")
             and gate_built[0] == 0 and gate_built[3] == ["render"]),
            ("no swift and a swift that cannot be started are refused with exit 69 and one line each",
             no_swift == (REFUSED, "", said % "swift build --show-bin-path could not be asked: no swift toolchain", None, "")
             and locked_swift == (REFUSED, "", said % "swift build --show-bin-path could not be asked: swift could not "
                                                       "be started (PermissionError)", None, "")),
            ("a binary that cannot be started is refused and nothing ran",
             unstartable == (REFUSED, "", said % (shown + " could not be started (PermissionError)"), None, "")),
        ]
    failed = [n for n, ok in checks if not ok]
    for n in failed:
        print("FAIL " + n)
    print("harness self-test: %d/%d" % (len(checks) - len(failed), len(checks)))
    return 1 if failed else 0


def main():
    arguments = sys.argv[1:]
    if arguments == ["--self-test"]:
        sys.exit(self_test())
    sys.exit(run(arguments))


if __name__ == "__main__":
    main()
