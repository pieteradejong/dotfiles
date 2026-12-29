#!/usr/bin/env python3
"""test-flows-map.py — tests for scripts/app/flows.py, the control room's Flows tab (D89, D125).

Hermetic: each case builds a fake HOME with an invented catalog, backup state files, logs, a
stub `launchctl` and a stub `tmutil`, and points the script at them through its env vars. NOW is
fixed to Sunday 2026-11-22 12:00. Nothing is read from the real catalog or the real job state.

Usage:  scripts/test-flows-map.py [--verbose]     Exit: 0 all passed, 1 otherwise.
"""

import json
import os
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
SCRIPT = REPO / "scripts" / "app" / "flows.py"
NOW = "2026-11-22T12:00:00"

CATALOG = {
    "sources": {"docs": "~/docs", "notes": "~/notes", "pics": "Pictures <b>&</b>"},
    "destinations": {"cloud": {"label": "Cloud A", "offsite": True}, "cloud2": {"label": "Cloud B", "offsite": True},
                     "local": {"label": "Same disk", "offsite": False}},
    "flows": [
        {"id": "good", "name": "Docs to cloud", "kind": "backup", "sources": ["docs"], "dests": ["cloud"],
         "trigger": {"type": "schedule", "label": "com.example.nightly", "times": ["03:00"], "days": "daily"},
         "script": "backup.py", "log": "~/logs/", "checks": [{"state": "good"}]},
        {"id": "broken", "name": "Notes to cloud B", "kind": "backup", "sources": ["notes"], "dests": ["cloud2"],
         "trigger": {"type": "schedule", "label": "com.example.nightly", "times": ["03:00"], "days": "daily"},
         "script": "backup.py", "log": "", "checks": [{"state": "broken"}], "note": "remote missing"},
        {"id": "old", "name": "Notes to cloud (old)", "kind": "backup", "sources": ["notes"], "dests": ["cloud"],
         "trigger": {"type": "schedule", "times": ["03:00"], "days": "daily"}, "script": "x", "log": "",
         "checks": [{"state": "old"}]},
        {"id": "nostate", "name": "Pictures nowhere yet", "kind": "backup", "sources": ["pics"], "dests": ["cloud"],
         "trigger": {"type": "schedule", "times": ["04:00"], "days": "daily"}, "script": "x", "log": "",
         "checks": [{"state": "nostate"}]},
        {"id": "planned", "name": "Planned job", "kind": "backup", "sources": ["docs"], "dests": ["cloud2"],
         "trigger": {"type": "schedule", "times": ["05:00"], "days": "daily"}, "installed": False, "script": "x", "log": ""},
        {"id": "byhand", "name": "By hand </script><script>alert(1)</script>", "kind": "backup", "sources": ["docs"],
         "dests": ["local"], "trigger": {"type": "manual"}, "script": "x", "log": ""},
        {"id": "watcher", "name": "Watcher", "kind": "backup", "sources": ["notes"], "dests": ["local"],
         "trigger": {"type": "watch", "label": "com.example.watch"}, "script": "x", "log": "",
         "checks": [{"launchd": "com.example.watch", "running": True}]},
        {"id": "mirror", "name": "Mirror", "kind": "backup", "sources": ["docs"], "dests": ["cloud2"],
         "trigger": {"type": "watch"}, "script": "x", "log": "",
         "checks": [{"log_tail": "~/logs/mirror.out", "what": "mirror", "fail": "mirror failed", "ok": "mirror ok"}]},
        {"id": "tm", "name": "Time Machine", "kind": "backup", "sources": ["docs"], "dests": ["local"],
         "trigger": {"type": "schedule", "times": [], "days": "hourly"}, "script": "tmutil", "log": "",
         "checks": [{"tmutil": True}]},
        {"id": "weekly", "name": "Weekly clean", "kind": "maintenance",
         "trigger": {"type": "schedule", "label": "com.example.weekly", "times": ["09:00"], "days": "sun"},
         "script": "clean.sh", "log": "", "checks": [{"launchd": "com.example.weekly"}]},
        {"id": "monthly", "name": "Monthly canary", "kind": "maintenance",
         "trigger": {"type": "schedule", "label": "com.example.monthly", "times": ["12:00"], "days": "monthly", "day": 1},
         "script": "canary.sh", "log": ""},
        {"id": "findings", "name": "Audit", "kind": "maintenance",
         "trigger": {"type": "schedule", "label": "com.example.audit", "times": ["10:00"], "days": "sun"},
         "script": "audit.sh", "log": "", "checks": [{"launchd": "com.example.audit", "ok_exit": [0, 1]}]},
        {"id": "report", "name": "Report", "kind": "maintenance",
         "trigger": {"type": "schedule", "times": ["07:00"], "days": "daily"}, "script": "r.py", "log": "",
         "checks": [{"newest": "~/reports/daily-*.json"}]},
    ],
    "coverage": [
        {"data": "~/docs", "copies": {"cloud": ["good"], "cloud2": ["planned", "mirror"]}},
        {"data": "~/notes", "copies": {"cloud": ["old"], "cloud2": ["broken"], "local": ["watcher"]}},
        {"data": "Pictures", "copies": {"cloud": ["nostate"]}},
    ],
    "not_backed_up": ["~/data (invented)"],
}


class FlowsMapTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        t = self.t = Path(self.tmp.name)
        self.home = t / "home"
        for d in ("state", "logs", "reports", "bin", "out"):
            (self.home / d).mkdir(parents=True)
        st = self.home / "state"
        (st / "good.json").write_text(json.dumps({"ok": True, "finished": "2026-11-22T03:02:00"}))
        (st / "broken.json").write_text(json.dumps({"ok": False, "finished": "2026-11-22T03:05:00"}))
        (st / "old.json").write_text(json.dumps({"ok": True, "finished": "2026-11-15T03:00:00+00:00"}))
        (self.home / "logs/mirror.out").write_text("10:00 mirror ok\n11:00 mirror failed, rc=1: secret-file-name.md\n")
        r = self.home / "reports/daily-2026-11-22.json"
        r.write_text("{}")
        os.utime(r, (1795330800, 1795330800))  # 2026-11-22 07:00 local-ish, inside the window
        self.write_exec(self.home / "bin/launchctl",
                        "#!/bin/sh\nprintf 'PID\\tStatus\\tLabel\\n123\\t0\\tcom.example.watch\\n"
                        "-\\t2\\tcom.example.weekly\\n-\\t1\\tcom.example.audit\\n'\n")
        self.write_exec(self.home / "bin/tmutil", "#!/bin/sh\necho 'Failed to mount backup destination' >&2\nexit 1\n")
        (t / "catalog.json").write_text(json.dumps(CATALOG))
        self.env = dict(os.environ, HOME=str(self.home), DEV_ROOT=str(self.home / "dev"), NOW=NOW,
                        FLOWS_CATALOG=str(t / "catalog.json"),
                        BACKUP_STATE_DIR=str(st), LAUNCHCTL=str(self.home / "bin/launchctl"),
                        TMUTIL=str(self.home / "bin/tmutil"))

    def tearDown(self):
        self.tmp.cleanup()

    def write_exec(self, path, text):
        path.write_text(text)
        path.chmod(0o755)

    def run_map(self, *args, env=None):
        return subprocess.run([sys.executable, str(SCRIPT), *args], check=False, env=env or self.env,
                              capture_output=True, text=True, timeout=60)

    def data(self):
        r = self.run_map("--json")
        self.assertEqual(r.returncode, 0, r.stderr)
        return json.loads(r.stdout)

    def status(self, d, fid):
        return next(f for f in d["flows"] if f["id"] == fid)["status"]

    def test_status_classification(self):
        d = self.data()
        expect = {"good": "ok", "broken": "failing", "old": "stale", "nostate": "never run",
                  "planned": "not installed", "byhand": "manual", "watcher": "ok", "mirror": "failing",
                  "tm": "failing", "weekly": "failing", "findings": "ok", "report": "ok"}
        self.assertEqual({k: self.status(d, k) for k in expect}, expect)
        self.assertEqual(sorted(d["attention"]), ["broken", "mirror", "nostate", "old", "tm", "weekly"])

    def test_report_goes_stale(self):
        d = self.data()
        self.assertEqual(self.status(d, "report"), "ok")
        r = self.run_map("--json", env=dict(self.env, NOW="2026-11-25T12:00:00"))
        self.assertEqual(self.status(json.loads(r.stdout), "report"), "stale")

    def test_coverage_verdicts(self):
        cov = {r["data"]: r for r in self.data()["coverage"]}
        self.assertEqual(cov["~/docs"]["cells"], {"cloud": "ok", "cloud2": "not installed"})
        self.assertEqual(cov["~/docs"]["verdict"], "1 off-site copy (1 more not working)")
        self.assertEqual(cov["~/notes"]["verdict"], "no working off-site copy (2 more not working)")
        self.assertEqual(cov["Pictures"]["verdict_status"], "none")
        self.assertEqual(cov["~/docs"]["verdict_status"], "thin")

    def tree(self):
        return sorted((str(p), p.stat().st_mtime_ns) for p in self.t.rglob("*") if "__pycache__" not in p.parts)

    def test_page_is_self_contained_and_in_the_control_room_shell(self):
        r = self.run_map("--stdout")
        self.assertEqual(r.returncode, 0, r.stderr)
        text = r.stdout
        self.assertIsNone(re.search(r"https?://", text), "page must not load or link anything external")
        self.assertIn("<title>Flows · Control room</title>", text)
        self.assertIn('<a href="/flows" aria-current=page>', text)  # the shared nav, this tab marked (D125)
        self.assertEqual(text.count('<nav class="hub"'), 1)
        for f in CATALOG["flows"]:
            self.assertIn(f'data-key="flow:{f["id"]}"' if f["kind"] == "backup" else "<h4>", text)
        for view in ('id="map"', 'id="when"', 'id="cov"', 'id="maint"', "Needs attention (6)"):
            self.assertIn(view, text)

    def test_monthly_flow_is_listed_with_its_day(self):
        page = self.run_map("--stdout").stdout
        self.assertIn("Every month: day 1, 12:00", page)
        self.assertIn("monthly, day 1 12:00", page)

    def test_escaping(self):
        text = self.run_map("--stdout").stdout
        self.assertNotIn("<script>alert(1)", text.split('id="flows-data">', 1)[0])
        self.assertNotIn("Pictures <b>", text)
        self.assertIn("Pictures &lt;b&gt;", text)
        # the embedded JSON holds no "<" at all, so it cannot close or reopen a script element
        blob = text.split('id="flows-data">', 1)[1].split("</script>", 1)[0]
        self.assertNotIn("<", blob)
        self.assertIn("\\u003cscript>alert(1)", blob)

    def test_log_lines_never_shown(self):
        text = self.run_map("--stdout").stdout
        self.assertNotIn("secret-file-name", text)
        self.assertIn("last mirror failed", text)

    def test_nothing_is_written(self):
        before = self.tree()  # no flows.html, no folder for one: the page exists only when asked for (D125)
        self.assertEqual(self.run_map("--stdout").returncode, 0)
        self.assertEqual(self.run_map("--json").returncode, 0)
        self.assertEqual(self.tree(), before)

    def test_usage(self):
        self.assertEqual(self.run_map().returncode, 2)  # it prints or does nothing: one of the two is asked for
        self.assertEqual(self.run_map("--stdout", "--json").returncode, 2)
        self.assertEqual(self.run_map("--out", str(self.t / "x")).returncode, 2)  # the option that wrote a file is gone
        self.assertEqual(self.run_map("--help").returncode, 0)

    def test_bad_catalog_exit_2(self):
        (self.t / "catalog.json").write_text("{not json")
        self.assertEqual(self.run_map("--stdout").returncode, 2)


if __name__ == "__main__":
    verbose = "--verbose" in sys.argv
    sys.argv = [a for a in sys.argv if a != "--verbose"]
    unittest.main(verbosity=2 if verbose else 1)
