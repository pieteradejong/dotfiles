#!/usr/bin/env python3
"""scripts/app/control-room.py — one local app for agents, launchd and maintenance (D100).

Merges what were agents-app (D96) and maintenance-app (D71) into one server, one port, one
bookmark. notes-app stays its own app. Tabs, each with the same nav:

  /              Home: four tiles (agents, launchd, models, maintenance) and one "needs you" list
  /agents        every agent running now and what it is for (scripts/app/agents.py), refreshed every 5 s
  /launchd       our launch agents in one table (state, schedule, last run and result, register
                 flags), then every flagged plist, then the rest on request
  /models        local models: what is in memory now, what Ollama has installed against the lineup,
                 the Hugging Face cache, disk free (scripts/app/models.py, D101), refreshed every 10 s
  /maintenance, /day/YYYY-MM-DD[.md], /live, /dashboard, /flows
                 the maintenance pages (scripts/maintenance-app.py)
  /api/agents, /api/models, /api/summary, /api/days, /api/day/YYYY-MM-DD   the same data as JSON

Read-only and local by construction (docs/policy/secure-development.md), on maintenance-app's
handler: 127.0.0.1 only, a token (per run, or kept in a mode-600 file with --token-file for an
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
import importlib.util
import json
import re
import secrets
import subprocess
import sys
import time
from http.server import ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

HERE = Path(__file__).resolve().parent


def _load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


A = _load("cr_agents", HERE / "agents.py")  # the agent collectors and the Agents tab
M = _load("cr_models", HERE / "models.py")  # the local models (Models tab)
C = _load("cr_cloud", HERE / "cloud.py")    # cloud storage health checks
MA, DR = A.MA, A.DR                          # maintenance pages and handler; the daily report
NA = MA.load("notes_app", "notes-app.py")    # load_token (D81)
E = html.escape
CSP = A.CSP
TAB_PATHS = {"/", "/agents", "/launchd", "/models", "/maintenance", "/live", "/dashboard", "/flows"}
INVENTORY_TTL = 30  # seconds: launchctl print per LaunchDaemon is slow, so the plist inventory is cached
_inventory = {"t": 0.0, "rows": None}


# --- data -------------------------------------------------------------------------------------

def inventory():
    """Every launchd plist with its flags (the daily report's inventory, D78), cached briefly."""
    if _inventory["rows"] is None or time.monotonic() - _inventory["t"] > INVENTORY_TTL:
        registered = {r["label"] for r in DR.parse_register(DR.REGISTER)}
        _inventory["rows"] = DR.launchd_inventory(DR.launchctl_list(""), registered, None)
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
        rows.append({"label": label, "name": a["name"], "purpose": a["purpose"], "status": a["status"],
                     "detail": a["detail"], "report": j.get("status"), "last_run": j.get("last_run"),
                     "result": j.get("result") or "", "flags": list(flags.get(label, []))})
    for r in DR.parse_register(DR.REGISTER):
        if r["installed"] and r["label"] not in seen:
            rows.append({"label": r["label"], "name": r["label"].replace(A.OURS, ""), "purpose": "",
                         "status": "not loaded", "detail": [f"when: {A.clean(r['trigger'])}"], "report": None,
                         "last_run": None, "result": "", "flags": ["in the register, but no plist installed"]})
    rows.sort(key=lambda r: (A.RANK.get(r["status"], 9), r["name"]))
    return rows


def summary(agents, inv, day, aud, models=None, cloud=None):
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
    for r in inv:
        if r["flags"] and r["own"]:
            needs.append({"tab": "/launchd", "text": f"🟡 {r['label']}: {', '.join(r['flags'])}"})
    for x in M.needs(models) if models else []:
        needs.append({"tab": "/models", "text": x})
    for x in C.needs(cloud) if cloud else []:
        needs.append({"tab": "/", "text": x})
    for x in (day or {}).get("needs_action", []):
        needs.append({"tab": "/maintenance", "text": f"🧰 {x}"})
    return {
        "generated": agents["generated"],
        "agents": {"waiting": sum(a["status"] == "waiting" for a in claude), "busy": sum(a["status"] == "busy" for a in claude),
                   "idle": sum(a["status"] == "idle" for a in claude), "sessions": len(claude)},
        "launchd": {"ours": len(ours), "running": sum(a["status"] == "running" for a in ours),
                    "failed": sum(a["status"] == "failed" for a in ours),
                    "not_loaded": sum(a["status"] == "not loaded" for a in ours),
                    "flagged": sum(bool(r["flags"]) for r in inv), "plists": len(inv)},
        "maintenance": {"date": day["date"] if day else None,
                        "to_act_on": len(day["needs_action"]) if day else None,
                        "jobs_bad": day["counts"].get("jobs_bad") if day else None,
                        "backups_bad": day["counts"].get("backups_bad") if day else None,
                        "audit": aud},
        "models": dict(models["totals"], up=models["ollama"]["up"]) if models else None,
        "cloud": cloud["totals"] if cloud else None,
        "counts": c, "needs": needs,
    }


# --- pages ------------------------------------------------------------------------------------

CSS = A.CSS + """
.tiles3{display:grid;grid-template-columns:repeat(auto-fit,minmax(220px,1fr));gap:10px;margin:12px 0}
a.tile{display:block;background:var(--panel);border:1px solid var(--line);border-radius:12px;padding:12px 14px;color:var(--ink);text-decoration:none}
a.tile:hover{border-color:var(--ink)}
.tile h2{font-size:17px;margin:0 0 6px}.tile .big{font-size:15px;display:flex;flex-wrap:wrap;gap:6px 10px}
.tile .sub{font-size:13px;color:var(--muted);margin-top:6px;overflow-wrap:break-word}
ul.needs{list-style:none;padding:0;margin:0;display:grid;gap:6px}
ul.needs a{display:block;min-height:44px;padding:10px 12px;background:var(--panel);border:1px solid var(--line);border-radius:10px;color:var(--ink);text-decoration:none;overflow-wrap:break-word}
h2.sec{font-size:17px;margin:18px 0 8px}
.tbl{overflow-x:auto;border:1px solid var(--line);border-radius:10px;background:var(--panel)}
table.ld{border-collapse:collapse;width:100%;font-size:14px}
table.ld th,table.ld td{text-align:left;vertical-align:top;padding:8px 10px;border-bottom:1px solid var(--line)}
table.ld th{font-size:12px;color:var(--muted);font-weight:600}
table.ld td.n{font-weight:650;white-space:nowrap}
table.ld td.w{min-width:14em}
.flag{display:inline-block;background:var(--warn-bg);color:var(--warn);border-radius:6px;padding:0 6px;font-size:12px;margin:2px 4px 0 0}
details summary{min-height:44px;display:flex;align-items:center;cursor:pointer;font-weight:600}
@media (max-width:640px){table.ld,table.ld tbody,table.ld tr,table.ld td{display:block;width:auto}
 table.ld tr:first-child{display:none}table.ld tr{border-bottom:1px solid var(--line);padding:8px 0}
 table.ld td{border:0;padding:2px 12px}table.ld td.n{white-space:normal}table.ld td.w{min-width:0}
 table.ld td[data-l]::before{content:attr(data-l) ": ";color:var(--muted);font-size:13px}table.ld td.e{display:none}}
"""


def shell(title, active, body, refresh=0):
    meta = f'<meta http-equiv="refresh" content="{int(refresh)}">' if refresh else ""
    return f"""<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">{meta}
<title>{E(title)} · Control room</title><style>{CSS}{MA.NAV_CSS}</style></head><body>{MA.nav(active)}<main>
{body}
</main></body></html>
"""


def count(n, word):
    return f"<span><b>{E(str(n))}</b> {E(word)}</span>"


def home(s, cloud=None):
    ag, ld, mt = s["agents"], s["launchd"], s["maintenance"]
    aud = mt["audit"]
    m_big = (count(mt["to_act_on"], "to act on") + count(mt["jobs_bad"], "jobs failed or missing")
             + count(mt["backups_bad"], "backups not OK")) if mt["date"] else "<span>no daily report yet</span>"
    tiles = (
        f'<a class="tile" href="/agents"><h2>🤖 Agents</h2><div class="big">{count(ag["waiting"], "🟡 waiting for you")}'
        f'{count(ag["busy"], "🔵 busy")}{count(ag["idle"], "⚪ idle")}</div>'
        f'<div class="sub">{ag["sessions"]} Claude sessions live</div></a>'
        f'<a class="tile" href="/launchd"><h2>🕒 Launchd</h2><div class="big">{count(ld["running"], "🟢 running")}'
        f'{count(ld["failed"], "🔴 failed")}{count(ld["not_loaded"], "⚫ not loaded")}</div>'
        f'<div class="sub">{ld["ours"]} of ours · {ld["flagged"]} of {ld["plists"]} plists flagged</div></a>'
        + models_tile(s.get("models"))
        + cloud_tile(s.get("cloud"))
        + f'<a class="tile" href="/maintenance"><h2>🧰 Maintenance</h2><div class="big">{m_big}</div>'
        f'<div class="sub">daily report {E(mt["date"] or "—")}'
        + (f' · audit {E(aud["ran"])}: {E(aud["result"])}' if aud else "") + "</div></a>")
    needs = "".join(f'<li><a href="{E(n["tab"])}">{A.brk(n["text"])}</a></li>' for n in s["needs"])
    cloud_section = cloud_health_section(cloud) if cloud else ""
    body = (f'<h1>Control room</h1><p class="muted">as of {E(s["generated"].replace("T", " "))} · local, read-only (D100)</p>'
            f'<div class="tiles3">{tiles}</div>'
            f'<h2 class="sec">Needs you ({len(s["needs"])})</h2>'
            + (f'<ul class="needs">{needs}</ul>' if needs else '<p class="muted">🟢 Nothing needs you.</p>')
            + cloud_section)
    return shell("Home", "home", body)


def cloud_health_section(cloud):
    if not cloud or not cloud.get("services"):
        return ""
    rows = []
    for s in cloud["services"]:
        status_class = {"ok": "s-running", "failing": "s-failed", "not_configured": "s-not-loaded"}.get(s["status"], "")
        emoji = {"ok": "🟢", "failing": "🔴", "not_configured": "⚪"}.get(s["status"], "")
        label = {"ok": "ok", "failing": "failing", "not_configured": "not configured"}.get(s["status"], s["status"])
        chip = f'<span class="st {status_class}">{emoji} {E(label)}</span>'
        name = f'{E(s["name"])} (S3)' if s["type"] == "s3" else E(s["name"])
        checked = s.get("checked_at", "").replace("T", " ")[:19] if s.get("checked_at") else "—"
        ms = f'{s["response_ms"]} ms' if s.get("response_ms") else "—"
        rows.append(f'<tr><td class="n">{name}</td><td>{chip}</td><td class="w">{E(s["reason"])}</td>'
                    f'<td>{E(checked)}</td><td>{ms}</td></tr>')
    head = "<tr><th>Service</th><th>Status</th><th>Reason</th><th>Checked</th><th>Response</th></tr>"
    return (f'<h2 class="sec" id="cloud">☁️ Cloud storage ({len(cloud["services"])})</h2>'
            f'<p class="muted">rclone and S3 health checks (cached {C.TTL}s) · configure with CLOUD_REMOTES / CLOUD_S3_BUCKETS</p>'
            f'<div class="tbl"><table class="ld">{head}{"".join(rows)}</table></div>')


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
        big = '<span>🔴 Ollama not answering</span>'
    else:
        big = (count(m["loaded"], f"🧠 in memory ({gb(m['loaded_gb'])})") + count(m["installed"], "installed")
               + count(m["missing"], "🟡 lineup gaps"))
    return (f'<a class="tile" href="/models"><h2>🧠 Models</h2><div class="big">{big}</div>'
            f'<div class="sub">Ollama {gb(m["installed_gb"])} · Hugging Face cache {m["hf"]} repos, {gb(m["hf_gb"])}</div></a>')


def cloud_tile(c):
    if c is None:
        return ""
    t = c
    if t["failing"]:
        big = count(t["failing"], "🔴 failing") + count(t["ok"], "🟢 ok")
    elif t["ok"]:
        big = count(t["ok"], "🟢 ok") + count(t["not_configured"], "⚪ not configured")
    else:
        big = count(t["not_configured"], "⚪ not configured")
    sub = f'{t["total"]} service(s) checked'
    return f'<a class="tile" href="#cloud"><h2>☁️ Cloud</h2><div class="big">{big}</div><div class="sub">{sub}</div></a>'


def models_page(d):
    o, t, dk = d["ollama"], d["totals"], d["disk"]
    if not o["up"]:
        status = '<p class="flag">⚠ ' + E(o.get("refused") or f"Ollama is not answering ({o.get('error', 'down')}): `brew services start ollama`") + "</p>"
    else:
        status = ""
    if o["loaded"]:
        cards = "".join(f'<li class="agent"><div class="top"><span class="st s-running">🧠 in memory</span>'
                        f'<span class="kind">{E(m["role"] or "not in the lineup")}</span></div>'
                        f'<div class="name">{A.brk(m["name"])}</div>'
                        f'<div class="meta">{gb(m["vram_gb"])} in memory · {E(until(m["unloads_in_s"]))}</div></li>'
                        for m in o["loaded"])
        mem = f'<ul class="list">{cards}</ul>'
    else:
        mem = '<p class="muted">⚪ Nothing loaded' + (" (Ollama is down)" if not o["up"] else "") + ".</p>"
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
        foot.append(f'{"🟡 " if dk["free_gb"] < dk["floor_gb"] else ""}{gb(dk["free_gb"])} free of {gb(dk["total_gb"])} '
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


def launchd_page(rows, inv):
    def tr(r):
        det = "; ".join(r["detail"])
        flags = "".join(f'<span class="flag">⚠ {E(f)}</span>' for f in r["flags"])
        report = (f'{E(r["report"])}' + (f' · {E(r["last_run"])}' if r["last_run"] else "")) if r["report"] else "—"
        return (f'<tr><td class="n">{A.brk(r["name"])}{"<br>" + flags if flags else ""}</td><td>{A.chip(r["status"])}</td>'
                f'<td class="w">{A.brk(r["purpose"] or "—")}<div class="muted">{E(det)}</div></td>'
                f'<td>{report}</td><td class="w">{E(r["result"] or "—")}</td></tr>')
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
            f'<div class="tbl"><table class="ld">{head}{"".join(tr(r) for r in rows)}</table></div>'
            f'<h2 class="sec">Flagged plists ({len(flagged)})</h2>'
            + (f'<div class="tbl"><table class="ld">{phead}{plist_rows(flagged)}</table></div>' if flagged
               else '<p class="muted">🟢 None flagged.</p>')
            + f'<details><summary>All other plists ({len(rest)})</summary>'
            f'<div class="tbl"><table class="ld">{phead}{plist_rows(rest)}</table></div></details>')
    return shell("Launchd", "launchd", body)


# --- server -----------------------------------------------------------------------------------

class ControlRoom(MA.App):
    """maintenance-app's handler (send, authorised, HEAD, quiet logging, the maintenance routes)
    with the control room's own routes in front."""
    server_version = "control-room"

    def do_GET(self):
        url = urlsplit(self.path)
        query = parse_qs(url.query)
        if not self.authorised(query):
            return self.send(403, "forbidden\n", "text/plain; charset=utf-8")
        cfg, path = self.server.cfg, url.path
        if "t" in query:  # take the token out of the address bar, keep it in a cookie
            cookie = f"{cfg['cookie']}={cfg['token']}; HttpOnly; SameSite=Strict; Path=/"
            return self.send(303, "", extra=(("Location", path or "/"), ("Set-Cookie", cookie)))
        try:
            if path in ("/", "/api/summary"):
                agents = A.collect()
                cloud = C.collect()
                s = summary(agents, inventory(), latest_day(cfg["reports"]), audit(), M.collect(A.now()), cloud)
                if path == "/":
                    return self.send(200, home(s, cloud))
                return self.send(200, json.dumps(s), "application/json")
            if path == "/api/cloud":
                return self.send(200, json.dumps(C.collect()), "application/json")
            if path == "/agents":
                return self.send(200, A.page(A.collect(), MA.nav("agents")))
            if path == "/api/agents":
                return self.send(200, json.dumps(A.collect()), "application/json")
            if path == "/models":
                return self.send(200, models_page(M.collect(A.now())))
            if path == "/api/models":
                return self.send(200, json.dumps(M.collect(A.now())), "application/json")
            if path == "/launchd":
                inv = inventory()
                return self.send(200, launchd_page(launchd_rows(A.collect(), inv, latest_day(cfg["reports"])), inv))
        except (OSError, ValueError, KeyError, TypeError, AttributeError) as e:
            return self.send(500, f"error: {E(type(e).__name__)}\n", "text/plain; charset=utf-8")
        return super().do_GET()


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
        token, err = NA.load_token(args.token_file)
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
        srv = ThreadingHTTPServer(("127.0.0.1", args.port), ControlRoom)
    except OSError as e:
        print(f"control-room: cannot listen on 127.0.0.1:{args.port} ({e.strerror}); leave out --port", file=sys.stderr)
        return 2
    port = srv.server_address[1]
    stable = token is not None
    token = token or secrets.token_urlsafe(24)
    srv.cfg = {"token": token, "cookie": "cr", "csp": CSP, "reports": args.reports, "report_mod": DR,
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
