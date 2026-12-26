#!/usr/bin/env python3
"""memwatch.py — memory per app, compressed and swapped memory included, now and over time (D120).

Usage:  memwatch.py [--trend [DAYS]] | --apps | --sample [--no-notify]

Resident size (ps rss) leaves out what macOS has compressed or swapped, which under memory
pressure is most of an idle app. top's MEM column counts both, so every number here is top's.

  --sample   append one JSON line to memwatch-YYYY-MM.jsonl: time, boot time, pressure level
             (1 normal, 2 warn, 4 critical), swap, compressor and wired MB, free disk GB, and the
             15 biggest apps as [name, MB, compressed MB, processes]. About 3 s.
             Alert: when the last 3 samples in a row, this one included, are warn or critical, it
             shows one notification (bin/notify-local), at most once every 6 hours.
  --apps     what bin/maintenance reads: "MB<TAB>processes<TAB>name<TAB>app|cli", largest first,
             the OS's own processes left out. Exit 1 when top or ps gives nothing.
  --trend    sparklines over the last DAYS days (default 7).

Privacy: app and executable names only, never arguments, paths or window titles. The log stays on
this Mac (folder 700, files 600). Nothing is quit, freed or sent anywhere. Never pruned: a sample
is under 1 KB, so a month is about 4 MB.

Env:   MEMWATCH_DIR  the log folder (default ~/Library/Logs/memwatch)
       NOTIFY_BIN    the notifier (default ../bin/notify-local)
Exit:  0 done, 1 nothing could be measured or no samples yet, 2 bad usage.
"""

import argparse
import itertools
import json
import os
import re
import subprocess
import sys
import time
from pathlib import Path

DIR = Path(os.environ.get("MEMWATCH_DIR") or Path.home() / "Library/Logs/memwatch")
NOTIFY = os.environ.get("NOTIFY_BIN") or str(Path(__file__).resolve().parent.parent / "bin" / "notify-local")
TOP_APPS = 15
BAD_LEVEL = 2             # warn
BAD_RUN = 3               # samples in a row
MAX_GAP = 45 * 60         # a longer gap (sleep) breaks the run
ALERT_EVERY = 6 * 3600
LEVELS = {1: "normal", 2: "warn", 4: "critical"}
OS_DIRS = ("/System/", "/usr/", "/sbin/", "/bin/")
UNITS = {"B": 1 / 1048576, "K": 1 / 1024, "M": 1, "G": 1024, "T": 1048576}
BARS = "▁▂▃▄▅▆▇█"


def run(*cmd):
    try:
        env = dict(os.environ, PATH=os.environ.get("PATH", "") + ":/usr/bin:/bin:/usr/sbin:/sbin")
        r = subprocess.run(cmd, capture_output=True, timeout=60, check=False, env=env)
        return r.stdout.decode("utf-8", "replace")
    except (OSError, subprocess.SubprocessError):
        return ""


# --- measuring --------------------------------------------------------------------------------

def to_mb(text):
    """top's "2524M+", "96K-" or "1.5G" as MB; None when it is not a size."""
    m = re.match(r"^([\d.]+)([BKMGT])", text)
    return float(m.group(1)) * UNITS[m.group(2)] if m else None


def app_name(comm):
    """(name, app|cli). Every process inside X.app counts for the outermost X. A process can set
    its own title, so anything else is cut at the first ":" and to 40 characters."""
    m = re.search(r"/([^/]+)\.app/", comm)
    if m:
        return m.group(1), "app"
    return comm.rsplit("/", 1)[-1].lstrip("-").split(":")[0].strip()[:40] or "?", "cli"


def parse_top(text):
    """{pid: (MB, compressed MB)} from `top -l 1 -stats pid,mem,cmprs`."""
    out, on = {}, False
    for line in text.splitlines():
        f = line.split()
        if f[:3] == ["PID", "MEM", "CMPRS"]:
            on = True
        elif on and len(f) >= 3 and f[0].rstrip("*").isdigit():
            mem, comp = to_mb(f[1]), to_mb(f[2])
            if mem is not None:
                out[int(f[0].rstrip("*"))] = (mem, min(comp or 0, mem))
    return out


def group(sizes, ps_text, with_os=True):
    """[[name, MB, compressed MB, processes, kind]], largest first."""
    apps = {}
    for line in ps_text.splitlines():
        f = line.split(None, 1)
        if len(f) < 2 or not f[0].isdigit() or int(f[0]) not in sizes:
            continue
        comm = f[1].strip()
        name, kind = app_name(comm)
        if not with_os and (comm.startswith(OS_DIRS) or name in ("WindowServer", "kernel_task")):
            continue
        a = apps.setdefault(name, [name, 0, 0, 0, kind])
        mem, comp = sizes[int(f[0])]
        a[1] += mem
        a[2] += comp
        a[3] += 1
    return sorted(([n, round(m), round(c), k, kind] for n, m, c, k, kind in apps.values()), key=lambda a: -a[1])


def apps_now(with_os=True):
    return group(parse_top(run("top", "-l", "1", "-n", "5000", "-stats", "pid,mem,cmprs")),
                 run("ps", "-axo", "pid=,comm="), with_os)


def first(pattern, text, scale=1.0):
    m = re.search(pattern, text)
    return round(float(m.group(1)) * scale) if m else None


def measure(now):
    vm = run("vm_stat")
    page = (first(r"page size of (\d+)", vm) or 16384) / 1048576
    s = {"t": int(now),
         "boot": first(r"sec = (\d+)", run("sysctl", "-n", "kern.boottime")),
         "level": first(r"^(\d+)", run("sysctl", "-n", "kern.memorystatus_vm_pressure_level")),
         "swap": first(r"used = ([\d.]+)M", run("sysctl", "-n", "vm.swapusage")),
         "comp": first(r"occupied by compressor:\s+(\d+)", vm, page),
         "wired": first(r"wired down:\s+(\d+)", vm, page)}
    try:
        st = os.statvfs(Path.home())
        s["disk"] = round(st.f_bavail * st.f_frsize / 1e9, 1)
    except OSError:
        s["disk"] = None
    apps = apps_now()
    s["apps_mb"] = sum(a[1] for a in apps)
    s["apps"] = [a[:4] for a in apps[:TOP_APPS]]
    return s


# --- the log ----------------------------------------------------------------------------------

def read_samples(since, folder=None):
    """Samples from `since` on, oldest first. A damaged line is skipped, never fatal."""
    out = []
    first_month = time.strftime("%Y-%m", time.localtime(since))
    for f in sorted((folder or DIR).glob("memwatch-????-??.jsonl")):
        if f.stem[-7:] < first_month:
            continue
        try:
            lines = f.read_text(errors="replace").splitlines()
        except OSError:
            continue
        for line in lines:
            try:
                s = json.loads(line)
                if isinstance(s, dict) and s["t"] >= since and isinstance(s.get("apps"), list):
                    out.append(s)
            except (ValueError, KeyError, TypeError):
                continue
    return sorted(out, key=lambda s: s["t"])


def should_alert(samples):
    """samples: recent ones, oldest first, the new one last."""
    run_ = samples[-BAD_RUN:]
    if len(run_) < BAD_RUN or any((s.get("level") or 0) < BAD_LEVEL for s in run_):
        return False
    if any(b["t"] - a["t"] > MAX_GAP for a, b in itertools.pairwise(run_)):
        return False
    return not any(s.get("alert") and samples[-1]["t"] - s["t"] < ALERT_EVERY for s in samples[:-1])


def alert_text(s):
    big = " · ".join(f"{a[0]} {a[1] / 1024:.1f} GB" for a in s["apps"][:3])
    return f"Memory {LEVELS.get(s['level'], s['level'])}, swap {(s['swap'] or 0) / 1024:.1f} GB. Biggest: {big}. Run: maintenance"


def sample(notify=True):
    s = measure(time.time())
    if s["swap"] is None and s["level"] is None and not s["apps"]:
        print("memwatch: nothing could be measured", file=sys.stderr)
        return 1
    if notify and should_alert(read_samples(s["t"] - ALERT_EVERY) + [s]):
        s["alert"] = True
    DIR.mkdir(parents=True, exist_ok=True, mode=0o700)
    path = DIR / time.strftime("memwatch-%Y-%m.jsonl", time.localtime(s["t"]))
    fd = os.open(path, os.O_WRONLY | os.O_APPEND | os.O_CREAT, 0o600)
    try:
        os.write(fd, (json.dumps(s, separators=(",", ":"), ensure_ascii=False) + "\n").encode())
    finally:
        os.close(fd)
    if s.get("alert"):
        run(NOTIFY, "Memory pressure", alert_text(s))
    print(f"{time.strftime('%Y-%m-%d %H:%M', time.localtime(s['t']))} {LEVELS.get(s['level'], 'unknown')}, "
          f"swap {s['swap']} MB, {len(s['apps'])} apps{', alerted' if s.get('alert') else ''}")
    return 0


# --- the terminal view ------------------------------------------------------------------------

def spark(values, width=48):
    """Averages in `width` slots, scaled from 0 to the highest value."""
    vals = [v for v in values if v is not None]
    if not vals:
        return ""
    n = min(width, len(vals))
    slots = [vals[i * len(vals) // n:(i + 1) * len(vals) // n] for i in range(n)]
    means = [sum(x) / len(x) for x in slots]
    top = max(means) or 1
    return "".join(BARS[min(7, int(m / top * 7.999))] for m in means)


def trend(days):
    rows = read_samples(time.time() - days * 86400)
    if not rows:
        print("no samples yet — launchd adds one every 10 minutes; memwatch --sample adds one now")
        return 1
    span = f"{time.strftime('%d %b %H:%M', time.localtime(rows[0]['t']))} → {time.strftime('%d %b %H:%M', time.localtime(rows[-1]['t']))}"
    print(f"--- Memory trend: {len(rows)} samples, {span} ---")
    for label, key, scale in (("Swap", "swap", 1024), ("Compressed", "comp", 1024), ("Free disk", "disk", 1)):
        v = [r.get(key) for r in rows]
        known = [x for x in v if x is not None]
        if known:
            print(f"{label:<11} {spark(v)}  now {known[-1] / scale:.1f} GB · low {min(known) / scale:.1f} · high {max(known) / scale:.1f}")
    bad = sum((r.get("level") or 0) >= BAD_LEVEL for r in rows)
    boots = len({r.get("boot") for r in rows if r.get("boot")}) - 1
    print(f"{'⚠' if bad else '✓'} pressure warn or critical in {bad} of {len(rows)} samples · {max(boots, 0)} restart(s)")
    print("Biggest apps now, compressed memory included:")
    for name, *_ in rows[-1]["apps"][:6]:
        hist = [next((a[1] for a in r["apps"] if a[0] == name), 0) for r in rows]
        print(f"  {hist[-1] / 1024:5.1f} GB  {name[:24]:<24} {spark(hist, 32)}")
    return 0


def main(argv):
    p = argparse.ArgumentParser(description="Memory per app, compressed memory included, now and over time.")
    g = p.add_mutually_exclusive_group()
    g.add_argument("--sample", action="store_true")
    g.add_argument("--apps", action="store_true")
    g.add_argument("--trend", nargs="?", type=int, const=7, default=7, metavar="DAYS")
    p.add_argument("--no-notify", action="store_true")
    a = p.parse_args(argv)
    if a.sample:
        return sample(not a.no_notify)
    if a.apps:
        rows = apps_now(with_os=False)
        for name, mem, _comp, procs, kind in rows:
            print(f"{mem}\t{procs}\t{name}\t{kind}")
        return 0 if rows else 1
    if a.trend < 1:
        p.error("DAYS must be 1 or more")
    return trend(a.trend)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
