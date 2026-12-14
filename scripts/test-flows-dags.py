#!/usr/bin/env python3
"""test-flows-dags.py — tests for scripts/flows-dags.py, the flows page's DAGs tab (D114).

Hermetic: a fake HOME with invented result files (a backup report, a messages daily log, a run log,
an upload log, a Python file with a TARGETS dict) and an invented catalog. Module functions are
called directly; one case runs scripts/flows-map.py end to end over the fake HOME. Every name in
the fixtures is invented; nothing reads the private catalog or this Mac's job state.

Usage:  scripts/test-flows-dags.py [--verbose]     Exit: 0 all passed, 1 otherwise.
"""

import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import unittest
from datetime import datetime
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
MAP = REPO / "scripts" / "flows-map.py"


def load():
    spec = importlib.util.spec_from_file_location("flows_dags_t", REPO / "scripts" / "flows-dags.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


G = load()

REPORT = """# Backup run 2026-11-22 03:00

- Mode: execute
- Result: **FAIL**: alpha (rc=1), gamma (remote vault: not configured)

| Target | Result | Started | Took | Uploaded | Moved to versions | Check | Errors |
|---|---|---|---|---|---|---|---|
| alpha | FAIL | 03:00 | 1m 0s | 2 (1 MiB) | 0 | 0 differences, 10 matching | 3 |
| beta | OK | 03:01 | 0m 5s | 0 | 0 | 0 differences, 4 matching | 0 |
| gamma | FAIL (remote vault: not configured) | 03:01 | 0m 0s | 0 | 0 | — | 0 |

## alpha: `~/stuff` → `cloud:alpha`

- Log: `~/logs/20261122_030000_alpha.log` holds secret-file-name.pdf
"""

MSGLOG = """# Messages backup: 2026-11-22

## 03:30 run (scheduled (launcher)): OK

- Ledger: no loss reported
- Full log: `logs/backup-private-name.log`

| Source | Result | Files | Added | Archive |
|---|---|---|---|---|
| chat | **archived** | 3 | 1MB | `backups/chat/private-archive-name` |
| photos | skipped: archived 0.2 days ago |  |  |  |

## 12:30 run (scheduled (launcher)): STOPPED: archive photos failed

- Ledger: not reached

| Source | Result | Files | Added | Archive |
|---|---|---|---|---|
| chat | unchanged | 3 | 0 | same |
| photos | FAILED |  |  |  |
"""


def docs_dag(state):
    return {
        "id": "nightly", "description": "Nightly <copies> & more", "schedule": "0 3 * * *", "trigger": "launchd",
        "label": "com.example.nightly", "catchup": True, "state": state,
        "drift": {"file": "~/ext/backup.py", "dict": "TARGETS", "suffix": ".sync"},
        "tasks": [
            {"id": "preflight", "operator": "BashOperator", "role": "preflight"},
            {"id": "alpha.sync", "operator": "RcloneSyncOperator", "upstream": ["preflight"], "pool": "alpha"},
            {"id": "alpha.check", "operator": "RcloneCheckOperator", "upstream": ["alpha.sync"]},
            {"id": "beta.sync", "operator": "RcloneSyncOperator", "upstream": ["preflight"], "pool": "beta"},
            {"id": "beta.check", "operator": "RcloneCheckOperator", "upstream": ["beta.sync"]},
            {"id": "gamma.sync", "operator": "RcloneSyncOperator", "upstream": ["preflight"]},
            {"id": "gamma.check", "operator": "RcloneCheckOperator", "upstream": ["gamma.sync"]},
            {"id": "report", "operator": "PythonOperator", "role": "report", "trigger_rule": "all_done",
             "upstream": ["alpha.check", "beta.check", "gamma.check"]},
            {"id": "notify", "operator": "NotifyOperator", "role": "notify", "trigger_rule": "one_failed",
             "upstream": ["alpha.check", "beta.check", "gamma.check"]},
        ]}


def msg_dag():
    chain = ["guard", "doctor", "archive.chat", "archive.photos", "verify", "ledger"]
    tasks = []
    for i, tid in enumerate(chain):
        t = {"id": tid, "operator": "PythonOperator", "upstream": [chain[i - 1]] if i else []}
        if tid.startswith("archive.") or tid == "verify":
            t["trigger_rule"] = "none_failed"
        tasks.append(t)
    tasks += [{"id": "daily_log", "operator": "PythonOperator", "upstream": ["ledger"], "trigger_rule": "all_done"},
              {"id": "upload", "operator": "BashOperator", "upstream": ["ledger"], "status": "planned"}]
    return {"id": "chats", "schedule": "30 3,12 * * *", "trigger": "launchd",
            "state": {"kind": "messages_daily", "glob": "~/msglogs/20*.md"}, "tasks": tasks}


def mirror_dag():
    return {"id": "mirror", "schedule": "0 11 * * 0", "trigger": "launchd",
            "state": {"kind": "runs_log", "path": "~/logs/runs.log", "match": "only=- "},
            "tasks": [
                {"id": "list", "operator": "BashOperator", "role": "list"},
                {"id": "canary_commit", "operator": "BashOperator", "upstream": ["list"], "role": "canary_commit"},
                {"id": "push", "operator": "BashOperator", "upstream": ["canary_commit"], "role": "map", "map": "repos"},
                {"id": "canary_restore", "operator": "BashOperator", "upstream": ["push"], "trigger_rule": "all_done",
                 "role": "canary_restore"},
                {"id": "report", "operator": "BashOperator", "upstream": ["canary_restore"], "trigger_rule": "all_done",
                 "role": "report"}]}


def media_dag():
    return {"id": "media", "trigger": "manual",
            "state": {"kind": "summary_log", "glob": "~/cache/upload-*.log",
                      "steps": {"talks": "talks_up", "video + audio": "media_up"}},
            "tasks": [{"id": "talks_up", "operator": "S3UploadOperator"},
                      {"id": "media_up", "operator": "S3UploadOperator", "upstream": ["talks_up"], "trigger_rule": "all_done"},
                      {"id": "summary", "operator": "BashOperator", "upstream": ["media_up"], "trigger_rule": "all_done"}]}


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.home = Path(self.tmp.name) / "home"
        for d in ("reports", "msglogs", "logs", "cache", "ext"):
            (self.home / d).mkdir(parents=True)

    def tearDown(self):
        self.tmp.cleanup()

    def put(self, rel, text):
        p = self.home / rel
        p.write_text(text)
        return p


class GraphRules(unittest.TestCase):
    def test_validate_finds_unknown_upstream_bad_rule_duplicates_and_cycles(self):
        dag = {"tasks": [{"id": "a"}, {"id": "b", "upstream": ["zz"], "trigger_rule": "whenever"}, {"id": "a"}]}
        probs = " | ".join(G.validate(dag))
        self.assertIn("unknown upstream zz", probs)
        self.assertIn("unknown trigger_rule whenever", probs)
        self.assertIn("duplicate task id a", probs)
        cyc = {"tasks": [{"id": "a", "upstream": ["b"]}, {"id": "b", "upstream": ["a"]}]}
        self.assertEqual(G.validate(cyc), ["cycle in task dependencies"])
        self.assertIsNone(G.topo(cyc))
        self.assertEqual(G.validate(docs_dag({})), [])

    def test_failure_propagates_through_all_success_not_all_done(self):
        dag = docs_dag({})
        st = G.infer(dag, {"gamma.sync": "failed", "beta.check": "success"})
        self.assertEqual(st["gamma.check"], "upstream_failed")
        self.assertEqual(st["report"], "no_status")  # all_done: a failure upstream does not decide it
        self.assertEqual(st["beta.sync"], "success")  # beta.check ran, so its upstream succeeded
        self.assertEqual(st["preflight"], "success")

    def test_skipped_and_none_failed_and_planned(self):
        dag = msg_dag()
        st = G.infer(dag, {"archive.photos": "skipped", "verify": "failed"})
        self.assertEqual(st["archive.chat"], "success")
        self.assertEqual(st["guard"], "success")
        self.assertEqual(st["ledger"], "upstream_failed")
        self.assertEqual(st["upload"], "planned")
        self.assertEqual(st["daily_log"], "no_status")
        self.assertEqual(G.run_state(st, dag), "failed")

    def test_layout_puts_upstream_left_of_downstream(self):
        pos, w, h = G.layout(docs_dag({}))
        for t in docs_dag({})["tasks"]:
            for u in t.get("upstream") or []:
                self.assertLess(pos[u][0], pos[t["id"]][0], (u, t["id"]))
        self.assertGreater(w, 0)
        self.assertGreater(h, 0)


class Readers(Base):
    def test_backup_report_maps_sync_check_and_run_tasks(self):
        self.put("reports/20261122_030000.md", REPORT)
        self.put("reports/20261122_210000_watch.md", REPORT.replace("FAIL", "OK"))
        dag = docs_dag({"kind": "backup_report", "history": "~/reports/20*_[0-9][0-9][0-9][0-9][0-9][0-9].md"})
        runs = G.backup_runs(dag, self.home)
        self.assertEqual(len(runs), 1, "the _watch report is another DAG's")
        when, st, notes = runs[0]
        self.assertEqual(when, datetime(2026, 11, 22, 3, 0))
        self.assertEqual(st["alpha.sync"], "success")  # a check result means the sync passed
        self.assertEqual(st["alpha.check"], "failed")
        self.assertIn("3 errors", notes["alpha.check"])
        self.assertEqual(st["beta.check"], "success")
        self.assertEqual(st["gamma.sync"], "failed")
        self.assertEqual(notes["gamma.sync"], "remote vault: not configured")
        self.assertNotIn("gamma.check", st)
        self.assertEqual((st["preflight"], st["report"], st["notify"]), ("success", "success", "success"))
        ok = G.backup_states(dag, REPORT.replace("FAIL (remote vault: not configured)", "OK")
                             .replace("| alpha | FAIL", "| alpha | OK"))[1]
        self.assertEqual(ok["notify"], "skipped")

    def test_messages_daily_runs_ok_and_stopped(self):
        self.put("msglogs/2026-11-22.md", MSGLOG)
        runs = G.messages_runs(msg_dag(), self.home)
        self.assertEqual([r[0].strftime("%H:%M") for r in runs], ["12:30", "03:30"])
        late, early = runs[0][1], runs[1][1]
        self.assertEqual(late["archive.photos"], "failed")
        self.assertEqual(late["archive.chat"], "success")
        self.assertNotIn("ledger", late)
        self.assertEqual(late["daily_log"], "success")
        self.assertEqual(early["archive.photos"], "skipped")
        self.assertEqual(early["ledger"], "success")
        self.assertEqual(early["verify"], "success")
        warn = MSGLOG.replace("no loss reported", "WARNING: a source lost messages/notes since an earlier archive")
        st, notes = G.messages_states(msg_dag(), "OK, with a ledger warning", warn.split("## 12:30")[0])
        self.assertEqual(st["ledger"], "failed")
        self.assertIn("exit 3", notes["ledger"])
        full = G.infer(msg_dag(), dict(late))
        self.assertEqual(full["verify"], "upstream_failed")
        self.assertEqual(full["doctor"], "success")

    def test_messages_unknown_stop_step_is_flagged_not_guessed(self):
        self.put("msglogs/2026-11-22.md", "## 09:00 run (manual): STOPPED: teleport failed\n")
        _when, st, notes = G.messages_runs(msg_dag(), self.home)[0]
        self.assertNotIn("failed", st.values())
        self.assertIn("_run", notes)

    def test_runs_log_full_runs_only(self):
        self.put("logs/runs.log",
                 "2026-11-15T11:00:01 trigger=launchd mode=push only=- repos=0 exit=2 report=-\n"
                 "2026-11-20T09:00:00 trigger=manual mode=push only=one,two repos=2 ok=2 failed=0 exit=0\n"
                 "2026-11-22T11:00:05 trigger=launchd mode=push only=- repos=12 ok=10 created=0 empty=1 "
                 "failed=1 drift=0 exit=1 secs=60 report=/x/r.md canary=ok\n")
        runs = G.runs_log_runs(mirror_dag(), self.home)
        self.assertEqual(len(runs), 2)
        _w, st, notes = runs[0]
        self.assertEqual(st["push"], "failed")
        self.assertEqual(notes["push"], "10 ok, 1 failed, 1 empty")
        self.assertEqual((st["canary_commit"], st["canary_restore"], st["report"]), ("success",) * 3)
        _w, st, notes = runs[1]
        self.assertEqual(st, {"list": "failed"})
        self.assertIn("exit 2", notes["list"])

    def test_summary_log(self):
        self.put("cache/upload-20261101-101010.log", "x\n== media-backup (execute): talks OK, video + audio FAILED\n")
        _w, st, _n = G.summary_runs(media_dag(), self.home)[0]
        self.assertEqual(st, {"talks_up": "success", "media_up": "failed", "summary": "success"})

    def test_drift_reads_dict_keys_and_skips_comments(self):
        self.put("ext/backup.py", 'X = 1\nTARGETS = {\n    "alpha": (1, 2),\n    "beta": (3,\n             4),\n'
                                  '    "delta": (5, 6),\n    # "omega": (7, 8),\n}\n')
        dr = G.drift(docs_dag({}), self.home)
        self.assertTrue(dr["checked"])
        self.assertEqual(dr["missing"], ["delta"])
        self.assertEqual(dr["extra"], ["gamma"])
        self.assertFalse(G.drift(dict(docs_dag({}), drift={"file": "~/nope.py", "dict": "T"}), self.home)["checked"])


class Page(Base):
    def catalog(self):
        bad = {"id": "broken", "tasks": [{"id": "a", "upstream": ["missing"]}]}
        return {"flows": [], "dags": {
            "pools": {"alpha": {"slots": 1, "doc": "lock file"}},
            "datasets": [{"id": "d", "label": "~/stuff", "producers": [], "consumers": ["nightly.alpha.sync"]}],
            "dags": [docs_dag({"kind": "backup_report", "history": "~/reports/20*.md"}), msg_dag(), mirror_dag(),
                     media_dag(), bad]}}

    def test_section_renders_states_escapes_and_never_shows_log_lines(self):
        self.put("reports/20261122_030000.md", REPORT)
        self.put("msglogs/2026-11-22.md", MSGLOG)
        g = G.collect_dags(self.catalog(), self.home, datetime(2026, 11, 22, 12, 0))
        html = G.section_dags(g)
        self.assertIn('id="dags"', html)
        self.assertIn("Nightly &lt;copies&gt; &amp; more", html)
        self.assertNotIn("<copies>", html)
        self.assertIn("st-failed", html)
        self.assertIn("st-upstream_failed", html)
        self.assertIn("Failed tasks in the latest runs", html)
        self.assertIn("Catalog error", html)
        self.assertIn("unknown upstream missing", html)
        for leak in ("secret-file-name", "private-archive-name", "backup-private-name"):
            self.assertNotIn(leak, html)
        self.assertNotIn("http", html.replace("http-equiv", ""))
        self.assertIn("<svg", html)
        self.assertIn("Pools", html)
        self.assertIn("~/stuff", html)

    def test_no_dags_section(self):
        self.assertIn("no <code>dags</code> section", G.section_dags(G.collect_dags({}, self.home, None)))

    def test_flows_map_end_to_end(self):
        self.put("reports/20261122_030000.md", REPORT)
        cat = Path(self.tmp.name) / "catalog.json"
        cat.write_text(json.dumps(self.catalog()))
        env = dict(os.environ, HOME=str(self.home), DEV_ROOT=str(self.home / "dev"), NOW="2026-11-22T12:00:00",
                   FLOWS_CATALOG=str(cat), FLOWS_OUT=str(Path(self.tmp.name) / "out"), TMUTIL="/usr/bin/false",
                   LAUNCHCTL="/usr/bin/true", BACKUP_STATE_DIR=str(self.home / "state"), FLOWS_REPO=str(REPO),
                   DAILY_OUT=str(self.home / "daily"))
        r = subprocess.run([sys.executable, str(MAP), "--stdout"], check=False, env=env, capture_output=True, text=True, timeout=60)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn('data-view="dags"', r.stdout)
        self.assertIn('id="dag-nightly"', r.stdout)
        r = subprocess.run([sys.executable, str(MAP), "--json"], check=False, env=env, capture_output=True, text=True, timeout=60)
        d = json.loads(r.stdout)["dags"]
        nightly = next(x for x in d["dags"] if x["id"] == "nightly")
        self.assertEqual(nightly["latest"]["state"], "failed")
        self.assertEqual(nightly["latest"]["states"]["gamma.check"], "upstream_failed")


if __name__ == "__main__":
    verbose = "--verbose" in sys.argv
    sys.argv = [sys.argv[0]]
    unittest.main(verbosity=2 if verbose else 1)
