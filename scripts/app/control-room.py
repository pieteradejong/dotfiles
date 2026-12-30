#!/usr/bin/env python3
"""scripts/app/control-room.py — one local app for agents, launchd and maintenance (D100).

Merges what were agents-app (D96) and maintenance-app (D71) into one server, one port, one
bookmark. notes-app stays its own app. Tabs, each with the same nav:

  /              Home: four tiles (agents, launchd, models, maintenance) and one "needs you" list
  /agents        every agent running now and what it is for (scripts/app/agents.py), refreshed every 5 s
  /launchd       a timeline per agent (the last 7 days from the daily reports, the runs due in the
                 next 24 hours from its plist; timeline.py, D126), then our launch agents in one
                 table (state, schedule, last run and result, register flags), then every flagged
                 plist, then the rest on request
  /templates     each curated template: when it last changed, and its pins against the latest stable
                 releases from the newest template-versions report (templates.py, D130)
  /models        local models: what is in memory now, what Ollama has installed against the lineup,
                 the Hugging Face cache, disk free (scripts/app/models.py, D101), refreshed every 10 s
  /maintenance, /memory, /day/YYYY-MM-DD[.md], /live
                 the Maintenance tab: the pages over the daily reports (web.py)
  /dashboard     the Audit tab: the weekly audit and cleanup output (dashboard.py)
  /flows         the Flows tab: flow map, Scripts graph, Run history, DAGs (flows.py)
                 Both are drawn on request; no dashboard.html or flows.html is written (D125)
  /api/agents, /api/models, /api/summary, /api/days, /api/day/YYYY-MM-DD   the same data as JSON
                 (/api/summary's "jobs": every job of ours that is failed, known or found, with
                 the reason and the next step from the one rule, scripts/app/status.py, D123)

Every module here is imported by name; this file is the only command, and imports run one way
(kit.py has the order). Read-only and local by construction (docs/policy/secure-development.md),
on kit.py's handler: 127.0.0.1 only, a token (per run, or kept in a mode-600 file with --token-file for an
always-on bookmark, D81's rules) given once in the URL and then a cookie "cr", a Host allowlist,
CSP default-src 'none' (connect-src 'self' for the refresh), no POST, no handler writes.

Usage:  control-room [--port N] [--no-open] [--token-file PATH] [--print-url [PATH]] [--reports DIR]
        control-room --json      print the agents data once and exit (no server)
        --print-url /agents      with --token-file and --port: print the bookmark URL of that tab
Env:    the agents module's (CLAUDE_SESSIONS_DIR, PS, LAUNCHCTL, ...), the models module's (OLLAMA_HOST,
        LLM_LINEUP, HF_HUB_CACHE, LLM_MIN_FREE_GB) and the daily report's
Exit:   0 · 2 usage error, bad token file, or the port is taken
"""
import argparse
import html
import json
import re
import secrets
import subprocess
import sys
import time
from datetime import datetime
from pathlib import Path

import agents as A  # the agent collectors and the Agents tab
import daily as DR
import kit
import models as M  # the local models (Models tab)
import templates as TP  # the Templates tab (D130)
import timeline as TL  # the Launchd tab's timeline (D126)
import web as MA  # the pages drawn from files: Maintenance, Audit, Flows

E = html.escape
CSP = A.CSP
TAB_PATHS = {"/", "/agents", "/launchd", "/models", "/maintenance", "/memory", "/live", "/dashboard", "/flows", "/templates"}
COOKIE_DAYS = 30  # the browser keeps the access cookie this long, so the plain address keeps working (D128)
FORBIDDEN = ("\nThis browser has no access cookie for the control room (a new browser or profile, or the cookie expired).\n"
             "In a terminal on this Mac, run:\n\n    control-room open\n\n"
             "It opens the control room in your default browser, with access for 30 days.\n")
INVENTORY_TTL = 30  # seconds: launchctl print per LaunchDaemon is slow, so the plist inventory is cached
_inventory = {"t": 0.0, "rows": None}


# --- data -------------------------------------------------------------------------------------

def register_rows():
    """The launchd register's rows of ours; [] when the file is absent (it is private, so a fresh
    checkout or a CI runner has none) — Home and Launchd then still load, and Home says so."""
    try:
        return DR.parse_register(DR.REGISTER)
    except OSError:
        return []


def inventory():
    """Every launchd plist with its flags (the daily report's inventory, D78), cached briefly."""
    if _inventory["rows"] is None or time.monotonic() - _inventory["t"] > INVENTORY_TTL:
        registered = {r["label"] for r in register_rows()}
        _inventory["rows"] = DR.launchd_inventory(A.S.launchctl_list(""), registered, None)
        _inventory["t"] = time.monotonic()
    return _inventory["rows"]


def latest_day(reports):
    try:
        all_days = MA.days(reports)
    except (OSError, ValueError, KeyError):
        return None
    return all_days[-1] if all_days else None


def audit():
    """The newest security audit's line: {"ran", "result"} or None."""
    try:
        ev = DR.ev_audit()
    except (OSError, ValueError, IndexError, AttributeError):
        return None
    return {"ran": ev["ran"].strftime("%Y-%m-%d %H:%M"), "result": ev["result"]}


def launchd_rows(agents, inv, day):
    """Our agents, one row each: the live state (agents tab), the register trigger, the daily
    report's last run and result, and the inventory's flags; plus registered agents with no plist."""
    jobs = {j["label"]: j for j in (day or {}).get("jobs", [])}
    flags = {r["label"]: r["flags"] for r in inv}
    rows = []
    seen = set()
    for a in agents["agents"]:
        if a["kind"] != "Our agent":
            continue
        label = a["where"]
        seen.add(label)
        j = jobs.get(label, {})
        seen_at = [t for t in (a.get("last_run"), (j.get("last_run") or "").replace(" ", "T") or None) if t]
        last = None
        for t in seen_at:  # the job's own log, or the daily report's last run: whichever is newer
            try:
                at = datetime.fromisoformat(t)
            except ValueError:
                continue
            last = at if last is None or at > last else last
        rows.append({"label": label, "last": last, "name": a["name"], "purpose": a["purpose"], "status": a["status"],
                     "detail": a["detail"], "report": j.get("status"), "last_run": j.get("last_run"),
                     "result": j.get("result") or "", "flags": list(flags.get(label, [])),
                     "next": a.get("next", "")})
    for r in register_rows():
        if r["installed"] and r["label"] not in seen:
            rows.append({"label": r["label"], "name": r["label"].replace(A.OURS, ""), "purpose": "",
                         "status": "not loaded", "detail": [f"when: {A.clean(r['trigger'])}"], "report": None, "last": None,
                         "last_run": None, "result": "", "flags": ["in the register, but no plist installed"],
                         "next": ""})
    rows.sort(key=lambda r: (A.RANK.get(r["status"], 9), r["name"]))
    return rows


def summary(agents, inv, day, aud, models=None):
    c = agents["counts"]
    ours = [a for a in agents["agents"] if a["kind"] == "Our agent"]
    claude = [a for a in agents["agents"] if a["kind"] == "Claude session"]
    needs = []
    for a in agents["agents"]:
        if a["status"] == "waiting":
            needs.append({"tab": "/agents", "text": f"🟡 {a['name']} is waiting for you ({A.tilde(a['where'])})"})
    for a in ours:
        if a["status"] == "failed":
            needs.append({"tab": "/launchd", "text": f"🔴 {a['name']} failed ({'; '.join(a['detail']) or 'last exit not 0'})"})
    # every job that is not plainly fine, with the one rule's reason and next step (status.py, D123)
    jobs = [{"name": a["name"], "state": a["verdict"], "why": a["why"], "next": a["next"]}
            for a in ours if a.get("verdict") in ("failed", "known", "found")]
    if not Path(DR.REGISTER).is_file():
        needs.append({"tab": "/launchd", "text": "🟡 the launchd register is missing: no schedules, and every plist of ours is flagged"})
    for r in inv:
        if r["flags"] and r["own"]:
            needs.append({"tab": "/launchd", "text": f"🟡 {r['label']}: {', '.join(r['flags'])}"})
    for x in M.needs(models) if models else []:
        needs.append({"tab": "/models", "text": x})
    failed = {a["name"] for a in ours if a["status"] == "failed"}
    for x in (day or {}).get("needs_action", []):
        m = re.fullmatch(r"([\w.-]+): last run exited -?\d+", x)
        if m and m.group(1) in failed:
            continue  # the same failure is already listed from launchd, with its exit code: one line per job (D132)
        needs.append({"tab": "/maintenance", "text": f"🧰 {x}"})
    for n in needs:  # the leading emoji was the state; it is now a field, drawn as a chip
        mark, _, rest = n["text"].partition(" ")
        n["level"] = LEVELS.get(mark, "warn")
        n["text"] = rest if mark in LEVELS else n["text"]
    return {
        "generated": agents["generated"],
        "agents": {"waiting": sum(a["status"] == "waiting" for a in claude), "busy": sum(a["status"] == "busy" for a in claude),
                   "idle": sum(a["status"] == "idle" for a in claude), "sessions": len(claude)},
        "launchd": {"ours": len(ours), "running": sum(a["status"] == "running" for a in ours),
                    "failed": sum(a["status"] == "failed" for a in ours),
                    "known": sum(a["status"] == "known" for a in ours),
                    "found": sum(a.get("verdict") == "found" for a in ours),
                    "not_loaded": sum(a["status"] == "not loaded" for a in ours),
                    "flagged": sum(bool(r["flags"]) for r in inv), "plists": len(inv)},
        "maintenance": {"date": day["date"] if day else None,
                        "to_act_on": len(day["needs_action"]) if day else None,
                        "jobs_bad": day["counts"].get("jobs_bad") if day else None,
                        "backups_bad": day["counts"].get("backups_bad") if day else None,
                        "audit": aud},
        "models": dict(models["totals"], up=models["ollama"]["up"]) if models else None,
        "jobs": jobs, "counts": c, "needs": needs,
    }


LEVELS = {"🔴": "bad", "🟡": "warn", "🧰": "warn", "🟢": "ok", "🔵": "busy"}

# --- pages ------------------------------------------------------------------------------------

CSS = A.CSS + TL.CSS + TP.CSS + """
.tiles3{display:grid;grid-template-columns:repeat(auto-fit,minmax(230px,1fr));gap:12px;margin:16px 0 8px}
a.tile{display:block;background:var(--panel);border:1px solid var(--line);border-top:3px solid var(--ink);border-radius:2px;
 padding:12px 14px 14px;color:var(--ink);text-decoration:none}
a.tile:hover{border-color:var(--rule);border-top-color:var(--accent)}
.tile h2{margin:0 0 10px}.tile .big{display:grid;gap:4px}
.stat{display:flex;align-items:baseline;gap:9px;font-size:15px}.stat .num{font-size:24px;line-height:1.15;min-width:1.9em}
.stat.zero{color:var(--muted)}.stat.zero .num{font-weight:400}
.stat.s-bad{color:var(--bad)}.stat.s-warn{color:var(--warn)}.stat.s-ok{color:var(--ok)}.stat.s-busy{color:var(--busy)}
.tile .sub{font-size:13px;color:var(--muted);margin-top:10px;padding-top:8px;border-top:1px solid var(--line);overflow-wrap:break-word}
ul.needs{list-style:none;padding:0;margin:0;border-top:1px solid var(--line)}
ul.needs a{display:grid;grid-template-columns:8.6em 1fr;gap:4px 12px;align-items:start;min-height:44px;padding:11px 2px;
 border-bottom:1px solid var(--line);color:var(--ink);text-decoration:none;overflow-wrap:break-word}
ul.needs a>span:last-child{min-width:0}ul.needs a:hover{background:var(--panel)}ul.needs .chip{justify-self:start;margin-top:1px}
@media (max-width:520px){ul.needs a{grid-template-columns:1fr}}
h2.sec{font-size:17px;margin:18px 0 8px}h2.lbl{font-size:12px}h2.lbl.sec{margin:26px 0 8px}
.tbl{overflow-x:auto;border:1px solid var(--line);border-radius:10px;background:var(--panel)}
table.ld{border-collapse:collapse;width:100%;font-size:14px}
table.ld th,table.ld td{text-align:left;vertical-align:top;padding:8px 10px;border-bottom:1px solid var(--line)}
table.ld th{font-size:12px;color:var(--muted);font-weight:600}
table.ld td.n{font-weight:650;white-space:nowrap}
table.ld td.w{min-width:14em}
.flag.big{font-size:14px;padding:6px 10px}
.flag{display:inline-block;background:var(--warn-bg);color:var(--warn);border-radius:6px;padding:0 6px;font-size:12px;margin:2px 4px 0 0}
details summary{min-height:44px;display:flex;align-items:center;cursor:pointer;font-weight:600}
@media (max-width:640px){table.ld,table.ld tbody,table.ld tr,table.ld td{display:block;width:auto}
 table.ld tr:first-child{display:none}table.ld tr{border-bottom:1px solid var(--line);padding:8px 0}
 table.ld td{border:0;padding:2px 12px}table.ld td.n{white-space:normal}table.ld td.w{min-width:0}
 table.ld td[data-l]::before{content:attr(data-l) ": ";color:var(--muted);font-size:13px}table.ld td.e{display:none}}
"""


def shell(title, active, body, refresh=0):
    return kit.shell(title, active, f"<main>\n{body}\n</main>", CSS, refresh=refresh)


def count(n, word, level=None):
    """One figure of a Home tile. A zero steps back; a figure that is not zero takes its state's colour
    and symbol (never colour alone). `level` is ok, bad, warn or busy; None is a plain count."""
    live = bool(n) and level in kit.SYMBOL
    mark = f'<span aria-hidden="true">{kit.SYMBOL[level]}</span> ' if live else ""
    cls = f"stat s-{level}" if live else "stat zero" if not n else "stat"
    return f'<span class="{cls}"><b class="num">{E(str(n))}</b><span>{mark}{E(word)}</span></span>'


def home(s, templates=None):
    ag, ld, mt = s["agents"], s["launchd"], s["maintenance"]
    aud = mt["audit"]
    m_big = (count(mt["to_act_on"], "to act on", "warn") + count(mt["jobs_bad"], "jobs failed or missing", "bad")
             + count(mt["backups_bad"], "backups not OK", "bad")) if mt["date"] else '<span class="muted">no daily report yet</span>'
    tiles = (
        f'<a class="tile" href="/agents"><h2 class="lbl">{kit.tab_label("/agents")}</h2><div class="big">{count(ag["waiting"], "waiting for you", "warn")}'
        f'{count(ag["busy"], "busy", "busy")}{count(ag["idle"], "idle")}</div>'
        f'<div class="sub">{ag["sessions"]} Claude sessions live</div></a>'
        f'<a class="tile" href="/launchd"><h2 class="lbl">{kit.tab_label("/launchd")}</h2><div class="big">{count(ld["failed"], "failed", "bad")}'
        f'{count(ld["known"], "known issue", "warn") if ld["known"] else ""}'
        f'{count(ld["running"], "running", "ok")}{count(ld["not_loaded"], "not loaded")}</div>'
        f'<div class="sub">{ld["ours"]} of ours · {ld["flagged"]} of {ld["plists"]} plists flagged</div></a>'
        + models_tile(s.get("models"))
        + f'<a class="tile" href="/maintenance"><h2 class="lbl">{kit.tab_label("/maintenance")}</h2><div class="big">{m_big}</div>'
        f'<div class="sub">daily report {E(mt["date"] or "—")}'
        + (f' · audit {E(aud["ran"])}: {E(aud["result"])}' if aud else "") + "</div></a>"
        + (TP.tile(templates) if templates else ""))
    needs = "".join(f'<li><a href="{E(n["tab"])}">{kit.chip(n["level"], kit.tab_label(n["tab"], icon=False))}'
                    f'<span>{A.brk(n["text"])}</span></a></li>' for n in s["needs"])
    body = (f'<h1>Control room</h1><p class="muted">as of {E(s["generated"].replace("T", " "))} · local, read-only (D100)</p>'
            f'<div class="tiles3">{tiles}</div>'
            f'<h2 class="lbl sec">Needs you · {len(s["needs"])}</h2>'
            + (f'<ul class="needs">{needs}</ul>' if needs else f'<p>{kit.chip("ok", "Nothing needs you")}</p>'))
    return shell("Home", "home", body)


def gb(x):
    return f"{x:g} GB"


def human(n):
    """Bytes as kB or MB under 1 GB, else GB: a 30 MB repo is not "0 GB"."""
    if n < 1e6:
        return f"{n / 1e3:.0f} kB"
    return f"{n / 1e6:.0f} MB" if n < 1e9 else f"{n / 1e9:.1f} GB"


def cell(label, html_text, empty=False):
    """A table cell that carries its column name for the phone card layout; an empty one is hidden there."""
    return f'<td data-l="{E(label)}"{" class=e" if empty else ""}>{html_text}</td>'


def until(sec):
    if sec is None:
        return "stays loaded"
    if sec <= 0:
        return "unloading now"
    return f"unloads in {sec // 60} min" if sec >= 60 else f"unloads in {sec} s"


def models_tile(m):
    if m is None:
        return ""
    if not m["up"]:
        big = kit.chip("bad", "Ollama not answering")
    else:
        big = (count(m["loaded"], f"in memory ({gb(m['loaded_gb'])})", "busy") + count(m["installed"], "installed")
               + count(m["missing"], "lineup gaps", "warn"))
    return (f'<a class="tile" href="/models"><h2 class="lbl">{kit.tab_label("/models")}</h2><div class="big">{big}</div>'
            f'<div class="sub">Ollama {gb(m["installed_gb"])} · Hugging Face cache {m["hf"]} repos, {gb(m["hf_gb"])}</div></a>')


def models_page(d):
    o, t, dk = d["ollama"], d["totals"], d["disk"]
    if not o["up"]:
        status = '<p class="flag big">⚠ ' + E(o.get("refused") or f"Ollama is not answering ({o.get('error', 'down')}): `brew services start ollama`") + "</p>"
    else:
        status = ""
    if o["loaded"]:
        cards = "".join(f'<li class="agent"><div class="top"><span class="st s-busy"><span aria-hidden="true">…</span>in memory</span>'
                        f'<span class="kind">{E(m["role"] or "not in the lineup")}</span></div>'
                        f'<div class="name">{A.brk(m["name"])}</div>'
                        f'<div class="meta">{gb(m["vram_gb"])} in memory · {E(until(m["unloads_in_s"]))}</div></li>'
                        for m in o["loaded"])
        mem = f'<ul class="list">{cards}</ul>'
    else:
        mem = '<p class="muted">Nothing loaded' + (" (Ollama is down)" if not o["up"] else "") + ".</p>"
    rows = "".join(
        f'<tr><td class="n">{A.brk(m["name"])}'
        + "".join(f'<br><span class="flag">⚠ {E(f)}</span>' for f in m["flags"]) + "</td>"
        + cell("Role", E(m["role"] or "—"), not m["role"])
        + cell("Params", E(" · ".join(x for x in (m["params"], m["quant"], m["runner"]) if x) or "—"),
               not (m["params"] or m["quant"] or m["runner"]))
        + cell("On disk", gb(m["size_gb"])) + cell("Pulled", E(m["modified"])) + "</tr>" for m in o["installed"])
    rows += "".join(f'<tr><td class="n">{A.brk(m["name"])}<br><span class="flag">⚠ in the lineup, not installed</span></td>'
                    + cell("Role", E(m["role"])) + cell("Params", "—", True) + cell("On disk", "—", True)
                    + cell("Pulled", "—", True) + "</tr>" for m in d["lineup"]["missing"])
    head = "<tr><th>Model</th><th>Role</th><th>Params · quant · runner</th><th>On disk</th><th>Pulled</th></tr>"
    hf = "".join(f'<tr><td class="n">{A.brk(r["repo"])}</td>' + cell("On disk", human(r["bytes"]))
                 + cell("Snapshots", str(r["snapshots"])) + cell("Changed", E(r["changed"] or "—"), not r["changed"])
                 + "</tr>" for r in d["hf"])
    hhead = "<tr><th>Repo</th><th>On disk</th><th>Snapshots</th><th>Changed</th></tr>"
    foot = [f'Ollama {E(o["version"])}' if o.get("version") else "Ollama down"]
    if dk:
        foot.append(f'{"⚠ low: " if dk["free_gb"] < dk["floor_gb"] else ""}{gb(dk["free_gb"])} free of {gb(dk["total_gb"])} '
                    f'(llm update keeps {dk["floor_gb"]:g} GB)')
    foot.append("lineup: config/llm/lineup · commands: llm models, llm free (docs/llm.md)")
    body = (f'<h1>Models</h1><p class="muted">as of {E(d["generated"].replace("T", " "))} · refreshes every 10 s · '
            f'local, read-only (D101)</p>{status}'
            f'<h2 class="sec">In memory ({t["loaded"]}, {gb(t["loaded_gb"])})</h2>{mem}'
            f'<h2 class="sec">Ollama, installed ({t["installed"]}, {gb(t["installed_gb"])})</h2>'
            + (f'<div class="tbl"><table class="ld">{head}{rows}</table></div>' if rows else '<p class="muted">None.</p>')
            + f'<h2 class="sec">Hugging Face cache ({t["hf"]}, {gb(t["hf_gb"])})</h2>'
            + (f'<div class="tbl"><table class="ld">{hhead}{hf}</table></div>' if hf else '<p class="muted">Empty or not present.</p>')
            + f'<p class="muted">{" · ".join(foot)}</p>')
    return shell("Models", "models", body, refresh=10)


def launchd_page(rows, inv, timeline="", now=None):
    def tr(r):
        ran = (f'<div class="muted">last ran {E(kit.ago((now - r["last"]).total_seconds()))}</div>'
               if now and r.get("last") and r["status"] != "running" else "")
        det = "; ".join(r["detail"])
        flags = "".join(f'<span class="flag">⚠ {E(f)}</span>' for f in r["flags"])
        report = (f'{E(r["report"])}' + (f' · {E(r["last_run"])}' if r["last_run"] else "")) if r["report"] else "—"
        return (f'<tr><td class="n">{A.brk(r["name"])}{"<br>" + flags if flags else ""}</td><td>{A.chip(r["status"])}</td>'
                f'<td class="w">{A.brk(r["purpose"] or "—")}<div class="muted">{E(det)}</div>'
                + (f'<div class="muted">next: <code>{E(r["next"])}</code></div>' if r.get("next") else "")
                + f'</td><td>{report}{ran}</td><td class="w">{E(r["result"] or "—")}</td></tr>')
    head = "<tr><th>Agent</th><th>Now</th><th>Purpose · schedule</th><th>Daily report</th><th>Last result</th></tr>"
    flagged = [r for r in inv if r["flags"]]
    rest = [r for r in inv if not r["flags"]]

    def plist_rows(rs):
        return "".join(f'<tr><td class="n">{A.brk(r["label"])}</td><td>{E(r["state"])}</td>'
                       f'<td>{E("" if r["last_exit"] is None else str(r["last_exit"]))}</td>'
                       f'<td class="w">{A.brk(A.tilde(r["program"]) or "—")}</td>'
                       f'<td>{"".join(f"<span class=flag>⚠ {E(f)}</span>" for f in r["flags"]) or E(r["where"])}</td></tr>'
                       for r in rs)
    phead = "<tr><th>Label</th><th>State</th><th>Last exit</th><th>Program</th><th>Flags · where</th></tr>"
    body = (f'<h1>Launchd</h1><p class="muted">{len(rows)} of our agents · {len(inv)} plists on this Mac, '
            f'{len(flagged)} flagged · register: private/registers/launchd.md (D69)</p>'
            f'{timeline}<h2 class="sec">Now, per agent</h2>'
            f'<div class="tbl"><table class="ld">{head}{"".join(tr(r) for r in rows)}</table></div>'
            f'<h2 class="sec">Flagged plists ({len(flagged)})</h2>'
            + (f'<div class="tbl"><table class="ld">{phead}{plist_rows(flagged)}</table></div>' if flagged
               else f'<p>{kit.chip("ok", "None flagged")}</p>')
            + f'<details><summary>All other plists ({len(rest)})</summary>'
            f'<div class="tbl"><table class="ld">{phead}{plist_rows(rest)}</table></div></details>')
    return shell("Launchd", "launchd", body)


# --- server -----------------------------------------------------------------------------------

class ControlRoom(MA.Pages):
    """kit's handler (the guards, HEAD, quiet logging) and web's routes, with the live tabs in front."""
    server_version = "control-room"
    errors = (OSError, ValueError, KeyError, TypeError, AttributeError)

    def route(self, path, query):
        cfg = self.server.cfg
        if path in ("/", "/api/summary"):
            agents = A.collect()
            s = summary(agents, inventory(), latest_day(cfg["reports"]), audit(), M.collect(A.now()))
            if path == "/":
                return self.send(200, home(s, TP.collect(A.now())))
            return self.send(200, json.dumps(s), "application/json")
        if path == "/agents":
            return self.send(200, A.page(A.collect()))
        if path == "/api/agents":
            return self.send(200, json.dumps(A.collect()), "application/json")
        if path == "/models":
            return self.send(200, models_page(M.collect(A.now())))
        if path == "/api/models":
            return self.send(200, json.dumps(M.collect(A.now())), "application/json")
        if path == "/templates":
            return self.send(200, shell("Templates", "templates", TP.body(TP.collect(A.now()))))
        if path == "/api/templates":
            return self.send(200, json.dumps(TP.collect(A.now())), "application/json")
        if path == "/launchd":
            inv = inventory()
            rows = launchd_rows(A.collect(), inv, latest_day(cfg["reports"]))
            now = A.now().replace(tzinfo=None)
            tl = TL.render(TL.rows(rows, MA.days(cfg["reports"]), DR.AGENTS_DIR, now), now)
            return self.send(200, launchd_page(rows, inv, tl, now))
        return super().route(path, query)


def main(argv):
    p = argparse.ArgumentParser(description="One local app for agents, launchd, models and maintenance (D100, D101).")
    p.add_argument("--port", type=int, default=0, help="0 (default): any free port")
    p.add_argument("--no-open", action="store_true")
    p.add_argument("--token-file", type=Path, help="keep the token in this file (mode 600, made if missing), "
                   "so a bookmark keeps working; the token is then never printed")
    p.add_argument("--print-url", nargs="?", const="/", metavar="TAB",
                   help="with --token-file and --port: print the bookmark URL (of TAB, default /) and exit")
    p.add_argument("--reports", type=Path, default=DR.OUT, help="the daily reports folder")
    p.add_argument("--json", action="store_true", help="print the agents data once and exit; no server")
    try:
        args = p.parse_args(argv)
    except SystemExit as e:
        return 0 if e.code == 0 else 2
    if args.json:
        print(json.dumps(A.collect(), indent=2))
        return 0
    token = None
    if args.token_file:
        token, err = kit.load_token(args.token_file)
        if err:
            print(f"control-room: {err}", file=sys.stderr)
            return 2
    if args.print_url is not None:
        if not (token and args.port):
            print("control-room: --print-url needs --token-file and --port", file=sys.stderr)
            return 2
        tab = args.print_url if args.print_url in TAB_PATHS else None
        if tab is None and not re.fullmatch(r"/day/\d{4}-\d{2}-\d{2}", args.print_url):
            print(f"control-room: --print-url takes one of {', '.join(sorted(TAB_PATHS))}", file=sys.stderr)
            return 2
        print(f"http://127.0.0.1:{args.port}{tab or args.print_url}?t={token}")
        return 0
    try:
        srv = kit.LocalServer(("127.0.0.1", args.port), ControlRoom)
    except OSError as e:
        print(f"control-room: cannot listen on 127.0.0.1:{args.port} ({e.strerror}); leave out --port", file=sys.stderr)
        return 2
    port = srv.server_address[1]
    stable = token is not None
    token = token or secrets.token_urlsafe(24)
    srv.cfg = {"token": token, "cookie": "cr", "csp": CSP, "cookie_days": COOKIE_DAYS, "forbidden": FORBIDDEN, "reports": args.reports,
               "hosts": {f"127.0.0.1:{port}", f"localhost:{port}"}}
    url = f"http://127.0.0.1:{port}/?t={token}"
    shown = f"http://127.0.0.1:{port}/ (token in {args.token_file})" if stable else url
    print(f"control-room: {shown}  (Ctrl-C stops it)", flush=True)
    if not args.no_open:
        subprocess.run(["open", url], check=False)
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        srv.server_close()
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
