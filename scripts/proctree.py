#!/usr/bin/env python3
"""How the gate, the mutation step and the doctor start, stop and look for processes (HE-157, E-GATE-8).

  scripts/proctree.py --self-test

A module, not a tool: `scripts/gate`, `scripts/mutate.py` and `scripts/loop-doctor` import it from beside them.

`run(cmd, ...)` starts a command in a session, and so a process group, of its own, with stdin /dev/null. At its
time limit `stop` ends the whole tree: the group, every process that descends from the command (found by parent
pid, so one that left the group with `setsid` is found too) and every process already seen in that tree (so one
reparented to launchd when its parent died is still aimed at). SIGTERM first, then SIGKILL after `GRACE`
seconds, and it returns when none of them is alive, a zombie counting as gone. A command that ended by itself
and left a member in its group has that member stopped the same way. Until HE-157 the scripts used
`subprocess.run(timeout=)`, which SIGKILLs the direct child alone: the `swiftpm-testing-helper` a `swift test`
started lived on (2026-12-11: fifteen of them, one at 61 GB).

`orphans(root)` finds what a run left in a checkout: a process whose parent is launchd (ppid 1), whose working
directory is the checkout or below it, and which is a `swiftpm-testing-helper` or carries the gate's mark
(`HEARTH_GATE_CHECKOUT=<the checkout>`, which the gate puts into the environment of every command it starts, so
every descendant of a step inherits it). Parent and folder alone are not enough: a `scripts/gate` started through
`loop-log --pid`, the detached run itself and a session started with `nohup` are launchd children working in the
checkout. The folder and the environment are read through libproc and sysctl(KERN_PROCARGS2), which see the
caller's own processes only; the environment of a platform binary (`/bin/sleep`) is refused, so such a process is
found by its name or not at all.

`LIVE` holds the commands in flight, so a signal handler can stop them (`stop_live`) before its process ends.
"""
import os
import signal
import subprocess
import sys
import time

GRACE = 5.0
# How long `stop` waits after SIGKILL for the tree to be gone before it gives up and names what is left.
KILL_WAIT = 5.0
POLL = 0.05
MARK = "HEARTH_GATE_CHECKOUT"
HELPERS = ("swiftpm-testing-helper",)
LIVE = set()


class Row(tuple):
    """One process: (ppid, pgid, stat, executable)."""
    ppid = property(lambda s: s[0])
    pgid = property(lambda s: s[1])
    stat = property(lambda s: s[2])
    exe = property(lambda s: s[3])


def parse_table(text):
    """{pid: Row} from `ps -axo pid=,ppid=,pgid=,stat=,comm=`; a line that is not such a row is left out. The
    executable is the rest of the line and may hold spaces."""
    rows = {}
    for line in text.splitlines():
        f = line.split(None, 4)
        if len(f) == 5 and f[0].isdigit() and f[1].isdigit() and f[2].isdigit():
            rows[int(f[0])] = Row((int(f[1]), int(f[2]), f[3], f[4].strip()))
    return rows


PS = ("ps", "-axo", "pid=,ppid=,pgid=,stat=,comm=")


def table(ps=PS):
    """The process table, or {} when `ps` cannot be run."""
    try:
        r = subprocess.run(list(ps), capture_output=True, text=True,
                           timeout=60, env=dict(os.environ, LC_ALL="C"), stdin=subprocess.DEVNULL)
    except (OSError, subprocess.TimeoutExpired):
        return {}
    return parse_table(r.stdout)


def descendants(pid, rows):
    """Every pid below `pid` in `rows` by parent pid, `pid` itself not included."""
    children = {}
    for p, row in rows.items():
        children.setdefault(row.ppid, []).append(p)
    found, todo = set(), [pid]
    while todo:
        for c in children.get(todo.pop(), ()):
            if c not in found and c != pid:
                found.add(c)
                todo.append(c)
    return found


def alive(pid, rows):
    return pid in rows and not rows[pid].stat.startswith("Z")


def _signal(pid, sig, group):
    try:
        (os.killpg if group else os.kill)(pid, sig)
    except OSError:
        pass


def stop(pid, grace=GRACE, child=None, group=True, ps=table):
    """Stops `pid`, its process group (when `group`; `pid` must lead it) and everything that descends from it:
    SIGTERM, then SIGKILL to what is left after `grace` seconds. `child` is the Popen of `pid` when it is ours,
    so it is reaped, and counted alive until it is even when `ps` gives no table. -> (every pid stopped, the ones
    still alive KILL_WAIT seconds after SIGKILL), each sorted."""
    seen = set()

    def targets():
        rows = ps()
        found = {pid} | seen | descendants(pid, rows)
        for p in list(seen):
            found |= descendants(p, rows)
        if group:
            found |= {p for p, row in rows.items() if row.pgid == pid}
        living = {p for p in found if alive(p, rows)}
        if child is not None:
            living.discard(pid)
            if child.poll() is None:
                living.add(pid)
        return living

    # The tree as it is before any signal: once the leader ends, what it started is launchd's and no longer below it.
    seen |= targets()
    left = set()
    for sig, wait in ((signal.SIGTERM, grace), (signal.SIGKILL, KILL_WAIT)):
        deadline = time.monotonic() + wait
        # The leader (or the group it leads) at once, before the table is asked: a table that cannot be had
        # still leaves the command stopped.
        _signal(pid, sig, group)
        sent = {pid}
        while True:
            left = targets()
            seen |= left
            if not left:
                return sorted(seen), []
            for p in left - sent:
                _signal(p, sig, False)
            sent |= left
            if time.monotonic() >= deadline:
                break
            time.sleep(POLL)
    return sorted(seen), sorted(left)


def group_has_members(pgid):
    """Whether any process is in the group `pgid` (a zombie member counts): killpg with signal 0 is ESRCH when
    there is none, EPERM when there is one this user may not signal."""
    try:
        os.killpg(pgid, 0)
    except ProcessLookupError:
        return False
    except OSError:
        return True
    return True


def run(cmd, cwd=None, env=None, timeout=None, grace=GRACE):
    """Runs `cmd` in a session of its own. -> (exit code, stdout + stderr, whether the limit stopped it). At the
    limit the whole tree is stopped (`stop`) and the output it wrote until then is kept, also when a process
    outside the tree still holds the pipes (then `run` returns KILL_WAIT seconds after the stop with what was
    read). A command that is not there raises FileNotFoundError, as subprocess does."""
    p = subprocess.Popen(cmd, cwd=cwd, env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                         stderr=subprocess.PIPE, text=True, errors="replace", start_new_session=True)
    LIVE.add(p)
    timed_out = False
    try:
        try:
            out, err = p.communicate(timeout=timeout)
        except subprocess.TimeoutExpired:
            timed_out = True
            stop(p.pid, grace, child=p)
            try:
                out, err = p.communicate(timeout=KILL_WAIT)
            except subprocess.TimeoutExpired as x:
                # Something outside the tree holds the pipes: what was read is all there is. The exception
                # carries it all, as bytes (communicate keeps what it read across calls).
                for f in (p.stdout, p.stderr):
                    f.close()
                p.wait()
                out, err = (b.decode("utf-8", "replace") if b else "" for b in (x.output, x.stderr))
        else:
            # Ended by itself; a member it left in its group (one that let go of the pipes) goes too. An empty
            # group (ESRCH) is the common case and needs no process table.
            if group_has_members(p.pid) and any(row.pgid == p.pid for row in table().values()):
                stop(p.pid, grace, child=p)
    finally:
        LIVE.discard(p)
    return p.returncode, (out or "") + (err or ""), timed_out


def stop_live(grace=GRACE):
    """Stops every command `run` has in flight, with its tree: what a signal handler calls before its process
    ends, since a command in a session of its own is not reached by a signal to the caller's group."""
    for p in list(LIVE):
        stop(p.pid, grace, child=p)


def _libc():
    import ctypes
    import ctypes.util
    lib = ctypes.CDLL(ctypes.util.find_library("c") or "/usr/lib/libSystem.dylib", use_errno=True)
    lib.proc_pidinfo.argtypes = [ctypes.c_int, ctypes.c_int, ctypes.c_uint64, ctypes.c_void_p, ctypes.c_int]
    lib.sysctl.argtypes = [ctypes.c_void_p, ctypes.c_uint, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p,
                           ctypes.c_size_t]
    return lib


# proc_pidinfo(PROC_PIDVNODEPATHINFO): struct proc_vnodepathinfo is two vnode_info_path (the current and the root
# directory), each a 152-byte vnode_info followed by a path of MAXPATHLEN bytes.
PIDVNODEPATHINFO, VNODE_INFO, MAXPATHLEN = 9, 152, 1024


def cwd_of(pid):
    """The working directory of a process of this user, or None when it cannot be read."""
    if pid <= 0:
        return None
    try:
        import ctypes
        lib = _libc()
        size = 2 * (VNODE_INFO + MAXPATHLEN)
        buf = ctypes.create_string_buffer(size)
        if lib.proc_pidinfo(pid, PIDVNODEPATHINFO, 0, buf, size) != size:
            return None
    except (OSError, AttributeError):
        return None
    path = buf.raw[VNODE_INFO:VNODE_INFO + MAXPATHLEN].split(b"\0", 1)[0]
    return path.decode("utf-8", "replace") or None


def parse_procargs(data):
    """{name: value} of the environment in a KERN_PROCARGS2 buffer, or None when it is not one: an int argc, the
    executable path and its NUL padding, argc arguments, then the environment up to the first empty string."""
    if len(data) < 4 or data.find(b"\0", 4) < 0:
        return None
    argc = int.from_bytes(data[:4], sys.byteorder)
    i = data.find(b"\0", 4)
    while i < len(data) and data[i] == 0:
        i += 1
    parts = data[i:].split(b"\0")
    if len(parts) < argc:
        return None
    env = {}
    for s in parts[argc:]:
        if not s:
            break
        name, eq, value = s.decode("utf-8", "replace").partition("=")
        if eq:
            env.setdefault(name, value)
    return env


def env_of(pid):
    """The environment of a process of this user, or None when it cannot be read."""
    if pid <= 0:
        return None
    try:
        import ctypes
        lib = _libc()
        argmax, size = ctypes.c_int(0), ctypes.c_size_t(ctypes.sizeof(ctypes.c_int))
        mib = (ctypes.c_int * 2)(1, 8)  # CTL_KERN, KERN_ARGMAX
        if lib.sysctl(mib, 2, ctypes.byref(argmax), ctypes.byref(size), None, 0) != 0 or argmax.value <= 0:
            return None
        buf, size = ctypes.create_string_buffer(argmax.value), ctypes.c_size_t(argmax.value)
        mib = (ctypes.c_int * 3)(1, 49, pid)  # CTL_KERN, KERN_PROCARGS2
        if lib.sysctl(mib, 3, buf, ctypes.byref(size), None, 0) != 0:
            return None
    except (OSError, AttributeError):
        return None
    return parse_procargs(buf.raw[:size.value])


def within(path, root):
    return path == root or path.startswith(root.rstrip("/") + "/")


def ancestors(pid, rows):
    """`pid` and every process above it in `rows`, up to launchd."""
    chain = set()
    while pid > 1 and pid not in chain:
        chain.add(pid)
        if pid not in rows:
            break
        pid = rows[pid].ppid
    return chain


def orphans(root, rows=None, cwd=cwd_of, env=env_of, spare=()):
    """[(pid, executable, why)] of the processes left behind in the checkout `root` (the module's header): parent
    launchd, working directory `root` or below, and `why` is `helper` (a swiftpm-testing-helper) or `marked` (the
    gate's mark for `root`). The caller and its ancestors are never one, nor a pid in `spare`."""
    rows = table() if rows is None else rows
    real = os.path.realpath(root)
    spared = set(spare) | ancestors(os.getpid(), rows)
    found = []
    for pid in sorted(rows):
        row = rows[pid]
        if row.ppid != 1 or pid in spared or not alive(pid, rows):
            continue
        folder = cwd(pid)
        if folder is None or not within(os.path.realpath(folder), real):
            continue
        if os.path.basename(row.exe) in HELPERS:
            found.append((pid, os.path.basename(row.exe), "helper"))
            continue
        mark = (env(pid) or {}).get(MARK)
        if mark and os.path.realpath(mark) == real:
            found.append((pid, os.path.basename(row.exe), "marked"))
    return found


def stop_all(found, grace=GRACE, ps=table):
    """Stops each process `orphans` found with its tree (and its group, when it leads one). One that does not lead
    its group (a helper whose `swift test` died is in that test's group) is stopped with what descends from it,
    and the other members of that group are left alone: each is stopped only when it is found itself. -> the pids
    still alive afterwards."""
    left = []
    for pid, _, _ in found:
        rows = ps()
        leads = pid in rows and rows[pid].pgid == pid
        left += stop(pid, grace, group=leads, ps=ps)[1]
    return sorted(set(left))


def describe(found):
    """The words for what `orphans` found: `pid P (exe, why), ...`."""
    return ", ".join("pid %d (%s, %s)" % f for f in found)


# The self-test's fixture: a parent that starts a child which ignores SIGTERM and allocates in a loop (a ring of
# 32 one-megabyte blocks, so it never holds more), writes both pids into the file argv[1] names, and then waits.
# With argv[2] == "session" the child leaves the group with setsid first.
FIXTURE = r"""
import os, signal, subprocess, sys, time
child = subprocess.Popen([sys.executable, "-c", '''
import os, signal, sys, time
if sys.argv[1] == "session":
    os.setsid()
signal.signal(signal.SIGTERM, signal.SIG_IGN)
ring = []
while True:
    ring.append(bytearray(1 << 20))
    del ring[:-32]
    time.sleep(0.01)
''', sys.argv[2]])
with open(sys.argv[1] + ".tmp", "w") as f:
    f.write("%d %d\n" % (os.getpid(), child.pid))
os.replace(sys.argv[1] + ".tmp", sys.argv[1])
while True:
    time.sleep(1)
"""


def fixture_command(pids_file, how="group"):
    """The fixture command: its two pids are in `pids_file` once it has started its child."""
    return [sys.executable, "-I", "-c", FIXTURE, pids_file, how]


def fixture_pids(pids_file, seconds=30):
    """The fixture's (parent, child) pids once it wrote them, or None."""
    deadline = time.monotonic() + seconds
    while True:
        try:
            with open(pids_file) as f:
                a, b = f.read().split()
            return int(a), int(b)
        except (OSError, ValueError):
            if time.monotonic() >= deadline:
                return None
            time.sleep(POLL)


def gone(pids):
    """None of `pids` is alive now (a zombie counts as gone)."""
    rows = table()
    return not any(alive(p, rows) for p in pids)


def spawn_orphans(folder, mark=None, seconds=120, cmd=None, count=1, lead=True):
    """Starts `count` sleeping processes in `folder` whose parent is gone at once (their parent is launchd): the
    shape of a helper whose run ended. With `mark` they carry the gate's mark for that folder. By default each is
    a Python that sleeps, not /bin/sleep: the environment of a platform binary cannot be read (KERN_PROCARGS2
    refuses it); `cmd` starts another command instead, `seconds` appended. With `lead` each leads a session and
    group of its own; without, they share the group of the launcher, which has ended, so none leads it (the shape
    of a helper whose `swift test` died). -> their pids."""
    import json
    env = dict(os.environ)
    env.pop(MARK, None)
    if mark:
        env[MARK] = mark
    cmd = list(cmd or [sys.executable, "-I", "-c", "import sys, time; time.sleep(float(sys.argv[1]))"]) + [str(seconds)]
    launcher = ("import json, subprocess, sys\n"
                "spec = json.loads(sys.argv[1])\n"
                "ps = [subprocess.Popen(spec['cmd'], start_new_session=spec['lead'], stdin=subprocess.DEVNULL,\n"
                "                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL) for _ in range(spec['count'])]\n"
                "print(' '.join(str(p.pid) for p in ps))\n")
    spec = json.dumps({"cmd": cmd, "count": count, "lead": lead})
    # The launcher leads a group of its own, so the ones that stay in its group are not in the caller's.
    r = subprocess.run([sys.executable, "-I", "-c", launcher, spec], cwd=folder, env=env, capture_output=True,
                       text=True, timeout=60, start_new_session=True)
    pids = [int(p) for p in r.stdout.split()]
    deadline = time.monotonic() + 10
    while time.monotonic() < deadline and any(table().get(p, Row((0, 0, "", "")))[0] != 1 for p in pids):
        time.sleep(POLL)
    return pids


def spawn_orphan(folder, mark=None, seconds=120, cmd=None):
    """One process of `spawn_orphans`, leading its own group. -> its pid."""
    return spawn_orphans(folder, mark, seconds, cmd)[0]


def spawn_helper(folder, bin_dir, seconds=120):
    """Starts, as `spawn_orphan` does with no mark, a real process whose executable is named
    swiftpm-testing-helper: a copy, in `bin_dir`, of the interpreter running this (the executable `ps` names for
    it), that sleeps. `ps` names the file executed, not argv[0] nor a script's name, and a copy of a platform
    binary such as /bin/sleep is killed at its start. -> its pid."""
    import shutil
    helper = os.path.join(bin_dir, HELPERS[0])
    os.makedirs(bin_dir, exist_ok=True)
    shutil.copy(table()[os.getpid()].exe, helper)
    return spawn_orphan(folder, seconds=seconds,
                        cmd=[helper, "-I", "-c", "import sys, time; time.sleep(float(sys.argv[1]))"])


def kill_quietly(pids):
    for p in pids:
        _signal(p, signal.SIGKILL, False)


def self_test():
    import random
    import tempfile
    ps_text = ("    1     0     1 Ss   /sbin/launchd\n"
               "  500     1   500 S    /usr/bin/swiftpm-testing-helper\n"
               "  501   500   500 S    /Applications/Some App.app/Contents/MacOS/Some App\n"
               "not a row\n  502 x 1 S sh\n  503 1 503 S\n\n")
    rows = parse_table(ps_text)
    checks = [
        ("GRACE == 5", GRACE == 5),
        ("a ps row is pid, parent, group, state and the executable with its spaces; other lines are left out",
         rows == {1: (0, 1, "Ss", "/sbin/launchd"), 500: (1, 500, "S", "/usr/bin/swiftpm-testing-helper"),
                  501: (500, 500, "S", "/Applications/Some App.app/Contents/MacOS/Some App")}
         and rows[501].exe.endswith("Some App") and rows[500].pgid == 500 and parse_table("") == {}),
    ]
    forest = {2: Row((1, 2, "S", "a")), 3: Row((2, 2, "S", "b")), 4: Row((3, 9, "S", "c")), 5: Row((1, 5, "S", "d")),
              6: Row((4, 9, "Z", "e")), 7: Row((7, 7, "S", "loop"))}
    checks += [
        ("descendants are found through every level and across groups, the root left out",
         descendants(2, forest) == {3, 4, 6} and descendants(5, forest) == set() and descendants(99, forest) == set()),
        ("a process that is its own parent does not loop", descendants(7, forest) == set()),
        ("a zombie is not alive, and neither is a pid the table lacks",
         alive(4, forest) and not alive(6, forest) and not alive(99, forest)),
        ("ancestors run up to launchd, and stop at a pid the table lacks or a loop",
         ancestors(4, forest) == {4, 3, 2} and ancestors(99, forest) == {99} and ancestors(7, forest) == {7}
         and ancestors(1, forest) == set()),
    ]
    rng = random.Random(157)
    holds = True
    for _ in range(1000):
        n = rng.randint(1, 40)
        parents = {p: rng.randint(1, p - 1) if p > 2 else 1 for p in range(2, n + 2)}
        t = {p: Row((q, p, "S", "x")) for p, q in parents.items()}
        root = rng.choice(list(t))
        walked = set()
        for p in t:
            q = p
            while q in parents and q != root:
                q = parents[q]
            if q == root and p != root:
                walked.add(p)
        shuffled = list(t.items())
        rng.shuffle(shuffled)
        holds = holds and descendants(root, t) == walked == descendants(root, dict(shuffled)) and root not in walked
    checks.append(("descendants are what each parent chain reaches, in any table order (1000 seeded forests)", holds))

    def args(argc, path, argv, env, pad=3):
        return argc.to_bytes(4, sys.byteorder) + path + b"\0" * pad + b"".join(a + b"\0" for a in argv) + \
            b"".join(e + b"\0" for e in env)
    checks += [
        ("procargs: the environment follows the arguments and ends at the first empty string",
         parse_procargs(args(2, b"/bin/sleep", [b"sleep", b"60"], [b"A=1", b"B=x=y", b"", b"ptr_munge=9"]))
         == {"A": "1", "B": "x=y"}),
        ("procargs: no arguments, no environment, an entry without = and a repeated name",
         parse_procargs(args(0, b"/x", [], [b"A=1", b"junk", b"A=2"], pad=1)) == {"A": "1"}
         and parse_procargs(args(1, b"/x", [b"x"], [])) == {}),
        ("procargs that are too short or have no end of the executable path give no environment",
         [parse_procargs(b"\x01\x00\x00\x00"[:k]) for k in range(4)] == [None] * 4
         and parse_procargs((1).to_bytes(4, sys.byteorder) + b"/no/nul") is None),
        ("procargs with fewer arguments than argc give no environment",
         parse_procargs(args(5, b"/x", [b"a"], [])) is None),
    ]

    def standin(table_rows, folders, envs):
        return lambda **kw: orphans("/repo", table_rows, cwd=lambda p: folders.get(p),
                                    env=lambda p: envs.get(p), **kw)
    mark = {MARK: "/repo"}
    t = {10: Row((1, 10, "S", "/bin/sleep")), 11: Row((1, 11, "S", "/x/swiftpm-testing-helper")),
         12: Row((40, 12, "S", "/bin/sleep")), 13: Row((1, 13, "S", "/bin/sleep")), 14: Row((1, 14, "S", "/bin/sleep")),
         15: Row((1, 15, "S", "/bin/sleep")), 16: Row((1, 16, "Z", "/bin/sleep")), 17: Row((1, 17, "S", "python3")),
         18: Row((1, 18, "S", "/bin/sleep")), 19: Row((1, 19, "S", "/bin/sleep")), 20: Row((1, 20, "S", "/bin/sleep"))}
    folders = {10: "/repo", 11: "/repo/Tests", 12: "/repo", 13: "/elsewhere", 14: "/repo-other", 15: "/repo",
               16: "/repo", 17: "/repo", 18: None, 19: "/repo", 20: "/repo/.build"}
    envs = {10: mark, 12: mark, 13: mark, 14: mark, 15: {MARK: "/other"}, 16: mark, 17: {}, 19: None, 20: mark}
    found = standin(t, folders, envs)
    checks += [
        ("the orphan rule: launchd's children in the checkout that are marked for it or are the test helper",
         found() == [(10, "sleep", "marked"), (11, "swiftpm-testing-helper", "helper"), (20, "sleep", "marked")]),
        ("not an orphan: a live parent, another folder, a sibling folder of a longer name, another checkout's mark, "
         "a zombie, no mark, a folder or an environment that cannot be read",
         not {12, 13, 14, 15, 16, 17, 18, 19} & {f[0] for f in found()}),
        ("a spared pid is not an orphan", [f[0] for f in found(spare=(10, 11))] == [20]),
        ("the words name pid, executable and why", describe(found()[:2])
         == "pid 10 (sleep, marked), pid 11 (swiftpm-testing-helper, helper)" and describe([]) == ""),
    ]

    with tempfile.TemporaryDirectory() as tmp:
        # The real runner on the fixture: both pids are gone when `run` returns, in the group and out of it.
        for how in ("group", "session"):
            pids_file = os.path.join(tmp, how + ".pids")
            started = time.monotonic()
            code, out, timed_out = run(fixture_command(pids_file, how), cwd=tmp, timeout=2, grace=0.5)
            pids = fixture_pids(pids_file, 0)
            checks.append((("a command whose child ignores SIGTERM and allocates is stopped at its limit, both pids gone"
                            if how == "group" else
                            "a child that leaves its group with setsid and ignores SIGTERM is still stopped"),
                           timed_out and pids is not None and gone(pids) and time.monotonic() - started < 20))
            kill_quietly(pids or ())
        # A command that ends by itself and leaves a sleeping member in its group with the pipes let go.
        left_file = os.path.join(tmp, "left.pid")
        leave = ("import subprocess, sys\np = subprocess.Popen(['sleep', '60'], stdout=subprocess.DEVNULL, "
                 "stderr=subprocess.DEVNULL)\nopen(sys.argv[1], 'w').write(str(p.pid))\nprint('said')\nsys.exit(3)\n")
        code, out, timed_out = run([sys.executable, "-I", "-c", leave, left_file], cwd=tmp, timeout=30)
        left = int(open(left_file).read())
        checks.append(("a command that ends by itself and leaves a member in its group has it stopped",
                       (code, out, timed_out) == (3, "said\n", False) and gone([left])))
        kill_quietly([left])
        # A command that ends on SIGTERM is not held for the grace.
        p = subprocess.Popen(["sleep", "60"], start_new_session=True)
        started = time.monotonic()
        stopped, still = stop(p.pid, 3, child=p)
        checks.append(("a command that ends on SIGTERM is not held for the grace",
                       stopped == [p.pid] and still == [] and time.monotonic() - started < 2.5 and p.returncode == -15))
        p = subprocess.Popen(["sleep", "60"], start_new_session=True)
        checks.append(("a table that cannot be had still leaves the command stopped",
                       stop(p.pid, 1, child=p, ps=lambda: {}) == ([p.pid], []) and p.returncode == -15))
        # A process that left the tree before the limit (its parent ended, it leads a session of its own) and holds
        # the pipes: `run` gives up on the output KILL_WAIT seconds after the stop and returns. What is left is the
        # sweep's to find, by the mark it inherited (a platform binary like this `sleep` only by its name).
        escaped_file = os.path.join(tmp, "escaped.pid")
        escape = ("import os, subprocess, sys, time\n"
                  "p = subprocess.Popen([sys.executable, '-I', '-c', 'import os, subprocess, sys\\n"
                  "q = subprocess.Popen([\"sleep\", \"60\"], start_new_session=True)\\n"
                  "open(sys.argv[1], \"w\").write(str(q.pid))', sys.argv[1]])\n"
                  "p.wait()\nprint('before', flush=True)\ntime.sleep(60)\n")
        real_wait = globals()["KILL_WAIT"]
        globals()["KILL_WAIT"] = 0.5
        try:
            started = time.monotonic()
            escaped_run = run([sys.executable, "-I", "-c", escape, escaped_file], cwd=tmp, timeout=2, grace=0.5)
            took = time.monotonic() - started
        finally:
            globals()["KILL_WAIT"] = real_wait
        escaped = int(open(escaped_file).read())
        checks.append(("a process outside the tree that holds the pipes does not hold the runner: it returns, stopped, "
                       "with the output read until then", escaped_run == (-15, "before\n", True) and took < 10
                       and not gone([escaped])))
        kill_quietly([escaped])
        # A command that ends with nothing left in its group: no process table is read for it.
        reads = []
        real_table = globals()["table"]
        globals()["table"] = lambda *a: reads.append(1) or real_table(*a)
        try:
            quick = run([sys.executable, "-I", "-c", "pass"])
        finally:
            globals()["table"] = real_table
        ended = subprocess.Popen(["true"], start_new_session=True)
        ended.wait()
        checks += [
            ("a command that ends with an empty group is not followed by a process table read",
             quick == (0, "", False) and reads == []),
            ("a group has members: this one; launchd's, which this user may not signal; not one whose leader ended alone",
             group_has_members(os.getpgrp()) and group_has_members(1) and not group_has_members(ended.pid)),
            ("a positive pid that is gone gives no folder and no environment",
             cwd_of(ended.pid) is None and env_of(ended.pid) is None),
            ("a ps that cannot be run gives no table", table(("no-such-command-hearth",)) == {}),
        ]
        # A process the table always shows alive: `stop` gives up KILL_WAIT seconds after SIGKILL and names it.
        p = subprocess.Popen(["sleep", "60"], start_new_session=True)
        globals()["KILL_WAIT"] = 0.3
        try:
            started = time.monotonic()
            stubborn = stop(p.pid, 0.2, group=False, ps=lambda: {p.pid: Row((1, p.pid, "S", "sleep"))})
            took = time.monotonic() - started
        finally:
            globals()["KILL_WAIT"] = real_wait
        p.wait()
        checks.append(("a process still alive after SIGKILL and KILL_WAIT is named as left, and stop returns",
                       stubborn == ([p.pid], [p.pid]) and took < 5 and p.returncode == -15))
        # Two marked orphans in the group of a launcher that ended: neither leads it (a helper whose `swift test`
        # died). stop_all stops the one it is given and leaves the other member of the group alone.
        member, other = spawn_orphans(tmp, mark=tmp, count=2, lead=False)
        rows = table()
        shape = (rows[member].ppid, rows[other].ppid) == (1, 1) and rows[member].pgid == rows[other].pgid \
            and rows[member].pgid not in (member, other, os.getpgrp())
        named = {f[0]: f[2] for f in orphans(tmp)}
        left = stop_all([f for f in orphans(tmp) if f[0] == member], grace=1)
        rows = table()
        checks.append(("stop_all stops an orphan that does not lead its group, and not the other member of that group",
                       shape and named.get(member) == named.get(other) == "marked" and left == []
                       and not alive(member, rows) and alive(other, rows)))
        kill_quietly([member, other])
        # A real process whose executable is named swiftpm-testing-helper is found by that name, with no mark.
        hpid = spawn_helper(tmp, os.path.join(tmp, "bin"))
        checks.append(("a real swiftpm-testing-helper whose parent is gone is an orphan of its folder by its name",
                       [f for f in orphans(tmp) if f[0] == hpid] == [(hpid, HELPERS[0], "helper")]))
        kill_quietly([hpid])
        both = run([sys.executable, "-I", "-c", "import sys; print('o'); print('e', file=sys.stderr)"])
        try:
            run(["no-such-command-hearth"])
            raised = False
        except FileNotFoundError:
            raised = True
        checks.append(("no limit runs to the end with both streams; a command that is not there raises",
                       both == (0, "o\ne\n", False) and raised and not LIVE))
        # The real folder and environment of a process of this user.
        pid = spawn_orphan(tmp, mark=tmp)
        real_tmp = os.path.realpath(tmp)
        checks += [
            ("the real cwd and environment of a fixture", cwd_of(pid) == real_tmp and (env_of(pid) or {}).get(MARK) == tmp),
            ("pid 0 and a negative pid give no folder and no environment",
             cwd_of(0) is None and env_of(0) is None and cwd_of(-3) is None and env_of(-3) is None),
            ("a marked sleep whose parent is gone is an orphan of its folder, and of no other",
             [f[2] for f in orphans(tmp) if f[0] == pid] == ["marked"]
             and not [f for f in orphans(os.path.join(tmp, "x")) if f[0] == pid]),
        ]
        left = stop_all([f for f in orphans(tmp) if f[0] == pid], grace=1)
        checks.append(("stop_all stops what it was given and the pid is gone", left == [] and gone([pid])))
        kill_quietly([pid])
    failed = [n for n, ok in checks if not ok]
    for n in failed:
        print("FAIL " + n)
    print("proctree self-test: %d/%d" % (len(checks) - len(failed), len(checks)))
    return 1 if failed else 0


if __name__ == "__main__":
    if sys.argv[1:] == ["--self-test"]:
        sys.exit(self_test())
    print(__doc__.strip(), file=sys.stderr)
    sys.exit(64)
