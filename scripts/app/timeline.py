"""timeline.py — the Launchd tab's timeline: per job, the last 7 days and the next 24 hours (D126).

Imported by control-room.py. Read-only; it runs nothing.

Past:   one square per day, from the daily reports (one result per job per day). Most jobs write no
        time per run, so the past has no finer grain than a day. No report for a day is shown as such.
Ahead:  the runs due in the next 24 hours and the next run after that, worked out from the job's own
        plist (StartCalendarInterval, StartInterval, KeepAlive, WatchPaths, RunAtLoad). A missing key
        in a calendar entry is a wildcard, as in launchd. launchd runs a missed calendar job once on
        wake; that is not drawn.
Order:  the longest failing streak first, then the order the rows came in.
"""
import os
import plistlib
import re
import subprocess
from datetime import datetime, timedelta
from pathlib import Path
from xml.parsers.expat import ExpatError

from kit import ago, esc

PLUTIL = os.environ.get("PLUTIL", "/usr/bin/plutil")
PAST_DAYS = 7
_plists = {}  # path -> ((mtime, size), parsed): a job file is parsed again only when it changes
AHEAD_HOURS = 24
BAND = 12  # more runs than this in the window are drawn as one band, not as ticks
BAD = ("failed", "missing")
CLASS = {"ok": "d-ok", "running": "d-ok", "failed": "d-bad", "missing": "d-bad", "known": "d-known",
         "pending": "d-known", "idle": "d-idle", "not due": "d-idle"}
GLYPH = {"d-ok": "✓", "d-bad": "✗", "d-known": "!", "d-idle": "·", "d-none": ""}
WEEKDAY = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]

CSS = """
.tl{border:1px solid var(--line);border-radius:10px;background:var(--panel);padding:2px 12px}
.tl-row{display:grid;grid-template-columns:minmax(190px,1.3fr) auto minmax(120px,2fr) minmax(120px,1fr);gap:4px 14px;align-items:center;padding:8px 0;border-bottom:1px solid var(--line)}
.tl-row:last-child{border-bottom:0}
.tl-head{font-size:12px;color:var(--muted);font-weight:600}
.tl-name{font-weight:650;min-width:0;overflow-wrap:break-word}
.tl-name .streak{display:inline-block;font-weight:600;font-size:12px;color:var(--bad);background:var(--bad-bg);border-radius:6px;padding:0 6px;margin-left:4px}
.tl-past{display:flex;gap:2px}
.tl-past i{display:block;box-sizing:border-box;width:20px;height:20px;border-radius:4px;font:600 12px/20px -apple-system,BlinkMacSystemFont,sans-serif;text-align:center;border:1px solid transparent}
.tl-head .tl-past i{font-weight:600;color:var(--muted)}
.d-ok{background:var(--ok-bg);color:var(--ok)}.d-bad{background:var(--bad-bg);color:var(--bad);border-color:var(--bad)!important}
.d-known{background:var(--warn-bg);color:var(--warn)}.d-idle{background:var(--off-bg);color:var(--muted)}
.d-none{border:1px dashed var(--line)!important}
.tl-strip{min-width:0}.tl-strip svg{display:block;width:100%;height:16px}
.tl-strip .bg{fill:var(--off-bg)}.tl-strip .hr{stroke:var(--line);stroke-width:1}
.tl-strip .run{fill:var(--busy)}.tl-strip .band{fill:var(--busy);opacity:.35}
.tl-strip .on{fill:var(--ok)}.tl-strip .off{fill:var(--bad)}
.tl-axis{display:flex;justify-content:space-between}
.tl-when{font-size:13px;color:var(--muted);overflow-wrap:break-word;min-width:0}.tl-last{display:block;font-size:12px}
.tl-key{font-size:13px;color:var(--muted);margin:6px 0;display:flex;flex-wrap:wrap;gap:4px 12px;align-items:center}
.tl-key span{display:inline-flex;gap:4px;align-items:center}.tl-key i{display:inline-block;box-sizing:border-box;width:16px;height:16px;border-radius:4px;border:1px solid transparent;font:600 12px/14px -apple-system,sans-serif;text-align:center}
@media (max-width:760px){.tl-row{grid-template-columns:auto 1fr}.tl-name,.tl-when{grid-column:1/-1}
 .tl-head .tl-name,.tl-head .tl-when{display:none}}
"""


def load_plist(agents_dir, label):
    """The job's plist as a dict; {} when it is missing or unreadable. Python's parser refuses some
    files launchd accepts (a comment holding "--"), so those are normalised by plutil first."""
    path = Path(agents_dir) / f"{label}.plist"
    try:
        st = path.stat()
        sig = (st.st_mtime_ns, st.st_size)
        if _plists.get(str(path), (None,))[0] == sig:
            return _plists[str(path)][1]
        raw = path.read_bytes()
    except OSError:
        return {}
    _plists[str(path)] = (sig, _parse(raw, path))
    return _plists[str(path)][1]


def _parse(raw, path):
    for attempt in (0, 1):
        try:
            p = plistlib.loads(raw)
            return p if isinstance(p, dict) else {}
        except (plistlib.InvalidFileException, ValueError, ExpatError):
            if attempt:
                return {}
            try:
                raw = subprocess.run([PLUTIL, "-convert", "xml1", "-o", "-", str(path)], capture_output=True,
                                     timeout=5, check=True).stdout
            except (OSError, subprocess.SubprocessError):
                return {}
    return {}


_REDIRECT = re.compile(r'''>>?\s*(?:"([^"]+)"|([^\s;&|"'<>]+))''')


def log_paths(p, home=None):
    """Where a job writes: StandardOutPath, StandardErrorPath and the targets of > and >> in its command."""
    home = str(home or Path.home())
    found = [p.get(k) for k in ("StandardOutPath", "StandardErrorPath")]
    for arg in p.get("ProgramArguments") or []:
        if isinstance(arg, str) and ">" in arg:
            found += [a or b for a, b in _REDIRECT.findall(arg)]
    out = []
    for f in found:
        if not isinstance(f, str) or f.startswith(("&", "/dev/")):
            continue
        f = f.replace("${HOME}", home).replace("$HOME", home)
        f = home + f[1:] if f.startswith("~/") else f
        if f.startswith("/") and "$" not in f and f not in out:
            out.append(f)
    return out


def last_activity(p, home=None):
    """When the job last wrote to one of its logs, as a timestamp; None when it has no log or none exists.
    A job that writes nothing on a run is not seen here; the daily report's last run covers those."""
    times = []
    for f in log_paths(p, home):
        try:
            times.append(os.stat(f).st_mtime)
        except OSError:
            continue
    return max(times) if times else None


def schedule(p):
    """What starts the job: {"kind": always | calendar | interval | watch | login | unknown, ...}."""
    if p.get("KeepAlive"):
        return {"kind": "always"}
    cal = p.get("StartCalendarInterval")
    if isinstance(cal, dict):
        cal = [cal]
    if isinstance(cal, list):
        keys = ("Month", "Day", "Weekday", "Hour", "Minute")
        at = [{k: v for k, v in e.items() if k in keys} for e in cal
              if isinstance(e, dict) and all(type(v) is int for k, v in e.items() if k in keys)]  # a bad value: skip the entry
        if at:
            return {"kind": "calendar", "at": at}
    iv = p.get("StartInterval")
    if isinstance(iv, int) and iv > 0:
        return {"kind": "interval", "seconds": iv}
    if p.get("WatchPaths") or p.get("QueueDirectories"):
        return {"kind": "watch"}
    if p.get("RunAtLoad"):
        return {"kind": "login"}
    return {"kind": "unknown"}


def _day_matches(e, d):
    return (("Month" not in e or e["Month"] == d.month) and ("Day" not in e or e["Day"] == d.day)
            and ("Weekday" not in e or e["Weekday"] % 7 == (d.weekday() + 1) % 7))  # launchd: 0 and 7 are Sunday


def runs_between(s, start, end):
    """A calendar schedule's run times with start < t <= end, in order."""
    if s["kind"] != "calendar":
        return
    d = start.date()
    while d <= end.date():
        times = set()
        for e in s["at"]:
            if _day_matches(e, d):
                for h in ([e["Hour"]] if "Hour" in e else range(24)):
                    for m in ([e["Minute"]] if "Minute" in e else range(60)):
                        if 0 <= h < 24 and 0 <= m < 60:
                            times.add(datetime(d.year, d.month, d.day, h, m))
        for t in sorted(times):
            if start < t <= end:
                yield t
        d += timedelta(days=1)


def next_run(s, now):
    return next(runs_between(s, now, now + timedelta(days=400)), None)


def history(all_days, label, today, n=PAST_DAYS):
    """The last n days, oldest first: {"date", "status", "result"}; status None when there is no
    report for the day or the job is not in it."""
    by_date = {}
    for d in all_days:
        if isinstance(d, dict) and isinstance(d.get("date"), str):
            by_date[d["date"]] = next((j for j in d.get("jobs") or [] if j.get("label") == label), None)
    out = []
    for i in range(n - 1, -1, -1):
        day = (today - timedelta(days=i)).isoformat()
        j = by_date.get(day)
        out.append({"date": day, "status": j.get("status") if j else None, "result": (j.get("result") or "") if j else ""})
    return out


def streak(hist):
    """How many reports in a row, up to the newest, say failed or missing. A day with no report is skipped."""
    n = 0
    for h in reversed(hist):
        if h["status"] is None:
            continue
        if h["status"] not in BAD:
            break
        n += 1
    return n


def rows(launchd_rows, all_days, agents_dir, now):
    out = []
    for i, r in enumerate(launchd_rows):
        s = schedule(load_plist(agents_dir, r["label"]))
        hist = history(all_days, r["label"], now.date())
        ahead = list(runs_between(s, now, now + timedelta(hours=AHEAD_HOURS)))
        out.append({"label": r["label"], "name": r["name"], "status": r["status"], "schedule": s, "hist": hist,
                    "last": r.get("last"),
                    "streak": streak(hist), "ahead": ahead, "next": next_run(s, now), "order": i})
    out.sort(key=lambda t: (-t["streak"], t["order"]))
    return out


def when(t, now):
    """The next run in words."""
    s = t["schedule"]
    if s["kind"] == "always":
        return "always on" if t["status"] == "running" else "always on, not running now"
    if s["kind"] == "interval":
        sec = s["seconds"]
        return f"every {sec // 60} min" if sec % 60 == 0 and sec < 7200 else f"every {sec} s" if sec < 60 else f"every {sec / 3600:g} h"
    if s["kind"] == "watch":
        return "when a watched file changes"
    if s["kind"] == "login":
        return "at login only"
    nxt = t["next"]
    if nxt is None:
        return "no schedule found"
    days = (nxt.date() - now.date()).days
    day = "today" if days == 0 else "tomorrow" if days == 1 else WEEKDAY[nxt.weekday()] if days < 7 else f"{nxt.day} {nxt:%b}"
    return f"{day} {nxt:%H:%M}"


def _strip(t, now):
    w, h = 240, 16
    s = t["schedule"]
    parts = [f'<rect class="bg" width="{w}" height="{h}" rx="3"/>']
    if s["kind"] == "always":
        parts.append(f'<rect class="{"on" if t["status"] == "running" else "off"}" y="5" width="{w}" height="6" rx="3"/>')
    elif s["kind"] == "interval" or len(t["ahead"]) > BAND:
        parts.append(f'<rect class="band" width="{w}" height="{h}" rx="3"/>')
    else:
        parts += [f'<line class="hr" x1="{x}" y1="0" x2="{x}" y2="{h}"/>' for x in (60, 120, 180)]
        for at in t["ahead"]:
            x = (at - now).total_seconds() / (AHEAD_HOURS * 3600) * w
            parts.append(f'<rect class="run" x="{max(0.0, min(w - 3.0, x - 1.5)):.1f}" width="3" height="{h}" rx="1"/>')
    n = len(t["ahead"])
    label = when(t, now) if s["kind"] != "calendar" else (
        f'{n} run{"" if n == 1 else "s"} in the next {AHEAD_HOURS} hours'
        + (": " + ", ".join(f"{a:%H:%M}" for a in t["ahead"][:BAND]) if 0 < n <= BAND else ""))
    return (f'<svg viewBox="0 0 {w} {h}" preserveAspectRatio="none" role="img" aria-label="{esc(label)}">'
            f'<title>{esc(label)}</title>{"".join(parts)}</svg>')


def _past(hist):
    cells, words = [], []
    for h in hist:
        c = CLASS.get(h["status"], "d-none")
        st = h["status"] or "no report"
        tip = f'{h["date"]}: {st}' + (f' — {h["result"]}' if h["result"] else "")
        cells.append(f'<i class="{c}" title="{esc(tip)}">{GLYPH[c]}</i>')
        words.append(f'{h["date"][5:]} {st}')
    return f'<div class="tl-past" role="img" aria-label="{esc("; ".join(words))}">{"".join(cells)}</div>'


def render(trows, now):
    """The timeline section as HTML; an empty string when there is no job to draw."""
    if not trows:
        return ""
    days = [now.date() - timedelta(days=i) for i in range(PAST_DAYS - 1, -1, -1)]
    head = ('<div class="tl-row tl-head"><div class="tl-name">Job</div><div class="tl-past" aria-hidden="true">'
            + "".join(f'<i title="{d.isoformat()}">{WEEKDAY[d.weekday()][0]}</i>' for d in days)
            + '</div><div class="tl-strip tl-axis" aria-hidden="true"><span>now</span><span>+6h</span><span>+12h</span>'
            '<span>+18h</span><span>+24h</span></div><div class="tl-when">Next run · last ran</div></div>')
    body = []
    for t in trows:
        flag = f'<span class="streak">failing {t["streak"]} day{"" if t["streak"] == 1 else "s"}</span>' if t["streak"] else ""
        last = ("running now" if t["status"] == "running" and t["schedule"]["kind"] != "always"
                else f'{"last output" if t["schedule"]["kind"] == "always" else "ran"} {ago((now - t["last"]).total_seconds())}'
                if t.get("last") else "")
        body.append(f'<div class="tl-row"><div class="tl-name">{esc(t["name"])}{flag}</div>{_past(t["hist"])}'
                    f'<div class="tl-strip">{_strip(t, now)}</div><div class="tl-when">{esc(when(t, now))}'
                    + (f'<span class="tl-last">{esc(last)}</span>' if last else "") + "</div></div>")
    key = "".join(f'<span><i class="{c}">{GLYPH[c]}</i>{esc(w)}</span>' for c, w in (
        ("d-ok", "ok"), ("d-bad", "failed or missing"), ("d-known", "known issue or pending"),
        ("d-idle", "not due"), ("d-none", "no report")))
    return (f'<h2 class="sec">Last {PAST_DAYS} days and next {AHEAD_HOURS} hours</h2>'
            f'<div class="tl-key">{key}<span>one square per daily report · blue marks are runs to come</span></div>'
            f'<div class="tl">{head}{"".join(body)}</div>')
