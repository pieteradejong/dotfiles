#!/usr/bin/env python3
"""test-control-room.py — tests for scripts/app/control-room.py, agents.py and models.py (D100, D96, D101).

Hermetic: an invented sessions folder (with a .key file the app must never open), a stub `ps`
and `launchctl`, a fake LaunchAgents folder (and an empty system one), launchd register, flows
catalog, audit log and one daily report; for the Models tab an invented lineup, a Hugging Face cache
(with a shared-store symlink and one pointing out of the cache) and a stub Ollama that records every
request (OLLAMA_HOST points at a closed port unless a case starts the stub). TZ is fixed to America/New_York and NOW to 2026-11-22
12:00. The server cases start the real server on a free loopback port. One case reads the real
`ps` (its own process only) to catch a format change. The Maintenance tab's pages have their own
suite (scripts/test-maintenance-app.py), on the same server.

Usage:  scripts/app/test-control-room.py [--verbose]     Exit: 0 all passed, 1 otherwise.
"""

import hashlib
import http.client
import importlib.util
import json
import os
import plistlib
import re
import socket
import socketserver
import stat
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from datetime import date, datetime, timedelta
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

HERE = Path(__file__).resolve().parent
SCRIPT = HERE / "control-room.py"
MODULE = HERE / "agents.py"
REPO = HERE.parents[1]
EVIL = '<img src=x onerror="alert(1)">'

PS_OUT = """\
  101 Sat Nov 21 12:00:20 2026     claude
  102 Sat Nov 21 12:00:20 2026     claude
  103 Sat Nov 21 12:00:20 2026     claude
  104 Sat Nov 21 12:00:20 2026     claude
  105 Fri Nov 20 09:15:00 2026     claude
  106 Sat Nov 21 12:00:20 2026     claude
  107 Sat Nov  7 08:05:09 2026     claude
  201 Sat Nov 21 10:00:00 2026     /opt/homebrew/bin/python3 web.py
  501 Sat Nov 21 10:00:00 2026     /Applications/Logi Tune.app/Contents/MacOS/LogiTune
  601 Sat Nov 21 10:00:00 2026     /Applications/Spotify.app/Contents/MacOS/Spotify
"""

LAUNCHCTL_LINES = (
    "PID\\tStatus\\tLabel",
    "201\\t0\\tcom.pieterdejong.web",
    "-\\t2\\tcom.pieterdejong.broken",
    "-\\t1\\tcom.pieterdejong.audit",
    "-\\t0\\tcom.pieterdejong.weekly",
    "-\\t3\\tcom.pieterdejong.knownjob",
    "-\\t3\\tcom.pieterdejong.expired",
    "-\\t0\\tcom.pieterdejong.keepalive",
    "501\\t0\\tcom.logitech.thing",
    "-\\t0\\tcom.vendor.updater.helper",
    "-\\t0\\torg.example.registered",
    "601\\t0\\tapplication.com.spotify.client.1.2",
    "-\\t0\\tcom.apple.Finder",
)
LAUNCHCTL_OUT = "\\n".join(LAUNCHCTL_LINES) + "\\n"

REGISTER = """# launchd register

| Label | Installed | Trigger | Runs | Source | Last change | Decision / doc |
|---|---|---|---|---|---|---|
| `com.pieterdejong.weekly` | yes | Sundays 09:00 | `weekly.sh` cleans **caches** | x | x | x |
| `org.example.registered` | yes | at login | the example sync helper | x | x | x |
| `com.pieterdejong.gone` | yes | daily 05:00 | `gone.sh` | x | x | x |
| `com.pieterdejong.retired` | no | — | `old.sh` | x | x | x |
"""

AUDIT_LINE = "2026-11-21 10:00:00\t3 FAIL\t4 WARN\t1 new\t0 resolved\t/x/security-audit-2026-11-21.md\n"


def daily(date):
    return {"date": date, "generated": f"{date} 07:00:00",
            "window": {"since": f"{date} 00:00:00", "until": f"{date} 07:00:00"},
            "needs_action": [f"backup failed {EVIL}"], "incomplete": [],
            "jobs": [{"name": "broken", "label": "com.pieterdejong.broken", "trigger": "daily 03:00", "cadence": "daily",
                      "status": "failed", "last_exit": 2, "last_run": f"{date} 03:00:00",
                      "result": "gdrive FAIL, dev OK", "note": ""}],
            "backups": [], "admin": {"decisions": [], "changelog": [], "registers": [], "todo_opened": [],
                                     "todo_ticked": [], "baseline": False},
            "git": [], "sessions": {"logs": [], "claude": []},
            "counts": {"needs_action": 1, "jobs_ok": 0, "jobs_bad": 1, "backups_ok": 0, "backups_bad": 2,
                       "decisions": 0, "changelog": 0, "registers": 0, "todo_opened": 0, "todo_ticked": 0,
                       "commits": 0, "claude_sessions": 0, "session_logs": 0}}

CATALOG = {"flows": [
    {"id": "web", "name": "Web server", "trigger": {"type": "watch", "label": "com.pieterdejong.web"}},
    {"id": "audit", "name": "Audit", "trigger": {"type": "schedule", "label": "com.pieterdejong.audit"},
     "checks": [{"launchd": "com.pieterdejong.audit", "ok_exit": [0, 1]}]},
    {"id": "broken", "name": "Broken job", "trigger": {"type": "schedule", "label": "com.pieterdejong.broken"}},
    {"id": "planned", "name": "Planned job", "trigger": {"type": "schedule", "label": "com.pieterdejong.planned"}},
    {"id": "knownjob", "name": "Known job", "trigger": {"type": "schedule", "label": "com.pieterdejong.knownjob"},
     "checks": [{"launchd": "com.pieterdejong.knownjob", "known_issue": {"note": "waiting for a new key", "until": "2026-12-31"}}]},
    {"id": "expired", "name": "Expired job", "trigger": {"type": "schedule", "label": "com.pieterdejong.expired"},
     "checks": [{"launchd": "com.pieterdejong.expired", "known_issue": {"note": "old", "until": "2026-11-21"}}]},
    {"id": "keepalive", "name": "Keepalive job", "trigger": {"type": "watch", "label": "com.pieterdejong.keepalive"},
     "checks": [{"launchd": "com.pieterdejong.keepalive", "running": True}]},
]}


LINEUP = """# role tag GB
reasoner    big:27b        18
coder       coder:7b       5
general     absent:26b     20   # in the lineup, not installed
embed       embed:0.6b     1
"""

OLLAMA = {
    "/api/version": {"version": "0.40.18"},
    "/api/tags": {"models": [
        {"name": "big:27b", "size": 17741872154, "modified_at": "2026-10-06T22:36:33-04:00",
         "details": {"family": "qwen35", "parameter_size": "27.3B", "quantization_level": "Q4_K_M", "runner": "llamacpp",
                     "context_length": 262144}},
        {"name": "coder:7b", "size": 4_700_000_000, "modified_at": "2026-10-01T10:00:00-04:00",
         "details": {"parameter_size": "7B", "quantization_level": "Q4_K_M", "format": "gguf"}},
        {"name": "embed:0.6b", "size": 639150858, "modified_at": "2026-11-06T22:06:25-05:00", "details": {}},
        {"name": "stray " + EVIL, "size": 1_000_000_000, "modified_at": "2026-11-01T00:00:00Z", "details": {}}]},
    "/api/ps": {"models": [
        {"name": "big:27b", "size": 19_000_000_000, "size_vram": 19_000_000_000, "expires_at": "2026-11-22T12:04:00-05:00"},
        {"name": "coder:7b", "size": 6_000_000_000, "size_vram": 6_000_000_000, "expires_at": "2318-01-01T00:00:00Z"}]},
}


class QuickServer(ThreadingHTTPServer):
    """No reverse lookup of 127.0.0.1 at start: slow on a CI runner (kit.LocalServer, D123)."""

    def server_bind(self):
        socketserver.TCPServer.server_bind(self)
        self.server_name, self.server_port = self.server_address[:2]


class StubOllama:
    """An in-test Ollama on a free loopback port: serves OLLAMA, records (method, path) of every request."""

    def __init__(self, data=OLLAMA):
        seen = self.seen = []

        class H(BaseHTTPRequestHandler):
            def _any(self):
                seen.append((self.command, self.path))
                body = json.dumps(data.get(self.path, {})).encode()
                self.send_response(200 if self.path in data else 404)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
            do_GET = do_POST = do_DELETE = _any

            def log_message(self, *a):
                pass
        self.srv = QuickServer(("127.0.0.1", 0), H)
        self.host = f"127.0.0.1:{self.srv.server_address[1]}"
        threading.Thread(target=self.srv.serve_forever, daemon=True).start()

    def close(self):
        self.srv.shutdown()
        self.srv.server_close()


def closed_port():
    with socket.socket() as so:
        so.bind(("127.0.0.1", 0))
        return so.getsockname()[1]


def session(pid, status, name, proc_start="Sat Nov 21 12:00:20 2026", **extra):
    d = {"pid": str(pid), "sessionId": f"s-{pid}", "cwd": f"HOME/dev/projects/p{pid}", "startedAt": "1795262424367",
         "procStart": proc_start, "version": "2.1.330", "kind": "interactive", "name": name,
         "nameSource": "user", "status": status, "updatedAt": "1795264576036",
         "statusUpdatedAt": "1795264576036", "messagingSocketPath": f"/tmp/cc-socks/{pid}.sock"}
    d.update(extra)
    return d


def usage_line(rid, ts, vals, model="claude-test-1", text="PRIVATE-CONVERSATION-TEXT"):
    """One transcript line as Claude Code writes it: counts under message.usage, the words beside them."""
    keys = ("input_tokens", "output_tokens", "cache_creation_input_tokens", "cache_read_input_tokens")
    return json.dumps({"type": "assistant", "requestId": rid, "timestamp": ts, "sessionId": "s-101",
                       "message": {"id": f"m-{rid}", "model": model, "content": [{"type": "text", "text": text}],
                                   "usage": dict(zip(keys, vals))}}) + "\n"


def tree(root):
    out = {}
    for dp, _dn, fn in os.walk(root):
        for f in fn:
            p = os.path.join(dp, f)
            st = os.lstat(p)
            data = b""
            if stat.S_ISREG(st.st_mode):
                with open(p, "rb") as fh:
                    data = fh.read()
            out[p] = (hashlib.sha256(data).hexdigest(), st.st_mtime_ns, st.st_mode)
    return out


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        t = self.t = Path(self.tmp.name)
        self.home = t / "home"
        self.inputs = t / "inputs"
        s = self.sessions = self.inputs / "sessions"
        for d in (s, self.inputs / "agents", self.home, t / "bin"):
            d.mkdir(parents=True)
        h = str(self.home)

        def put(name, d):
            (s / name).write_text(json.dumps(d).replace("HOME", h))

        put("101.json", session(101, "busy", "fix-the-build"))
        put("102.json", session(102, "waiting", "review " + EVIL))
        put("103.json", session(103, "idle", "", bridgeSessionId="session_x", nameSource="auto"))
        put("104.json", session(104, "idle", "local-time-start", proc_start="Sat Nov 21 07:00:20 2026"))
        put("105.json", session(105, "idle", "recycled-pid"))          # pid alive, other start: ended
        put("106.json", session(106, "idle", "no-proc-start", proc_start=""))
        put("107.json", session(107, "idle", "single-digit-day", proc_start="Sat Nov 7 08:05:09 2026"))
        put("199.json", session(199, "busy", "process-gone"))            # no such pid: ended
        put("evil.json", session(101, "busy", "not-a-session-file-name"))
        (s / "108.json").write_text("not json")
        (s / "109.json").write_text("[1, 2]")
        (s / "110.json").write_text(json.dumps(session(110, "busy", "x" * 70000)))  # over 64 KB
        (s / "101.abc123.key").write_text("SECRET-KEY-MATERIAL")
        os.mkfifo(s / "102.def456.key")  # opening it to read would hang: proof it is never opened
        os.symlink(s / "101.json", s / "111.json")
        ag = self.inputs / "agents"
        for name in ("com.pieterdejong.web", "com.pieterdejong.planned", "com.other.ghost"):
            (ag / f"{name}.plist").write_text("<plist/>")
        proj = self.projects = self.inputs / "projects" / "-no-such-folder"
        (proj / "s-101" / "subagents").mkdir(parents=True)
        (proj / "s-101.jsonl").write_text(                      # r1 is written twice: counted once
            usage_line("r1", "2026-11-22T15:00:00.000Z", (10, 200, 3000, 40000)) * 2
            + usage_line("r2", "2026-11-21T15:00:00.000Z", (1, 2, 3, 4), model="claude-test-2")
            + usage_line("r3", "2026-11-22T15:00:00.000Z", (9, 9, 9, 9), model="<synthetic>")
            + '{"type":"user","message":{"content":"PRIVATE-CONVERSATION-TEXT \\"usage\\""}}\nnot json "usage"\n')
        (proj / "s-101" / "subagents" / "agent-1.jsonl").write_text(usage_line("r9", "2026-11-22T16:00:00.000Z", (0, 500, 0, 0)))
        tr = self.treports = self.inputs / "audit-reports"
        tr.mkdir()
        head = "template\tkind\tname\tpinned\ttarget\tclass\tnote\tfile\tsection\n"
        (tr / "template-versions-2026-11-01.tsv").write_text(head + "old-one\tnpm\tgone\t1.0.0\t9.0.0\tmajor\t\tpackage.json\t\n")
        (tr / "template-versions-2026-11-20.tsv").write_text(
            head + "web/min\tnpm\treact\t19.0.0\t19.0.0\tcurrent\t\tpackage.json\tdependencies\n"
            "web/min\tnpm\tvite\t7.0.0\t8.1.0\tmajor\t\tpackage.json\tdevDependencies\n"
            "web/min\tnpm\ttypescript\t6.0.3\t6.0.3\theld\thold <6.1.0: peer range\tpackage.json\tdevDependencies\n"
            f"web/min\tpypi\t{EVIL}\t1.0.0\t1.0.1\tpatch\t{EVIL}\trequirements.txt\t\n"
            "api\tpypi\tfastapi\t0.130.0\t0.130.0\tcurrent\t\trequirements.txt\t\n"
            "../../etc\tnpm\tx\t1\t2\tmajor\t\tpackage.json\t\n"          # not a template folder name: dropped
            "api\tnpm\ty\t1\t2\tnonsense\t\tpackage.json\t\n")           # not a known class: dropped
        (tr / "template-versions-notadate.tsv").write_text(head)
        troot = self.troot = self.inputs / "templates"
        (troot / "web" / "min" / "node_modules" / "x").mkdir(parents=True)
        (troot / "api").mkdir()
        (troot / "CLAUDE.md").write_text(f"| Stack | Dir | Variants | Description |\n|---|---|---|---|\n"
                                         f"| Web | `templates/web/` | min | A `web` thing {EVIL} |\n| Api | `templates/api/` | single | An API |\n")
        for f, day in ((troot / "web/min/package.json", 10), (troot / "web/min/node_modules/x/new.js", 22), (troot / "api/requirements.txt", 21)):
            f.write_text("x")
            ts = datetime(2026, 11, day, 9, 0).timestamp()
            os.utime(f, (ts, ts))
        (self.inputs / "launchd.md").write_text(REGISTER)
        (self.inputs / "flows.json").write_text(json.dumps(CATALOG))
        (self.inputs / "system").mkdir()
        (self.inputs / "audit.log").write_text(AUDIT_LINE)
        self.reports = self.inputs / "reports" / "daily"
        self.reports.mkdir(parents=True)
        (self.reports / "daily-2026-11-22.json").write_text(json.dumps(daily("2026-11-22")))
        (self.reports / "daily-2026-11-22.md").write_text("# Daily report\n")
        (self.inputs / "lineup").write_text(LINEUP)
        hub = self.hub = self.inputs / "hf" / "hub"
        for repo, blobs in (("models--org--small", {"aaa": 1000, "bbb": 2500}), ("models--org--shared", {"ccc": 300})):
            (hub / repo / "blobs").mkdir(parents=True)
            (hub / repo / "snapshots" / "rev1").mkdir(parents=True)
            for name, n in blobs.items():
                (hub / repo / "blobs" / name).write_bytes(b"x" * n)
        (hub / "blobs" / "ab").mkdir(parents=True)
        (hub / "blobs" / "ab" / "abcdef").write_bytes(b"y" * 4000)     # the shared store (deduplicated blobs)
        os.symlink("../../blobs/ab/abcdef", hub / "models--org--shared" / "blobs" / "ddd")
        (self.inputs / "outside.bin").write_bytes(b"z" * 9000)
        os.symlink(self.inputs / "outside.bin", hub / "models--org--shared" / "blobs" / "eee")  # never counted
        (hub / "version.txt").write_text("1")
        self.stub("ps", f"#!/bin/sh\ncat <<'EOF'\n{PS_OUT}EOF\n")
        self.stub("launchctl", f"#!/bin/sh\nprintf '{LAUNCHCTL_OUT}'\n")
        self.env = dict(os.environ, HOME=h, TZ="America/New_York", NOW="2026-11-22T12:00:00",
                        TEMPLATE_REPORTS=str(tr), TEMPLATES_ROOT=str(troot),
                        CLAUDE_PROJECTS=str(self.inputs / "projects"), CLAUDE_SESSIONS_DIR=str(s), PS=str(t / "bin/ps"), LAUNCHCTL=str(t / "bin/launchctl"),
                        LAUNCH_AGENTS_DIR=str(ag), LAUNCHD_REGISTER=str(self.inputs / "launchd.md"),
                        FLOWS_CATALOG=str(self.inputs / "flows.json"), DEV_ROOT=str(self.home / "dev"),
                        LAUNCHD_SYSTEM_DIRS=str(self.inputs / "system"), AUDIT_LOG=str(self.inputs / "audit.log"),
                        DAILY_OUT=str(self.reports), DAILY_STATE_DIR=str(self.t / "state"),
                        OLLAMA_HOST=f"127.0.0.1:{closed_port()}", LLM_LINEUP=str(self.inputs / "lineup"),
                        HF_HUB_CACHE=str(hub), LLM_MIN_FREE_GB="15")

    def tearDown(self):
        self.tmp.cleanup()

    def stub(self, name, text):
        p = self.t / "bin" / name
        p.write_text(text)
        p.chmod(0o755)

    def run_app(self, *args, env=None):
        return subprocess.run([sys.executable, str(SCRIPT), *args], env=env or self.env, capture_output=True,
                              text=True, timeout=60, check=False)

    def data(self, env=None):
        r = self.run_app("--json", env=env)
        self.assertEqual(r.returncode, 0, r.stderr)
        return json.loads(r.stdout)

    def by_name(self, d):
        return {a["name"]: a for a in d["agents"]}


class SessionsTest(Base):
    def test_live_sessions_and_their_status(self):
        d = self.data()
        live = {a["name"]: a["status"] for a in d["agents"] if a["kind"] == "Claude session"}
        self.assertEqual(live, {"fix-the-build": "busy", "review " + EVIL: "waiting", "(no name yet)": "idle",
                                "local-time-start": "idle", "no-proc-start": "idle", "single-digit-day": "idle"})
        self.assertIn("2 session file(s) belong to Claude sessions that have ended", d["notes"])

    def test_session_fields(self):
        a = self.by_name(self.data())["fix-the-build"]
        self.assertEqual(a["where"], "~/dev/projects/p101")
        self.assertEqual(a["pid"], "101")
        self.assertTrue(a["since"] and a["last"])
        self.assertIn("Claude Code 2.1.330", a["detail"])
        r = self.by_name(self.data())["(no name yet)"]
        self.assertTrue(r["remote"])
        self.assertIn("Remote Control: reachable from claude.ai and the phone", r["detail"])
        self.assertIn("name given automatically", r["detail"])

    def test_only_digit_json_files_are_read(self):
        d = self.data()
        names = {a["name"] for a in d["agents"]}
        self.assertNotIn("not-a-session-file-name", names)   # evil.json
        self.assertNotIn("x" * 70000, names)                  # over the size cap
        self.assertEqual(sum(1 for a in d["agents"] if a["name"] == "fix-the-build"), 1)  # the symlink is skipped
        out = self.run_app("--json").stdout
        self.assertNotIn("SECRET-KEY-MATERIAL", out)
        self.assertNotIn("cc-socks", out)                     # the socket path is never shown

    def test_key_files_are_never_opened(self):
        # a FIFO named like a key file: any read of it blocks, and the run would time out
        r = subprocess.run([sys.executable, str(SCRIPT), "--json"], env=self.env, capture_output=True,
                           text=True, timeout=20, check=False)
        self.assertEqual(r.returncode, 0, r.stderr)

    def test_sort_puts_what_needs_you_first(self):
        statuses = [a["status"] for a in self.data()["agents"]]
        order = {"waiting": 0, "failed": 1, "known": 2, "busy": 3, "running": 4, "idle": 5, "scheduled": 6,
                 "loaded": 7, "not loaded": 8}
        self.assertEqual(statuses, sorted(statuses, key=order.get))
        self.assertEqual(statuses[0], "waiting")

    def test_without_ps_no_session_is_claimed(self):
        d = self.data(env=dict(self.env, PS=str(self.t / "bin" / "missing")))
        self.assertFalse([a for a in d["agents"] if a["kind"] == "Claude session"])
        self.assertIn("ps could not be run: no Claude session can be confirmed alive", d["notes"])

    def test_missing_sessions_folder(self):
        d = self.data(env=dict(self.env, CLAUDE_SESSIONS_DIR=str(self.t / "nope")))
        self.assertFalse([a for a in d["agents"] if a["kind"] == "Claude session"])


class StatusRuleTest(Base):
    """scripts/app/status.py: the one rule for a job's state (D123)."""

    def setUp(self):
        super().setUp()
        spec = importlib.util.spec_from_file_location("status_rule", HERE / "status.py")
        self.S = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(self.S)
        self.day = self.S.date(2026, 11, 22)

    def v(self, pid, code, **rule):
        return self.S.verdict("com.pieterdejong.x", pid, code, rule, self.day)["state"]

    def test_verdicts(self):
        self.assertEqual(self.v("12", 1), "running")                       # a process beats a past exit
        self.assertEqual((self.v(None, 0), self.v(None, None)), ("ok", "ok"))
        self.assertEqual(self.v(None, 1, found={1}), "found")
        self.assertEqual(self.v(None, 2, found={1}), "failed")             # only the accepted code
        self.assertEqual(self.v(None, 0, always=True), "failed")           # should run, does not
        self.assertEqual(self.v("12", 0, always=True), "running")

    def test_known_issue_needs_a_date_that_has_not_passed(self):
        def known(until):
            return {"note": "n", "until": until}
        self.assertEqual(self.v(None, 1, known=known("2026-11-22")), "known")   # its last day counts
        self.assertEqual(self.v(None, 1, known=known("2026-11-21")), "failed")
        self.assertEqual(self.v(None, 1, known={"note": "n"}), "failed")        # no date: never known
        self.assertEqual(self.v(None, 1, known=known("soon")), "failed")
        self.assertEqual(self.v(None, 0, known=known("2026-12-31")), "ok")      # it works again
        self.assertEqual(self.v(None, 1, found={1}, known=known("2026-12-31")), "found")

    def test_catalog(self):
        c = self.S.catalog(self.inputs / "flows.json")
        self.assertEqual(c["com.pieterdejong.audit"]["found"], {1})        # 0 is never "found"
        self.assertTrue(c["com.pieterdejong.keepalive"]["always"])
        self.assertEqual(c["com.pieterdejong.knownjob"]["known"]["until"], "2026-12-31")
        self.assertEqual(c["com.pieterdejong.dailyreport"]["found"], {1})  # built in (D70)
        for bad in ("not json", "[1, 2]", '{"flows": [1, {"trigger": "x"}, {"trigger": {"label": "a"}, "checks": [3]}]}'):
            (self.inputs / "bad.json").write_text(bad)
            self.assertIn("com.pieterdejong.dailyreport", self.S.catalog(self.inputs / "bad.json"))
        self.assertEqual(set(self.S.catalog(self.inputs / "missing.json")), {"com.pieterdejong.dailyreport"})

    def status(self, *args, env=None):
        return subprocess.run([sys.executable, str(HERE / "status.py"), *args], env=env or self.env,
                              capture_output=True, text=True, timeout=60, check=False)

    def test_lines_and_json(self):
        r = self.status("--lines")
        self.assertEqual(r.returncode, 0, r.stderr)
        rows = [ln.split("\t") for ln in r.stdout.splitlines()]
        self.assertEqual({(x[0], x[1], x[2]) for x in rows},
                         {("broken", "2", "failed"), ("expired", "3", "failed"), ("keepalive", "0", "failed"),
                          ("knownjob", "3", "known")})                     # audit (found) and web (running) are not listed
        d = json.loads(self.status("--json").stdout)
        self.assertEqual(d["counts"], {"running": 1, "ok": 1, "found": 1, "known": 1, "failed": 3})
        self.assertNotIn("com.logitech.thing", {j["label"] for j in d["jobs"]})

    def test_without_launchctl_and_bad_usage(self):
        r = self.status("--lines", env=dict(self.env, LAUNCHCTL=str(self.t / "bin" / "missing")))
        self.assertEqual((r.returncode, r.stdout), (3, ""))
        self.assertEqual(self.status().returncode, 2)
        self.assertEqual(self.status("--lines", "--json").returncode, 2)


class LaunchdTest(Base):
    def test_our_agents(self):
        a = self.by_name(self.data())
        self.assertEqual((a["web"]["status"], a["web"]["purpose"], a["web"]["kind"]), ("running", "Web server", "Our agent"))
        self.assertEqual((a["broken"]["status"], a["broken"]["purpose"]), ("failed", "Broken job"))
        self.assertIn("last exit 2", a["broken"]["detail"])
        self.assertEqual(a["audit"]["status"], "scheduled")  # exit 1 is in its ok_exit
        self.assertIn("last exit 1 (fine for this job)", a["audit"]["detail"])
        self.assertEqual(a["weekly"]["purpose"], "weekly.sh cleans caches")  # from the register, markdown removed
        self.assertIn("when: Sundays 09:00", a["weekly"]["detail"])
        self.assertEqual((a["planned"]["status"], a["planned"]["purpose"]), ("not loaded", "Planned job"))

    def test_one_rule_for_our_agents(self):
        """status.py's verdict is on every row of ours (D123): found, known, expired, always-on."""
        a = self.by_name(self.data())
        self.assertEqual((a["audit"]["verdict"], a["audit"]["status"]), ("found", "scheduled"))
        self.assertEqual((a["knownjob"]["verdict"], a["knownjob"]["status"]), ("known", "known"))
        self.assertIn("known issue until 2026-12-31: waiting for a new key (exit 3)", a["knownjob"]["detail"])
        self.assertEqual((a["expired"]["verdict"], a["expired"]["status"]), ("failed", "failed"))
        self.assertIn("expired", a["expired"]["why"])
        self.assertEqual(a["keepalive"]["status"], "failed")      # exit 0, but it should always run
        self.assertIn("not running, and it should always run", a["keepalive"]["detail"])
        self.assertIn("launchctl kickstart gui/$(id -u)/com.pieterdejong.broken", a["broken"]["next"])
        self.assertEqual((a["web"]["verdict"], a["web"]["next"]), ("running", ""))
        self.assertEqual(a["com.logitech.thing"].get("verdict"), "")   # the rule is for our jobs only

    def test_third_party_purpose(self):
        a = self.by_name(self.data())
        self.assertEqual((a["com.logitech.thing"]["status"], a["com.logitech.thing"]["purpose"]), ("running", "Logi Tune"))
        self.assertEqual(a["com.vendor.updater.helper"]["purpose"], "vendor · updater · helper")
        self.assertEqual(a["org.example.registered"]["purpose"], "the example sync helper")
        self.assertEqual(a["com.other.ghost"]["status"], "not loaded")

    def test_apps_and_apple_are_counted_not_mixed_in(self):
        d = self.data()
        self.assertEqual(d["by_kind"]["App"], 1)
        self.assertEqual(d["by_kind"]["Apple"], 1)
        self.assertEqual(self.by_name(d)["Spotify"]["kind"], "App")
        self.assertEqual(sum(d["counts"].values()), sum(1 for a in d["agents"] if a["kind"] not in ("App", "Apple")))

    def test_without_launchctl(self):
        d = self.data(env=dict(self.env, LAUNCHCTL=str(self.t / "bin" / "missing")))
        self.assertIn("launchctl could not be run: no launch agents listed", d["notes"])
        self.assertFalse([a for a in d["agents"] if a["kind"] == "Our agent"])


class UnitTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        spec = importlib.util.spec_from_file_location("agents_t", MODULE)
        cls.m = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(cls.m)

    def test_start_forms_accept_utc_and_local(self):
        env_tz = os.environ.get("TZ")
        try:
            os.environ["TZ"] = "America/New_York"
            time.tzset()
            forms = self.m.start_forms("Sat Nov 21 12:00:20 2026")
            self.assertIn("Sat Nov 21 12:00:20 2026", forms)
            self.assertIn("Sat Nov 21 07:00:20 2026", forms)
            self.assertIn("Sat Nov 7 08:05:09 2026", self.m.start_forms("Sat Nov 7 08:05:09 2026"))
            self.assertEqual(self.m.start_forms("garbage"), {"garbage"})
        finally:
            if env_tz is None:
                os.environ.pop("TZ", None)
            else:
                os.environ["TZ"] = env_tz
            time.tzset()

    def test_real_ps_is_parsed(self):
        procs = self.m.processes()
        me = procs.get(str(os.getpid()))
        self.assertIsNotNone(me, "the real ps output no longer parses")
        self.assertIn("python", me[1].lower())
        self.assertRegex(me[0], r"^\w{3} \w{3} \d{1,2} \d\d:\d\d:\d\d \d{4}$")

    def test_label_words_and_program_name(self):
        self.assertEqual(self.m.label_words("com.vendor.updater.helper"), "vendor · updater · helper")
        self.assertEqual(self.m.label_words("application.com.spotify.client.123"), "spotify · client")
        self.assertEqual(self.m.program_name("/Applications/Logi Tune.app/Contents/MacOS/x"), "Logi Tune")
        self.assertEqual(self.m.program_name("/opt/homebrew/bin/ollama serve"), "ollama")


class ServerBase(Base):
    """Starts the real server on a free loopback port (start()), with get()."""

    def setUp(self):
        super().setUp()
        self.start()

    def start(self):
        self.before = tree(self.inputs)
        self.token_file = self.t / "cfg" / "token"
        self.proc = subprocess.Popen([sys.executable, str(SCRIPT), "--port", "0", "--no-open",
                                      "--token-file", str(self.token_file), "--reports", str(self.reports)], env=self.env,
                                     stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        line = self.proc.stdout.readline()
        m = re.search(r"http://127\.0\.0\.1:(\d+)/", line)
        if not m:
            self.proc.kill()
            raise RuntimeError(f"no URL line: {line!r} {self.proc.stderr.read()}")
        self.line, self.port = line, int(m.group(1))
        self.token = self.token_file.read_text().strip()

    def tearDown(self):
        self.proc.terminate()
        self.proc.wait(timeout=10)
        self.proc.stdout.close()
        self.proc.stderr.close()
        super().tearDown()

    def get(self, path, token=True, host=None, method="GET"):
        c = http.client.HTTPConnection("127.0.0.1", self.port, timeout=30)
        headers = {"Host": host or f"127.0.0.1:{self.port}"}
        if token:
            headers["Cookie"] = f"cr={self.token}"
        c.request(method, path, headers=headers)
        r = c.getresponse()
        body = r.read().decode(errors="replace")
        c.close()
        return r, body


class ServerTest(ServerBase):
    def test_token_file_is_private_and_never_printed(self):
        self.assertEqual(stat.S_IMODE(self.token_file.stat().st_mode), 0o600)
        self.assertNotIn(self.token, self.line)
        self.assertIn("(token in", self.line)

    def test_guards(self):
        self.assertEqual(self.get("/", token=False)[0].status, 403)
        self.assertEqual(self.get("/", host="evil.example:80")[0].status, 403)
        self.assertEqual(self.get("/nope")[0].status, 404)
        self.assertEqual(self.get("/", method="POST")[0].status, 501)
        r, _ = self.get(f"/?t={self.token}", token=False)
        self.assertEqual(r.status, 303)
        self.assertIn(f"cr={self.token}; HttpOnly; SameSite=Strict", r.getheader("Set-Cookie"))
        self.assertIn("Max-Age=2592000", r.getheader("Set-Cookie"))   # 30 days: the plain address keeps working (D128)
        self.assertEqual(r.getheader("Location"), "/")
        self.assertNotIn(self.token, r.getheader("Location"))
        r, body = self.get("/launchd", token=False)
        self.assertEqual(r.status, 403)
        self.assertTrue(body.startswith("forbidden\n"))
        self.assertIn("control-room open", body)                      # the 403 page says how to get in
        self.assertNotIn(self.token, body)
        r, _ = self.get("/")
        csp = r.getheader("Content-Security-Policy")
        self.assertIn("default-src 'none'", csp)
        self.assertIn("connect-src 'self'", csp)
        self.assertEqual(r.getheader("Cache-Control"), "no-store")

    def test_page_and_api(self):
        r, body = self.get("/agents")
        self.assertEqual(r.status, 200)
        for s in ("Agents running now", "fix-the-build", "Web server", "Logi Tune", "setInterval(tick,5000)",
                  "waiting for you"):
            self.assertIn(s, body)
        self.assertNotIn(EVIL, body)
        self.assertIn("&lt;img src=x", body)
        self.assertIn("com.<wbr>logitech.<wbr>thing", body)  # long labels wrap at dots, not mid-word
        self.assertIn("📱 Remote · Claude session", body)       # the compact card's badge
        self.assertRegex(body, r'<span class="cnt"><span class="st s-waiting">')  # a count never wraps from its chip
        self.assertNotIn("Claude Code 2.1.330", body.split('id="data">')[0])  # version only in the data
        self.assertIn("~/<wbr>dev/<wbr>projects/<wbr>p101", body)
        data = body.split('id="data">', 1)[1].split("</script>", 1)[0]
        self.assertNotIn("<", data)
        self.assertNotRegex(body, r"(?i)(src|href)=\"?https?:")
        r, body = self.get("/api/agents")
        self.assertEqual(r.getheader("Content-Type"), "application/json")
        self.assertIn("fix-the-build", {a["name"] for a in json.loads(body)["agents"]})

    def test_server_start_does_no_hostname_lookup(self):
        """HTTPServer.server_bind calls socket.getfqdn; LocalServer must not (seconds per start on a CI runner)."""
        src = (REPO / "scripts" / "app" / "kit.py").read_text()
        self.assertIn("class LocalServer(ThreadingHTTPServer)", src)
        for f in ("scripts/app/control-room.py", "scripts/notes-app.py"):
            text = (REPO / f).read_text()
            self.assertIn("kit.LocalServer((", text, f)
            self.assertNotIn("ThreadingHTTPServer(", text, f)

    def test_binds_loopback_only(self):
        out = subprocess.run(["lsof", "-nP", "-a", "-p", str(self.proc.pid), "-iTCP", "-sTCP:LISTEN"],
                             capture_output=True, text=True, check=False).stdout
        self.assertIn(f"127.0.0.1:{self.port}", out)
        self.assertNotIn("*:", out)

    def test_inputs_unchanged(self):
        for path in ("/", "/agents", "/launchd", "/models", "/api/models", "/api/agents", "/api/summary", "/maintenance", "/memory", "/live",
                     "/day/2026-11-22", "/api/days"):
            self.assertIn(self.get(path)[0].status, (200, 404), path)
        self.run_app("--json")
        self.assertEqual(tree(self.inputs), self.before)


    def test_every_tab_needs_the_token_and_has_the_nav(self):
        for path in ("/", "/agents", "/launchd", "/models", "/maintenance", "/memory", "/live", "/dashboard", "/flows", "/templates",
                     "/day/2026-11-22", "/day/2026-11-22.md", "/api/summary", "/api/agents", "/api/models", "/api/days"):
            self.assertEqual(self.get(path, token=False)[0].status, 403, path)
            self.assertEqual(self.get(path, host="evil.example:80")[0].status, 403, path)
            r, body = self.get(path)
            self.assertEqual(r.status, 200, path)
            if r.getheader("Content-Type").startswith("text/html"):
                self.assertIn('<nav class="hub" aria-label="Control room">', body, path)
                self.assertEqual(body.count(" aria-current=page>"), 1, path)
        self.assertEqual(self.get("/flows.html")[0].status, 404)  # the tabs are drawn on request, never a file (D125)
        self.assertEqual(self.get("/day/../../etc/passwd")[0].status, 404)

    def test_home_tiles_match_the_summary(self):
        _, body = self.get("/")
        _, js = self.get("/api/summary")
        s = json.loads(js)
        self.assertEqual(s["agents"]["waiting"], 1)
        self.assertEqual(s["agents"]["busy"], 1)
        self.assertEqual(s["launchd"]["failed"], 3)            # broken (exit 2), expired, keepalive
        self.assertEqual((s["launchd"]["known"], s["launchd"]["found"]), (1, 1))   # knownjob; audit
        self.assertEqual({j["name"]: j["state"] for j in s["jobs"]},
                         {"broken": "failed", "expired": "failed", "keepalive": "failed", "knownjob": "known",
                          "audit": "found"})
        self.assertTrue(all(j["why"] for j in s["jobs"]))
        self.assertIn('<span class="stat s-warn"><b class="num">1</b><span><span aria-hidden="true">⚠</span> known issue</span></span>', body)
        self.assertIn('<span class="stat s-bad"><b class="num">3</b><span><span aria-hidden="true">✗</span> failed</span></span>', body)
        self.assertEqual(s["maintenance"]["date"], "2026-11-22")
        self.assertEqual(s["maintenance"]["to_act_on"], 1)
        self.assertEqual(s["maintenance"]["backups_bad"], 2)
        self.assertIn("3 FAIL, 4 WARN (1 new, 0 resolved)", s["maintenance"]["audit"]["result"])
        for text in ('<h2 class="lbl">🤖 Agents</h2>', '<h2 class="lbl">🕒 Launchd</h2>', '<h2 class="lbl">🧠 Models</h2>',
                     '<h2 class="lbl">🧰 Maintenance</h2>', '<a href="/" aria-current=page><span aria-hidden="true">🏠</span>Home</a>', "3 FAIL, 4 WARN", "2026-11-22", f"Needs you · {len(s['needs'])}",
                     '<span class="chip c-bad"><span aria-hidden="true">✗</span>Launchd</span>'):
            self.assertIn(text, body)
        # the state is a field and a chip now (D132): no emoji leads a line; emoji mark a tab, never a state
        self.assertEqual({n["level"] for n in s["needs"]} - {"bad", "warn", "ok", "busy"}, set())
        self.assertFalse([n["text"] for n in s["needs"] if n["text"][:1] in "🔴🟡🧰🟢🔵"])
        for emoji in "🔴🟡🟢🔵⚫⚪":
            self.assertNotIn(emoji, body)
        tabs = {n["tab"] for n in s["needs"]}
        self.assertEqual(tabs, {"/agents", "/launchd", "/models", "/maintenance"})   # /models: Ollama is down here
        self.assertFalse(s["models"]["up"])
        self.assertIn('<span class="chip c-bad"><span aria-hidden="true">✗</span>Models</span><span>Ollama is not answering', body)
        self.assertNotIn(EVIL, body)                            # report text and session names are escaped
        self.assertIn("&lt;img src=x", body)

    def test_home_and_launchd_load_without_the_register(self):
        """The register is private: a fresh checkout or a CI runner has none. No 500 (D123)."""
        (self.inputs / "launchd.md").unlink()
        r, body = self.get("/")
        self.assertEqual(r.status, 200)
        self.assertIn("the launchd register is missing", body)
        self.assertEqual(self.get("/launchd")[0].status, 200)
        self.assertEqual(self.get("/api/summary")[0].status, 200)

    def test_launchd_tab(self):
        r, body = self.get("/launchd")
        self.assertEqual(r.status, 200)
        self.assertIn("next: <code>read its log, then run it again: launchctl kickstart gui/$(id -u)/com.pieterdejong.broken</code>", body)
        self.assertIn('<span class="st s-known"><span aria-hidden="true">⚠</span>known issue</span>', body)
        for emoji in "🔴🟡🟢🔵⚫⚪":                              # a state is never an emoji dot (D133)
            self.assertNotIn(emoji, body)
        for text in ("broken", "gdrive FAIL, dev OK", "failed · 2026-11-22 03:00:00",  # the daily report's result
                     "own, not in the register",                                       # web and planned
                     "in the register, but no plist installed",                         # gone
                     "All other plists"):
            self.assertIn(text, body)
        self.assertNotIn("retired", body)                       # Installed: no is not expected on disk
        self.assertNotIn(EVIL, body)
        self.assertIn('failed · 2026-11-22 03:00:00<div class="muted">last ran 9 h ago</div>', body)   # from the report's last run (D131)
        # the timeline (D126): the fixture's one report is dated today, so the newest square is the failure
        self.assertIn("Last 7 days and next 24 hours", body)
        self.assertIn('<div class="tl-name">broken<span class="streak">failing 1 day</span></div>', body)
        self.assertIn('title="2026-11-22: failed — gdrive FAIL, dev OK">✗</i>', body)
        self.assertEqual(body.count('<nav'), 1)

    def test_print_url_per_tab(self):
        tf = self.t / "cfg" / "token"
        r = self.run_app("--port", "8750", "--token-file", str(tf), "--print-url", "/agents")
        self.assertRegex(r.stdout.strip(), r"^http://127\.0\.0\.1:8750/agents\?t=[A-Za-z0-9_-]{32,}$")
        r = self.run_app("--port", "8750", "--token-file", str(tf), "--print-url", "https://evil.example/")
        self.assertEqual(r.returncode, 2)
        self.assertEqual(r.stdout, "")


class UsageTest(ServerBase):
    """Token counts on the Agents tab (D127): numbers only, a request counted once, nothing written."""

    def test_agents_tab_and_api(self):
        r, body = self.get("/api/agents")
        d = json.loads(body)
        u = d["usage"]
        self.assertEqual(u["today"], {"input": 10, "output": 700, "cache_write": 3000, "cache_read": 40000, "total": 43710})
        self.assertEqual(u["total"]["total"], 43710 + 10)        # plus the day before; the synthetic line is not counted
        self.assertEqual([x["date"] for x in u["days"]][0::6], ["2026-11-16", "2026-11-22"])
        self.assertEqual([(m["name"], m["total"]) for m in u["models"]], [("claude-test-1", 43710), ("claude-test-2", 10)])
        self.assertEqual([(m["name"], m["total"]) for m in u["projects"]], [("-no-such-folder", 43720)])
        self.assertEqual(u["files"], 2)
        self.assertNotIn("sessions", u)
        by = {a["name"]: a for a in d["agents"]}
        self.assertEqual(by["fix-the-build"]["tokens"], 43720)   # session s-101, its subagent file included
        self.assertIsNone(by["local-time-start"]["tokens"])
        r, page = self.get("/agents")
        self.assertEqual(r.status, 200)
        for text in ('id="tokens">Claude Code tokens, last 7 days', "43,720 in all, 43,710 today", '<a class="use-jump" href="#tokens">',
                     "2026-11-22: 40,000 cache read tokens", "<td>claude-test-2</td>", "43.7k tokens</span>"):
            self.assertIn(text, page)
        for out in (body, page):
            self.assertNotIn("PRIVATE-CONVERSATION-TEXT", out)   # only the counts leave the transcript
            self.assertNotIn("s-101", out)
        self.assertEqual(tree(self.inputs), self.before)         # nothing written, nothing changed

    def test_no_transcripts(self):
        self.proc.terminate()
        self.proc.wait(timeout=10)
        self.proc.stdout.close()
        self.proc.stderr.close()
        self.env["CLAUDE_PROJECTS"] = str(self.inputs / "none")
        self.start()
        r, page = self.get("/agents")
        self.assertEqual(r.status, 200)
        self.assertIn("No session transcript changed in the last 7 days.", page)
        self.assertNotIn('class="use-jump"', page)


class TemplatesTest(ServerBase):
    """The Templates tab (D130): the newest version report and each template's last change; nothing is run."""

    def test_tab_api_and_home_tile(self):
        r, body = self.get("/api/templates")
        self.assertEqual(r.status, 200)
        d = json.loads(body)
        self.assertEqual(d["report"], {"date": "2026-11-20", "age_days": 2, "stale": False, "file": "template-versions-2026-11-20.tsv"})
        self.assertEqual([t["name"] for t in d["templates"]], ["web/min", "api"])        # the major first; the old report is not read
        web, api = d["templates"]
        self.assertEqual(web["counts"], {"current": 1, "patch": 1, "minor": 0, "major": 1, "held": 1})
        self.assertEqual((web["behind"], web["pins"], api["behind"], api["rows"]), (2, 4, 0, []))
        self.assertEqual([r["class"] for r in web["rows"]], ["major", "patch", "held"])
        self.assertEqual(web["updated"], {"date": "2026-11-10", "source": "files", "days": 12})   # node_modules is not looked at
        self.assertEqual(api["updated"], {"date": "2026-11-21", "source": "files", "days": 1})
        self.assertEqual((d["behind"], d["major"], d["totals"]["pins"]), (1, 1, 5))
        r, page = self.get("/templates")
        self.assertEqual(r.status, 200)
        for text in ("<title>Templates · Control room</title>", '<a href="/templates" aria-current=page><span aria-hidden="true">🧩</span>Templates</a>',
                     "Versions checked 2026-11-20 (2 days ago)", "2 templates, 5 pins: 2 current, 2 behind (1 major), 1 held on purpose",
                     '<b class="v-bad"><span aria-hidden="true">⚠</span> 2 updates (1 major)</b>', '<b class="v-ok"><span aria-hidden="true">✓</span> up to date</b>', "2026-11-10 · 12 days ago<small>newest file date (not a git repo)",
                     "<td>7.0.0</td><td>8.1.0</td>", "hold &lt;6.1.0: peer range", "A web thing", "this page changes nothing"):
            self.assertIn(text, page)
        self.assertNotIn(EVIL, page)
        self.assertNotIn("old-one", page)
        _, home = self.get("/")
        self.assertIn('<a class="tile" href="/templates"><h2 class="lbl">🧩 Templates</h2>', home)
        self.assertIn('<b class="num">1</b><span><span aria-hidden="true">⚠</span> of 2 behind</span>', home)
        self.assertEqual(tree(self.inputs), self.before)

    def test_a_template_that_is_a_git_repo_gets_its_commit_date(self):
        sys.path.insert(0, str(HERE))
        import templates  # after the path line above
        (self.troot / "api" / ".git").mkdir()
        self.stub("git", "#!/bin/sh\necho 2026-11-05\n")           # stands in for git log: no repo is made
        real = templates.DR.GIT
        try:
            templates.DR.GIT = str(self.t / "bin" / "git")
            self.assertEqual(templates.last_updated(self.troot, "api"), {"date": "2026-11-05", "source": "git"})
            self.stub("git", "#!/bin/sh\necho not a date\n")       # git gives nothing usable: the file date is used
            self.assertEqual(templates.last_updated(self.troot, "api"), {"date": "2026-11-21", "source": "files"})
        finally:
            templates.DR.GIT = real
        self.assertEqual(templates.last_updated(self.troot, "nope"), {"date": None, "source": None})

    def test_stale_and_missing_reports(self):
        sys.path.insert(0, str(HERE))
        import templates  # after the path line above
        d = templates.collect(datetime(2026, 12, 1, 9, 0), self.treports, self.troot)
        self.assertEqual((d["report"]["age_days"], d["report"]["stale"]), (11, True))
        self.assertIn("⚠ 11 days old", templates.body(d))
        self.assertIn("⚠ 11 days old", templates.tile(d))
        empty = templates.collect(datetime(2026, 12, 1, 9, 0), self.inputs / "none", self.troot)
        self.assertEqual((empty["report"]["date"], empty["templates"]), (None, []))
        self.assertIn("No version report yet", templates.body(empty))
        self.assertIn("no version report yet", templates.tile(empty))
        self.assertEqual([templates.ago(n) for n in (None, 0, 1, 9)], ["", "today", "yesterday", "9 days ago"])


class StylesTest(unittest.TestCase):
    """The look (D132): every text and background pair keeps its contrast, and docs/STYLES.md says what the code says."""

    def setUp(self):
        sys.path.insert(0, str(HERE))
        import kit  # after the path line above
        self.kit = kit
        self.doc = (HERE.parent.parent / "docs" / "STYLES.md").read_text(encoding="utf-8")

    def test_contrast_maths(self):
        self.assertAlmostEqual(self.kit.contrast("#000000", "#FFFFFF"), 21.0, places=2)
        self.assertAlmostEqual(self.kit.contrast("#FFFFFF", "#FFFFFF"), 1.0, places=2)
        self.assertAlmostEqual(self.kit.contrast("#767676", "#FFFFFF"), 4.54, places=2)   # the well-known 4.5:1 grey

    def test_every_pair_keeps_its_contrast_in_both_schemes(self):
        k = self.kit
        low = [(fg, bg, scheme, round(k.contrast(k.TOKENS[fg][i], k.TOKENS[bg][i]), 2), need)
               for fg, bg, need in k.PAIRS for i, scheme in enumerate(("light", "dark"))
               if k.contrast(k.TOKENS[fg][i], k.TOKENS[bg][i]) < need]
        self.assertEqual(low, [])
        named = {x for fg, bg, _ in k.PAIRS for x in (fg, bg)}
        self.assertEqual(set(k.TOKENS) - named, {"line"})          # every colour but the hairline is in a checked pair
        for state in ("ok", "bad", "warn", "busy"):                # a state colour is checked on all three grounds
            self.assertEqual({bg for fg, bg, _ in k.PAIRS if fg == state}, {"bg", "panel", f"{state}-bg"})

    def test_the_style_sheet_says_what_the_code_says(self):
        k = self.kit
        for name, (light, dark) in k.TOKENS.items():
            self.assertIn(f"| `--{name}` | `{light}` | `{dark}` |", self.doc)
        for fg, bg, need in k.PAIRS:
            row = (f"| `--{fg}` | `--{bg}` | {k.contrast(k.TOKENS[fg][0], k.TOKENS[bg][0]):.2f} "
                   f"| {k.contrast(k.TOKENS[fg][1], k.TOKENS[bg][1]):.2f} | {need:g} |")
            self.assertIn(row, self.doc)

    def test_the_tokens_reach_the_page_and_a_chip_is_never_colour_alone(self):
        k = self.kit
        css = k.theme_css({"fg": "ink"}, ":root.x")
        self.assertIn(f"--ink:{k.TOKENS['ink'][0]}", css)
        self.assertIn(f"--fg:{k.TOKENS['ink'][1]}", css)
        self.assertIn("@media (prefers-color-scheme:dark){:root.x{", css)
        self.assertEqual(k.chip("bad", "<x>"), '<span class="chip c-bad"><span aria-hidden="true">✗</span>&lt;x&gt;</span>')
        self.assertIn('class="chip c-off"', k.chip("nonsense", "x"))
        self.assertEqual((k.tab_label("/launchd"), k.tab_label("/launchd", icon=False), k.tab_label("/nope", icon=False)),
                         ("🕒 Launchd", "Launchd", "Home"))


class UsageUnitTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        sys.path.insert(0, str(HERE))
        import usage  # after the path line above
        cls.u = usage

    def test_human_and_day(self):
        U = self.u
        self.assertEqual([U.human(n) for n in (0, 999, 1000, 12345, 218073653, 2500000000)], ["0", "999", "1.0k", "12.3k", "218M", "2.5B"])
        self.assertIsNone(U.local_day("yesterday"))
        self.assertIsNone(U.local_day(5))
        self.assertRegex(U.local_day("2026-11-22T15:00:00.000Z"), r"^2026-11-2[123]$")

    def test_parse_takes_numbers_only(self):
        U = self.u
        with tempfile.TemporaryDirectory() as d:
            f = Path(d) / "x.jsonl"
            f.write_text(usage_line("a", "2026-11-22T15:00:00Z", (1, 2, 3, 4))
                         + usage_line("a", "2026-11-22T15:00:00Z", (1, 5, 3, 4))            # a later line of the same request
                         + usage_line("b", "2026-11-22T15:00:00Z", (-5, "7", None, 1.5))     # not counts: read as 0
                         + usage_line("c", "nope", (9, 9, 9, 9)) + usage_line("d", "2026-11-22T15:00:00Z", (9, 9, 9, 9), model=EVIL)
                         + '[1, "usage"]\n{"message": {"usage": 5}}\n')
            cells = U.parse(f)
        self.assertEqual(len(cells), 1)
        self.assertEqual(next(iter(cells.values())), [1, 5, 3, 4])

    def test_collect_window_fold_and_refresh(self):
        U = self.u
        now = datetime(2026, 11, 22, 12, 0)
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            for i in range(U.TOP + 2):
                (root / f"-p{i}").mkdir()
                (root / f"-p{i}" / f"s{i}.jsonl").write_text(usage_line(f"r{i}", "2026-11-22T15:00:00Z", (i + 1, 0, 0, 0)))
            old = root / "-p0" / "old.jsonl"
            old.write_text(usage_line("o", "2026-11-22T15:00:00Z", (1000, 0, 0, 0)))
            os.utime(old, (0, datetime(2026, 11, 1).timestamp()))                 # not changed in the window: not read
            os.symlink(root / "-p0" / "s0.jsonl", root / "-p0" / "link.jsonl")    # never followed
            (root / "-p1" / "early.jsonl").write_text(usage_line("e", "2026-11-01T15:00:00Z", (500, 0, 0, 0)))  # an old day in a fresh file
            u = U.collect(now, root)
            self.assertEqual(u["files"], U.TOP + 3)
            self.assertEqual(u["total"]["input"], sum(range(1, U.TOP + 3)))
            self.assertEqual(u["projects"][-1], {"input": 3, "output": 0, "cache_write": 0, "cache_read": 0, "total": 3, "name": "other (2)"})
            self.assertEqual(u["sessions"]["early"], 500)                         # a session's own total covers its whole file
            (root / "-p0" / "s0.jsonl").write_text(usage_line("r0", "2026-11-22T15:00:00Z", (100, 0, 0, 0)) + "\n")
            self.assertIs(U.collect(now, root), u)                                # within 30 s: the same answer
            U._answer["data"] = None
            self.assertEqual(U.collect(now, root)["total"]["input"], sum(range(1, U.TOP + 3)) + 99)   # the changed file is read again
        self.assertNotIn("PRIVATE", json.dumps(u))


class TimelineTest(unittest.TestCase):
    """timeline.py's pure parts: the schedule read from a plist, the runs ahead, the history and the streak."""
    @classmethod
    def setUpClass(cls):
        sys.path.insert(0, str(HERE))
        import timeline  # after the path line above
        cls.t = timeline

    def test_schedule_kinds(self):
        s = self.t.schedule
        self.assertEqual(s({"KeepAlive": True, "StartInterval": 60})["kind"], "always")
        self.assertEqual(s({"KeepAlive": {"SuccessfulExit": False}})["kind"], "always")
        self.assertEqual(s({"StartCalendarInterval": {"Hour": 3, "Minute": 0}}), {"kind": "calendar", "at": [{"Hour": 3, "Minute": 0}]})
        self.assertEqual(len(s({"StartCalendarInterval": [{"Hour": 3}, {"Hour": 12}, "junk"]})["at"]), 2)
        self.assertEqual(s({"StartInterval": 600}), {"kind": "interval", "seconds": 600})
        self.assertEqual(s({"WatchPaths": ["/x"]})["kind"], "watch")
        self.assertEqual(s({"RunAtLoad": True})["kind"], "login")
        self.assertEqual(s({})["kind"], "unknown")
        self.assertEqual(s({"StartCalendarInterval": {"Hour": "3"}})["kind"], "unknown")   # not a number: no schedule

    def test_runs_ahead(self):
        T = self.t
        now = datetime(2026, 12, 29, 13, 0)                     # a Tuesday
        day = timedelta(hours=24)
        three = T.schedule({"StartCalendarInterval": [{"Hour": 3, "Minute": 30}, {"Hour": 12, "Minute": 30}, {"Hour": 18, "Minute": 30}]})
        self.assertEqual([f"{x:%d %H:%M}" for x in T.runs_between(three, now, now + day)], ["29 18:30", "30 03:30", "30 12:30"])
        sunday = T.schedule({"StartCalendarInterval": {"Weekday": 0, "Hour": 10, "Minute": 0}})
        self.assertEqual(list(T.runs_between(sunday, now, now + day)), [])
        self.assertEqual(T.next_run(sunday, now), datetime(2027, 1, 3, 10, 0))
        self.assertEqual(T.next_run(T.schedule({"StartCalendarInterval": {"Weekday": 7, "Hour": 10, "Minute": 0}}), now),
                         datetime(2027, 1, 3, 10, 0))             # 7 is Sunday too
        first = T.schedule({"StartCalendarInterval": {"Day": 1, "Hour": 12, "Minute": 0}})
        self.assertEqual(T.next_run(first, now), datetime(2027, 1, 1, 12, 0))
        hourly = T.schedule({"StartCalendarInterval": {"Minute": 15}})   # no Hour: every hour
        self.assertEqual(len(list(T.runs_between(hourly, now, now + day))), 24)
        at_now = T.schedule({"StartCalendarInterval": {"Hour": 13, "Minute": 0}})
        self.assertEqual(T.next_run(at_now, now), datetime(2026, 12, 30, 13, 0))   # a run at this minute is not "next"
        self.assertIsNone(T.next_run({"kind": "interval", "seconds": 600}, now))

    def test_history_and_streak(self):
        T = self.t
        def day(date, status):
            return {"date": date, "jobs": [{"label": "a", "status": status, "result": "r"}]}
        days = [day("2026-12-20", "failed"), day("2026-12-25", "ok"), day("2026-12-26", "failed"),
                {"date": "2026-12-27", "jobs": []}, day("2026-12-29", "missing"), "junk", {"date": 5}]
        h = T.history(days, "a", date(2026, 12, 29))
        self.assertEqual([x["date"] for x in h], [f"2026-12-{d}" for d in range(23, 30)])
        self.assertEqual([x["status"] for x in h], [None, None, "ok", "failed", None, None, "missing"])
        self.assertEqual(T.streak(h), 2)                         # days with no report are skipped, not counted
        self.assertEqual(T.streak(T.history(days, "other", date(2026, 12, 29))), 0)
        self.assertEqual(T.streak([{"status": "failed"}, {"status": "known"}]), 0)

    def test_ago_wording_and_a_jobs_last_activity(self):
        T = self.t
        sys.path.insert(0, str(HERE))
        import kit  # after the path line above
        day = 86400
        self.assertEqual([kit.ago(s) for s in (None, 0, 59, 60, 3599, 3600, day - 1, day, 13 * day, 14 * day, 59 * day, 60 * day, 729 * day, 730 * day)],
                         ["", "just now", "just now", "1 min ago", "59 min ago", "1 h ago", "23 h ago", "1 d ago", "13 d ago", "2 w ago",
                          "8 w ago", "2 mo ago", "24 mo ago", "2 y ago"])
        with tempfile.TemporaryDirectory() as d:
            home = Path(d)
            (home / "logs").mkdir()
            for name, hour in (("out.log", 3), ("cmd.log", 9), ("err.log", 5)):
                (home / "logs" / name).write_text("x")
                ts = datetime(2026, 12, 29, hour, 0).timestamp()
                os.utime(home / "logs" / name, (ts, ts))
            p = {"StandardOutPath": str(home / "logs/out.log"), "StandardErrorPath": str(home / "logs/missing.log"),
                 "ProgramArguments": ["/bin/bash", "-c", 'mkdir -p "$HOME/logs" && exec "$HOME/x" --flag >> "$HOME/logs/cmd.log" 2>&1; y > ~/logs/err.log; z > /dev/null; w >> "$OTHER/v.log"']}
            self.assertEqual(T.log_paths(p, home), [str(home / "logs/out.log"), str(home / "logs/missing.log"),
                                                    str(home / "logs/cmd.log"), str(home / "logs/err.log")])
            self.assertEqual(datetime.fromtimestamp(T.last_activity(p, home)), datetime(2026, 12, 29, 9, 0))   # the newest that exists
            self.assertIsNone(T.last_activity({"ProgramArguments": ["/bin/true"]}, home))
            self.assertIsNone(T.last_activity({"StandardOutPath": str(home / "nope.log")}, home))
        now = datetime(2026, 12, 29, 13, 0)
        rows = [{"label": "x.a", "name": "a", "status": "scheduled", "schedule": {"kind": "unknown"}, "hist": T.history([], "x.a", now.date()),
                 "streak": 0, "ahead": [], "next": None, "order": 0, "last": datetime(2026, 12, 27, 12, 0)},
                {"label": "x.b", "name": "b", "status": "running", "schedule": {"kind": "calendar", "at": [{"Hour": 3}]}, "hist": T.history([], "x.b", now.date()),
                 "streak": 0, "ahead": [], "next": None, "order": 1, "last": datetime(2026, 12, 27, 12, 0)}]
        page = T.render(rows, now)
        self.assertIn('<span class="tl-last">ran 2 d ago</span>', page)
        self.assertIn('<span class="tl-last">running now</span>', page)

    def test_rows_order_words_and_escaping(self):
        T = self.t
        now = datetime(2026, 12, 29, 13, 0)
        with tempfile.TemporaryDirectory() as d:
            d = Path(d)
            (d / "com.x.cal.plist").write_bytes(plistlib.dumps({"StartCalendarInterval": {"Hour": 3, "Minute": 0}}))
            (d / "com.x.on.plist").write_bytes(plistlib.dumps({"KeepAlive": True}))
            (d / "com.x.iv.plist").write_bytes(plistlib.dumps({"StartInterval": 600}))
            (d / "com.x.bad.plist").write_text("<plist/>")
            src = [{"label": f"com.x.{n}", "name": n, "status": st} for n, st in
                   (("on", "running"), ("iv", "scheduled"), ("bad", "scheduled"), ("gone", "not loaded"), ("cal", "failed"))]
            src.append({"label": "com.x.evil", "name": EVIL, "status": "scheduled"})
            days = [{"date": "2026-12-29", "jobs": [{"label": "com.x.cal", "status": "failed", "result": EVIL}]}]
            rows = T.rows(src, days, d, now)
        self.assertEqual([r["name"] for r in rows][:2], ["cal", "on"])   # the failing streak first, then the given order
        words = {r["name"]: T.when(r, now) for r in rows}
        self.assertEqual(words["cal"], "tomorrow 03:00")
        self.assertEqual(words["on"], "always on")
        self.assertEqual(words["iv"], "every 10 min")
        self.assertEqual((words["bad"], words["gone"]), ("no schedule found", "no schedule found"))
        html_text = T.render(rows, now)
        self.assertNotIn(EVIL, html_text)
        self.assertIn('aria-label="1 run in the next 24 hours: 03:00"', html_text)
        self.assertIn('class="on"', html_text)
        self.assertIn('class="band"', html_text)
        self.assertEqual(T.render([], now), "")


class ModelsTest(ServerBase):
    """The Models tab against the stub Ollama (D101)."""

    def setUp(self):
        self.ollama = StubOllama()
        Base.setUp(self)
        self.env["OLLAMA_HOST"] = self.ollama.host
        self.start()

    def tearDown(self):
        super().tearDown()
        self.ollama.close()

    def test_page_lists_memory_installed_and_hf(self):
        r, body = self.get("/models")
        self.assertEqual(r.status, 200)
        self.assertIn('<meta http-equiv="refresh" content="10">', body)
        for text in ("In memory (2, 25 GB)", "19 GB in memory · unloads in 4 min", "stays loaded",
                     "Ollama, installed (4,", "27.3B · Q4_K_M · llamacpp", "7B · Q4_K_M · gguf", "reasoner",
                     "Hugging Face cache (2,", "org/<wbr>small", "data-l=\"On disk\">4 kB</td>", "Ollama 0.40.18", "llm update keeps 15 GB"):
            self.assertIn(text, body)
        self.assertNotIn(EVIL, body)
        self.assertIn("&lt;img src=x", body)

    def test_lineup_flags(self):
        d = json.loads(self.get("/api/models")[1])
        self.assertEqual(d["lineup"]["missing"], [{"role": "general", "name": "absent:26b"}])
        flags = {m["name"]: m["flags"] for m in d["ollama"]["installed"]}
        self.assertEqual(flags["stray " + EVIL], ["not in the lineup"])
        self.assertEqual(flags["big:27b"], [])
        self.assertIn("in the lineup, not installed", self.get("/models")[1])

    def test_only_read_only_gets_reach_ollama(self):
        self.get("/models")
        self.get("/")
        self.get("/api/models")
        self.assertTrue(self.ollama.seen)
        self.assertEqual({m for m, _ in self.ollama.seen}, {"GET"})
        self.assertLessEqual({p for _, p in self.ollama.seen}, {"/api/version", "/api/tags", "/api/ps"})

    def test_home_tile_and_needs(self):
        s = json.loads(self.get("/api/summary")[1])
        m = s["models"]
        self.assertEqual((m["up"], m["installed"], m["loaded"], m["loaded_gb"], m["missing"], m["hf"]),
                         (True, 4, 2, 25.0, 1, 2))
        texts = [n["text"] for n in s["needs"] if n["tab"] == "/models"]
        self.assertIn("lineup model absent:26b (general) is not installed: `llm update`", texts)
        self.assertIn("2 models in memory, 25.0 GB: `llm free`", texts)
        body = self.get("/")[1]
        self.assertIn('href="/models"><h2 class="lbl">🧠 Models</h2>', body)
        self.assertIn('<span class="stat s-busy"><b class="num">2</b><span><span aria-hidden="true">…</span> in memory (25 GB)</span></span>', body)

    def test_hf_sizes_stay_in_the_cache(self):
        d = json.loads(self.get("/api/models")[1])
        hf = {r["repo"]: r for r in d["hf"]}
        self.assertEqual(set(hf), {"org/small", "org/shared"})          # version.txt and blobs/ are not repos
        self.assertEqual(hf["org/small"]["size_gb"], round(3500 / 1e9, 2))
        self.assertEqual(hf["org/shared"]["size_gb"], round(4300 / 1e9, 2))  # 300 + the shared 4000, not the outside 9000
        self.assertEqual(hf["org/shared"]["snapshots"], 1)
        self.assertEqual(tree(self.inputs), self.before)


class ModelsUnitTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        spec = importlib.util.spec_from_file_location("cr_models_t", HERE / "models.py")
        cls.m = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(cls.m)

    def test_only_loopback_is_asked(self):
        for host, base in (("127.0.0.1:11434", "http://127.0.0.1:11434"), ("localhost", "http://localhost:11434"),
                           ("::1", "http://[::1]:11434"), ("http://127.0.0.1:5/", "http://127.0.0.1:5")):
            os.environ["OLLAMA_HOST"] = host
            self.assertEqual(self.m.endpoint(), (base, None), host)
        for host in ("10.0.0.5:11434", "evil.example", "http://ollama.example.com:11434", "127.0.0.1.evil.example:1"):
            os.environ["OLLAMA_HOST"] = host
            self.assertIsNone(self.m.endpoint()[0], host)
        del os.environ["OLLAMA_HOST"]

    def test_refused_host_makes_no_request(self):
        stub = StubOllama()
        try:
            os.environ["OLLAMA_HOST"] = "10.0.0.5:" + stub.host.split(":")[1]
            os.environ["LLM_LINEUP"] = os.devnull
            d = self.m.collect()
        finally:
            del os.environ["OLLAMA_HOST"], os.environ["LLM_LINEUP"]
            stub.close()
        self.assertFalse(d["ollama"]["up"])
        self.assertIn("not loopback", d["ollama"]["refused"])
        self.assertEqual(stub.seen, [])
        self.assertTrue(any("not loopback" in n for n in self.m.needs(d)))

    def test_until(self):
        from datetime import UTC, datetime
        ref = datetime(2026, 11, 22, 17, 0, tzinfo=UTC)
        self.assertEqual(self.m._until("2026-11-22T12:04:00-05:00", ref), 240)
        self.assertIsNone(self.m._until("2318-01-01T00:00:00Z", ref))
        self.assertIsNone(self.m._until("garbage", ref))


class SimulateTest(unittest.TestCase):
    """simulate.py: the public pages are drawn from an invented machine, labelled, and hold nothing real (D134)."""

    SIM = Path(__file__).resolve().parent / "simulate.py"

    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        cls.out = Path(cls.tmp.name) / "site"
        cls.made = subprocess.run([sys.executable, str(cls.SIM), "--out", str(cls.out), "--days", "2", "--holder", "Acme & Co"],
                                 capture_output=True, text=True, timeout=300, check=False)

    @classmethod
    def tearDownClass(cls):
        cls.tmp.cleanup()

    def pages(self):
        return sorted(self.out.glob("f*/*.html"))

    def test_two_days_of_every_tab_are_written(self):
        self.assertEqual(self.made.returncode, 0, self.made.stderr)
        self.assertIn("[2/2]", self.made.stdout)
        for k in (0, 1):
            for tab in ("index", "agents", "launchd", "models", "maintenance", "dashboard", "flows", "templates"):
                self.assertTrue((self.out / f"f{k}" / f"{tab}.html").is_file(), f"f{k}/{tab}.html")
        self.assertIn("f0/index.html", (self.out / "index.html").read_text())

    def test_every_page_has_the_banner_the_footer_and_noindex(self):
        self.assertGreater(len(self.pages()), 20)
        for p in self.pages():
            text = p.read_text()
            self.assertRegex(text, r'<body[^>]*><div class="sim" role="note"><b>Simulated data</b>', p.name)
            self.assertEqual(text.count("© 2026 Acme &amp; Co"), 2, p.name)   # the banner and the footer
            self.assertIn('<footer class="site">© 2026 Acme &amp; Co · Simulated data', text)
            self.assertIn('<meta name="robots" content="noindex">', text)
            self.assertNotIn('http-equiv="refresh"', text)

    def test_nothing_of_this_machine_or_the_private_app_is_in_a_page(self):
        import getpass
        for p in sorted(self.out.rglob("*")):
            if p.is_file():
                text = p.read_text()
                for real in (str(Path.home()), getpass.getuser(), "com.pieterdejong", "/var/folders/", "private/registers", "do not publish", "?t="):
                    self.assertNotIn(real, text, f"{p.name}: {real}")
        self.assertIn("com.example.backup-photos", (self.out / "f0" / "api-agents.json").read_text())

    def test_links_stay_inside_the_day_and_the_page_rolls_to_the_next(self):
        for p in self.pages():
            text = p.read_text()
            for target in re.findall(r'href="([^"#][^"]*)"', text) + re.findall(r"fetch\('([^']*)'", text):
                self.assertNotRegex(target, r"^(/|[a-z]+:)", f"{p.name}: {target}")
                self.assertTrue((p.parent / target.split("#")[0]).is_file(), f"{p.name}: {target}")
        self.assertIn('var next="../f1/flows.html"', (self.out / "f0" / "flows.html").read_text())
        self.assertIn('var next="../f0/flows.html"', (self.out / "f1" / "flows.html").read_text())
        self.assertIn("Day 2 of 2", (self.out / "f1" / "index.html").read_text())

    def test_the_story_is_the_invented_one_and_the_clock_is_the_storys(self):
        home = (self.out / "f0" / "index.html").read_text()
        self.assertIn("as of 2026-03-02 09:00:00", home)
        self.assertNotIn(f"{datetime.now():%Y-%m-%d}", "".join(p.read_text() for p in self.pages()))

    def test_a_folder_it_did_not_write_is_left_alone_and_bad_arguments_exit_2(self):
        other = Path(self.tmp.name) / "mine"
        other.mkdir()
        (other / "keep.txt").write_text("keep")
        r = subprocess.run([sys.executable, str(self.SIM), "--out", str(other), "--days", "1"], capture_output=True, text=True, timeout=300, check=False)
        self.assertEqual(r.returncode, 1)
        self.assertIn("left alone", r.stderr)
        self.assertEqual((other / "keep.txt").read_text(), "keep")
        for bad in (["--days", "9"], ["--seconds", "1"], ["--holder", "<b>"], []):
            r = subprocess.run([sys.executable, str(self.SIM), *(["--out", str(other)] if bad else []), *bad], capture_output=True, text=True, timeout=60, check=False)
            self.assertEqual(r.returncode, 2, bad)


class CliTest(Base):
    def test_print_url_and_bad_token_file(self):
        tf = self.t / "cfg" / "token"
        r = self.run_app("--port", "8750", "--token-file", str(tf), "--print-url")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertRegex(r.stdout.strip(), r"^http://127\.0\.0\.1:8750/\?t=[A-Za-z0-9_-]{32,}$")
        tf.chmod(0o644)
        r = self.run_app("--port", "8750", "--token-file", str(tf), "--print-url")
        self.assertEqual(r.returncode, 2)
        self.assertIn("readable by others", r.stderr)
        self.assertEqual(self.run_app("--print-url").returncode, 2)
        self.assertEqual(self.run_app("--bogus").returncode, 2)
        self.assertEqual(self.run_app("--help").returncode, 0)


if __name__ == "__main__":
    verbose = "--verbose" in sys.argv
    sys.argv = [sys.argv[0]]
    unittest.main(verbosity=2 if verbose else 1)
