#!/usr/bin/env python3
"""flows.py — the Flows tab of the control room (D125): every backup and maintenance flow and its status.

Reads, never changes: a catalog of flows (private/registers/flows.json: sources, destinations,
trigger, script, log and the checks that give each flow its status), the backup state files
(~/docs/.backup/state/<target>.json), `launchctl list`, `tmutil latestbackup`, and the
modification times and last lines of the logs and reports the catalog names. Writes nothing: the
control room (scripts/app/control-room.py) draws the page at /flows on request, from live state,
and keeps a draw for a minute.

Views: Needs attention · Flow map (sources → jobs → destinations, coloured by status) · Scripts graph
(triggers → scripts → calls → outputs) and Run history (every run of the last FLOWS_DAYS days against the
schedule), both from flows_views.py (D95) · DAGs (each backup job as an Airflow-style
DAG: tasks, trigger rules, latest-run states and a grid of recent runs; flows_dags.py, D114) · Schedule
(24 h timeline and week) · Coverage (data × copies, with an off-site verdict per row) ·
Maintenance (one card per job). Status per flow: ok · failing · stale (no run within twice its
interval) · never run · not installed · manual · one-time · unknown; the worst check wins.

What it never does: print a log line (a log can hold file names, the D70 rule the daily report
follows); send anything off the Mac; write a file.

Live:   /api/flows/live (live() here) says which flows have a process right now and for how long, from
        `launchctl list` and `ps`. The page asks every 3 seconds while it is on screen, lights the
        running flow's lines on the map and names it above the tabs (D129). An always-on watcher is
        shown as "watching", without motion. It says a job is running, not how much data moves.

Usage:  scripts/app/flows.py --stdout      print the HTML (tests, a look without the server)
        scripts/app/flows.py --json        print the evaluated flows
        options: --catalog FILE  -h
Exit:   0 printed · 2 catalog unreadable or bad usage
Env:    FLOWS_REPO (the repo whose scripts the graph reads) · FLOWS_DAYS (14) · DAILY_OUT · FLOWS_CATALOG ·
        DEV_ROOT · BACKUP_STATE_DIR (~/docs/.backup/state) · LAUNCHCTL · TMUTIL (tmutil) · NOW (ISO, for tests)
"""

import argparse
import glob
import html
import json
import os
import re
import subprocess
import sys
import time
from datetime import datetime, timedelta
from pathlib import Path

import daily as DR  # launchctl_list, now
import flows_dags as G  # the DAGs tab: each backup job as an Airflow-style DAG (D114)
import flows_views as V  # the Scripts graph and Run history views (D95)
import kit

REPO = Path(__file__).resolve().parents[2]


HOME = Path.home()
DEV_ROOT = Path(os.environ.get("DEV_ROOT") or HOME / "dev")
CATALOG = Path(os.environ.get("FLOWS_CATALOG") or REPO / "private" / "registers" / "flows.json")
BACKUP_STATE = Path(os.environ.get("BACKUP_STATE_DIR") or HOME / "docs" / ".backup" / "state")
TMUTIL = os.environ.get("TMUTIL", "tmutil")
SCRIPTS_REPO = Path(os.environ.get("FLOWS_REPO") or REPO)  # whose bin/, scripts/, test.sh the graph reads
RUN_DAYS = int(os.environ.get("FLOWS_DAYS") or 14)
TAIL_BYTES = 65536
PAGE_TTL = 60  # seconds a drawn page is kept
PS = os.environ.get("PS", "ps")
LIVE_EVERY = 3  # seconds between the page's questions to /api/flows/live

# Worst first. "ok" is best; the informational statuses sit between.
RANK = {"failing": 7, "stale": 6, "never run": 5, "not installed": 4, "unknown": 3,
        "manual": 2, "one-time": 1, "ok": 0}
ATTENTION = ("failing", "stale", "never run")
HELD = ("ok", "one-time", "manual")  # counts as a copy in the coverage verdict
WEEKDAYS = {"mon": 0, "tue": 1, "wed": 2, "thu": 3, "fri": 4, "sat": 5, "sun": 6}
DAY_NAMES = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]


def expand(p):
    p = str(p or "")
    return str(HOME) + p[1:] if p.startswith("~") else p


def parse_time(s):
    try:
        t = datetime.fromisoformat(str(s))
    except (TypeError, ValueError):
        return None
    if t.tzinfo is not None:  # state files mix naive local and UTC-aware stamps
        t = t.astimezone().replace(tzinfo=None)
    return t.replace(microsecond=0)


def interval(trigger):
    """How often a scheduled flow should run, or None when it has no schedule."""
    if trigger.get("type") != "schedule":
        return None
    days = trigger.get("days", "daily")
    if days == "hourly":
        return timedelta(hours=1)
    if days in WEEKDAYS:
        return timedelta(days=7)
    if days == "monthly":
        return timedelta(days=31)
    return timedelta(days=1)


class Ctx:
    """Things read once per run and shared by every check."""

    def __init__(self, now):
        self.now = now
        self._lc = False

    @property
    def launchctl(self):
        if self._lc is False:
            self._lc = DR.launchctl_list("")
        return self._lc


def check_state(path):
    try:
        d = json.loads(Path(path).read_text())
    except FileNotFoundError:
        return "never run", None, "no state file"
    except (OSError, ValueError):
        return "unknown", None, "state file unreadable"
    last = parse_time(d.get("finished") or d.get("started"))
    if d.get("ok") is False:
        return "failing", last, "last run failed"
    if d.get("ok") is True:
        return "ok", last, "last run ok"
    return "unknown", last, "state has no ok field"


def newest(pattern):
    best = None
    for f in glob.glob(expand(pattern)):
        t = DR.mtime(f)
        if t and (best is None or t > best):
            best = t
    return best


def check_log_tail(c):
    path = Path(expand(c["log_tail"]))
    try:
        with open(path, "rb") as fh:
            fh.seek(0, os.SEEK_END)
            fh.seek(max(0, fh.tell() - TAIL_BYTES))
            lines = fh.read().decode(errors="replace").splitlines()
    except OSError:
        return None, None, "log missing"
    fail = re.compile(c.get("fail") or r"(?!)", re.IGNORECASE)
    ok = re.compile(c.get("ok") or r"(?!)", re.IGNORECASE)
    what = c.get("what") or "log"
    for line in reversed(lines):
        if ok.search(line):
            return "ok", DR.mtime(path), f"last {what} ok"
        if fail.search(line):
            return "failing", DR.mtime(path), f"last {what} failed"
    return None, DR.mtime(path), ""


def check_launchd(c, ctx):
    label = c["launchd"]
    lc = ctx.launchctl
    if lc is None:
        return "unknown", None, "launchctl not readable"
    st = lc.get(label)
    if st is None:
        return "not installed", None, f"{label} not loaded"
    pid, code = st
    if c.get("running"):
        return ("ok", None, "running") if pid else ("failing", None, f"not running, last exit {code}")
    if pid:
        return "ok", None, "running now"
    if code not in (*c.get("ok_exit", [0]), None):
        return "failing", None, f"last exit {code}"
    return "ok", None, "last exit 0"


def check_tmutil():
    try:
        r = subprocess.run([TMUTIL, "latestbackup"], capture_output=True, text=True, timeout=20, check=False)
    except (OSError, subprocess.TimeoutExpired):
        return "unknown", None, "tmutil not runnable"
    m = re.search(r"(\d{4}-\d{2}-\d{2})-(\d{6})", r.stdout)
    if r.returncode != 0 or not m:
        return "failing", None, "no reachable Time Machine backup"
    return "ok", datetime.strptime(m.group(1) + m.group(2), "%Y-%m-%d%H%M%S"), "latest backup found"


def run_check(c, ctx):
    """(status or None, last run or None, detail)."""
    if "state" in c:
        return check_state(BACKUP_STATE / f"{c['state']}.json")
    if "json_ok" in c:
        return check_state(expand(c["json_ok"]))
    if "newest" in c:
        t = newest(c["newest"])
        return (None if c.get("info") else ("ok" if t else "never run")), t, "" if t else "no output yet"
    if "launchd" in c:
        return check_launchd(c, ctx)
    if "log_tail" in c:
        return check_log_tail(c)
    if "tmutil" in c:
        return check_tmutil()
    return "unknown", None, f"unknown check {sorted(c)}"


def worst(statuses):
    statuses = [s for s in statuses if s]
    return max(statuses, key=lambda s: RANK.get(s, 3)) if statuses else None


def best(statuses):
    statuses = [s for s in statuses if s]
    return min(statuses, key=lambda s: RANK.get(s, 3)) if statuses else None


def fmt(t):
    return t.strftime("%Y-%m-%d %H:%M") if t else ""


def evaluate(flow, ctx):
    trig = flow.get("trigger") or {}
    results = [(c, *run_check(c, ctx)) for c in flow.get("checks") or []]
    lasts = [r[2] for r in results if r[2]]
    last = max(lasts) if lasts else None
    details = [r[3] for r in results if r[3]]
    if flow.get("installed") is False:
        status = "not installed"
    elif flow.get("never_run"):
        status = "never run"
    else:
        status = worst(r[1] for r in results if not r[0].get("info"))
        if status is None:
            status = {"manual": "manual", "once": "one-time"}.get(trig.get("type"), "unknown")
        iv = interval(trig)
        if status == "ok" and iv and last and ctx.now - last > 2 * iv + timedelta(hours=1):
            status = "stale"
            details.append(f"no run since {fmt(last)}")
    return {
        "id": flow["id"], "name": flow.get("name", flow["id"]), "kind": flow.get("kind", "backup"),
        "sources": flow.get("sources") or [], "dests": flow.get("dests") or [], "trigger": trig,
        "script": flow.get("script", ""), "log": flow.get("log", ""), "note": flow.get("note", ""),
        "status": status, "last_run": fmt(last), "details": details,
    }


def trigger_text(t):
    kind = t.get("type", "")
    parts = []
    if kind == "schedule":
        days = t.get("days", "daily")
        when = ", ".join(t.get("times") or [])
        name = DAY_NAMES[WEEKDAYS[days]] if days in WEEKDAYS else days
        if days == "monthly":
            name += f", day {t.get('day', 1)}"
        parts.append(f"{name} {when}".strip())
    elif kind == "watch":
        parts.append("watcher / always on")
    elif kind == "once":
        parts.append("one-time")
    else:
        parts.append("manual")
    if t.get("detail"):
        parts.append(t["detail"])
    if t.get("label"):
        parts.append(t["label"])
    return " · ".join(parts)


def coverage(catalog, flows):
    by_id = {f["id"]: f for f in flows}
    dests = catalog.get("destinations") or {}
    rows = []
    for row in catalog.get("coverage") or []:
        cells = {}
        for d, ids in (row.get("copies") or {}).items():
            cells[d] = best(by_id[i]["status"] for i in ids if i in by_id) or "unknown"
        off = sum(1 for d, s in cells.items() if s in HELD and (dests.get(d) or {}).get("offsite"))
        failing_off = sum(1 for d, s in cells.items() if s not in HELD and (dests.get(d) or {}).get("offsite"))
        if off >= 2:
            verdict, vs = f"{off} off-site copies", "good"
        elif off == 1:
            verdict, vs = "1 off-site copy", "thin"
        else:
            verdict, vs = "no working off-site copy", "none"
        if failing_off and off < 2:
            verdict += f" ({failing_off} more not working)"
        rows.append({"data": row["data"], "cells": cells, "verdict": verdict, "verdict_status": vs})
    return rows


def collect(catalog, ctx):
    flows = [evaluate(f, ctx) for f in catalog.get("flows") or []]
    counts = {}
    for f in flows:
        counts[f["status"]] = counts.get(f["status"], 0) + 1
    return {
        "generated": fmt(ctx.now),
        "sources": catalog.get("sources") or {},
        "destinations": {k: (v.get("label", k) if isinstance(v, dict) else str(v))
                         for k, v in (catalog.get("destinations") or {}).items()},
        "offsite": {k: bool(isinstance(v, dict) and v.get("offsite"))
                    for k, v in (catalog.get("destinations") or {}).items()},
        "flows": flows,
        "attention": [f["id"] for f in flows if f["status"] in ATTENTION],
        "coverage": coverage(catalog, flows),
        "not_backed_up": catalog.get("not_backed_up") or [],
        "counts": counts,
        "graph": V.collect_graph(catalog, flows, SCRIPTS_REPO, HOME),
        "runs": V.collect_runs(catalog, flows, HOME, DR.OUT, ctx.now, RUN_DAYS),
        "dags": G.collect_dags(catalog, HOME, ctx.now),
    }


# --- rendering --------------------------------------------------------------------------------

E = html.escape


def slug(s):
    return re.sub(r"[^a-z0-9]+", "-", s.lower()).strip("-")


def chip(status):
    return f'<span class="chip s-{slug(status)}">{E(status)}</span>'


def short(s, n):
    s = str(s)
    return s if len(s) <= n else s[: n - 1] + "…"


def place(ideal, h, gap, top):
    """Order nodes by their ideal y and push each down until it no longer overlaps the one above."""
    out, y = {}, top
    for key, want in sorted(ideal.items(), key=lambda kv: (kv[1], kv[0])):
        y = max(want, y)
        out[key] = y
        y += h + gap
    return out


def render_map(d):
    flows = [f for f in d["flows"] if f["kind"] == "backup"]
    src_order = list(d["sources"])
    dst_order = list(d["destinations"])

    def first_src(f):
        return min((src_order.index(s) for s in f["sources"] if s in src_order), default=len(src_order))

    flows.sort(key=lambda f: (first_src(f), RANK.get(f["status"], 3) * -1))
    h, gap, top = 44, 6, 34
    fy = {f["id"]: top + i * (h + gap) for i, f in enumerate(flows)}

    def ideal(key, attr):
        ys = [fy[f["id"]] for f in flows if key in f[attr]]
        return sum(ys) / len(ys) if ys else top

    sy = place({s: ideal(s, "sources") for s in src_order if any(s in f["sources"] for f in flows)}, h, gap, top)
    dy = place({k: ideal(k, "dests") for k in dst_order if any(k in f["dests"] for f in flows)}, h, gap, top)
    height = max([top] + [v + h for v in (*fy.values(), *sy.values(), *dy.values())]) + 12
    xs, xj, xd, ws, wj, wd = 4, 262, 594, 196, 250, 218
    parts = [f'<svg class="map" viewBox="0 0 820 {height:.0f}" role="img" aria-label="Backup flow map">',
             f'<text class="colhead" x="{xs}" y="18">Data</text>',
             f'<text class="colhead" x="{xj}" y="18">Backup job</text>',
             f'<text class="colhead" x="{xd}" y="18">Copy lands on</text>']
    for f in flows:
        dash = ' stroke-dasharray="5 4"' if f["trigger"].get("type") in ("manual", "once") or f["status"] == "not installed" else ""
        cls = f"edge s-{slug(f['status'])}"
        y = fy[f["id"]] + h / 2
        for s in f["sources"]:
            if s in sy:
                y0 = sy[s] + h / 2
                parts.append(f'<path class="{cls}" data-flow="{E(f["id"])}" data-node="src:{E(s)}"{dash} '
                             f'd="M{xs + ws} {y0:.1f} C{xs + ws + 50} {y0:.1f} {xj - 50} {y:.1f} {xj} {y:.1f}"/>')
        for k in f["dests"]:
            if k in dy:
                y1 = dy[k] + h / 2
                parts.append(f'<path class="{cls}" data-flow="{E(f["id"])}" data-node="dst:{E(k)}"{dash} '
                             f'd="M{xj + wj} {y:.1f} C{xj + wj + 50} {y:.1f} {xd - 50} {y1:.1f} {xd} {y1:.1f}"/>')

    def node(key, x, y, w, label, status=None, sub=""):
        cls = f"node s-{slug(status)}" if status else "node end"
        dot = f'<circle cx="{x + 12}" cy="{y + h / 2:.1f}" r="4" class="dot s-{slug(status)}"/>' if status else ""
        tx = x + (22 if status else 10)
        return (f'<g class="{cls}" tabindex="0" role="button" data-key="{E(key)}">'
                f'<title>{E(label)}{" — " + E(sub) if sub else ""}</title>'
                f'<rect x="{x}" y="{y:.1f}" width="{w}" height="{h}" rx="6"/>{dot}'
                f'<text x="{tx}" y="{y + h / 2 + 4:.1f}">{E(short(label, int((w - tx + x) / 6.6)))}</text></g>')

    for s, y in sy.items():
        parts.append(node(f"src:{s}", xs, y, ws, d["sources"][s]))
    for f in flows:
        parts.append(node(f"flow:{f['id']}", xj, fy[f["id"]], wj, f["name"], f["status"], f["status"]))
    for k, y in dy.items():
        label = d["destinations"][k] + ("" if d["offsite"].get(k) else " (on this Mac)")
        parts.append(node(f"dst:{k}", xd, y, wd, label))
    parts.append("</svg>")
    return "".join(parts)


def schedule_rows(d):
    """One row per launchd label (the docs backup is one job with many targets)."""
    rows = {}
    for f in d["flows"]:
        t = f["trigger"]
        if t.get("type") not in ("schedule", "watch"):
            continue
        key = t.get("label") or f["id"]
        r = rows.setdefault(key, {"name": key.replace("com.pieterdejong.", ""), "type": t["type"],
                                  "times": t.get("times") or [], "days": t.get("days", "daily"), "day": t.get("day", 1),
                                  "flows": [], "statuses": []})
        r["flows"].append(f["name"])
        r["statuses"].append(f["status"])
    out = []
    for r in rows.values():
        r["status"] = worst(r["statuses"]) or "unknown"
        out.append(r)
    order = {"schedule": 0, "watch": 1}
    out.sort(key=lambda r: (order[r["type"]], r["days"] in WEEKDAYS, (r["times"] or ["99"])[0], r["name"]))
    return out


def render_timeline(rows):
    lw, x0, x1, rh = 150, 160, 812, 30
    height = 40 + rh * len(rows)
    p = [f'<svg class="timeline" viewBox="0 0 820 {height}" role="img" aria-label="When jobs run, 24 hours">']
    for hr in range(0, 25, 3):
        x = x0 + (x1 - x0) * hr / 24
        p.append(f'<line class="grid" x1="{x:.1f}" y1="22" x2="{x:.1f}" y2="{height - 6}"/>'
                 f'<text class="tick" x="{x:.1f}" y="16" text-anchor="middle">{hr:02d}:00</text>')
    for i, r in enumerate(rows):
        y = 28 + i * rh
        cy = y + rh / 2
        p.append(f'<text class="rowlabel" x="{lw}" y="{cy + 4:.1f}" text-anchor="end">'
                 f'<title>{E(", ".join(r["flows"]))}</title>{E(short(r["name"], 22))}</text>')
        s = slug(r["status"])
        if r["type"] == "watch":
            p.append(f'<rect class="band s-{s}" x="{x0}" y="{cy - 5:.1f}" width="{x1 - x0}" height="10" rx="5"/>')
            continue
        if not r["times"]:
            p.append(f'<text class="muted" x="{x0 + 6}" y="{cy + 4:.1f}">no schedule — {E(r["status"])}</text>')
            continue
        for tm in r["times"]:
            hh, mm = (int(v) for v in tm.split(":"))
            x = x0 + (x1 - x0) * (hh + mm / 60) / 24
            day = DAY_NAMES[WEEKDAYS[r["days"]]] + " " if r["days"] in WEEKDAYS else ""
            if r["days"] == "monthly":
                day = f"day {r['day']} "
            p.append(f'<circle class="mark s-{s}" cx="{x:.1f}" cy="{cy:.1f}" r="7"/>'
                     f'<text class="marklabel" x="{x + 11:.1f}" y="{cy + 4:.1f}">{E(day + tm)}</text>')
    p.append("</svg>")
    return "".join(p)


def render_week(rows):
    cols = {i: [] for i in range(7)}
    daily, monthly = [], []
    for r in rows:
        if r["type"] != "schedule" or not r["times"]:
            continue
        if r["days"] in WEEKDAYS:
            cols[WEEKDAYS[r["days"]]].append(r)
        elif r["days"] == "monthly":
            monthly.append(r)
        else:
            daily.append(r)
    item = lambda r: f'<li>{chip(r["status"])} <b>{E(", ".join(r["times"]))}</b> {E(r["name"])}</li>'
    out = ['<div class="week">']
    for i in range(7):
        out.append(f'<div class="day"><h4>{DAY_NAMES[i]}</h4><ul>{"".join(item(r) for r in cols[i]) or "<li class=muted>—</li>"}</ul></div>')
    out.append("</div>")
    out.append('<p class="muted">Every day: ' + " · ".join(f'{E(", ".join(r["times"]))} {E(r["name"])}' for r in daily) + "</p>")
    if monthly:
        out.append('<p class="muted">Every month: ' + " · ".join(f'day {r["day"]}, {E(", ".join(r["times"]))} {E(r["name"])}' for r in monthly) + "</p>")
    return "".join(out)


def render_coverage(d):
    dests = list(d["destinations"])
    head = "".join(f'<th>{E(d["destinations"][k])}{"" if d["offsite"].get(k) else "<br><small>on this Mac</small>"}</th>' for k in dests)
    rows = []
    for r in d["coverage"]:
        cells = "".join(f'<td>{chip(r["cells"][k]) if k in r["cells"] else "<span class=none>—</span>"}</td>' for k in dests)
        rows.append(f'<tr><th scope="row">{E(r["data"])}</th>{cells}<td>{chip(r["verdict_status"])} {E(r["verdict"])}</td></tr>')
    nb = "".join(f"<li>{E(x)}</li>" for x in d["not_backed_up"])
    return (f'<div class="scroll"><table class="cov"><thead><tr><th>Data</th>{head}<th>Off-site verdict</th></tr></thead>'
            f'<tbody>{"".join(rows)}</tbody></table></div>'
            f'<h3>Not backed up anywhere</h3><ul class="gaps">{nb}</ul>')


def ran_ago(last_run, now=None):
    """" · 2 d ago" for a flow's last run ("YYYY-MM-DD HH:MM"); "" when there is none."""
    try:
        at = datetime.strptime(last_run or "", "%Y-%m-%d %H:%M")
    except ValueError:
        return ""
    return f' <span class="muted">· {E(kit.ago(((now or DR.now()).replace(tzinfo=None) - at).total_seconds()))}</span>'


def card(f):
    note = f'<p>{E(f["note"])}</p>' if f["note"] else ""
    det = f'<p class="muted">{E(" · ".join(f["details"]))}</p>' if f["details"] else ""
    return (f'<article class="card s-{slug(f["status"])}"><header>{chip(f["status"])}<h4>{E(f["name"])}</h4></header>'
            f'<dl><dt>When</dt><dd>{E(trigger_text(f["trigger"]))}</dd>'
            f'<dt>Runs</dt><dd><code>{E(f["script"])}</code></dd>'
            + (f'<dt>Log</dt><dd><code>{E(f["log"])}</code></dd>' if f["log"] else "")
            + f'<dt>Last run</dt><dd>{E(f["last_run"] or "unknown")}{ran_ago(f["last_run"])}</dd></dl>{det}{note}</article>')


CSS = """
:root{--bg:#f7f7f5;--panel:#fff;--ink:#1c1c1a;--muted:#6b6b66;--line:#dcdcd6;--edge:#b9b9b2;
--ok:#1f8a4c;--fail:#c62828;--stale:#b26a00;--never:#7b3fb3;--off:#8a8a84;--manual:#1f5fbf;--once:#0f7c80;
--ok-bg:#e3f3e9;--fail-bg:#fbe5e5;--stale-bg:#fbefd9;--never-bg:#efe5f8;--off-bg:#ececea;--manual-bg:#e3ecfa;--once-bg:#def2f2}
@media (prefers-color-scheme:dark){:root:not([data-theme="light"]){--bg:#151514;--panel:#1f1f1d;--ink:#ecece8;--muted:#a0a09a;
--line:#3a3a36;--edge:#55554f;--ok:#4cc07e;--fail:#ff6b6b;--stale:#f0a23a;--never:#b98ae6;--off:#8f8f88;--manual:#6fa2ff;--once:#45c4c8;
--ok-bg:#183424;--fail-bg:#3d1c1c;--stale-bg:#3a2a12;--never-bg:#2e2140;--off-bg:#2a2a27;--manual-bg:#1b2a44;--once-bg:#143334}}
%THEME%*{box-sizing:border-box}html{-webkit-text-size-adjust:100%}
body{margin:0;background:var(--bg);color:var(--ink);font:15px/1.45 -apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif}
main{max-width:1100px;margin:0 auto;padding:16px 16px 48px}
h1{font-size:22px;margin:4px 0 2px}h3{font-size:16px;margin:20px 0 8px}h4{margin:0;font-size:15px}
.muted{color:var(--muted)}small{color:var(--muted);font-weight:400}
code{font:12px ui-monospace,Menlo,monospace;word-break:break-all}
.summary{display:flex;flex-wrap:wrap;gap:6px;margin:10px 0}
.chip{display:inline-block;padding:1px 8px;border-radius:999px;font-size:12px;font-weight:600;white-space:nowrap;border:1px solid transparent}
.chip.s-ok{background:var(--ok-bg);color:var(--ok)}.chip.s-failing{background:var(--fail-bg);color:var(--fail)}
.chip.s-stale{background:var(--stale-bg);color:var(--stale)}.chip.s-never-run{background:var(--never-bg);color:var(--never)}
.chip.s-not-installed,.chip.s-unknown{background:var(--off-bg);color:var(--off)}.chip.s-manual{background:var(--manual-bg);color:var(--manual)}
.chip.s-one-time{background:var(--once-bg);color:var(--once)}
.chip.s-good{background:var(--ok-bg);color:var(--ok)}.chip.s-thin{background:var(--stale-bg);color:var(--stale)}.chip.s-none{background:var(--fail-bg);color:var(--fail)}
svg text.muted{fill:var(--muted);font-size:12px}
.attn{background:var(--panel);border:1px solid var(--line);border-left:4px solid var(--fail);border-radius:8px;padding:10px 14px;margin:12px 0}
.attn ul{margin:6px 0 0;padding-left:18px}.attn li{margin:3px 0}
nav.tabs{display:flex;gap:4px;flex-wrap:wrap;border-bottom:1px solid var(--line);margin:16px 0 12px}
nav.tabs button{font:inherit;background:none;border:0;border-bottom:3px solid transparent;color:var(--muted);padding:10px 12px;min-height:44px;cursor:pointer}
nav.tabs button[aria-selected="true"]{color:var(--ink);border-bottom-color:var(--manual);font-weight:600}
.js section.view{display:none}.js section.view.on{display:block}
.scroll{overflow-x:auto;-webkit-overflow-scrolling:touch;border:1px solid var(--line);border-radius:8px;background:var(--panel)}
svg{display:block;width:100%;min-width:820px;height:auto;font-size:13px}
svg text{fill:var(--ink)}.colhead,.tick{fill:var(--muted)!important;font-weight:600}
.node rect{fill:var(--panel);stroke:var(--line)}.node.end rect{fill:var(--bg)}
.node{cursor:pointer}.node:focus{outline:none}.node:focus rect,.node.sel rect{stroke:var(--manual);stroke-width:2}
.dot.s-ok,.mark.s-ok,.band.s-ok{fill:var(--ok)}.dot.s-failing,.mark.s-failing,.band.s-failing{fill:var(--fail)}
.dot.s-stale,.mark.s-stale,.band.s-stale{fill:var(--stale)}.dot.s-never-run,.mark.s-never-run,.band.s-never-run{fill:var(--never)}
.dot.s-not-installed,.mark.s-not-installed,.dot.s-unknown,.mark.s-unknown,.band.s-unknown,.band.s-not-installed{fill:var(--off)}
.dot.s-manual,.mark.s-manual{fill:var(--manual)}.dot.s-one-time,.mark.s-one-time{fill:var(--once)}
.edge{fill:none;stroke:var(--edge);stroke-width:1.6;opacity:.9}
.edge.s-failing{stroke:var(--fail)}.edge.s-stale{stroke:var(--stale)}.edge.s-never-run{stroke:var(--never)}.edge.s-ok{stroke:var(--ok)}
.edge.live{stroke:var(--manual);stroke-width:3.2;stroke-dasharray:7 7;opacity:1;animation:flowing .7s linear infinite}
.map.focus .edge.live{opacity:1}
@keyframes flowing{to{stroke-dashoffset:-14}}
.node.live rect{stroke:var(--manual);stroke-width:2.4}.node.watch rect{stroke:var(--ok);stroke-width:2}
#live{display:none;background:var(--panel);border:1px solid var(--line);border-left:4px solid var(--line);border-radius:8px;padding:8px 12px;margin:10px 0;font-size:14px}
.js #live{display:block}#live.on{border-left-color:var(--manual)}#live.bad{border-left-color:var(--stale)}
#live .run{display:inline-block;background:var(--manual-bg);color:var(--manual);border-radius:999px;padding:1px 9px;font-weight:600;margin:2px 4px 2px 0}
#live .beat{display:inline-block;width:8px;height:8px;border-radius:50%;background:var(--manual);margin-right:6px;animation:beat 1.2s ease-in-out infinite}
@keyframes beat{50%{opacity:.25}}
@media (prefers-reduced-motion:reduce){.edge.live,#live .beat{animation:none}}
.map.focus .edge{opacity:.12}.map.focus .edge.hl{opacity:1;stroke-width:2.6}
.grid{stroke:var(--line)}.rowlabel{font-weight:600}.marklabel{fill:var(--muted)!important;font-size:11px}
.legend{display:flex;flex-wrap:wrap;gap:6px;margin:8px 0}
#detail{background:var(--panel);border:1px solid var(--line);border-radius:8px;padding:12px 14px;margin-top:10px;min-height:54px}
.week{display:grid;grid-template-columns:repeat(auto-fill,minmax(130px,1fr));gap:8px;margin-top:12px}
.day{background:var(--panel);border:1px solid var(--line);border-radius:8px;padding:8px 10px}
.day ul{list-style:none;margin:6px 0 0;padding:0}.day li{margin:4px 0;font-size:13px}
table.cov{border-collapse:collapse;width:100%;min-width:760px}
.cov th,.cov td{border-bottom:1px solid var(--line);padding:8px;text-align:left;vertical-align:top;font-size:13px}
.cov thead th{font-size:12px;color:var(--muted)}.none{color:var(--muted)}
.gaps li{margin:3px 0}.hint{display:none;margin:4px 0}@media (max-width:760px){.hint{display:block}}
.cards{display:grid;grid-template-columns:repeat(auto-fill,minmax(260px,1fr));gap:10px}
.card{background:var(--panel);border:1px solid var(--line);border-left:4px solid var(--off);border-radius:8px;padding:10px 12px;min-width:0}
.card.s-ok{border-left-color:var(--ok)}.card.s-failing{border-left-color:var(--fail)}.card.s-stale{border-left-color:var(--stale)}
.card.s-never-run{border-left-color:var(--never)}.card.s-manual{border-left-color:var(--manual)}
.card header{display:flex;gap:8px;align-items:center;flex-wrap:wrap}
.card dl{display:grid;grid-template-columns:auto 1fr;gap:2px 10px;margin:8px 0 4px;font-size:13px}.card dt{color:var(--muted)}.card dd{margin:0;min-width:0}
.card p{margin:4px 0;font-size:13px}
""".replace("%THEME%", kit.theme_css(
    {"fail": "bad", "stale": "warn", "manual": "busy", "fail-bg": "bad-bg", "stale-bg": "warn-bg", "manual-bg": "busy-bg"},
    ':root:not([data-theme="light"])'))

JS = """
document.documentElement.classList.add('js');
const D=JSON.parse(document.getElementById('flows-data').textContent);
const byId=Object.fromEntries(D.flows.map(f=>[f.id,f]));
const tabs=[...document.querySelectorAll('nav.tabs button')];
function show(id){tabs.forEach(b=>b.setAttribute('aria-selected',b.dataset.view===id));
 document.querySelectorAll('section.view').forEach(s=>s.classList.toggle('on',s.id===id));
 try{localStorage.setItem('flows-tab',id)}catch(e){}}
tabs.forEach(b=>b.addEventListener('click',()=>show(b.dataset.view)));
let start='map';try{start=localStorage.getItem('flows-tab')||'map'}catch(e){}
const want=location.hash.slice(1);if(want&&document.querySelector(`nav.tabs button[data-view="${CSS.escape(want)}"]`))start=want;
show(document.getElementById(start)?start:'map');
addEventListener('hashchange',()=>{const h=location.hash.slice(1);if(document.querySelector(`nav.tabs button[data-view="${CSS.escape(h)}"]`))show(h)});
const svg=document.querySelector('svg.map'),detail=document.getElementById('detail');
function esc(s){return String(s??'').replace(/[&<>"]/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;'}[c]))}
function chip(s){return `<span class="chip s-${s.replace(/[^a-z0-9]+/g,'-')}">${esc(s)}</span>`}
function agoText(t){const s=Math.floor((Date.now()-Date.parse(t.replace(' ','T')))/1000);if(isNaN(s))return'';
 return s<60?'just now':s<3600?Math.floor(s/60)+' min ago':s<86400?Math.floor(s/3600)+' h ago':s<1209600?Math.floor(s/86400)+' d ago':
  s<5184000?Math.floor(s/604800)+' w ago':s<63072000?Math.floor(s/2592000)+' mo ago':Math.floor(s/31536000)+' y ago'}
function flowHtml(f){return `<p>${chip(f.status)} <b>${esc(f.name)}</b></p><p><span class="muted">Runs</span> <code>${esc(f.script)}</code>`+
 (f.log?`<br><span class="muted">Log</span> <code>${esc(f.log)}</code>`:'')+
 `<br><span class="muted">Last run</span> ${esc(f.last_run||'unknown')}${f.last_run?' <span class="muted">· '+esc(agoText(f.last_run))+'</span>':''}`+
 (f.details.length?`<br><span class="muted">${esc(f.details.join(' · '))}</span>`:'')+
 (f.note?`<br>${esc(f.note)}`:'')+'</p>'}
function select(g){svg.querySelectorAll('.node').forEach(n=>n.classList.remove('sel'));g.classList.add('sel');
 const key=g.dataset.key;let ids;
 if(key.startsWith('flow:')){ids=[key.slice(5)];detail.innerHTML=flowHtml(byId[ids[0]]);}
 else{const [kind,k]=key.split(':');ids=D.flows.filter(f=>(kind==='src'?f.sources:f.dests).includes(k)).map(f=>f.id);
  const label=kind==='src'?D.sources[k]:D.destinations[k];
  detail.innerHTML=`<p><b>${esc(label)}</b> — ${ids.length} flow(s)</p><ul>`+ids.map(i=>`<li>${chip(byId[i].status)} ${esc(byId[i].name)}</li>`).join('')+'</ul>';}
 svg.classList.add('focus');svg.querySelectorAll('.edge').forEach(e=>e.classList.toggle('hl',ids.includes(e.dataset.flow)&&(key.startsWith('flow:')||e.dataset.node===key)));}
const liveBox=document.getElementById('live');
function dur(s){if(s==null)return'';return s<90?s+' s':s<5400?Math.round(s/60)+' min':(s/3600).toFixed(1)+' h'}
function jobs(rows){const m=new Map();rows.forEach(r=>{const j=m.get(r.job);if(j)j.n++;else m.set(r.job,{job:r.job,name:r.name,seconds:r.seconds,n:1})});return[...m.values()]}
function paint(L,failed){const run=L.running.filter(r=>!r.always),watch=L.running.filter(r=>r.always);
 const on=new Set(run.map(r=>r.id)),w=new Set(watch.map(r=>r.id));
 if(svg){svg.querySelectorAll('.edge').forEach(e=>e.classList.toggle('live',on.has(e.dataset.flow)));
  svg.querySelectorAll('.node[data-key^="flow:"]').forEach(g=>{const id=g.dataset.key.slice(5);g.classList.toggle('live',on.has(id));g.classList.toggle('watch',w.has(id))});}
 liveBox.className=failed||!L.ok?'bad':run.length?'on':'';
 const at=esc((L.generated||'').slice(11));
 liveBox.innerHTML=failed?'⚠️ Live state is not updating.':!L.ok?'⚠️ Live state cannot be read (launchctl or the catalog).':
  (run.length?`<span class="beat"></span><b>Running now:</b> `+jobs(run).map(j=>`<span class="run">${esc(j.n>1?j.job.replace(/_/g,' ')+' ('+j.n+' routes)':j.name)}${j.seconds==null?'':' · '+dur(j.seconds)}</span>`).join(''):
   '<b>Nothing is running right now.</b> ')+
  `<span class="muted">${watch.length?watch.length+' always-on watcher'+(watch.length>1?'s':'')+' up · ':''}checked ${at} · every %EVERY% s</span>`}
async function liveTick(){if(document.hidden)return;try{const r=await fetch('/api/flows/live',{cache:'no-store',credentials:'same-origin'});
 if(!r.ok)throw new Error(r.status);paint(await r.json(),false)}catch(e){paint({running:[],ok:false},true)}}
if(liveBox){liveTick();setInterval(liveTick,%EVERY%000);document.addEventListener('visibilitychange',liveTick)}
if(svg){svg.querySelectorAll('.node').forEach(g=>{g.addEventListener('click',()=>select(g));
 g.addEventListener('keydown',e=>{if(e.key==='Enter'||e.key===' '){e.preventDefault();select(g)}})});}
"""


def render_html(d):
    flows = d["flows"]
    by_id = {f["id"]: f for f in flows}
    order = ["failing", "stale", "never run", "not installed", "unknown", "manual", "one-time", "ok"]
    summary = "".join(f'{chip(s)}<span class="muted">{d["counts"][s]}</span>' for s in order if s in d["counts"])
    attn = ""
    if d["attention"]:
        items = "".join(
            f'<li>{chip(by_id[i]["status"])} <b>{E(by_id[i]["name"])}</b>'
            f'{" — " + E(by_id[i]["note"] or " · ".join(by_id[i]["details"])) if (by_id[i]["note"] or by_id[i]["details"]) else ""}</li>'
            for i in sorted(d["attention"], key=lambda i: -RANK[by_id[i]["status"]]))
        attn = f'<div class="attn"><b>Needs attention ({len(d["attention"])})</b><ul>{items}</ul></div>'
    legend = "".join(chip(s) for s in order) + ' <span class="muted">dashed line = manual, one-time or not installed</span>'
    rows = schedule_rows(d)
    maint = "".join(card(f) for f in sorted((f for f in flows if f["kind"] == "maintenance"),
                                            key=lambda f: -RANK.get(f["status"], 3)))
    backups = "".join(card(f) for f in sorted((f for f in flows if f["kind"] == "backup"),
                                              key=lambda f: -RANK.get(f["status"], 3)))
    data = json.dumps({k: d[k] for k in ("flows", "sources", "destinations")}).replace("<", "\\u003c")
    body = f"""<main>
<h1>Backup &amp; maintenance flows</h1>
<p class="muted">As of {E(d["generated"])}, from <code>private/registers/flows.json</code> and live job state. Local page; nothing here leaves the Mac.</p>
<div class="summary">{summary}</div>
{attn}
<div id="live" role="status" aria-live="polite">Checking what is running…</div>
<nav class="tabs" role="tablist">
<button data-view="map" role="tab">Flow map</button><button data-view="graph" role="tab">Scripts graph</button>
<button data-view="runs" role="tab">Run history</button><button data-view="dags" role="tab">DAGs</button><button data-view="when" role="tab">Schedule</button>
<button data-view="cov" role="tab">Coverage</button><button data-view="maint" role="tab">Maintenance</button>
<button data-view="all" role="tab">All backup jobs</button></nav>
<section class="view" id="map"><h3>Where each piece of data is copied to</h3>
<div class="legend">{legend}</div>
<p class="hint muted">Swipe sideways to see where each copy lands.</p>
<div class="scroll">{render_map(d)}</div>
<div id="detail" class="muted">Tap a box to see its script, log and last run, and to highlight its lines.</div></section>
{V.section_graph(d["graph"])}
{V.section_runs(d["runs"])}
{G.section_dags(d["dags"])}
<section class="view" id="when"><h3>When jobs run (24 hours)</h3>
<p class="muted">Dots are scheduled runs; full-width bars are watchers and always-on agents.</p>
<div class="scroll">{render_timeline(rows)}</div>
<h3>The week</h3>{render_week(rows)}</section>
<section class="view" id="cov"><h3>Copies per data set</h3>
<p class="muted">A cell shows the best status among the flows that write that copy. Off-site means off this Mac.</p>
{render_coverage(d)}</section>
<section class="view" id="maint"><h3>Maintenance jobs</h3><div class="cards">{maint}</div></section>
<section class="view" id="all"><h3>Every backup flow</h3><div class="cards">{backups}</div></section>
</main>
<script type="application/json" id="flows-data">{data}</script>
<script type="application/json" id="graph-data">{V.data_json(d["graph"])}</script>
"""
    return kit.shell("Flows", "flows", body, CSS + V.CSS + G.CSS, JS.replace("%EVERY%", str(LIVE_EVERY)) + V.JS)


_cache = {"t": 0.0, "key": None, "page": None}
_catalog = {"sig": None, "flows": []}


def elapsed(text):
    """ps's etime, "[[dd-]hh:]mm:ss", as seconds; None when it is not one."""
    m = re.fullmatch(r"(?:(?:(\d+)-)?(\d+):)?(\d+):(\d+)", text.strip())
    if not m:
        return None
    d, h, mi, s = (int(x or 0) for x in m.groups())
    return ((d * 24 + h) * 60 + mi) * 60 + s


def running_for(pid):
    """How long a process has been running, in seconds, from ps; None when ps cannot say."""
    try:
        out = subprocess.run([PS, "-o", "etime=", "-p", str(int(pid))], capture_output=True, text=True, timeout=5, check=False).stdout
    except (OSError, ValueError, subprocess.SubprocessError):
        return None
    return elapsed(out)


def live(catalog_path=None, launchctl=None):
    """The flows that have a process now: [{id, name, kind, always, job, seconds}], always-on watchers
    last. A flow is found through its own launchd check or through the pipeline job that carries it
    (the catalog's dags section); "job" is that pipeline's id, the same for every flow it carries.
    Reads the catalog (kept until the file changes), `launchctl list` and `ps`; runs and writes nothing else."""
    path = Path(catalog_path or CATALOG)
    try:
        st = path.stat()
        sig = (str(path), st.st_mtime_ns, st.st_size)
        if _catalog["sig"] != sig:
            cat = json.loads(path.read_text())
            flows = cat.get("flows") or []
            via = {}  # a flow's pipeline job (the dags section): one launchd job can carry several flows
            for g in (cat.get("dags") or {}).get("dags") or []:
                if g.get("label"):
                    for fid in g.get("flows") or []:
                        via.setdefault(fid, []).append((g["label"], g.get("trigger") == "fswatch", g.get("id", "")))
            _catalog.update(sig=sig, flows=[
                {"id": f["id"], "name": f.get("name", f["id"]), "kind": f.get("kind", "backup"),
                 "jobs": [(c["launchd"], bool(c.get("running")), "") for c in f.get("checks") or [] if c.get("launchd")]
                         + via.get(f["id"], [])}
                for f in flows if isinstance(f, dict) and f.get("id")])
    except (OSError, ValueError, KeyError, TypeError, AttributeError):
        return {"generated": f"{DR.now():%Y-%m-%d %H:%M:%S}", "ok": False, "running": []}
    lc = DR.launchctl_list("") if launchctl is None else launchctl
    rows, seconds = [], {}
    for f in _catalog["flows"]:
        for label, always, job in f["jobs"]:
            pid = (lc or {}).get(label, (None, None))[0]
            if pid:
                if pid not in seconds:
                    seconds[pid] = running_for(pid)
                rows.append({"id": f["id"], "name": f["name"], "kind": f["kind"], "always": always,
                             "job": job or f["id"], "seconds": seconds[pid]})
                break
    rows.sort(key=lambda r: (r["always"], r["name"].lower()))
    return {"generated": f"{DR.now():%Y-%m-%d %H:%M:%S}", "ok": lc is not None, "running": rows}


def page(catalog_path=None, ttl=PAGE_TTL):
    """The Flows tab of the control room (D125), drawn from the catalog and live job state. A draw
    reads every script and log the catalog names, so the last one is kept for `ttl` seconds."""
    path = Path(catalog_path or CATALOG)
    if _cache["page"] and _cache["key"] == str(path) and time.monotonic() - _cache["t"] < ttl:
        return _cache["page"]
    try:
        catalog = json.loads(path.read_text())
    except (OSError, ValueError) as e:
        return kit.shell("Flows", "flows", '<main><h1>Backup &amp; maintenance flows</h1><p class="muted">'
                         f"The flows catalog cannot be read ({E(type(e).__name__)}): "
                         "<code>private/registers/flows.json</code>.</p></main>", CSS)
    _cache.update(t=time.monotonic(), key=str(path), page=render_html(collect(catalog, Ctx(DR.now()))))
    return _cache["page"]


def main(argv):
    p = argparse.ArgumentParser(description="Print the control room's Flows page, or its data; write nothing.")
    p.add_argument("--catalog", type=Path, default=CATALOG)
    g = p.add_mutually_exclusive_group(required=True)
    g.add_argument("--stdout", action="store_true", help="print the HTML")
    g.add_argument("--json", action="store_true", help="print the evaluated flows")
    try:
        args = p.parse_args(argv)
    except SystemExit as e:
        return 0 if e.code == 0 else 2
    try:
        catalog = json.loads(args.catalog.read_text())
    except (OSError, ValueError) as e:
        print(f"flows: catalog unreadable: {args.catalog}: {e}", file=sys.stderr)
        return 2
    data = collect(catalog, Ctx(DR.now()))
    print(json.dumps(data, indent=2) if args.json else render_html(data), end="\n" if args.json else "")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
