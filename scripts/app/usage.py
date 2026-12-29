"""usage.py — Claude Code token counts for the Agents tab, from the session transcripts (D127).

Imported by agents.py. Read-only.

Source:  ~/.claude/projects/<project>/**/*.jsonl ($CLAUDE_PROJECTS), the transcripts Claude Code
         writes on this Mac, subagent files included. Only files changed in the last 7 days.
Reads:   from each line that has a "usage" object: the four token counts, the model name, the
         time and the request id. Nothing else of a line is kept, shown, logged or cached: a
         transcript holds whole conversations. The daily report still never opens these files.
Counts:  one request is written on several lines with the same counts, so a request is counted
         once (by its request id). Times are UTC in the file and shown as local days.
Cache:   in memory only: per file until it changes, and the whole answer for 30 seconds.
Not here: cost in money, plan limits, claude.ai chats, other machines, local models.
"""
import json
import re
import time
from datetime import datetime, timedelta
from pathlib import Path

import daily as DR
from kit import esc

DAYS = 7
TTL = 30
KINDS = (("input", "input_tokens", "Input"), ("output", "output_tokens", "Output"),
         ("cache_write", "cache_creation_input_tokens", "Cache write"), ("cache_read", "cache_read_input_tokens", "Cache read"))
MODEL = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._:\[\]-]{0,63}$")
TOP = 8  # projects and models listed; the rest fold into "other"
_files = {}
_answer = {"t": 0.0, "key": None, "data": None}

CSS = """
a.use-jump{display:inline-block;padding:11px 0;color:var(--ink);font-size:15px}
h2.sec{font-size:17px;margin:18px 0 8px}
details.use-d summary{min-height:44px;display:flex;align-items:center;cursor:pointer;font-weight:600}
.use-tiles{display:grid;grid-template-columns:repeat(auto-fit,minmax(150px,1fr));gap:10px;margin:10px 0}
.use-tile{background:var(--panel);border:1px solid var(--line);border-radius:12px;padding:10px 12px;min-width:0}
.use-tile h3{font-size:13px;font-weight:600;color:var(--muted);margin:0}
.use-tile .n{font-size:22px;font-weight:700;line-height:1.2}.use-tile .s{font-size:13px;color:var(--muted)}
.use-tile svg{display:block;width:100%;height:56px;margin-top:6px}
.use-tile svg rect.b{fill:var(--busy)}.use-tile svg rect.b:hover{opacity:.7}.use-tile svg line{stroke:var(--line);stroke-width:1}
.use-days{display:flex;justify-content:space-between;font-size:12px;color:var(--muted)}
table.use{border-collapse:collapse;width:100%;font-size:14px}
table.use th,table.use td{text-align:right;padding:6px 10px;border-bottom:1px solid var(--line);white-space:nowrap}
table.use th:first-child,table.use td:first-child{text-align:left;white-space:normal;overflow-wrap:break-word}
table.use th{font-size:12px;color:var(--muted);font-weight:600}
.use-wrap{overflow-x:auto;border:1px solid var(--line);border-radius:10px;background:var(--panel);margin:8px 0}
"""


def local_day(ts):
    """A transcript's UTC time as a local date, "YYYY-MM-DD"; None when it is not a time."""
    if not isinstance(ts, str):
        return None
    try:
        t = datetime.fromisoformat(ts)
    except ValueError:
        return None
    return (t.astimezone() if t.tzinfo else t).date().isoformat()


def parse(path):
    """One transcript -> {(day, model): [input, output, cache write, cache read]}, a request counted once."""
    best = {}
    with open(path, encoding="utf-8", errors="replace") as fh:
        for line in fh:
            if '"usage"' not in line:
                continue
            try:
                o = json.loads(line)
            except ValueError:
                continue
            m = o.get("message") if isinstance(o, dict) else None
            u = m.get("usage") if isinstance(m, dict) else None
            if not isinstance(u, dict):
                continue
            model, day = m.get("model"), local_day(o.get("timestamp"))
            if day is None or not isinstance(model, str) or not MODEL.match(model):
                continue  # "<synthetic>" and anything that is not a model name
            vals = [u[k] if type(u.get(k)) is int and u[k] > 0 else 0 for _, k, _ in KINDS]
            rid = o.get("requestId") or m.get("id") or o.get("uuid") or f"line-{len(best)}"
            old = best.get(rid)
            best[rid] = (day, model, [max(a, b) for a, b in zip(old[2], vals)] if old else vals)
    cells = {}
    for day, model, vals in best.values():
        c = cells.setdefault((day, model), [0, 0, 0, 0])
        for i, v in enumerate(vals):
            c[i] += v
    return cells


def project_name(dirname):
    """"-Users-me-dev-x" -> "~/dev/x" when that folder exists, else the folder's own name (as the daily report does)."""
    guess = "/" + dirname.lstrip("-").replace("-", "/")
    return DR.rel(guess) if Path(guess).is_dir() else dirname


def _row(vals, **extra):
    d = {k: v for (k, _, _), v in zip(KINDS, vals)}
    d["total"] = sum(vals)
    d.update(extra)
    return d


def _top(table):
    rows = sorted(table.items(), key=lambda kv: (-sum(kv[1]), kv[0]))
    out = [_row(v, name=k) for k, v in rows[:TOP]]
    if len(rows) > TOP:
        out.append(_row([sum(v[i] for _, v in rows[TOP:]) for i in range(4)], name=f"other ({len(rows) - TOP})"))
    return out


def collect(now=None, root=None):
    """The last DAYS days: per day, per project, per model, and a total per session id."""
    now = now or DR.now()
    root = Path(root or DR.CLAUDE_PROJECTS)
    today = now.date()
    days = [(today - timedelta(days=i)).isoformat() for i in range(DAYS - 1, -1, -1)]
    key = (str(root), days[-1])
    if _answer["data"] is not None and _answer["key"] == key and time.monotonic() - _answer["t"] < TTL:
        return _answer["data"]
    cutoff = datetime.fromisoformat(days[0]).timestamp()
    by_day = {d: [0, 0, 0, 0] for d in days}
    projects, models, sessions = {}, {}, {}
    seen, files, unread = set(), 0, 0
    try:
        dirs = sorted(d for d in root.iterdir() if d.is_dir() and not d.is_symlink())
    except OSError:
        dirs = []
    for proj in dirs:
        pname = None
        for f in proj.rglob("*.jsonl"):
            try:
                if f.is_symlink() or not f.is_file():
                    continue
                st = f.stat()
                if st.st_mtime < cutoff:
                    continue
                sig = (st.st_mtime_ns, st.st_size)
                hit = _files.get(str(f))
                if not hit or hit[0] != sig:
                    hit = _files[str(f)] = (sig, parse(f))
            except OSError:
                unread += 1
                continue
            seen.add(str(f))
            files += 1
            pname = pname or project_name(proj.name)
            sid = f.relative_to(proj).parts[0].removesuffix(".jsonl")  # the session's file, or its folder of subagent files
            for (day, model), vals in hit[1].items():
                sessions[sid] = sessions.get(sid, 0) + sum(vals)
                if day not in by_day:
                    continue
                for table, k in ((projects, pname), (models, model)):
                    c = table.setdefault(k, [0, 0, 0, 0])
                    for i, v in enumerate(vals):
                        c[i] += v
                for i, v in enumerate(vals):
                    by_day[day][i] += v
    for k in set(_files) - seen:
        del _files[k]
    data = {"generated": now.isoformat(), "days": [_row(by_day[d], date=d) for d in days],
            "total": _row([sum(by_day[d][i] for d in days) for i in range(4)]), "today": _row(by_day[days[-1]]),
            "projects": _top(projects), "models": _top(models), "sessions": sessions, "files": files, "unread": unread}
    _answer.update(t=time.monotonic(), key=key, data=data)
    return data


def human(n):
    """12345678 -> "12.3M": three figures, for a tile. The table keeps the full number."""
    for limit, unit in ((1e9, "B"), (1e6, "M"), (1e3, "k")):
        if n >= limit:
            v = n / limit
            return f"{v:.0f}{unit}" if v >= 100 else f"{v:.1f}{unit}"
    return str(n)


def full(n):
    return f"{n:,}"


def _bars(days, kind, label):
    w, h, n = 210, 56, len(days)
    top = max(d[kind] for d in days) or 1
    slot = w / n
    parts = [f'<line x1="0" y1="{h - 0.5}" x2="{w}" y2="{h - 0.5}"/>']
    for i, d in enumerate(days):
        bh = round(d[kind] / top * (h - 4), 1)
        if d[kind] and bh < 2:
            bh = 2.0
        tip = f'{d["date"]}: {full(d[kind])} {label.lower()} tokens'
        parts.append(f'<rect class="b" x="{i * slot + 3:.1f}" y="{h - 1 - bh:.1f}" width="{slot - 6:.1f}" height="{bh}" rx="2">'
                     f'<title>{esc(tip)}</title></rect>')
    return (f'<svg viewBox="0 0 {w} {h}" preserveAspectRatio="none" role="img" '
            f'aria-label="{esc(label)} tokens per day, last {n} days; the numbers are in the table below">{"".join(parts)}</svg>')


def _table(head, rows, first):
    th = f"<tr><th>{esc(head)}</th>" + "".join(f"<th>{esc(lbl)}</th>" for _, _, lbl in KINDS) + "<th>Total</th></tr>"
    tr = "".join(f"<tr><td>{first(r)}</td>" + "".join(f"<td>{full(r[k])}</td>" for k, _, _ in KINDS)
                 + f"<td><b>{full(r['total'])}</b></td></tr>" for r in rows)
    return f'<div class="use-wrap"><table class="use">{th}{tr}</table></div>'


def jump(u):
    """One line for the top of the tab, linking to the section at its end; empty when there is nothing to count."""
    if not u["files"]:
        return ""
    return (f'<a class="use-jump" href="#tokens">🔢 Tokens: <b>{human(u["today"]["total"])}</b> today · '
            f'<b>{human(u["total"]["total"])}</b> in {len(u["days"])} days ↓</a>')


def section(u):
    """The Agents tab's token section as HTML."""
    days = u["days"]
    if not u["files"]:
        return ('<h2 class="sec" id="tokens">Claude Code tokens, last 7 days</h2>'
                '<p class="muted">No session transcript changed in the last 7 days.</p>')
    span = f'{days[0]["date"][5:]} to {days[-1]["date"][5:]}'
    tiles = []
    for k, _, label in KINDS:
        tiles.append(f'<div class="use-tile"><h3>{esc(label)}</h3><div class="n" title="{full(u["total"][k])}">{human(u["total"][k])}</div>'
                     f'<div class="s">today {human(u["today"][k])}</div>{_bars(days, k, label)}'
                     f'<div class="use-days" aria-hidden="true"><span>{days[0]["date"][5:]}</span><span>today</span></div></div>')
    note = f' · {u["unread"]} file(s) could not be read' if u["unread"] else ""
    return (f'<h2 class="sec" id="tokens">Claude Code tokens, last {len(days)} days</h2>'
            f'<p class="muted">{full(u["total"]["total"])} in all, {full(u["today"]["total"])} today · {span} · '
            f'{u["files"]} session files on this Mac, counts only{note}. Each chart has its own scale: cache reads are far larger than the rest.</p>'
            f'<div class="use-tiles">{"".join(tiles)}</div>'
            f'<details class="use-d"><summary>Per day, project and model</summary>'
            + _table("Day", list(reversed(days)), lambda r: esc(r["date"]))
            + _table("Project", u["projects"], lambda r: esc(r["name"]))
            + _table("Model", u["models"], lambda r: esc(r["name"])) + "</details>")
