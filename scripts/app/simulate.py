#!/usr/bin/env python3
"""simulate.py — the control room over an invented machine, saved as a static site (D134).

For each of eight days of a made-up week it builds a throwaway folder that stands in for a whole
Mac (launchd jobs, Claude sessions, daily reports, audit reports, templates, models, a flows
catalog), starts the real control-room.py against it with every input pointed there, fetches every
tab, and writes the pages to OUT/f0 … f7. The pages are the real ones, drawn by the real code;
only the data is invented. Nothing of this machine is read: HOME and every path the app knows are
replaced, ps and launchctl are stubs, and the result is scanned for this machine's names before
anything is kept.

Each page gets a banner ("Simulated data", the day, a pause button), a footer, a noindex tag, and
a small script that moves to the same tab of the next day every few seconds, round and round.

Usage:  scripts/app/simulate.py --out DIR [--holder NAME] [--seconds N] [--days N] [--keep-work DIR]
Exit:   0 written · 1 a page failed or the scan found a real name (nothing is kept) · 2 bad usage
Story:  day 4 a photo backup fails (expired token), day 5 it is still failing, day 6 it is fixed;
        day 7 the templates are bumped. Told in docs of the demo repo.
"""

import argparse
import html as htmllib
import http.client
import json
import os
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import time
from datetime import datetime, timedelta
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

HERE = Path(__file__).resolve().parent
SCRIPT = HERE / "control-room.py"
PREFIX = "com.pieterdejong."        # what the app calls "ours"; written as SHOWN in every page
SHOWN = "com.example."
FRAMES = 8
START = datetime(2026, 3, 2, 12, 0)  # a Monday; frame k is START + k days, at a different hour
HOURS = (9, 14, 11, 8, 16, 10, 13, 9)
TABS = ("/", "/agents", "/launchd", "/models", "/maintenance", "/dashboard", "/flows", "/templates")
APIS = {"/api/agents": "api-agents.json", "/api/flows/live": "api-flows-live.json"}

# label suffix, name in the register, trigger words, schedule for the plist, what it runs
JOBS = (
    ("dashboard", "RunAtLoad + KeepAlive", {"KeepAlive": True, "RunAtLoad": True}, "`dashboard.py --port 8750` (this app)"),
    ("notes-sync", "RunAtLoad + KeepAlive", {"KeepAlive": True, "RunAtLoad": True}, "`notes-watch.sh` (copies a note when it is saved)"),
    ("backup-docs", "daily 03:00", {"StartCalendarInterval": {"Hour": 3, "Minute": 0}}, "`backup.py --target docs` (documents to cloud storage)"),
    ("backup-photos", "daily 03:30", {"StartCalendarInterval": {"Hour": 3, "Minute": 30}}, "`backup.py --target photos` (photo library to cloud storage)"),
    ("daily-report", "daily 07:00", {"StartCalendarInterval": {"Hour": 7, "Minute": 0}}, "`daily-report.py --summary`"),
    ("version-check", "daily 08:30", {"StartCalendarInterval": {"Hour": 8, "Minute": 30}}, "`template-versions.py` (pins against latest stable)"),
    ("disk-cleanup", "Sundays 09:00", {"StartCalendarInterval": {"Weekday": 0, "Hour": 9, "Minute": 0}}, "`weekly-disk-cleanup.sh`"),
    ("security-audit", "Sundays 10:00", {"StartCalendarInterval": {"Weekday": 0, "Hour": 10, "Minute": 0}}, "`security-audit.sh`"),
    ("git-mirror", "Sundays 11:00", {"StartCalendarInterval": {"Weekday": 0, "Hour": 11, "Minute": 0}}, "`git-mirror.sh` (every repo to a second host)"),
)
BROKEN = {3, 4}                      # the frames on which backup-photos has failed
SESSIONS = (                         # pid, name, project folder, status per frame
    (4101, "fix-checkout-tests", "shop-api", "bbwibbii"),
    (4102, "draft-release-notes", "shop-web", "iibbwiib"),
    (4103, "upgrade-router", "shop-web", "iiibbbwi"),
    (4104, "invoice-export", "ledger", "biiiibbb"),
    (4105, "photo-backup-token", "ops", "---bbi--"),
)
STATUS = {"b": "busy", "w": "waiting", "i": "idle"}
TEMPLATES = (("web/minimal", "Vite + React"), ("web/production", "Vite + React, tests and CI"), ("api", "FastAPI service"),
             ("pipeline", "Stdlib CLI: fetch, parse, store"), ("mobile", "Expo app"))
PINS = (  # template, kind, name, pinned, target, class before the bump on day 7, note
    ("web/minimal", "npm", "react", "19.3.0", "19.3.1", "patch", ""), ("web/minimal", "npm", "vite", "8.4.4", "8.4.6", "patch", ""),
    ("web/minimal", "npm", "typescript", "6.0.3", "6.0.3", "held", "hold <6.1.0: peer range of the linter"),
    ("web/minimal", "npm", "eslint", "10.13.0", "10.13.0", "current", ""),
    ("web/production", "npm", "react", "19.3.0", "19.3.1", "patch", ""), ("web/production", "npm", "vitest", "4.2.0", "4.5.1", "minor", ""),
    ("web/production", "npm", "tailwindcss", "4.3.0", "4.3.0", "current", ""), ("web/production", "npm", "zod", "4.2.0", "4.2.0", "current", ""),
    ("web/production", "action", "actions/checkout", "v7.0.1", "v7.0.1", "current", ""),
    ("api", "pypi", "fastapi", "0.143.3", "1.0.0", "major", ""), ("api", "pypi", "uvicorn", "0.32.1", "0.32.4", "patch", ""),
    ("api", "pypi", "pydantic", "2.14.0", "2.14.0", "current", ""), ("api", "python", "python", "3.15", "3.15", "current", ""),
    ("pipeline", "pypi", "httpx", "0.31.0", "0.31.0", "current", ""), ("pipeline", "pypi", "ruff", "0.19.2", "0.19.2", "current", ""),
    ("mobile", "npm", "expo", "58.0.20", "58.0.22", "patch", ""), ("mobile", "npm", "react-native", "0.88.0", "0.88.1", "patch", ""),
    ("mobile", "npm", "zustand", "5.1.0", "5.1.0", "current", ""),
)
REAL = None  # set in main(): this machine's names, which must never appear in a page


def when(k):
    return (START + timedelta(days=k)).replace(hour=HOURS[k % len(HOURS)])


def lstart(t):
    return t.strftime("%a %b %e %H:%M:%S %Y")


# --- one invented machine per frame ---------------------------------------------------------------

def write(path, text):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8")
    return path


def touch(path, at):
    os.utime(path, (at.timestamp(), at.timestamp()))


def job_state(k):
    """label suffix -> (pid or None, last exit) at frame k."""
    out = {}
    for n, (name, _, sched, _) in enumerate(JOBS):
        if sched.get("KeepAlive"):
            out[name] = (600 + n, 0)
        elif name == "backup-photos" and k in BROKEN:
            out[name] = (None, 4)
        else:
            out[name] = (None, 0)
    return out


def daily(date, k):
    """One daily report, in the shape daily-report.py writes."""
    bad = k in BROKEN
    jobs = []
    for name, trigger, sched, _ in JOBS:
        failed = bad and name == "backup-photos"
        hh = sched.get("StartCalendarInterval", {})
        jobs.append({"name": name, "label": PREFIX + name, "trigger": trigger,
                     "cadence": "always" if sched.get("KeepAlive") else "weekly" if "Weekday" in hh else "daily",
                     "status": "failed" if failed else "running" if sched.get("KeepAlive") else "ok",
                     "last_exit": 4 if failed else 0,
                     "last_run": f"{date} {hh['Hour']:02d}:{hh['Minute']:02d}:00" if "Hour" in hh and "Weekday" not in hh else None,
                     "result": "cloud: token expired, 0 of 412 files copied" if failed else "running" if sched.get("KeepAlive") else "all files verified",
                     "note": ""})
    backups = [
        {"name": "docs", "source": "`~/Documents`", "dest": "`cloud:backups/docs`", "encrypted": "no", "schedule": "daily 03:00",
         "verify": "`check`, every file", "status": "ok", "last_run": f"{date} 03:04:10", "result": "last run OK"},
        {"name": "photos", "source": "`~/Pictures`", "dest": "`cloud-crypt:backups/photos`", "encrypted": "yes", "schedule": "daily 03:30",
         "verify": "`cryptcheck`, every file", "status": "failed" if bad else "ok", "last_run": f"{date} 03:31:40",
         "result": "token expired: sign in again" if bad else "last run OK"},
        {"name": "code", "source": "`~/dev`", "dest": "`mirror:` (second git host)", "encrypted": "no", "schedule": "Sundays 11:00",
         "verify": "refs compared", "status": "ok", "last_run": None, "result": "last run OK"},
    ]
    needs = (["backup photos: last run failed, token expired: sign in to the cloud drive again",
              "backup-photos: last run exited 4"] if bad else [])
    commits = [{"sha": f"{(k * 7919 + i * 104729) % 0xfffffff:07x}", "subject": s}
               for i, s in enumerate(("checkout: retry a declined card once", "tests for the retry", "release notes for 2.4",
                                      "router upgrade, step 1", "export invoices as CSV", "rotate the cloud token")[: (k % 4) + 1])]
    return {"date": date, "generated": f"{date} 07:00:00", "window": {"since": f"{date} 00:00:00", "until": f"{date} 07:00:00"},
            "needs_action": needs, "incomplete": [], "jobs": jobs, "backups": backups,
            "admin": {"decisions": [], "changelog": [], "registers": [], "todo_opened": [], "todo_ticked": [], "baseline": False},
            "git": [{"repo": "~/dev/projects/shop-api", "branch": "main", "commits": commits, "dirty": 0, "unpushed": k % 2}],
            "sessions": {"logs": [], "claude": []},
            "counts": {"needs_action": len(needs), "jobs_ok": len(JOBS) - int(bad), "jobs_bad": int(bad), "backups_ok": 3 - int(bad),
                       "backups_bad": int(bad), "decisions": k % 2, "changelog": k % 3, "registers": 0, "todo_opened": k % 3,
                       "todo_ticked": (k + 1) % 2, "commits": len(commits), "claude_sessions": 3 + k % 2, "session_logs": 0}}


def catalog():
    def job(i, name, label, times=None, days=None, watch=False, **extra):
        trig = {"type": "watch", "label": PREFIX + label, "detail": "always on"} if watch else \
               {"type": "schedule", "label": PREFIX + label, "times": times, **({"days": days} if days else {})}
        return {"id": i, "name": name, "trigger": trig, "script": f"~/bin/{label}", "log": f"~/Library/Logs/{label}/run.log",
                "checks": [{"launchd": PREFIX + label, **({"running": True} if watch else {})}], "note": "", **extra}
    return {
        "sources": {"docs": "~/Documents", "photos": "~/Pictures", "code": "~/dev", "notes": "~/notes"},
        "destinations": {"cloud": {"label": "Cloud drive", "offsite": True}, "crypt": {"label": "Cloud drive (encrypted)", "offsite": True},
                         "mirror": {"label": "Second git host", "offsite": True}, "disk": {"label": "External disk", "offsite": False}},
        "flows": [
            job("docs", "Documents → cloud", "backup-docs", ["03:00"], kind="backup", sources=["docs"], dests=["cloud"]),
            job("photos", "Photos → cloud (encrypted)", "backup-photos", ["03:30"], kind="backup", sources=["photos"], dests=["crypt"]),
            job("code", "Code → second git host", "git-mirror", ["11:00"], "sun", kind="backup", sources=["code"], dests=["mirror"]),
            job("notes", "Notes sync on save", "notes-sync", watch=True, kind="backup", sources=["notes"], dests=["cloud"]),
            {"id": "disk", "name": "Everything → external disk", "kind": "backup", "sources": ["docs", "photos", "code", "notes"],
             "dests": ["disk"], "trigger": {"type": "manual"}, "script": "", "log": "", "checks": [], "note": "Plugged in by hand, monthly."},
            job("report", "Daily report", "daily-report", ["07:00"], kind="maintenance"),
            job("versions", "Template version check", "version-check", ["08:30"], kind="maintenance"),
            job("cleanup", "Weekly disk cleanup", "disk-cleanup", ["09:00"], "sun", kind="maintenance"),
            job("audit", "Weekly security audit", "security-audit", ["10:00"], "sun", kind="maintenance"),
            job("app", "This dashboard", "dashboard", watch=True, kind="maintenance"),
        ],
        "coverage": [{"data": "Documents", "copies": {"cloud": ["docs"], "disk": ["disk"]}},
                     {"data": "Photos", "copies": {"crypt": ["photos"], "disk": ["disk"]}},
                     {"data": "Code", "copies": {"mirror": ["code"], "disk": ["disk"]}},
                     {"data": "Notes", "copies": {"cloud": ["notes"], "disk": ["disk"]}}],
        "not_backed_up": ["~/Downloads (by choice)"],
    }


def usage_line(rid, ts, vals, sid):
    keys = ("input_tokens", "output_tokens", "cache_creation_input_tokens", "cache_read_input_tokens")
    return json.dumps({"type": "assistant", "requestId": rid, "timestamp": ts, "sessionId": sid,
                       "message": {"id": f"m-{rid}", "model": "claude-sonnet-5-6", "content": [],
                                   "usage": dict(zip(keys, vals))}}) + "\n"


def build_machine(root, k):
    """Everything the app reads, for frame k, under root. Returns the environment to start it with."""
    now = when(k)
    home, inp, binp = root / "home", root / "inputs", root / "bin"
    if root.exists():
        shutil.rmtree(root)   # a machine left by an earlier --keep-work run
    for d in (home / "dev", inp / "system", inp / "empty", binp):
        d.mkdir(parents=True)
    state = job_state(k)

    # launchd: plists (with a log each, last written when the job last ran), the list, the register
    agents = inp / "agents"
    rows = ["# launchd register", "", "| Label | Installed | Trigger | Runs | Source | Last change | Decision / doc |", "|---|---|---|---|---|---|---|"]
    lines = ["PID\tStatus\tLabel"]
    ps = []
    for name, trigger, sched, runs in JOBS:
        log = home / "Library" / "Logs" / name / "run.log"
        write(log, "ok\n")
        cal = sched.get("StartCalendarInterval")
        if sched.get("KeepAlive"):
            last = now - timedelta(minutes=3 + len(name))
        elif "Weekday" in cal:
            last = (START - timedelta(days=1) + timedelta(days=7 * ((k + 1) // 7))).replace(hour=cal["Hour"], minute=cal["Minute"] + 2)
        else:
            at = now.replace(hour=cal["Hour"], minute=cal["Minute"] + 2)
            last = at if at < now else at - timedelta(days=1)
        touch(log, last)
        agents.mkdir(exist_ok=True)
        with open(agents / f"{PREFIX}{name}.plist", "wb") as f:
            plistlib.dump({"Label": PREFIX + name, "ProgramArguments": ["/bin/bash", "-c", f"exec ~/bin/{name}"],
                           "StandardOutPath": str(log), **sched}, f)
        pid, code = state[name]
        lines.append(f"{pid or '-'}\t{code}\t{PREFIX}{name}")
        if pid:
            ps.append(f"{pid:5d} {lstart(START - timedelta(days=2, hours=3))}     /opt/homebrew/bin/python3 {name}")
        rows.append(f"| `{PREFIX}{name}` | yes | {trigger} | {runs} | `~/dotfiles/macos/{SHOWN}{name}.plist` | 2026-02-01 installed | docs |")
    write(inp / "launchd.md", "\n".join(rows) + "\n")

    # Claude sessions: a file each, and its process in ps
    sess = inp / "sessions"
    sess.mkdir()
    proj = inp / "projects"
    for pid, name, folder, plan in SESSIONS:
        st = plan[k % len(plan)]
        if st == "-":
            continue
        started = now - timedelta(hours=5 + pid % 7, minutes=pid % 50)
        last = now - (timedelta(minutes=2) if st == "b" else timedelta(minutes=25 + pid % 30))
        ms = lambda t: str(int(t.timestamp() * 1000))
        write(sess / f"{pid}.json", json.dumps({
            "pid": str(pid), "sessionId": f"s-{pid}", "cwd": f"{home}/dev/projects/{folder}", "startedAt": ms(started),
            "procStart": lstart(started), "version": "2.1.358", "kind": "interactive", "name": name, "nameSource": "user",
            "status": STATUS[st], "updatedAt": ms(last), "statusUpdatedAt": ms(last),
            **({"bridgeSessionId": "session_demo"} if pid % 2 else {})}))
        ps.append(f"{pid:5d} {lstart(started)}     claude")
        text = "".join(usage_line(f"r{pid}-{d}-{i}", (now - timedelta(days=d, hours=i)).strftime("%Y-%m-%dT%H:%M:%S.000Z"),
                                  (40 + i, 900 + 37 * i + 11 * d, 12000 + 500 * i, 180000 + 9000 * i + 20000 * ((pid + d) % 5)), f"s-{pid}")
                       for d in range(7) for i in range(1 + (pid + d + k) % 4))
        write(proj / f"-demo-{folder}" / f"s-{pid}.jsonl", text)
    sh = "#!/bin/sh\ncat <<'EOF'\n%sEOF\n"
    for name, body in (("ps", "\n".join(ps) + "\n"), ("launchctl", "\n".join(lines) + "\n")):
        write(binp / name, sh % body).chmod(0o755)

    # reports: a daily report per day so far (and six days before the story, all fine), audits, cleanup
    reports = home / "dev" / "audit-reports"
    for d in range(-6, k + 1):
        date = (START + timedelta(days=d)).strftime("%Y-%m-%d")
        rep = daily(date, d if d >= 0 else -1)
        write(reports / "daily" / f"daily-{date}.json", json.dumps(rep))
        write(reports / "daily" / f"daily-{date}.md", f"# Daily report — {date}\n\n" + ("## Needs action\n\n" + "".join(f"- {x}\n" for x in rep["needs_action"])
                                                                                       if rep["needs_action"] else "Nothing needs action.\n"))
    audits = [(START - timedelta(days=15), 6, 14), (START - timedelta(days=8), 4, 11), (START - timedelta(days=1), 3, 9)]
    if k >= 6:
        audits.append((START + timedelta(days=6), 1, 7))
    for at, fail, warn in audits:
        date = at.strftime("%Y-%m-%d")
        finds = [("FAIL", "local", "shop-web", "unpinned-deps", "2 dependencies use a ^ range"),
                 ("FAIL", "local", "ledger", "no-security-ci", "no security workflow in CI"),
                 ("FAIL", "github", "old-prototype", "no-license", "public repo without a LICENSE"),
                 ("FAIL", "local", "shop-api", "unpushed", "3 commits exist only on this machine"),
                 ("FAIL", "local", "photo-tools", "tracked-media", "a 40 MB video is tracked"),
                 ("FAIL", "local", "notes-app", "no-test-sh", "no test.sh")][:fail]
        finds += [("WARN", "local", f"repo-{i:02d}", "stale-branch", "a branch untouched for 90 days") for i in range(warn)]
        write(reports / f"security-audit-{date}.md",
              f"# Weekly security & privacy audit — {date}\n\n**{fail} FAIL · {warn} WARN · 5 info** · generated {date} 10:00\n\n"
              "## 1. Local repos\n\n" + "".join(f"- **{s}** {r}: {c}: {t}\n" for s, _, r, c, t in finds))
        write(reports / f"findings-{date}.tsv", "".join("\t".join(f) + "\n" for f in finds))
    last_audit = audits[-1]
    write(inp / "audit.log", f"{last_audit[0].strftime('%Y-%m-%d')} 10:00:00\t{last_audit[1]} FAIL\t{last_audit[2]} WARN\t"
                             f"0 new\t{1 if k < 6 else 3} resolved\t~/dev/audit-reports/security-audit-{last_audit[0].strftime('%Y-%m-%d')}.md\n")
    cleanup = ""
    for w, gb in ((15, 3.1), (8, 2.4), (1, 4.0)):
        at = START - timedelta(days=w)
        cleanup += (f"=== Weekly disk cleanup - {at.strftime('%a %b %d')} 09:00:00 EST {at.year}\n--- Package caches ---\nBefore: {gb + 1.2:.1f}G\nAfter: 1.2G\n"
                    f"--- Build output ---\nBefore: {gb / 2 + 0.3:.1f}G\nAfter: 0.3G\nSelf-check: OK\n")
    write(inp / "cleanup.log", cleanup)

    # templates: the version report and a folder per template
    bumped = k >= 7
    head = "template\tkind\tname\tpinned\ttarget\tclass\tnote\tfile\tsection\n"
    tsv = head
    for t, kind, name, pinned, target, cls, note in PINS:
        if bumped and cls in ("patch", "minor"):
            pinned, cls = target, "current"
        tsv += f"{t}\t{kind}\t{name}\t{pinned}\t{target}\t{cls}\t{note}\t{'package.json' if kind == 'npm' else 'requirements.txt'}\t\n"
    write(reports / f"template-versions-{now.strftime('%Y-%m-%d')}.tsv", tsv)
    troot = home / "dev" / "templates"
    write(troot / "CLAUDE.md", "| Stack | Dir | Variants | Description |\n|---|---|---|---|\n"
          + "".join(f"| x | `templates/{t.split('/')[0]}/` | {t.split('/')[-1] if '/' in t else 'single'} | {d} |\n" for t, d in TEMPLATES))
    for i, (t, _) in enumerate(TEMPLATES):
        f = write(troot / t / "manifest.txt", "x\n")
        touch(f, now.replace(hour=8, minute=40) if bumped else START - timedelta(days=9 + 3 * i))

    # models: the lineup, a few bytes of Hugging Face cache; Ollama itself is the stub server
    write(inp / "lineup", "# role tag GB\nreasoner    owl:27b      18\ncoder       wren:7b      5\ngeneral     heron:12b    9\nembed       finch:0.6b   1\n")
    for repo, n in (("models--demo--tiny-embed", 4000), ("models--demo--whisper-small", 9000)):
        blob = write(inp / "hf" / "hub" / repo / "blobs" / "a", "x" * n)
        (inp / "hf" / "hub" / repo / "snapshots" / "r1").mkdir(parents=True)
        for f in (blob, blob.parent, blob.parent.parent / "snapshots" / "r1", blob.parent.parent / "snapshots", blob.parent.parent):
            touch(f, START - timedelta(days=20))

    return {
        "PATH": "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin", "LANG": "en_US.UTF-8", "TZ": "UTC",
        "HOME": str(home), "NOW": now.isoformat(), "DEV_ROOT": str(home / "dev"),
        "PS": str(binp / "ps"), "LAUNCHCTL": str(binp / "launchctl"), "TMUTIL": "/usr/bin/false", "GIT": "/usr/bin/false",
        "CLAUDE_SESSIONS_DIR": str(sess), "CLAUDE_PROJECTS": str(proj), "LAUNCH_AGENTS_DIR": str(agents),
        "LAUNCHD_SYSTEM_DIRS": str(inp / "system"), "LAUNCHD_REGISTER": str(inp / "launchd.md"), "FLOWS_CATALOG": str(inp / "flows.json"),
        "FLOWS_REPO": str(inp / "empty"), "BACKUP_STATE_DIR": str(inp / "empty"), "AUDIT_LOG": str(inp / "audit.log"),
        "CLEANUP_LOG": str(inp / "cleanup.log"), "DAILY_OUT": str(reports / "daily"), "DAILY_STATE_DIR": str(root / "state"),
        "TEMPLATE_REPORTS": str(reports), "TEMPLATES_ROOT": str(troot), "LLM_LINEUP": str(inp / "lineup"),
        "HF_HUB_CACHE": str(inp / "hf" / "hub"), "LLM_MIN_FREE_GB": "15", "MEMWATCH_DIR": str(inp / "empty"),
        "SKIPLIST_FILE": str(inp / "empty" / "none"), "BACKUP_REGISTER": str(inp / "empty" / "none"),
        "BACKUP_REPORT": str(inp / "empty" / "none"), "PYTHONDONTWRITEBYTECODE": "1",
    }, reports / "daily", inp


def ollama(k):
    """A stand-in Ollama on a free loopback port for frame k. Returns (server, host)."""
    now = when(k)
    tags = [{"name": "owl:27b", "size": 17_700_000_000, "modified_at": "2026-02-10T10:00:00Z",
             "details": {"parameter_size": "27B", "quantization_level": "Q4_K_M", "runner": "llamacpp"}},
            {"name": "wren:7b", "size": 4_700_000_000, "modified_at": "2026-02-12T10:00:00Z", "details": {"parameter_size": "7B", "quantization_level": "Q4_K_M"}},
            {"name": "finch:0.6b", "size": 640_000_000, "modified_at": "2026-02-12T10:05:00Z", "details": {"parameter_size": "0.6B"}}]
    if k >= 5:  # the missing lineup model is pulled on day 6
        tags.append({"name": "heron:12b", "size": 8_900_000_000, "modified_at": when(5).strftime("%Y-%m-%dT08:00:00Z"),
                     "details": {"parameter_size": "12B", "quantization_level": "Q4_K_M"}})
    loaded = [[], ["wren:7b"], ["wren:7b", "owl:27b"], [], ["wren:7b"], ["heron:12b"], [], ["wren:7b"]][k % 8]
    sizes = {"wren:7b": 6_000_000_000, "owl:27b": 19_000_000_000, "heron:12b": 10_000_000_000}
    data = {"/api/version": {"version": "0.40.18"}, "/api/tags": {"models": tags},
            "/api/ps": {"models": [{"name": n, "size": sizes[n], "size_vram": sizes[n],
                                    "expires_at": (now + timedelta(minutes=4)).strftime("%Y-%m-%dT%H:%M:%SZ")} for n in loaded]}}

    class H(BaseHTTPRequestHandler):
        def do_GET(self):
            body = json.dumps(data.get(self.path, {})).encode()
            self.send_response(200 if self.path in data else 404)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, *a):
            pass
    srv = ThreadingHTTPServer(("127.0.0.1", 0), H)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    return srv, f"127.0.0.1:{srv.server_address[1]}"


# --- from the running app to static pages ---------------------------------------------------------

def file_for(path):
    """The file a path is saved as, flat inside its frame: "/" → index.html, "/day/2026-03-02" → day-2026-03-02.html."""
    path = path.split("?")[0].split("#")[0]
    if path in APIS:
        return APIS[path]
    if path == "/":
        return "index.html"
    if re.fullmatch(r"/[A-Za-z0-9/_.-]+", path) and ".." not in path and not path.endswith(".md"):
        return path.strip("/").replace("/", "-") + ".html"
    return None


BANNER_CSS = """
.sim{position:sticky;top:0;z-index:50;display:flex;flex-wrap:wrap;align-items:center;gap:4px 14px;padding:8px 14px;
 background:#FFD866;color:#1C1917;border-bottom:2px solid #1C1917;font:600 14px/1.4 -apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif}
.sim b{font-weight:800;letter-spacing:.06em;text-transform:uppercase}.sim span{font-weight:500}
.sim button{font:inherit;font-weight:700;min-height:44px;min-width:92px;padding:0 14px;margin-left:auto;border:2px solid #1C1917;border-radius:4px;
 background:#1C1917;color:#FFD866;cursor:pointer}.sim button[aria-pressed=true]{background:#FFD866;color:#1C1917}
nav.sub{top:auto}
"""
ROLL_JS = """
(function(){var next=%NEXT%,secs=%SECS%,key='sim-paused',left=secs,b=document.getElementById('sim-pause'),c=document.getElementById('sim-left');
 var y=sessionStorage.getItem('sim-y');if(y){window.scrollTo(0,+y);sessionStorage.removeItem('sim-y')}
 function paused(){return sessionStorage.getItem(key)==='1'}
 function draw(){b.textContent=paused()?'Play':'Pause';b.setAttribute('aria-pressed',paused());c.textContent=paused()?'paused':'next day in '+left+' s'}
 b.addEventListener('click',function(){sessionStorage.setItem(key,paused()?'0':'1');left=secs;draw()});
 setInterval(function(){if(paused()||document.hidden)return;left-=1;if(left<=0){sessionStorage.setItem('sim-y',window.scrollY);location.replace(next)}else draw()},1000);draw()})();
"""


# Wording that is true of the private local app and not of a public page of invented data
WORDING = (
    (r" · local only, do not publish", " · simulated"),
    (r" · local, read-only \([^)]*\)", " · simulated"),
    (r"from <code>private/registers/flows\.json</code> and live job state\. Local page; nothing here leaves the Mac\.", "from an invented catalog. Simulated."),
    (r" · register: private/registers/launchd\.md \([^)]*\)", ""),
    (r"[\d.]+ GB free of [\d.]+ GB", "212 GB free of 500 GB"),   # the one figure the app measures itself: the disk
)


def shown(text):
    """The app's own label prefix as the invented one, also where a label is split for wrapping (com.<wbr>name.<wbr>…)."""
    own, new = PREFIX.strip(".").split("."), SHOWN.strip(".").split(".")
    for pattern, repl in WORDING:
        text = re.sub(pattern, repl, text)
    return text.replace(PREFIX, SHOWN).replace(own[-1], new[-1])


def to_static(html, k, page, holder, seconds, known, total=FRAMES):
    """One fetched page as a static one: links and live-data calls made relative, the banner, the
    footer, the roll to the next day. `page` is the file to roll to in the next day's folder; `known`
    is the set of files of this day, so a link to a page that was not saved goes nowhere."""
    def link(m):
        target = file_for(m.group(2))
        return f'{m.group(1)}"{target}"' if target and target in known else f'{m.group(1)}"#"'
    html = re.sub(r'(href=)"(/[^"]*)"', link, html)
    for api, name in APIS.items():
        html = html.replace(f"fetch('{api}'", f"fetch('{name}'")
    html = re.sub(r'<meta http-equiv="refresh"[^>]*>', "", html)
    html = shown(html)
    day = when(k)
    holder = htmllib.escape(holder)
    banner = (f'<div class="sim" role="note"><b>Simulated data</b><span>Everything here is invented for illustration; no real system is shown. '
              f'© {day.year} {holder}.</span><span>Day {k + 1} of {total} · <span id="sim-left"></span></span>'
              f'<button id="sim-pause" type="button" aria-pressed="false">Pause</button></div>')
    footer = (f'<footer class="site">© {day.year} {holder} · Simulated data, for illustration only: no real machine, person or '
              f'account is shown.</footer>')
    nxt = f"../f{(k + 1) % total}/{page}"
    script = "<script>" + ROLL_JS.replace("%NEXT%", json.dumps(nxt)).replace("%SECS%", str(int(seconds))) + "</script>"
    html = html.replace("</style></head>", BANNER_CSS + '</style><meta name="robots" content="noindex"></head>', 1)
    html = re.sub(r"<body([^>]*)>", lambda m: f"<body{m.group(1)}>{banner}", html, count=1)
    return html.replace("</body>", footer + script + "</body>", 1)


def fetch(port, token, path):
    c = http.client.HTTPConnection("127.0.0.1", port, timeout=60)
    c.request("GET", path, headers={"Host": f"127.0.0.1:{port}", "Cookie": f"cr={token}"})
    r = c.getresponse()
    body = r.read().decode("utf-8", errors="replace")
    c.close()
    return r.status, r.getheader("Content-Type") or "", body


def crawl(port, token):
    """Every page reachable from the tabs, and the two live-data answers: {file: (path, text)}."""
    todo, got = list(TABS) + list(APIS), {}
    while todo:
        path = todo.pop(0)
        name = file_for(path)
        if not name or name in got or path.startswith("/live"):   # /live builds a report on the spot: not part of the demo
            continue
        status, ctype, body = fetch(port, token, path)
        if status != 200:
            raise RuntimeError(f"{path} answered {status}: {' '.join(body.split())[:300]}")
        got[name] = (path, body)
        if "html" in ctype:
            todo += [h.split("?")[0].split("#")[0] for h in re.findall(r'href="(/[^"]*)"', body)]
    return got


def frame(k, work):
    root = Path(work) / f"m{k}"
    env, reports, _ = build_machine(root, k)
    write(root / "inputs" / "flows.json", json.dumps(catalog()))
    srv, host = ollama(k)
    env["OLLAMA_HOST"] = host
    proc = subprocess.Popen([sys.executable, str(SCRIPT), "--port", "0", "--no-open", "--token-file", str(root / "cfg" / "token"),
                             "--reports", str(reports)], env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    try:
        m = re.search(r"http://127\.0\.0\.1:(\d+)/", proc.stdout.readline())
        if not m:
            raise RuntimeError(f"the app did not start: {proc.stderr.read()[:400]}")
        return crawl(int(m.group(1)), (root / "cfg" / "token").read_text().strip()), str(root)
    finally:
        proc.terminate()
        proc.wait(timeout=10)
        proc.stdout.close()
        proc.stderr.close()
        srv.shutdown()
        srv.server_close()


def real_names():
    """This machine's names. A page that holds one is a leak, and the run fails."""
    import getpass
    import socket
    home = str(Path.home())
    names = {home, getpass.getuser(), socket.gethostname().split(".")[0], PREFIX.strip(".").split(".")[-1]}
    return sorted(n for n in names if len(n) >= 4)


def ours(folder):
    """Whether a folder is a site this script wrote: only such a folder is ever replaced."""
    index = folder / "index.html"
    return index.is_file() and "Control room · simulated" in index.read_text(errors="replace")[:600]


def main(argv):
    p = argparse.ArgumentParser(description="The control room over an invented machine, as a static site (D134).")
    p.add_argument("--out", type=Path, required=True, help="where the site is written (f0 … f7 and index.html); replaced if it exists")
    p.add_argument("--holder", default="Coevian", help="the name in the copyright line of the banner and the footer")
    p.add_argument("--seconds", type=int, default=12, help="how long a day stays before the next (default 12)")
    p.add_argument("--days", type=int, default=FRAMES, help=f"only the first N days of the story (default {FRAMES}: all of it)")
    p.add_argument("--keep-work", type=Path, help="keep the invented machines in this folder, to look at")
    try:
        args = p.parse_args(argv)
    except SystemExit as e:
        return 0 if e.code == 0 else 2
    if args.seconds < 3 or not 1 <= args.days <= FRAMES or not re.fullmatch(r"[\w .&-]{1,60}", args.holder):
        print(f"simulate: --seconds is at least 3, --days is 1 to {FRAMES}, and --holder is a plain name", file=sys.stderr)
        return 2
    os.environ["TZ"] = "UTC"   # the invented machine lives in UTC, and so do the file times set here
    time.tzset()
    work = args.keep_work or Path(tempfile.mkdtemp(prefix="simulate-"))
    work.mkdir(parents=True, exist_ok=True)
    try:
        frames, roots = [], []
        for k in range(args.days):
            print(f"[{k + 1}/{args.days}] ▶ day {k + 1}: {when(k):%a %Y-%m-%d %H:%M}", flush=True)
            got, root = frame(k, work)
            frames.append(got)
            roots.append(root)
        staged = Path(tempfile.mkdtemp(prefix="simulate-out-"))
        bad = []
        for k, got in enumerate(frames):
            known, after = set(got), set(frames[(k + 1) % args.days])
            for name in sorted(known):
                text = got[name][1].replace(roots[k] + "/home", "~").replace(roots[k], "/demo")
                if name.endswith(".html"):
                    text = to_static(text, k, name if name in after else "maintenance.html", args.holder, args.seconds, known, args.days)
                else:
                    text = shown(text)
                low = text.lower()
                bad += [f"f{k}/{name}: {n}" for n in real_names() if n.lower() in low]
                bad += [f"f{k}/{name}: a temp path" for _ in [0] if "/var/folders/" in text or "/tmp/" in text or "simulate-" in text]
                write(staged / f"f{k}" / name, text)
        write(staged / "index.html", '<!doctype html>\n<html lang="en"><head><meta charset="utf-8"><meta name="robots" content="noindex">'
              '<meta http-equiv="refresh" content="0;url=f0/index.html"><title>Control room · simulated</title></head>'
              '<body><p><a href="f0/index.html">Control room, simulated data</a></p></body></html>\n')
        if bad:
            shutil.rmtree(staged)
            print("✗ a real name reached a page; nothing was kept:\n  " + "\n  ".join(sorted(set(bad))[:20]), file=sys.stderr)
            return 1
        if args.out.exists():
            if not args.out.is_dir() or (any(args.out.iterdir()) and not ours(args.out)):
                shutil.rmtree(staged)
                print(f"✗ {args.out} exists and is not a site this script wrote; it is left alone", file=sys.stderr)
                return 1
            shutil.rmtree(args.out)
        shutil.move(str(staged), str(args.out))
        print(f"✓ {args.days} days, {sum(len(f) for f in frames)} files in {args.out}")
        return 0
    except (RuntimeError, OSError) as e:
        print(f"✗ {e}", file=sys.stderr)
        return 1
    finally:
        if not args.keep_work:
            shutil.rmtree(work, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
