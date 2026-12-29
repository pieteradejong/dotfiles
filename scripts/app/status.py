#!/usr/bin/env python3
"""scripts/app/status.py — one rule for how a scheduled job of ours is doing (D123).

Before this file three readers each had their own rule, and their counts disagreed: the control
room (the catalog's accepted exit codes), bin/maintenance-status (three jobs skipped by name) and
the daily report (a list per log reader). Now all three ask verdict():

  running   the job has a process
  ok        its last run exited 0, or it has not run yet
  found     it ran to the end and found something to read: its exit code is one the catalog
            accepts for it (a check's "ok_exit", e.g. [0, 1] for the security audit)
  known     it failed, and the catalog carries a known issue for it that has not expired
  failed    anything else: a crash, a refusal, or a job that should always run and does not

The catalog is the private flows catalog (private/registers/flows.json). A check that names a
launchd label may carry:
  "ok_exit": [0, 1]                                   exit codes that are not a failure
  "running": true                                     the job should always have a process
  "known_issue": {"note": "…", "until": "YYYY-MM-DD"}   shown as known, not failed, up to that day
A known issue needs its date: without one, or after it, the job is failed again, so a known
issue can never hide a job for good.

Usage:  status.py --json     every job of ours, one row each: label, name, pid, code, state, why, next
        status.py --lines    one line per job that is failed or known: name<TAB>code<TAB>state<TAB>why
Env:    FLOWS_CATALOG (the catalog) · LAUNCHCTL (launchctl; tests stub it) · NOW (ISO, for tests)
Exit:   0 · 2 usage error · 3 launchctl could not be run
Read-only: reads the catalog and `launchctl list`. Standard library only.
"""
import argparse
import json
import os
import subprocess
import sys
from datetime import date, datetime
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
PREFIX = "com.pieterdejong."
LAUNCHCTL = os.environ.get("LAUNCHCTL", "launchctl")
# Jobs with no catalog check of their own. dailyreport exits 1 when there is something to act on (D70).
BUILTIN = {PREFIX + "dailyreport": {"found": {1}}}
STATES = ("running", "ok", "found", "known", "failed")


def catalog_path():
    return Path(os.environ.get("FLOWS_CATALOG") or REPO / "private" / "registers" / "flows.json")


def today():
    now = os.environ.get("NOW")
    try:
        return datetime.fromisoformat(now).date() if now else date.today()
    except ValueError:
        return date.today()


def catalog(path=None):
    """label -> {"names": [flow names], "found": {exit codes}, "always": bool, "known": {...} or None}.
    A missing or unreadable catalog gives only the built-in rules."""
    out = {}

    def rule(label):
        return out.setdefault(label, {"names": [], "found": set(), "always": False, "known": None})

    for label, r in BUILTIN.items():
        rule(label)["found"] |= r["found"]
    try:
        c = json.loads(Path(path or catalog_path()).read_text())
        flows = c.get("flows") or []
    except (OSError, ValueError, AttributeError):
        return out
    for f in flows:
        if not isinstance(f, dict):
            continue
        t = f.get("trigger") or {}
        label = t.get("label") if isinstance(t, dict) else None
        if not label:
            continue
        r = rule(label)
        r["names"].append(f.get("name", f.get("id", "")))
        for ch in f.get("checks") or []:
            if not isinstance(ch, dict) or ch.get("launchd") != label:
                continue
            r["found"] |= {c for c in ch.get("ok_exit") or [] if isinstance(c, int) and c != 0}
            r["always"] = r["always"] or ch.get("running") is True
            if isinstance(ch.get("known_issue"), dict):
                r["known"] = ch["known_issue"]
    return out


def known_until(known, day):
    """The known issue's last day when it still holds on `day`, else None."""
    try:
        until = date.fromisoformat(str((known or {}).get("until", "")))
    except ValueError:
        return None
    return until if until >= day else None


def verdict(label, pid, code, rule=None, day=None):
    """{"state", "why", "next"} for one job: pid (or None), its last exit code (or None), its catalog rule."""
    rule = rule or {}
    kick = f"launchctl kickstart gui/$(id -u)/{label}"
    if pid:
        return {"state": "running", "why": "", "next": ""}
    if rule.get("always"):
        return {"state": "failed", "why": "not running, and it should always run", "next": f"start it: {kick}"}
    if code in (None, 0):
        return {"state": "ok", "why": "", "next": ""}
    if code in (rule.get("found") or ()):
        return {"state": "found", "why": f"ran to the end and found something (exit {code})",
                "next": "read its report on the Maintenance tab"}
    until = known_until(rule.get("known"), day or today())
    if until:
        note = str(rule["known"].get("note") or "no note")
        return {"state": "known", "why": f"known issue until {until}: {note} (exit {code})", "next": ""}
    why = f"last run exited {code}"
    if rule.get("known"):
        why += "; its known issue has expired or has no date"
    return {"state": "failed", "why": why, "next": f"read its log, then run it again: {kick}"}


def launchctl_list(prefix=PREFIX):
    """label -> (pid or None, last exit int or None) for labels starting with prefix ("" = all);
    None when launchctl can't be run."""
    try:
        r = subprocess.run([LAUNCHCTL, "list"], capture_output=True, text=True, timeout=20, check=False)
    except (OSError, subprocess.TimeoutExpired):
        return None
    out = {}
    for line in r.stdout.splitlines():
        parts = line.split("\t")
        if len(parts) == 3 and parts[2].startswith(prefix) and parts[2] != "Label":
            pid = None if parts[0] == "-" else parts[0]
            try:
                code = int(parts[1])
            except ValueError:
                code = None
            out[parts[2]] = (pid, code)
    return out


def rows(lc=None, cat=None, day=None):
    """One row per job of ours that launchd has loaded; None when launchctl can't be run."""
    if lc is None:
        lc = launchctl_list(PREFIX)
    if lc is None:
        return None
    cat = catalog() if cat is None else cat
    out = []
    for label, (pid, code) in sorted(lc.items()):
        if not label.startswith(PREFIX):
            continue
        v = verdict(label, pid, code, cat.get(label), day)
        out.append({"label": label, "name": label[len(PREFIX):], "pid": pid, "code": code, **v})
    return out


def counts(job_rows):
    return {s: sum(r["state"] == s for r in job_rows) for s in STATES}


def main(argv):
    p = argparse.ArgumentParser(description="How each scheduled job of ours is doing, by one rule (D123).")
    g = p.add_mutually_exclusive_group(required=True)
    g.add_argument("--json", action="store_true", help="every job, one row each")
    g.add_argument("--lines", action="store_true", help="failed and known jobs: name, code, state, why (tabs)")
    try:
        args = p.parse_args(argv)
    except SystemExit as e:
        return 0 if e.code == 0 else 2
    job_rows = rows()
    if job_rows is None:
        print("status: launchctl could not be run", file=sys.stderr)
        return 3
    if args.json:
        print(json.dumps({"counts": counts(job_rows), "jobs": job_rows}, indent=2))
        return 0
    for r in job_rows:
        if r["state"] in ("failed", "known"):
            print("\t".join((r["name"], str(r["code"]), r["state"], r["why"])))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
