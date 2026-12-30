"""templates.py — the Templates tab of the control room: each curated template's pins against the
latest stable releases, and when the template was last changed (D130).

Imported by control-room.py. Read-only: it checks nothing itself and bumps nothing.

Versions:      the newest template-versions-YYYY-MM-DD.tsv in the audit reports folder, written by
               scripts/template-versions.py (the Sunday audit runs it). So the tab is as fresh as
               that file, and says how old it is; older than STALE_DAYS is marked.
Last updated:  a template that is its own git repo: the date of its last commit. A template that is a
               plain folder: the newest file date in it (dependency and build folders skipped),
               marked as a file date, since a file date also moves when nothing meaningful changed.
Description:   the table in <templates>/CLAUDE.md, when it is there.
Kept:          the whole answer for TTL seconds.

Env: TEMPLATES_ROOT (~/dev/templates) · TEMPLATE_REPORTS (~/dev/audit-reports) · GIT · NOW (tests)
"""
import csv
import os
import re
import subprocess
import time
from datetime import date
from pathlib import Path

import daily as DR
from kit import SYMBOL, esc, soft

ROOT = Path(os.environ.get("TEMPLATES_ROOT") or DR.DEV_ROOT / "templates")
REPORTS = Path(os.environ.get("TEMPLATE_REPORTS") or DR.DEV_ROOT / "audit-reports")
REPORT = re.compile(r"^template-versions-(\d{4}-\d{2}-\d{2})\.tsv$")
NAME = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*(/[A-Za-z0-9][A-Za-z0-9._-]*)?$")
CLASSES = ("current", "patch", "minor", "major", "held")
BEHIND = ("major", "minor", "patch")
GLYPH = {"current": "✓", "patch": "↑", "minor": "↑↑", "major": "⚠", "held": "⏸"}
STALE_DAYS = 8
TTL = 60
MAX_FILES = 20000
SKIP_DIRS = DR.PRUNE | {".expo", ".vercel", ".turbo", "coverage", ".pytest_cache", ".ruff_cache", "data"}
SKIP_FILES = {".DS_Store"}
_answer = {"t": 0.0, "key": None, "data": None}

CSS = """
.tp .v-bad{color:var(--bad)}.tp .v-busy{color:var(--busy)}.tp .v-ok{color:var(--ok)}
.tp-top{margin:6px 0 12px}.tp-stale{color:var(--warn);font-weight:600}
.tp{display:grid;gap:10px}
.tp details{background:var(--panel);border:1px solid var(--line);border-radius:12px;min-width:0}
.tp summary{display:grid;grid-template-columns:minmax(190px,1.4fr) minmax(150px,1fr) minmax(200px,1.6fr);gap:6px 16px;align-items:center;padding:10px 14px;min-height:44px;cursor:pointer;font-weight:400}
.tp .nm{font-weight:650;overflow-wrap:break-word;min-width:0}.tp .ds{font-size:13px;color:var(--muted);font-weight:400}
.tp .up{font-size:14px;min-width:0}.tp .up small{display:block;color:var(--muted);font-size:12px}
.tp .vd{min-width:0}.tp .vd b{font-weight:650}
.tp .bar{display:block;height:8px;border-radius:4px;background:var(--off-bg);overflow:hidden;margin:5px 0}
.tp .bar i{display:block;height:100%;background:var(--ok);border-radius:4px}
.tp .ch{display:flex;flex-wrap:wrap;gap:4px 6px;font-size:12px}
.tp .c{display:inline-block;border-radius:999px;padding:0 8px;font-weight:600;white-space:nowrap;background:var(--off-bg);color:var(--muted)}
.tp .c-current{background:var(--ok-bg);color:var(--ok)}.tp .c-patch,.tp .c-minor{background:var(--busy-bg);color:var(--busy)}
.tp .c-major{background:var(--bad-bg);color:var(--bad)}.tp .c-held{background:var(--warn-bg);color:var(--warn)}
.tp .in{padding:0 14px 12px}.tp .tbl{overflow-x:auto;border:1px solid var(--line);border-radius:8px}
table.pins{border-collapse:collapse;width:100%;font-size:14px}
table.pins th,table.pins td{text-align:left;vertical-align:top;padding:6px 10px;border-bottom:1px solid var(--line)}
table.pins th{font-size:12px;color:var(--muted);font-weight:600}table.pins tr:last-child td{border-bottom:0}
table.pins td.p{font-weight:600;overflow-wrap:break-word}table.pins td.n{color:var(--muted);font-size:13px;min-width:12em}
.tp-how{font-size:14px;margin-top:16px}.tp-how code{overflow-wrap:break-word}
@media (max-width:760px){.tp summary{grid-template-columns:1fr}}
"""


def newest_report(reports):
    """(path, "YYYY-MM-DD") of the newest version report, or (None, None)."""
    try:
        names = sorted(n for n in os.listdir(reports) if REPORT.match(n))
    except OSError:
        return None, None
    return (Path(reports) / names[-1], REPORT.match(names[-1]).group(1)) if names else (None, None)


def read_report(path):
    """The report's rows, kept only when they name a template folder and a known class."""
    rows = []
    try:
        with open(path, encoding="utf-8", errors="replace", newline="") as fh:
            for r in csv.DictReader(fh, delimiter="\t"):
                if NAME.match(r.get("template") or "") and r.get("class") in CLASSES and r.get("name"):
                    rows.append({k: (r.get(k) or "") for k in ("template", "kind", "name", "pinned", "target", "class", "note", "file")})
    except (OSError, csv.Error):
        return []
    return rows


def descriptions(root):
    """{"py-fastapi": "REST API, …"} from the table in <root>/CLAUDE.md; {} when it is not there."""
    try:
        text = (Path(root) / "CLAUDE.md").read_text(encoding="utf-8", errors="replace")
    except OSError:
        return {}
    out = {}
    for m in re.finditer(r"^\|[^|\n]*\|\s*`templates/([A-Za-z0-9._-]+)/`\s*\|[^|\n]*\|([^|\n]*)\|\s*$", text, re.MULTILINE):
        out[m.group(1)] = m.group(2).replace("`", "").strip()
    return out


def last_updated(root, name):
    """{"date": "YYYY-MM-DD" | None, "source": "git" | "files" | None} for one template folder."""
    folder = Path(root) / name
    if not folder.is_dir():
        return {"date": None, "source": None}
    if (folder / ".git").exists():
        try:
            out = subprocess.run([DR.GIT, "-C", str(folder), "log", "-1", "--format=%cs"], capture_output=True, text=True,
                                 timeout=10, check=False).stdout.strip()
            if re.fullmatch(r"\d{4}-\d{2}-\d{2}", out):
                return {"date": out, "source": "git"}
        except (OSError, subprocess.SubprocessError):
            pass
    newest, seen = 0.0, 0
    for dp, dirs, files in os.walk(folder):
        dirs[:] = [d for d in dirs if d not in SKIP_DIRS and not os.path.islink(os.path.join(dp, d))]
        for f in files:
            if f in SKIP_FILES:
                continue
            seen += 1
            try:
                newest = max(newest, os.lstat(os.path.join(dp, f)).st_mtime)
            except OSError:
                continue
        if seen > MAX_FILES:
            break
    return {"date": date.fromtimestamp(newest).isoformat() if newest else None, "source": "files" if newest else None}


def days_between(day, today):
    try:
        return (today - date.fromisoformat(day)).days
    except (TypeError, ValueError):
        return None


def collect(now=None, reports=None, root=None):
    now = now or DR.now()
    reports, root = Path(reports or REPORTS), Path(root or ROOT)
    path, day = newest_report(reports)
    key = (str(path), str(root), now.date().isoformat())
    if _answer["data"] is not None and _answer["key"] == key and time.monotonic() - _answer["t"] < TTL:
        return _answer["data"]
    today = now.date()
    desc = descriptions(root)
    by = {}
    for r in read_report(path) if path else []:
        by.setdefault(r["template"], []).append(r)
    out = []
    for name, rows in by.items():
        counts = {c: sum(r["class"] == c for r in rows) for c in CLASSES}
        up = last_updated(root, name)
        up["days"] = days_between(up["date"], today)
        behind = sum(counts[c] for c in BEHIND)
        todo = sorted((r for r in rows if r["class"] != "current"),
                      key=lambda r: (("major", "minor", "patch", "held").index(r["class"]), r["name"].lower()))
        out.append({"name": name, "description": desc.get(name.split("/")[0], ""), "updated": up, "pins": len(rows),
                    "counts": counts, "behind": behind,
                    "rows": [{k: r[k] for k in ("kind", "name", "pinned", "target", "class", "note", "file")} for r in todo]})
    out.sort(key=lambda t: (-t["counts"]["major"], -t["behind"], t["name"]))
    age = days_between(day, today)
    data = {"generated": now.isoformat(), "report": {"date": day, "age_days": age, "stale": age is None or age > STALE_DAYS,
                                                      "file": path.name if path else None},
            "totals": {c: sum(t["counts"][c] for t in out) for c in CLASSES} | {"pins": sum(t["pins"] for t in out)},
            "templates": out, "behind": sum(1 for t in out if t["behind"]), "major": sum(1 for t in out if t["counts"]["major"])}
    _answer.update(t=time.monotonic(), key=key, data=data)
    return data


def ago(days):
    if days is None:
        return ""
    return "today" if days <= 0 else "yesterday" if days == 1 else f"{days} days ago"


def verdict(t):
    c = t["counts"]
    if t["behind"]:
        extra = f' ({c["major"]} major)' if c["major"] else ""
        return f'{t["behind"]} update{"" if t["behind"] == 1 else "s"}{extra}'
    return "up to date, with holds" if c["held"] else "up to date"


def _chips(c):
    return "".join(f'<span class="c c-{k}">{GLYPH[k]} {c[k]} {k}</span>' for k in CLASSES if c[k])


def _row(t):
    up = t["updated"]
    if up["date"]:
        how = "last commit" if up["source"] == "git" else "newest file date (not a git repo)"
        when = f'{esc(up["date"])} · {esc(ago(up["days"]))}<small>{how}</small>'
    else:
        when = "—<small>folder not found</small>"
    share = round(100 * t["counts"]["current"] / t["pins"]) if t["pins"] else 0
    level = "bad" if t["counts"]["major"] else "busy" if t["behind"] else "ok"
    icon = {"bad": "⚠", "busy": "↑", "ok": "✓"}[level]
    head = (f'<summary><span class="nm">{soft(esc(t["name"]))}<span class="ds"><br>{esc(t["description"])}</span></span>'
            f'<span class="up">{when}</span>'
            f'<span class="vd"><b class="v-{level}"><span aria-hidden="true">{icon}</span> {esc(verdict(t))}</b><span class="bar" role="img" aria-label="{share}% of {t["pins"]} pins current">'
            f'<i style="width:{share}%"></i></span><span class="ch">{_chips(t["counts"])}</span></span></summary>')
    if not t["rows"]:
        return f'<details>{head}<div class="in"><p class="muted">Every pin is at the latest stable release.</p></div></details>'
    trs = "".join(
        f'<tr><td class="p">{soft(esc(r["name"]))}</td><td>{esc(r["pinned"])}</td><td>{esc(r["target"])}</td>'
        f'<td><span class="c c-{r["class"]}">{GLYPH[r["class"]]} {r["class"]}</span></td>'
        f'<td>{esc(r["kind"])} · {soft(esc(r["file"]))}</td><td class="n">{esc(r["note"])}</td></tr>' for r in t["rows"])
    return (f'<details>{head}<div class="in"><div class="tbl"><table class="pins"><tr><th>Component</th><th>Pinned</th>'
            f'<th>Latest stable</th><th>Step</th><th>Kind · file</th><th>Note</th></tr>{trs}</table></div></div></details>')


def body(d):
    """The tab's content; control-room.py puts it in its shell."""
    rep, tot = d["report"], d["totals"]
    how = ('<p class="tp-how muted">Check again: <code>scripts/template-versions.py --out ~/dev/audit-reports</code> · '
           'bump: <code>scripts/template-versions.py --apply</code> (one template at a time, tested) · '
           'this page changes nothing.</p>')
    if not rep["date"]:
        return '<h1>Templates</h1><p class="muted">No version report yet. The Sunday audit writes one, or run the check below.</p>' + how
    age = (f'<span class="tp-stale">⚠ {rep["age_days"]} days old</span>' if rep["stale"] else esc(ago(rep["age_days"])))
    behind = tot["patch"] + tot["minor"] + tot["major"]
    top = (f'<p class="muted tp-top">Versions checked {esc(rep["date"])} ({age}) · {len(d["templates"])} templates, {tot["pins"]} pins: '
           f'{tot["current"]} current, {behind} behind ({tot["major"]} major), {tot["held"]} held on purpose · '
           f'tap a template for its components</p>')
    return f'<h1>Templates</h1>{top}<div class="tp">{"".join(_row(t) for t in d["templates"])}</div>{how}'


def tile(d):
    """Home's tile."""
    rep = d["report"]
    if not rep["date"]:
        big, sub = '<span class="muted">no version report yet</span>', "written daily by the template check"
    else:
        def stat(n, word, level):
            live = f"stat s-{level}" if n else "stat zero"
            mark = f'<span aria-hidden="true">{SYMBOL[level]}</span> ' if n else ""
            return f'<span class="{live}"><b class="num">{n}</b><span>{mark}{esc(word)}</span></span>'
        big = stat(d["behind"], f'of {len(d["templates"])} behind', "warn") + stat(d["major"], "with a major", "bad")
        sub = f'checked {esc(rep["date"])}' + (f' · ⚠ {rep["age_days"]} days old' if rep["stale"] else "")
    return f'<a class="tile" href="/templates"><h2 class="lbl">🧩 Templates</h2><div class="big">{big}</div><div class="sub">{sub}</div></a>'

