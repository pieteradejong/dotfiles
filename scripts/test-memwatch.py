#!/usr/bin/env python3
"""test-memwatch.py — tests for bin/memwatch, scripts/app/memwatch.py and scripts/app/memory_page.py (D120).

Stub top, ps, sysctl, vm_stat and notifier in a temp folder; no real samples, no notification.

Usage:  scripts/test-memwatch.py [--verbose]     Exit: 0 all passed, 1 otherwise.
"""

import importlib.util
import json
import os
import plistlib
import re
import stat
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
EVIL = "<script>alert(1)</script>"
TOP = """Processes: 5 total
PhysMem: 31G used

PID    MEM    CMPRS
10     2048M+ 1024M-
11*    1G     512M
12     300M   100M
13     50M    0B
14     4096K- 8M
99     700M   1M
"""
PS = f"""   10 /Applications/Chrome.app/Contents/MacOS/Google Chrome
   11 /Applications/Chrome.app/Contents/Frameworks/X.framework/Helpers/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper
   12 /System/Library/CoreServices/Finder.app/Contents/MacOS/Finder
   13 postgres: someone secretdb
   14 {EVIL}
   55 /usr/bin/not-in-top
"""


def load(name, file):
    spec = importlib.util.spec_from_file_location(name, REPO / "scripts" / "app" / file)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


MW, PAGE = load("memwatch", "memwatch.py"), load("memory_page", "memory_page.py")


def smp(t, level=1, swap=1024, boot=1000, apps=None, **extra):
    apps = apps or [["Chrome", 3000, 1000, 5], ["Finder", 200, 100, 1]]
    return {"t": t, "boot": boot, "level": level, "swap": swap, "comp": 2048, "wired": 100, "disk": 40.0,
            "apps_mb": sum(a[1] for a in apps) + 500, "apps": apps, **extra}


class Parsing(unittest.TestCase):
    def test_sizes(self):
        self.assertEqual([MW.to_mb(x) for x in ("2524M+", "2G", "512K-", "0B", "N/A")], [2524, 2048, 0.5, 0, None])

    def test_top(self):
        t = MW.parse_top(TOP)
        self.assertEqual(t[10], (2048, 1024))
        self.assertEqual(t[11], (1024, 512))            # "11*" is pid 11
        self.assertEqual(t[14], (4, 4))                 # compressed is never more than the total
        self.assertEqual(MW.parse_top("CPU usage: 10%\n"), {})

    def test_group(self):
        g = MW.group(MW.parse_top(TOP), PS)
        self.assertEqual(g[0], ["Chrome", 3072, 1536, 2, "app"])     # helpers count for the app
        self.assertIn("Finder", [a[0] for a in g])
        self.assertIn(["postgres", 50, 0, 1, "cli"], g)              # a process title is cut at ":"
        self.assertNotIn("secretdb", json.dumps(g))
        self.assertNotIn("Finder", [a[0] for a in MW.group(MW.parse_top(TOP), PS, with_os=False)])


class Alert(unittest.TestCase):
    def test_rule(self):
        s = [smp(0, 2), smp(600, 4), smp(1200, 2)]
        self.assertTrue(MW.should_alert(s))
        self.assertFalse(MW.should_alert(s[:2]))                                   # too few
        self.assertFalse(MW.should_alert([smp(0, 2), smp(600, 1), smp(1200, 2)]))  # one was normal
        self.assertFalse(MW.should_alert([smp(0, 2), smp(9000, 2), smp(9600, 2)])) # slept in between
        self.assertFalse(MW.should_alert([smp(0, 2, alert=True), *s[1:]]))         # alerted recently
        late = MW.ALERT_EVERY + 600
        self.assertTrue(MW.should_alert([smp(0, 2, alert=True), smp(late - 1200, 2), smp(late - 600, 2), smp(late, 2)]))


class Command(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.t = Path(self.tmp.name)
        self.bin, self.log = self.t / "bin", self.t / "log"
        self.bin.mkdir()
        (self.t / "top.txt").write_text(TOP)
        (self.t / "ps.txt").write_text(PS)
        self.stub("top", f'cat "{self.t}/top.txt"')
        self.stub("ps", f'cat "{self.t}/ps.txt"')
        self.stub("vm_stat", 'echo "Mach Virtual Memory Statistics: (page size of 16384 bytes)"; '
                             'echo "Pages wired down:   64000."; echo "Pages occupied by compressor:   128000."')
        self.stub("sysctl", 'case "$2" in vm.swapusage) echo "total = 9.00M  used = 2048.50M  free = 1.00M";; '
                            'kern.boottime) echo "{ sec = 1700000000, usec = 1 } x";; *) echo 2;; esac')
        self.stub("notify", f'printf "%s|%s\\n" "$1" "$2" >> "{self.t}/notified"')

    def tearDown(self):
        self.tmp.cleanup()

    def stub(self, name, text):
        f = self.bin / name
        f.write_text(f"#!/bin/sh\n{text}\n")
        f.chmod(0o755)

    def run_it(self, *args):
        env = dict(os.environ, PATH=f"{self.bin}:{os.environ['PATH']}", MEMWATCH_DIR=str(self.log),
                   NOTIFY_BIN=str(self.bin / "notify"))
        return subprocess.run([str(REPO / "bin" / "memwatch"), *args], env=env, capture_output=True, text=True, check=False)

    def test_sample_alert_and_trend(self):
        self.assertEqual(self.run_it("--trend").returncode, 1)          # no samples yet
        for _ in range(4):
            r = self.run_it("--sample")
            self.assertEqual(r.returncode, 0, r.stderr)
        f = next(self.log.glob("*.jsonl"))
        self.assertEqual(stat.S_IMODE(f.stat().st_mode), 0o600)
        self.assertEqual(stat.S_IMODE(self.log.stat().st_mode), 0o700)
        rows = [json.loads(x) for x in f.read_text().splitlines()]
        self.assertEqual(len(rows), 4)
        self.assertEqual((rows[0]["level"], rows[0]["swap"], rows[0]["comp"], rows[0]["wired"], rows[0]["boot"]),
                         (2, 2048, 2000, 1000, 1700000000))
        self.assertNotIn("/Applications", f.read_text())
        self.assertEqual([bool(x.get("alert")) for x in rows], [False, False, True, False])
        note = (self.t / "notified").read_text()
        self.assertEqual(note.count("\n"), 1)
        self.assertTrue(note.startswith("Memory pressure|Memory warn, swap 2.0 GB. Biggest: Chrome 3.0 GB"), note)
        with f.open("a") as h:
            h.write('{"t": 1, broken\n[]\n')                           # a damaged line is skipped
        r = self.run_it("--trend", "2")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("4 samples", r.stdout)
        self.assertRegex(r.stdout, r"Swap +█+ +now 2\.0 GB")
        self.assertIn("⚠ pressure warn or critical in 4 of 4 samples", r.stdout)

    def test_no_notify(self):
        for _ in range(4):
            self.run_it("--sample", "--no-notify")
        self.assertFalse((self.t / "notified").exists())

    def test_apps(self):
        r = self.run_it("--apps")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(r.stdout.splitlines()[0], "3072\t2\tChrome\tapp")
        self.assertNotIn("Finder", r.stdout)
        self.assertFalse(self.log.exists())                             # reading writes nothing
        self.stub("top", "exit 1")
        r = self.run_it("--apps")
        self.assertEqual((r.returncode, r.stdout), (1, ""))

    def test_usage(self):
        self.assertIn("Usage: memwatch", self.run_it("--help").stdout)
        for bad in (("--bogus",), ("--trend", "0"), ("--trend", "x"), ("--apps", "--sample")):
            self.assertEqual(self.run_it(*bad).returncode, 2, bad)


class Page(unittest.TestCase):
    def week(self):
        return [smp(1_700_000_000 + i * 600, swap=1000 + i, boot=1000 if i < 500 else 9000) for i in range(1008)]

    def test_empty(self):
        self.assertIn("No samples yet", PAGE.body([], 0))

    def test_charts(self):
        week = self.week()
        b = PAGE.body(week, week[-1]["t"] + 60)
        for s in ("Memory by app, latest sample", "Swap and compressed memory", "Memory by app over time", "Chrome", "Other"):
            self.assertIn(s, b)
        self.assertEqual(b.count(">restart</text>"), 2)                 # one restart, on both charts
        self.assertLessEqual(max(len(p.split()) for p in re.findall(r'<polyline points="([^"]+)"', b)), PAGE.SLOTS)
        self.assertNotIn("minutes old", b)
        self.assertIn("minutes old", PAGE.body(week, week[-1]["t"] + 7200))

    def test_axis_is_round(self):
        self.assertEqual([PAGE.axis(g * 1024) for g in (0.5, 5, 21, 53)], [(1024, 1), (1024, 5), (5120, 5), (20480, 3)])

    def test_one_sample_and_missing_values(self):
        s = smp(1_700_000_000, level=None, swap=None)
        s.update(disk=None, comp=None, boot=None)
        self.assertIn("<circle", PAGE.body([s], s["t"]))

    def test_sleep_is_a_gap(self):
        rows = [smp(i * 600) for i in range(20)] + [smp(100_000 + i * 600) for i in range(20)]
        self.assertEqual(PAGE.body(rows, rows[-1]["t"]).count("<polyline"), 4)   # 2 lines x 2 stretches

    def test_names_escaped(self):
        s = smp(1_700_000_000, apps=[[EVIL, 900, 1, 1]])
        b = PAGE.body([s, smp(1_700_000_600, apps=[[EVIL, 900, 1, 1]])], s["t"])
        self.assertNotIn(EVIL, b)
        self.assertIn("&lt;script&gt;", b)


class Launchd(unittest.TestCase):
    def test_plist(self):
        with (REPO / "macos" / "com.pieterdejong.memwatch.plist").open("rb") as f:
            p = plistlib.load(f)
        self.assertEqual((p["StartInterval"], p["ProcessType"], p["Nice"], p["LowPriorityIO"]), (600, "Background", 10, True))
        self.assertIn('"$HOME/dev/dotfiles/bin/memwatch" --sample', p["ProgramArguments"][2])
        self.assertIn("/usr/sbin", p["EnvironmentVariables"]["PATH"])   # sysctl lives there


if __name__ == "__main__":
    verbosity = 2 if "--verbose" in sys.argv else 1
    sys.argv = [a for a in sys.argv if a != "--verbose"]
    sys.exit(0 if unittest.main(verbosity=verbosity, exit=False).result.wasSuccessful() else 1)
