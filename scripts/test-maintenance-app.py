#!/usr/bin/env python3
"""test-maintenance-app.py — tests for scripts/app/web.py: the control room's Maintenance, Audit and Flows tabs (D100, D125).

Starts the real control-room server (scripts/app/control-room.py --port 0 --no-open) over
fixture daily reports in a temp dir, then checks the maintenance pages and the guards: token,
Host header, day paths, escaping, CSP, the nav on the static pages, the 127.0.0.1 bind, and that
nothing under the reports directory changes. No network beyond loopback.

Usage:  scripts/test-maintenance-app.py [--verbose]     Exit: 0 all passed, 1 otherwise.
"""

import hashlib
import http.client
import json
import os
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
SCRIPT = REPO / "scripts" / "app" / "control-room.py"
APP = REPO / "scripts" / "app"
sys.path.insert(0, str(APP))  # the modules import each other by name
EVIL = "<script>alert(1)</script>"


def day(date, status, commits, subject="normal"):
    return {
        "date": date, "generated": f"{date} 07:00:00",
        "window": {"since": f"{date} 00:00:00", "until": f"{date} 07:00:00"},
        "needs_action": [f"backup failed {EVIL}"] if status == "failed" else [], "incomplete": [],
        "jobs": [{"name": "docsbackup", "label": "com.pieterdejong.docsbackup", "trigger": "daily 03:00",
                  "cadence": "daily", "status": status, "last_exit": 0, "last_run": None, "result": "r", "note": ""}],
        "backups": [{"name": "offsite", "source": "`~/stuff`", "dest": "crypt:offsite",
                     "encrypted": "yes", "schedule": "daily 03:00", "verify": "cryptcheck",
                     "status": "stale" if status == "failed" else "ok", "last_run": f"{date} 03:05:00",
                     "result": f"last OK run 50 h ago {EVIL}" if status == "failed" else "last run OK"}],
        "admin": {"decisions": [], "changelog": [], "registers": [], "todo_opened": [], "todo_ticked": [],
                  "baseline": False},
        "git": [{"repo": "~/dev/x", "branch": "main", "commits": [{"sha": "abc", "subject": subject}] * commits,
                 "dirty": 0, "unpushed": 0}],
        "sessions": {"logs": [], "claude": []},
        "counts": {"needs_action": int(status == "failed"), "jobs_ok": int(status == "ok"),
                   "jobs_bad": int(status == "failed"),
                   "backups_ok": int(status == "ok"), "backups_bad": int(status == "failed"), "decisions": 1, "changelog": 0, "registers": 0,
                   "todo_opened": 2, "todo_ticked": 1, "commits": commits, "claude_sessions": 3, "session_logs": 0},
    }


class App(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        cls.reports = Path(cls.tmp.name) / "audit-reports" / "daily"
        cls.reports.mkdir(parents=True)
        for d in (day("2026-11-13", "ok", 2), day("2026-11-14", "failed", 1, subject=EVIL)):
            (cls.reports / f"daily-{d['date']}.json").write_text(json.dumps(d))
            (cls.reports / f"daily-{d['date']}.md").write_text(
                f"# Daily report — {d['date']}\n\n## Git work\n\n| Repo | Commits |\n|---|---|\n"
                f"| `~/dev/x` | 1 |\n\n- `abc` {EVIL} and **bold**\n")
        (cls.reports.parent / "secret.txt").write_text("not served\n")
        # What the Audit tab reads (invented), and files left by the generators it replaced (D125): never served.
        (cls.reports.parent / "security-audit-2026-11-08.md").write_text(
            "# Weekly security & privacy audit — 2026-11-08\n\n**1 FAIL · 0 WARN · 2 info** · generated 2026-11-08 10:00\n\n"
            f"## 4. GitHub repos with no local clone\n\n- **FAIL** owner/thing: finding {EVIL}\n")
        (cls.reports.parent / "dashboard.html").write_text("<!doctype html><title>stale dashboard file</title><body>")
        (cls.reports.parent / "flows").mkdir()
        (cls.reports.parent / "flows" / "flows.html").write_text("<!doctype html><title>stale flows file</title><body>")
        catalog = Path(cls.tmp.name) / "catalog.json"
        catalog.write_text(json.dumps({
            "sources": {"docs": "~/docs"}, "destinations": {"cloud": {"label": f"Cloud {EVIL}", "offsite": True}},
            "flows": [{"id": "one", "name": "Docs to cloud", "kind": "backup", "sources": ["docs"], "dests": ["cloud"],
                       "trigger": {"type": "manual"}, "script": "", "log": "", "checks": []}]}))
        cls.before = cls.digest()
        env = dict(os.environ, DAILY_STATE_DIR=str(Path(cls.tmp.name) / "state"), FLOWS_CATALOG=str(catalog),
                   LAUNCHCTL="/usr/bin/true", TMUTIL="/usr/bin/false", CLEANUP_LOG=str(Path(cls.tmp.name) / "no-cleanup.log"),
                   DEV_ROOT=str(Path(cls.tmp.name)), HOME=str(Path(cls.tmp.name)))
        cls.proc = subprocess.Popen([sys.executable, str(SCRIPT), "--port", "0", "--no-open",
                                     "--reports", str(cls.reports)], env=env,
                                    stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        line = cls.proc.stdout.readline()
        m = re.search(r"http://127\.0\.0\.1:(\d+)/\?t=([A-Za-z0-9_\-]+)", line)
        if not m:
            cls.proc.kill()
            raise RuntimeError(f"no URL line: {line!r} {cls.proc.stderr.read()}")
        cls.port, cls.token = int(m.group(1)), m.group(2)

    @classmethod
    def tearDownClass(cls):
        cls.proc.terminate()
        cls.proc.wait(timeout=10)
        cls.proc.stdout.close()
        cls.proc.stderr.close()
        cls.tmp.cleanup()

    @classmethod
    def digest(cls):
        h = hashlib.sha256()
        for f in sorted(cls.reports.parent.rglob("*")):
            h.update(str(f).encode())
            if f.is_file():
                h.update(f.read_bytes())
        return h.hexdigest()

    def get(self, path, token=True, host=None, cookie=None):
        c = http.client.HTTPConnection("127.0.0.1", self.port, timeout=30)
        headers = {"Host": host or f"127.0.0.1:{self.port}"}
        if cookie:
            headers["Cookie"] = cookie
        elif token:
            headers["Cookie"] = f"cr={self.token}"
        c.request("GET", path, headers=headers)
        r = c.getresponse()
        body = r.read().decode(errors="replace")
        c.close()
        return r, body

    def test_overview_renders(self):
        r, body = self.get("/maintenance")
        self.assertEqual(r.status, 200)
        for s in ("Needs action", "Scheduled jobs", "Trends", "2026-11-14", "docsbackup", "<svg"):
            self.assertIn(s, body)

    def test_flows_tab_is_drawn_from_the_catalog_not_from_a_file(self):
        r, body = self.get("/flows")
        self.assertEqual(r.status, 200)
        self.assertIn("<title>Flows · Control room</title>", body)
        self.assertIn("Docs to cloud", body)                  # the fixture catalog, read on the request
        self.assertNotIn("stale flows file", body)            # flows.html on disk is not what is served (D125)
        self.assertNotIn(EVIL, body.split('id="flows-data">', 1)[0])
        for view in ('id="map"', 'id="graph"', 'id="runs"', 'id="dags"', 'id="cov"'):
            self.assertIn(view, body)
        self.assertIn("default-src 'none'", r.getheader("Content-Security-Policy") or "")
        _, home = self.get("/maintenance")
        self.assertIn('href="/flows"', home)
        self.assertEqual(body.count('<nav class="hub" aria-label="Control room">'), 1)
        self.assertIn('<a href="/flows" aria-current=page>', body)
        self.assertIn('<a href="/maintenance" aria-current=page>', home)
        self.assertEqual(self.get("/")[0].status, 200)                    # / is the control room's Home
        for bad in ("/flows/flows.html", "/flows/../secret.txt", "/flows/", "/flows.html", "/dashboard.html"):
            self.assertEqual(self.get(bad)[0].status, 404, bad)
        self.assertEqual(self.get("/flows", token=False)[0].status, 403)

    def test_audit_tab_is_drawn_from_the_reports_not_from_a_file(self):
        r, body = self.get("/dashboard")
        self.assertEqual(r.status, 200)
        self.assertIn("<title>Weekly maintenance · Control room</title>", body)
        self.assertIn('<div class="tl">Audit FAIL</div><div class="tv">1</div>', body)  # the fixture report
        self.assertNotIn("stale dashboard file", body)
        self.assertNotIn(EVIL, body)
        self.assertEqual(body.count('<nav class="hub" aria-label="Control room">'), 1)
        self.assertIn('<a href="/dashboard" aria-current=page>', body)
        self.assertEqual(self.get("/dashboard", token=False)[0].status, 403)

    def test_live_flows_endpoint_and_page_hook(self):
        r, body = self.get("/api/flows/live")
        self.assertEqual(r.status, 200)
        self.assertEqual(r.getheader("Content-Type"), "application/json")
        d = json.loads(body)
        self.assertEqual((d["ok"], d["running"]), (True, []))   # the stub launchctl lists nothing
        self.assertRegex(d["generated"], r"^\d{4}-\d\d-\d\d \d\d:\d\d:\d\d$")
        self.assertEqual(self.get("/api/flows/live", token=False)[0].status, 403)
        _, page = self.get("/flows")
        self.assertIn('<div id="live" role="status" aria-live="polite">', page)
        self.assertIn("fetch('/api/flows/live'", page)
        self.assertIn("prefers-reduced-motion:reduce", page)    # the moving lines stop for readers who ask

    def test_live_flows_which_have_a_process(self):
        import flows
        self.assertEqual([flows.elapsed(x) for x in ("00:07", "01:02", "02:03:04", "1-02:03:04", " 12:00\n", "", "x")],
                         [7, 62, 7384, 93784, 720, None, None])
        me, gone = os.getpid(), 2 ** 22 + 12345                 # this process, and a pid that does not exist
        cat = Path(self.tmp.name) / "live-catalog.json"
        cat.write_text(json.dumps({
            "flows": [{"id": "own", "name": "Own check", "checks": [{"launchd": "x.own"}]},
                      {"id": "watch", "name": "A watcher", "kind": "maintenance", "checks": [{"launchd": "x.watch", "running": True}]},
                      {"id": "idle", "name": "Idle", "checks": [{"launchd": "x.idle"}]},
                      {"id": "a", "name": f"Route A {EVIL}", "checks": [{"state": "a"}]}, {"id": "b", "name": "Route B"},
                      {"id": "manual", "name": "By hand", "checks": []}, {"name": "no id"}, "junk"],
            "dags": {"dags": [{"id": "pipe_line", "label": "x.pipe", "trigger": "launchd", "flows": ["a", "b", "nope"]},
                              {"id": "by_hand", "trigger": "manual", "flows": ["manual"]}]}}))
        lc = {"x.own": (me, 0), "x.watch": (me, 0), "x.idle": (None, 0), "x.pipe": (gone, None)}
        d = flows.live(cat, lc)
        self.assertTrue(d["ok"])
        rows = {r["id"]: r for r in d["running"]}
        self.assertEqual(sorted(rows), ["a", "b", "own", "watch"])
        self.assertEqual([r["id"] for r in d["running"]][-1], "watch")            # always-on last
        self.assertEqual((rows["a"]["job"], rows["b"]["job"], rows["own"]["job"]), ("pipe_line", "pipe_line", "own"))
        self.assertIsInstance(rows["own"]["seconds"], int)
        self.assertIsNone(rows["a"]["seconds"])                                    # ps knows no such process
        self.assertEqual((rows["watch"]["always"], rows["own"]["always"]), (True, False))
        self.assertEqual(flows.live(cat, {})["running"], [])
        missing = flows.live(Path(self.tmp.name) / "none.json", lc)
        self.assertEqual((missing["ok"], missing["running"]), (False, []))
        cat.write_text("{not json")
        self.assertFalse(flows.live(cat, lc)["ok"])

    def test_a_flow_card_says_how_long_ago_it_ran(self):
        from datetime import datetime

        import flows
        now = datetime(2026, 12, 29, 13, 0)
        self.assertEqual(flows.ran_ago("2026-12-27 12:00", now), ' <span class="muted">· 2 d ago</span>')
        self.assertEqual(flows.ran_ago("2026-12-29 12:55", now), ' <span class="muted">· 5 min ago</span>')
        self.assertEqual((flows.ran_ago("", now), flows.ran_ago(None, now), flows.ran_ago("soon", now)), ("", "", ""))

    def test_flows_tab_without_a_catalog_says_so(self):
        import flows
        page = flows.page(Path(self.tmp.name) / "no-such-catalog.json")
        self.assertIn("The flows catalog cannot be read (FileNotFoundError)", page)
        self.assertIn('<a href="/flows" aria-current=page>', page)

    def test_backups_section(self):
        _, body = self.get("/maintenance")
        sec = body[body.index("<h2>Backups</h2>"):body.index("<h2>Trends</h2>")]
        self.assertIn("offsite", sec)
        self.assertIn("crypt:offsite", sec)
        self.assertIn('<i class="s-bad"></i>stale', sec)          # latest day: stale is red
        self.assertIn('class="c s-ok"', sec)                        # 2026-11-13 cell in the grid
        self.assertIn('class="c s-bad"', sec)                       # 2026-11-14 cell
        self.assertIn("Backups ok", body)                           # tile
        self.assertNotIn(EVIL, sec)
        self.assertIn("&lt;script&gt;", sec)

    def test_report_without_backups_key(self):
        """Reports written before D72 have no "backups": the overview still renders."""
        old = {k: v for k, v in day("2026-11-01", "ok", 0).items() if k != "backups"}
        import web as mod
        self.assertIn("None recorded yet", mod.job_grid([old], "backups"))
        self.assertIn("No backup targets", mod.backup_table(old))

    def test_the_shell_and_the_nav(self):
        import kit
        self.assertIn('<a href="/flows" aria-current=page>', kit.nav("flows"))
        self.assertNotIn("aria-current", kit.nav(""))
        self.assertEqual([h for _k, h, _t in kit.TABS],
                         ["/", "/agents", "/launchd", "/models", "/maintenance", "/dashboard", "/flows", "/templates"])
        self.assertEqual(kit.nav("").count("<a "), 8)
        page = kit.shell(f"T {EVIL}", "audit", "<main>b</main>", "p{color:red}", "var x=1;")
        self.assertTrue(page.startswith("<!doctype html>"))
        self.assertIn("<title>T &lt;script&gt;alert(1)&lt;/script&gt; · Control room</title>", page)
        self.assertEqual(page.count('<nav class="hub"'), 1)
        self.assertIn('<a href="/dashboard" aria-current=page>', page)
        self.assertIn("<main>b</main><script>var x=1;</script></body>", page)
        self.assertNotIn("http", page)                                   # nothing loaded from anywhere
        self.assertNotIn("<nav", kit.shell("T", "", "b", with_nav=False, app="Notes"))
        # every module of the app is imported by name: no loader by file path is left (D125)
        for f in sorted(APP.glob("*.py")):
            if not f.name.startswith("test-"):
                self.assertNotIn("spec_from_file_location", f.read_text(), f.name)

    def test_day_page_and_raw(self):
        r, body = self.get("/day/2026-11-14")
        self.assertEqual(r.status, 200)
        self.assertIn("<table", body)
        self.assertIn("<strong>bold</strong>", body)
        r, body = self.get("/day/2026-11-14.md")
        self.assertEqual(r.status, 200)
        self.assertTrue(r.getheader("Content-Type").startswith("text/plain"))

    def test_untrusted_text_escaped(self):
        for path in ("/maintenance", "/day/2026-11-14"):
            _, body = self.get(path)
            self.assertNotIn(EVIL, body, path)
            self.assertIn("&lt;script&gt;", body, path)

    def test_token_required(self):
        self.assertEqual(self.get("/maintenance", token=False)[0].status, 403)
        self.assertEqual(self.get("/maintenance", cookie="cr=wrong")[0].status, 403)
        self.assertEqual(self.get("/api/days", token=False)[0].status, 403)

    def test_token_in_url_becomes_cookie(self):
        r, _ = self.get(f"/maintenance?t={self.token}", token=False)
        self.assertEqual(r.status, 303)
        self.assertEqual(r.getheader("Location"), "/maintenance")
        self.assertIn(f"cr={self.token}", r.getheader("Set-Cookie"))
        cookie = r.getheader("Set-Cookie")
        self.assertIn("HttpOnly", cookie)
        self.assertIn("SameSite=Strict", cookie)

    def test_foreign_host_rejected(self):
        self.assertEqual(self.get("/maintenance", host="evil.test")[0].status, 403)
        self.assertEqual(self.get("/maintenance", host=f"localhost:{self.port}")[0].status, 200)

    def test_bad_day_paths(self):
        for p in ("/day/../secret.txt", "/day/..%2Fsecret.txt", "/day/2026-13", "/api/day/../../etc",
                  "/day/2026-11-15", "/nope"):
            r, body = self.get(p)
            self.assertEqual(r.status, 404, p)
            self.assertNotIn("not served", body)

    def test_security_headers(self):
        r, _ = self.get("/maintenance")
        self.assertIn("default-src 'none'", r.getheader("Content-Security-Policy"))
        self.assertEqual(r.getheader("X-Content-Type-Options"), "nosniff")
        self.assertEqual(r.getheader("Cache-Control"), "no-store")

    def test_api(self):
        _, body = self.get("/api/days")
        self.assertEqual([d["date"] for d in json.loads(body)], ["2026-11-13", "2026-11-14"])
        _, body = self.get("/api/day/2026-11-13")
        self.assertEqual(json.loads(body)["counts"]["commits"], 2)

    def test_post_not_allowed(self):
        c = http.client.HTTPConnection("127.0.0.1", self.port, timeout=10)
        c.request("POST", "/maintenance", body="x", headers={"Host": f"127.0.0.1:{self.port}", "Cookie": f"cr={self.token}"})
        self.assertEqual(c.getresponse().status, 501)
        c.close()

    def test_binds_loopback_only(self):
        r = subprocess.run(["lsof", "-nP", f"-iTCP:{self.port}", "-sTCP:LISTEN"], capture_output=True,
                           text=True, check=False)
        if r.returncode != 0 and not r.stdout:
            self.skipTest("lsof unavailable")
        listen = [ln for ln in r.stdout.splitlines() if "LISTEN" in ln]
        self.assertTrue(listen)
        self.assertTrue(all(f"127.0.0.1:{self.port}" in ln for ln in listen), listen)

    def test_zz_nothing_written(self):
        self.get("/maintenance")
        self.get("/day/2026-11-14")
        self.assertEqual(self.digest(), self.before)


if __name__ == "__main__":
    verbosity = 2 if "--verbose" in sys.argv else 1
    sys.argv = [a for a in sys.argv if a != "--verbose"]
    sys.exit(0 if unittest.main(verbosity=verbosity, exit=False).result.wasSuccessful() else 1)
