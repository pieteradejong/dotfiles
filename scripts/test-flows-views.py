#!/usr/bin/env python3
"""test-flows-views.py — tests for scripts/app/flows_views.py, the Scripts graph and Run history (D95).

Hermetic: each case builds a fake repo (bin/, scripts/, claude/, test.sh, design-decisions.md),
a fake HOME with invented logs, daily reports and a catalog, and runs scripts/app/flows.py over
them through its env vars, or calls the module's functions directly. NOW is fixed to Sunday
2026-11-22 12:00. Every fixture name is invented. One case reads the real repo's scripts (code
only, never the private catalog or job state) to pin the edges that must and must not appear.

Usage:  scripts/test-flows-views.py [--verbose]     Exit: 0 all passed, 1 otherwise.
"""

import hashlib
import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import unittest
from datetime import datetime, timedelta
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
MAP = REPO / "scripts" / "app" / "flows.py"
NOW = "2026-11-22T12:00:00"
NOW_DT = datetime(2026, 11, 22, 12, 0, 0)


def load_views():
    spec = importlib.util.spec_from_file_location("flows_views_t", REPO / "scripts" / "app" / "flows_views.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


V = load_views()


def ts(s):
    return datetime.strptime(s, "%Y-%m-%d %H:%M").timestamp()


class Fixture:
    """A fake repo and HOME. Paths in the catalog use ~ so they expand to the fake HOME."""

    def __init__(self, root):
        self.root = root
        self.repo = root / "repo"
        self.home = root / "home"
        for d in ("bin", "scripts", "scripts/lib", "claude/hooks", "docs"):
            (self.repo / d).mkdir(parents=True, exist_ok=True)
        for d in ("logs", "reports/daily", "notes/tools", "ext", "state"):
            (self.home / d).mkdir(parents=True, exist_ok=True)

    def script(self, rel, text, mode=0o755, base=None):
        p = (base or self.repo) / rel
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(text)
        p.chmod(mode)
        return p

    def touch(self, rel, text="", when=None):
        p = self.home / rel
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(text)
        if when:
            os.utime(p, (ts(when), ts(when)))
        return p


def build_repo(fx):
    r = fx.repo
    # wrapper → python script; the script names its own wrapper in its usage text and argv
    fx.script("bin/report", '#!/usr/bin/env bash\nexec python3 "$(dirname "$0")/../scripts/report.py" "$@"\n')
    fx.script("scripts/report.py", '#!/usr/bin/env python3\n"""report.py — mentions ghost.sh and bin/flows in its docstring."""\n'
              'import argparse, subprocess\nfrom pathlib import Path\nREPO = Path(__file__).parent.parent\n'
              'NOTIFY = REPO / "bin" / "notify-x"\nPROG = "report"\n'
              'def main():\n    """Calls nothing named painter.py here."""\n'
              '    p = argparse.ArgumentParser(description="see unused.sh")\n'
              '    p.add_argument("--x", help="like quiet.sh")\n'
              '    print("hint: run painter.py by hand")\n'
              '    subprocess.run([str(REPO / "scripts" / "painter.py")])\n')
    fx.script("scripts/painter.py", '#!/usr/bin/env python3\nimport importlib.util\n'
              'SPEC = "report.py"  # loads the report helpers back: a cycle\n')
    fx.script("bin/notify-x", "#!/bin/sh\nexit 0\n")
    fx.script("bin/flows", "#!/bin/sh\nexit 0\n")
    fx.script("bin/llm", "#!/bin/sh\nexit 0\n")
    for name in ("ghost.sh", "unused.sh", "quiet.sh", "echoed.sh", "heredoc.sh", "commented.sh"):
        fx.script(f"scripts/{name}", "#!/bin/sh\nexit 0\n")
    fx.script("scripts/clean.sh", "#!/usr/bin/env bash\n# clean.sh — calls commented.sh only in this comment\n"
              '. "$(dirname "$0")/lib/common.sh"\n'
              'echo "then run echoed.sh"\nwarn_ "or quiet.sh"\n'
              "cat <<EOF\nUsage: heredoc.sh is only in usage text\nEOF\n"
              'CFG="$HOME/config/llm/lineup"\n'
              '"$(dirname "$0")/helper.sh" --go\n')
    fx.script("scripts/helper.sh", "#!/usr/bin/env bash\nexit 0\n")
    fx.script("scripts/lib/common.sh", "# sourced library, not executable\n", mode=0o644)
    fx.script("scripts/test-report.py", "#!/usr/bin/env python3\n")
    fx.script("claude/hooks/on-stop.sh", '#!/bin/sh\n"$HOME/dev/x/bin/flows"\n')
    (r / "claude" / "settings.json").write_text(json.dumps({"hooks": {"Stop": [
        {"hooks": [{"type": "command", "command": str(r / "claude/hooks/on-stop.sh")}]}]}}))
    (r / "test.sh").write_text("#!/usr/bin/env bash\nrun_suite reports python3 scripts/test-report.py $VERBOSE\n"
                               "run_suite cleaning bash scripts/test-clean.sh\n")
    (r / "docs" / "design-decisions.md").write_text(
        "# Decisions\n\n## D1 — report.py is written · 2026-01-01\n\nscripts/report.py does it. The flows are many.\n\n"
        "## D2 — the `flows` command · 2026-01-02\n\nbin/flows opens it; clean.sh runs nightly.\n")
    # a script outside the repo: names notify-x as a bare string (cross-tree, does not count) and
    # ~/notes the folder (not the notes tool), and calls the notes tool by path
    fx.script("notes/tools/notes", "#!/bin/sh\nexit 0\n", base=fx.home)
    fx.script("ext/backup.py", '#!/usr/bin/env python3\nBUCKET = "notify-x"\nSRC = "~/notes"\n'
              'TOOL = "~/notes/tools/notes"\n', base=fx.home)
    fx.script("ext/folder.sh", '#!/bin/sh\nrsync "$HOME/notes" /tmp/x\n', base=fx.home)


CATALOG = {
    "sources": {"docs": "~/docs"},
    "destinations": {"cloud": {"label": "Cloud <A>", "offsite": True}},
    "flows": [
        {"id": "nightly", "name": "Nightly report", "kind": "maintenance",
         "trigger": {"type": "schedule", "label": "com.example.report", "times": ["07:00"], "days": "daily"},
         "script": "REPO/bin/report", "log": "~/reports/daily/",
         "checks": [{"newest": "~/reports/daily/daily-*.json"}]},
        {"id": "clean", "name": "Weekly clean", "kind": "maintenance",
         "trigger": {"type": "schedule", "label": "com.example.clean", "times": ["09:00"], "days": "sun"},
         "script": "REPO/scripts/clean.sh", "log": "",
         "checks": [{"launchd": "com.example.clean", "ok_exit": [0, 1]}]},
        {"id": "cloud", "name": "Docs to cloud </script><b>", "kind": "backup", "sources": ["docs"], "dests": ["cloud"],
         "trigger": {"type": "schedule", "label": "com.example.backup", "times": ["03:00"], "days": "daily"},
         "script": "~/ext/backup.py --execute", "log": "~/logs/",
         "runs": {"glob": ["~/logs/*_cloud.log"], "fail": "ERROR :|Failed to "},
         "checks": [{"state": "cloud"}]},
        {"id": "thrice", "name": "Three a day", "kind": "backup", "sources": ["docs"], "dests": ["cloud"],
         "trigger": {"type": "schedule", "label": "com.example.thrice", "times": ["03:30", "12:30", "18:30"], "days": "daily"},
         "script": "~/ext/folder.sh", "log": "", "checks": [{"launchd": "com.example.thrice"}]},
        {"id": "utc", "name": "UTC-stamped", "kind": "backup", "sources": ["docs"], "dests": ["cloud"],
         "trigger": {"type": "schedule", "times": ["05:00"], "days": "daily"}, "script": "~/ext/folder.sh",
         "log": "", "runs": {"glob": "~/logs/run-*.log"}},
        {"id": "ghostly", "name": "Never ran", "kind": "backup", "sources": ["docs"], "dests": ["cloud"],
         "trigger": {"type": "schedule", "times": ["04:00"], "days": "daily"}, "script": "~/ext/missing.sh",
         "log": "", "checks": [{"state": "ghostly"}]},
        {"id": "notes-sync", "name": "Notes sync", "kind": "backup", "sources": ["docs"], "dests": ["cloud"],
         "trigger": {"type": "manual"}, "script": "~/notes/tools/notes --sync", "log": ""},
        {"id": "push", "name": "Git push", "kind": "backup", "sources": ["docs"], "dests": ["cloud"],
         "trigger": {"type": "manual"}, "script": "git push", "log": ""},
    ],
    "coverage": [], "not_backed_up": [],
}


def daily_json(fx, day, jobs):
    p = fx.home / "reports" / "daily" / f"daily-{day}.json"
    p.write_text(json.dumps({"date": day, "jobs": jobs}))
    os.utime(p, (ts(day + " 07:00"), ts(day + " 07:00")))


def tree_state(root):
    out = {}
    for dp, _dn, fn in os.walk(root):
        for f in fn:
            p = os.path.join(dp, f)
            st = os.lstat(p)
            with open(p, "rb") as fh:
                out[p] = (hashlib.sha256(fh.read()).hexdigest(), st.st_mtime_ns, st.st_mode)
    return out


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.fx = Fixture(Path(self.tmp.name))
        build_repo(self.fx)
        cat = json.loads(json.dumps(CATALOG).replace("REPO/", str(self.fx.repo) + "/"))
        (self.fx.root / "catalog.json").write_text(json.dumps(cat))
        self.catalog = cat
        h = self.fx.home
        # runs of the nightly backup: 20, 21 ok; 22 failed; 18 outside a 3-day window; 19 missing
        self.fx.touch("logs/20261118_030000_cloud.log", "fine\n", "2026-11-18 03:10")
        self.fx.touch("logs/20261120_030000_cloud.log", "copied secret-name.pdf\n", "2026-11-20 03:05")
        self.fx.touch("logs/20261121_030000_cloud.log", "ok\n", "2026-11-21 03:40")
        self.fx.touch("logs/20261122_030000_cloud.log", "2026/11/22 ERROR : private-file.txt: boom\n", "2026-11-22 03:02")
        self.fx.touch("logs/20261122_030000_other.log", "ERROR : not this flow\n", "2026-11-22 03:02")
        self.fx.touch("logs/run-20261122T040000Z.log", "", "2026-11-22 05:01")
        # daily reports: one per day from the 20th; the 21st's report is missing
        for day, ex in (("2026-11-20", 0), ("2026-11-22", 1)):
            daily_json(self.fx, day, [
                {"label": "com.example.clean", "last_run": "2026-11-22 09:00:30" if day == "2026-11-22" else "2026-11-15 09:00:10", "last_exit": ex},
                {"label": "com.example.thrice", "last_run": f"{day} 03:31:00", "last_exit": 0}])
        self.fx.touch("bin/launchctl", "#!/bin/sh\nprintf 'PID\\tStatus\\tLabel\\n-\\t1\\tcom.example.clean\\n'\n").chmod(0o755)
        self.env = dict(os.environ, HOME=str(h), DEV_ROOT=str(h / "dev"), NOW=NOW, FLOWS_REPO=str(self.fx.repo),
                        FLOWS_CATALOG=str(self.fx.root / "catalog.json"),
                        BACKUP_STATE_DIR=str(h / "state"), LAUNCHCTL=str(h / "bin/launchctl"), TMUTIL="/usr/bin/false",
                        DAILY_OUT=str(h / "reports" / "daily"), FLOWS_DAYS="3")

    def tearDown(self):
        self.tmp.cleanup()

    def run_map(self, *args, env=None):
        return subprocess.run([sys.executable, str(MAP), *args], check=False, env=env or self.env,
                              capture_output=True, text=True, timeout=60)

    def data(self, env=None):
        r = self.run_map("--json", env=env)
        self.assertEqual(r.returncode, 0, r.stderr)
        return json.loads(r.stdout)

    def graph(self):
        g = self.data()["graph"]
        lab = {n["key"]: n for n in g["nodes"]}
        calls = {(os.path.basename(lab[e["from"]].get("path", "")), os.path.basename(lab[e["to"]].get("path", "")))
                 for e in g["edges"] if e["kind"] == "calls"}
        return g, lab, calls

    def row(self, d, fid):
        return next(r for r in d["runs"]["rows"] if r["id"] == fid)


class GraphTest(Base):
    def test_triggers_start_scripts_and_scripts_write_outputs(self):
        g, lab, _ = self.graph()
        starts = {(lab[e["from"]]["label"], lab[e["to"]]["label"]) for e in g["edges"] if e["kind"] == "starts"}
        self.assertTrue(any(b == "report" and "com.example.report" in a for a, b in starts))
        self.assertTrue(any(b == "clean.sh" for _a, b in starts))
        self.assertTrue(any(a == "Claude Code: Stop" and b == "on-stop.sh" for a, b in starts))
        writes = {(lab[e["from"]]["label"], lab[e["to"]]["label"]) for e in g["edges"] if e["kind"] == "writes"}
        self.assertIn(("backup.py", "Cloud <A>"), writes)
        self.assertIn(("report", "daily/"), writes)

    def test_plain_command_and_missing_script_are_command_nodes(self):
        _g, lab, _ = self.graph()
        kinds = {n["label"]: n["kind"] for n in lab.values()}
        self.assertEqual(kinds.get("git push"), "command")
        self.assertEqual(kinds.get("~/ext/missing.sh"), "command")

    def test_python_references_count_code_not_docs(self):
        _g, _lab, calls = self.graph()
        self.assertIn(("report", "report.py"), calls)          # the wrapper runs the script
        self.assertIn(("report.py", "painter.py"), calls)      # REPO / "scripts" / "painter.py"
        self.assertIn(("report.py", "notify-x"), calls)        # REPO / "bin" / "notify-x", same repo
        for ghost in ("ghost.sh", "unused.sh", "quiet.sh", "flows"):
            self.assertNotIn(("report.py", ghost), calls, ghost)   # docstring, description=, help=, print()

    def test_script_never_points_back_at_its_own_wrapper(self):
        _g, _lab, calls = self.graph()
        self.assertNotIn(("report.py", "report"), calls)

    def test_shell_references_skip_comments_messages_and_heredocs(self):
        _g, _lab, calls = self.graph()
        self.assertIn(("clean.sh", "helper.sh"), calls)
        for name in ("commented.sh", "echoed.sh", "quiet.sh", "heredoc.sh", "llm", "common.sh"):
            self.assertNotIn(("clean.sh", name), calls, name)

    def test_one_word_names_need_their_folder_and_cross_tree_needs_a_path(self):
        _g, _lab, calls = self.graph()
        self.assertIn(("backup.py", "notes"), calls)        # ~/notes/tools/notes
        self.assertNotIn(("folder.sh", "notes"), calls)     # "$HOME/notes" is the folder
        self.assertNotIn(("backup.py", "notify-x"), calls)  # a bare string in another tree
        self.assertIn(("on-stop.sh", "flows"), calls)       # .../bin/flows from a hook

    def test_libraries_are_not_nodes_and_tests_are_not_scripts(self):
        _g, lab, _ = self.graph()
        labels = {n["label"] for n in lab.values()}
        self.assertNotIn("common.sh", labels)
        self.assertNotIn("test-report.py", labels)

    def test_columns_follow_shortest_distance_and_cycles_end(self):
        _g, lab, calls = self.graph()
        depth = {n["label"]: n.get("depth") for n in lab.values() if n["kind"] == "script"}
        self.assertEqual(depth["report"], 0)
        self.assertEqual(depth["report.py"], 1)
        self.assertEqual(depth["painter.py"], 2)
        self.assertIn(("painter.py", "report.py"), calls)  # the cycle is drawn, and the run ended

    def test_status_suites_and_decisions(self):
        _g, lab, _ = self.graph()
        by = {n["label"]: n for n in lab.values() if n["kind"] == "script"}
        self.assertEqual(by["report.py"]["suite"], "reports")
        self.assertEqual(by["clean.sh"]["suite"], "cleaning")
        self.assertEqual(by["report.py"]["decisions"], ["D1"])
        self.assertEqual(by["flows"]["decisions"], ["D2"])     # the bare word "flows" in D1 doesn't count
        self.assertEqual(by["painter.py"]["status"], "helper")
        self.assertEqual(by["clean.sh"]["status"], "ok")  # launchd exit 1 is in the flow's ok_exit
        self.assertEqual(by["notify-x"]["suite"], "bin")

    def test_graph_page_escapes_and_embeds_safe_json(self):
        r = self.run_map("--stdout")
        self.assertEqual(r.returncode, 0, r.stderr)
        page = r.stdout
        self.assertIn('id="graph"', page)
        self.assertIn('id="runs"', page)
        self.assertIn("<svg class=\"graph\"", page)
        self.assertNotIn("Cloud <A>", page)
        self.assertIn("Cloud &lt;A&gt;", page)
        data = page.split('id="graph-data">', 1)[1].split("</script>", 1)[0]
        self.assertNotIn("<", data)
        json.loads(data)
        self.assertNotIn("</script><b>", page.split("<script", 1)[0])
        self.assertNotRegex(page, r"(?i)(src|href)=\"?https?:")
        self.assertIn("strip.scrollLeft=strip.scrollWidth", page)  # the run strip opens at today


class RunsTest(Base):
    def test_log_runs_status_duration_and_window(self):
        row = self.row(self.data(), "cloud")
        starts = [r["start"] for r in row["runs"]]
        self.assertEqual(starts, ["2026-11-20 03:00", "2026-11-21 03:00", "2026-11-22 03:00"])  # 18th is outside
        st = {r["start"][:10]: r["status"] for r in row["runs"]}
        self.assertEqual(st, {"2026-11-20": "ok", "2026-11-21": "ok", "2026-11-22": "failing"})
        self.assertEqual(row["runs"][0]["secs"], 300)
        self.assertEqual(row["runs"][1]["secs"], 2400)
        self.assertEqual(row["failed"], 1)
        self.assertEqual(row["missed"], [])
        self.assertEqual(row["expected"], 3)

    def test_missed_slot_is_found_and_old_slots_need_evidence(self):
        os.remove(self.fx.home / "logs/20261121_030000_cloud.log")
        row = self.row(self.data(), "cloud")
        self.assertEqual(row["missed"], ["2026-11-21 03:00"])
        # no evidence before the 22nd: the 20th and 21st are not judged
        for f in ("logs/20261120_030000_cloud.log", "logs/20261118_030000_cloud.log"):
            os.remove(self.fx.home / f)
        row = self.row(self.data(), "cloud")
        self.assertEqual(row["missed"], [])
        self.assertIn("judged from 2026-11-22", row["note"])

    def test_utc_stamp_is_shown_in_local_time(self):
        row = self.row(self.data(), "utc")
        want = datetime(2026, 11, 22, 4, 0, tzinfo=__import__("datetime").timezone.utc).astimezone().strftime("%Y-%m-%d %H:%M")
        self.assertEqual(row["runs"][0]["start"], want)
        self.assertEqual(row["runs"][0]["status"], "ran")

    def test_newest_glob_files_are_runs(self):
        row = self.row(self.data(), "nightly")
        self.assertEqual([r["start"] for r in row["runs"]], ["2026-11-20 07:00", "2026-11-22 07:00"])
        self.assertEqual(row["missed"], ["2026-11-21 07:00"])

    def test_daily_reports_give_runs_and_honour_ok_exit(self):
        row = self.row(self.data(env=dict(self.env, FLOWS_DAYS="14")), "clean")
        self.assertEqual([(r["start"], r["status"]) for r in row["runs"]],
                         [("2026-11-15 09:00", "ok"), ("2026-11-22 09:00", "ok")])  # exit 1 is in ok_exit
        cat = json.loads((self.fx.root / "catalog.json").read_text())
        cat["flows"][1]["checks"][0]["ok_exit"] = [0]
        (self.fx.root / "catalog.json").write_text(json.dumps(cat))
        row = self.row(self.data(env=dict(self.env, FLOWS_DAYS="14")), "clean")
        self.assertEqual(row["runs"][-1]["status"], "failing")

    def test_old_daily_rows_do_not_move_the_start_of_per_run_logs(self):
        # an older job under the same label left a daily-report row on the 20th; per-run logs start
        # on the 22nd, so the 20th and 21st are not judged as missed
        for f in ("logs/20261118_030000_cloud.log", "logs/20261120_030000_cloud.log", "logs/20261121_030000_cloud.log"):
            os.remove(self.fx.home / f)
        cat = json.loads((self.fx.root / "catalog.json").read_text())
        cat["flows"][2]["runs"]["daily"] = True
        (self.fx.root / "catalog.json").write_text(json.dumps(cat))
        daily_json(self.fx, "2026-11-20", [{"label": "com.example.backup", "last_run": "2026-11-20 03:01:00", "last_exit": 6}])
        row = self.row(self.data(), "cloud")
        self.assertEqual(row["missed"], [])
        self.assertEqual([(r["start"][:10], r["status"]) for r in row["runs"]],
                         [("2026-11-20", "failing"), ("2026-11-22", "failing")])

    def test_scripts_are_grouped_under_their_trigger(self):
        page = self.run_map("--stdout").stdout
        graph = page[page.index('<svg class="graph"'):page.index("</svg>", page.index('<svg class="graph"'))]
        ys = {}
        for label in ("report", "clean.sh", "backup.py"):
            i = graph.index(f">{label}</text>")
            ys[label] = float(graph[:i].rsplit(' y="', 1)[1].split('"', 1)[0])
        # backup (com.example.backup) < clean (com.example.clean) < report (com.example.report)
        self.assertLess(ys["backup.py"], ys["clean.sh"])
        self.assertLess(ys["clean.sh"], ys["report"])

    def test_trigger_since_limits_judging(self):
        os.remove(self.fx.home / "logs/20261121_030000_cloud.log")
        self.assertEqual(self.row(self.data(), "cloud")["missed"], ["2026-11-21 03:00"])
        cat = json.loads((self.fx.root / "catalog.json").read_text())
        cat["flows"][2]["trigger"]["since"] = "2026-11-22"
        (self.fx.root / "catalog.json").write_text(json.dumps(cat))
        row = self.row(self.data(), "cloud")
        self.assertEqual(row["missed"], [])
        self.assertIn("judged from 2026-11-22", row["note"])

    def test_coarse_evidence_judges_days_not_slots(self):
        row = self.row(self.data(), "thrice")
        self.assertIn("one-run-a-day", row["note"])
        self.assertEqual(row["expected"], 7)  # 20th ×3, 21st ×3, 22nd 03:30 (12:30 is after NOW)
        self.assertEqual(row["missed"], ["2026-11-21 03:30"])  # one per day, at its first slot

    def test_no_evidence_is_not_judged(self):
        row = self.row(self.data(), "ghostly")
        self.assertEqual(row["runs"], [])
        self.assertEqual(row["missed"], [])
        self.assertIn("not judged", row["note"])

    def test_page_shows_no_file_names_or_log_lines(self):
        page = self.run_map("--stdout").stdout
        for secret in ("secret-name.pdf", "private-file.txt", "20261122_030000_cloud.log", "boom", "not this flow"):
            self.assertNotIn(secret, page)

    def test_days_setting_changes_the_window(self):
        d = self.data(env=dict(self.env, FLOWS_DAYS="7"))
        self.assertEqual(d["runs"]["since"], "2026-11-16")
        self.assertEqual(self.row(d, "cloud")["runs"][0]["start"][:10], "2026-11-18")

    def test_nothing_under_the_inputs_changes(self):
        before = tree_state(self.fx.root)
        self.assertEqual(self.run_map("--json").returncode, 0)
        self.assertEqual(self.run_map("--stdout").returncode, 0)
        self.assertEqual(tree_state(self.fx.root), before)  # and no page file beside them (D125)


class UnitTest(unittest.TestCase):
    def test_expected_slots_daily_weekly_and_unscheduled(self):
        since, until = datetime(2026, 11, 16), NOW_DT
        self.assertEqual(len(V.expected_slots({"type": "schedule", "times": ["03:00"], "days": "daily"}, since, until)), 7)
        self.assertEqual(V.expected_slots({"type": "schedule", "times": ["09:00"], "days": "sun"}, since, until),
                         [datetime(2026, 11, 22, 9, 0)])
        self.assertEqual(V.expected_slots({"type": "schedule", "times": ["12:00"], "days": "monthly", "day": 1},
                                          datetime(2026, 10, 2), until), [datetime(2026, 11, 1, 12, 0)])
        self.assertEqual(V.expected_slots({"type": "watch"}, since, until), [])
        self.assertEqual(V.expected_slots({"type": "schedule", "times": ["bad"], "days": "daily"}, since, until), [])

    def test_young_slot_is_not_judged(self):
        slots = [NOW_DT - timedelta(minutes=30)]
        self.assertEqual(V.missed_slots(slots, [], NOW_DT, datetime(2026, 1, 1)), [])
        slots = [NOW_DT - timedelta(hours=2)]
        self.assertEqual(V.missed_slots(slots, [], NOW_DT, datetime(2026, 1, 1)), slots)

    def test_late_run_after_sleep_still_counts(self):
        slot = datetime(2026, 11, 21, 3, 0)
        run = {"start": datetime(2026, 11, 21, 8, 15), "secs": None, "status": "ok", "source": "log"}
        self.assertEqual(V.missed_slots([slot], [run], NOW_DT, datetime(2026, 1, 1)), [])
        nxt = slot + timedelta(days=1)  # the next slot has no run of its own: that one is missed
        self.assertEqual(V.missed_slots([slot, nxt], [run], NOW_DT, datetime(2026, 1, 1)), [nxt])

    def test_merge_keeps_worst_and_log_details(self):
        t = datetime(2026, 11, 21, 3, 0)
        merged = V.merge_runs([
            {"start": t, "secs": None, "status": "ok", "source": "daily report"},
            {"start": t + timedelta(minutes=5), "secs": 60, "status": "failing", "source": "log"},
            {"start": t + timedelta(hours=2), "secs": None, "status": "ok", "source": "output"}])
        self.assertEqual(len(merged), 2)
        self.assertEqual((merged[0]["status"], merged[0]["secs"], merged[0]["source"]), ("failing", 60, "log"))

    def test_stamps(self):
        self.assertEqual(V.stamp("20261122_030000_x.log"), datetime(2026, 11, 22, 3, 0, 0))
        self.assertEqual(V.stamp("mac-maintenance-2026-11-21-203323.md"), datetime(2026, 11, 21, 20, 33, 23))
        self.assertIsNone(V.stamp("security-audit-2026-11-22.md"))  # date only: the file time is better
        self.assertIsNone(V.stamp("notes.log"))

    def test_command_path(self):
        h = Path("/h")
        self.assertEqual(V.command_path("~/x/run.sh --go", h), "/h/x/run.sh")
        self.assertEqual(V.command_path("$HOME/dev/a.sh", h), "/h/dev/a.sh")
        self.assertEqual(V.command_path("/usr/bin/env python3 /h/b.py --x", h), "/h/b.py")
        self.assertIsNone(V.command_path("git push", h))
        self.assertIsNone(V.command_path("-", h))

    def test_duration_text(self):
        self.assertEqual([V.dur(x) for x in (None, 30, 300, 9000)], ["—", "30 s", "5 min", "2.5 h"])

    def test_module_writes_nothing(self):
        src = (REPO / "scripts" / "app" / "flows_views.py").read_text()
        for bad in ("write_text(", "write_bytes(", '"w"', "'w'", '"a"', "os.remove", "unlink(", "rename(",
                    "shutil", "os.utime", "chmod("):
            self.assertNotIn(bad, src, bad)


class ShellCommentTest(unittest.TestCase):
    def test_trailing_comments_name_nothing(self):
        lines = V._sh_lines('ONLY="${5:-}"   # dev-audit.sh --only\nn=${#a}; f=$#\nx="a # b" y.sh\n'
                            'z="q\\"#" w.sh # c.sh\n')
        self.assertEqual(lines, ['ONLY="${5:-}"', "n=${#a}; f=$#", 'x="a # b" y.sh', 'z="q\\"#" w.sh'])


class RealRepoTest(unittest.TestCase):
    """Reads this repo's own scripts (code only): edges that must exist and false ones that must not."""

    def test_known_edges(self):
        names = ("daily-report.py", "security-audit.sh", "notes-app.py", "app/daily.py", "app/flows.py",
                 "app/web.py", "app/control-room.py", "app/kit.py", "app/status.py")
        roots = {os.path.realpath(REPO / "scripts" / n) for n in names}
        universe = V.known_scripts(REPO, roots)
        refs = {r: {os.path.basename(x) for x in V.references(r, universe, REPO)} for r in sorted(roots)}
        def b(n):
            return refs[os.path.realpath(REPO / "scripts" / n)]
        self.assertTrue(roots <= universe)  # the control room's modules are nodes without the executable bit
        self.assertNotIn("test-control-room.py", {os.path.basename(x) for x in universe})
        # an import is an edge (D125): beside the script, or in the folder it puts on sys.path
        self.assertEqual(b("daily-report.py"), {"daily.py"})
        self.assertLessEqual({"kit.py", "dashboard.py"}, b("notes-app.py"))
        self.assertLessEqual({"status.py", "dashboard.py", "notify-local"}, b("app/daily.py"))
        self.assertLessEqual({"daily.py", "flows_views.py", "flows_dags.py", "kit.py"}, b("app/flows.py"))
        self.assertLessEqual({"agents.py", "models.py", "web.py", "kit.py"}, b("app/control-room.py"))
        # and imports run one way: nothing the daily report needs imports it back
        self.assertEqual(b("app/kit.py"), set())
        self.assertEqual(b("app/status.py"), set())
        self.assertNotIn("flows.py", b("app/daily.py"))
        self.assertNotIn("control-room.py", b("app/web.py"))
        self.assertIn("dev-audit.sh", b("security-audit.sh"))
        self.assertIn("gate.sh", b("security-audit.sh"))
        self.assertNotIn("rcdev", b("app/daily.py"))
        render = str(REPO / "scripts" / "audit" / "render-report.sh")
        if os.path.exists(render):
            self.assertNotIn("dev-audit.sh", {os.path.basename(x) for x in V.references(render, universe, REPO)})


if __name__ == "__main__":
    verbose = "--verbose" in sys.argv
    sys.argv = [sys.argv[0]]
    unittest.main(verbosity=2 if verbose else 1)
