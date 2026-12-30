"""scripts/app/agents.py — which agents are running on this Mac right now, and what each one is for.
A module of the control room (scripts/app/control-room.py, D100; first built as agents-app, D96).
It lists, with equal weight:
  - Claude Code sessions: one per ~/.claude/sessions/<pid>.json whose process is alive (pid and
    start time both match, so a recycled pid is not a session). Name = its purpose, status busy /
    waiting for you / idle, project folder, running since, last activity, Remote Control link;
  - our launch agents (com.pieterdejong.*): loaded or only installed, running or not, last exit,
    trigger, and purpose from the flows catalog and the launchd register;
  - third-party launch agents and daemons in the user's launchd domain: purpose from the register
    when it has a row, else the app or program that runs;
  - apps launchd started (application.*) and Apple's own jobs are counted, and shown on request.
Read-only. From ~/.claude/sessions it opens only files named <digits>.json, at most 64 KB each —
never the .key files, never the sockets, never a transcript.
collect() returns the data; page(d, nav) renders the Agents tab (works without JavaScript; with
it, refreshes every 5 s from /api/agents).
Env:    CLAUDE_SESSIONS_DIR (~/.claude/sessions) · PS (ps) · LAUNCHCTL · LAUNCH_AGENTS_DIR ·
        LAUNCHD_REGISTER · FLOWS_CATALOG · NOW (ISO, for tests)
"""

import glob
import html
import json
import os
import re
import subprocess
from datetime import UTC, datetime
from pathlib import Path

import daily as DR  # AGENTS_DIR, REGISTER, now
import kit
import status as S
import timeline as TL  # a job's plist and when it last wrote to its log (D131)
import usage as U  # Claude Code token counts (D127)  # the one rule for a job's state (D123), and launchctl_list

REPO = Path(__file__).resolve().parents[2]  # scripts/app/agents-app.py → the repo root
HOME = Path.home()
SESSIONS = Path(os.environ.get("CLAUDE_SESSIONS_DIR") or HOME / ".claude" / "sessions")
CATALOG = Path(os.environ.get("FLOWS_CATALOG") or REPO / "private" / "registers" / "flows.json")
PS = os.environ.get("PS", "ps")
OURS = "com.pieterdejong."
SESSION_FILE = re.compile(r"^\d{1,10}\.json$")
SESSION_MAX = 64 * 1024
CSP = ("default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; connect-src 'self'; "
       "img-src data:; form-action 'none'; frame-ancestors 'none'; base-uri 'none'")
# lower = more urgent; the list sorts by it
RANK = {"waiting": 0, "failed": 1, "known": 2, "busy": 3, "running": 4, "idle": 5, "scheduled": 6, "loaded": 7,
        "not loaded": 8}
EMOJI = {"waiting": "🟡", "failed": "🔴", "busy": "🔵", "running": "🟢", "idle": "⚪", "scheduled": "🕒",
         "loaded": "⚪", "not loaded": "⚫", "known": "🟡"}
LABEL = {"waiting": "waiting for you", "failed": "failed", "busy": "busy", "running": "running",
         "idle": "idle", "scheduled": "waiting for its time", "loaded": "loaded, not running",
         "not loaded": "installed, not loaded", "known": "known issue"}
KINDS = ["Claude session", "Our agent", "Third-party agent", "App", "Apple"]


E = html.escape


def now():
    return DR.now().replace(microsecond=0)


def tilde(p):
    p, h = str(p or ""), str(HOME)
    return "~" + p[len(h):] if p == h or p.startswith(h + "/") else p


def from_ms(v):
    try:
        return datetime.fromtimestamp(int(v) / 1000).replace(microsecond=0)
    except (TypeError, ValueError, OverflowError, OSError):
        return None


def iso(t):
    return t.isoformat() if t else None


# --- sources ----------------------------------------------------------------------------------

LSTART = "%a %b %d %H:%M:%S %Y"


def start_forms(utc_text):
    """The ways a session file may write a process start: UTC (what Claude Code writes) or local."""
    try:
        t = datetime.strptime(utc_text, LSTART).replace(tzinfo=UTC)
    except ValueError:
        return {utc_text}
    fmt = lambda x: x.strftime("%a %b ") + str(x.day) + x.strftime(" %H:%M:%S %Y")
    return {fmt(t), fmt(t.astimezone().replace(tzinfo=None)), utc_text}


def processes():
    """pid -> (start in UTC, command) from one `ps` call; {} when ps can't run."""
    try:
        r = subprocess.run([PS, "-axo", "pid=,lstart=,command="], capture_output=True, text=True,
                           timeout=15, check=False, env=dict(os.environ, LC_ALL="C", TZ="UTC"))
    except (OSError, subprocess.TimeoutExpired):
        return {}
    out = {}
    for line in r.stdout.splitlines():
        m = re.match(r"\s*(\d+)\s+(\w{3}\s+\w{3}\s+\d+\s+[\d:]{8}\s+\d{4})\s+(.*)$", line)
        if m:
            out[m.group(1)] = (" ".join(m.group(2).split()), m.group(3))
    return out


def sessions(procs):
    """Live Claude Code sessions, and how many session files belong to ended processes."""
    live, ended = [], 0
    try:
        names = sorted(os.listdir(SESSIONS))
    except OSError:
        return live, ended
    for name in names:
        if not SESSION_FILE.match(name):
            continue  # never the .key files or anything else in the folder
        path = SESSIONS / name
        try:
            if path.is_symlink() or not path.is_file() or path.stat().st_size > SESSION_MAX:
                continue
            d = json.loads(path.read_text(encoding="utf-8", errors="replace"))
        except (OSError, ValueError):
            continue
        if not isinstance(d, dict):
            continue
        pid = str(d.get("pid") or name.split(".")[0])
        proc = procs.get(pid)
        want = " ".join(str(d.get("procStart") or "").split())
        if not proc or (want and want not in start_forms(proc[0])):
            ended += 1
            continue
        status = {"busy": "busy", "waiting": "waiting", "idle": "idle"}.get(str(d.get("status")), "running")
        title = str(d.get("name") or "").strip() or "(no name yet)"
        cwd = tilde(d.get("cwd"))
        detail = []
        if d.get("bridgeSessionId"):
            detail.append("Remote Control: reachable from claude.ai and the phone")
        if d.get("kind") and d.get("kind") != "interactive":
            detail.append(f"kind {d.get('kind')}")
        if d.get("nameSource") == "auto":
            detail.append("name given automatically")
        if d.get("version"):
            detail.append(f"Claude Code {d.get('version')}")
        live.append({
            "id": f"claude:{pid}", "kind": "Claude session", "name": title,
            "purpose": f"Claude Code in {cwd}" if cwd else "Claude Code",
            "card_detail": [],  # version, name source, bridge: in the API; the card shows a 📱 badge
            "status": status, "where": cwd, "pid": pid,
            "since": iso(from_ms(d.get("startedAt"))), "last": iso(from_ms(d.get("updatedAt"))),
            "status_since": iso(from_ms(d.get("statusUpdatedAt"))), "detail": detail,
            "remote": bool(d.get("bridgeSessionId")), "session_id": str(d.get("sessionId") or ""),
        })
    return live, ended


def clean(md):
    s = re.sub(r"`([^`]*)`", r"\1", md)
    s = re.sub(r"\*\*([^*]*)\*\*", r"\1", s)
    s = re.sub(r"\[([^\]]*)\]\([^)]*\)", r"\1", s)
    return s.strip()


def register():
    """label -> {"trigger", "runs"} from the launchd register's table (private; absent is fine)."""
    out = {}
    try:
        text = Path(DR.REGISTER).read_text(encoding="utf-8", errors="replace")
    except OSError:
        return out
    for line in text.splitlines():
        m = re.match(r"^\|\s*`([^`]+)`\s*\|(.*)\|\s*$", line)
        if not m:
            continue
        cells = [c.strip() for c in m.group(2).split(" | ")]
        if len(cells) >= 3:
            out[m.group(1)] = {"trigger": clean(cells[1]), "runs": clean(cells[2])}
    return out


def catalog():
    """label -> the job's rule (flow names, accepted exit codes, always-on, known issue): status.py."""
    return S.catalog(CATALOG)


def short(s, n):
    s = str(s)
    return s if len(s) <= n else s[: n - 1].rstrip() + "…"


def program_name(cmd):
    m = re.search(r"/([^/]+)\.app/", cmd or "")
    if m:
        return m.group(1)
    first = (cmd or "").split()
    return os.path.basename(first[0]) if first else ""


def label_words(label):
    parts = [p for p in re.split(r"[.]", label) if p and not p.isdigit()]
    if parts and parts[0] in ("com", "org", "net", "io", "sh", "application", "homebrew"):
        parts = parts[1:]
    if parts and parts[0] in ("com", "org", "net", "io"):
        parts = parts[1:]
    return " · ".join(parts[:3])


def launch_agents(procs, reg, cat):
    lc = S.launchctl_list("")
    rows = []
    seen = set()
    for label, (pid, code) in sorted((lc or {}).items()):
        seen.add(label)
        if label.startswith(OURS):
            kind = "Our agent"
        elif label.startswith(("com.apple.", "application.com.apple.")):
            kind = "Apple"
        elif label.startswith("application."):
            kind = "App"
        else:
            kind = "Third-party agent"
        cmd = procs.get(str(pid), ("", ""))[1] if pid else ""
        names = cat.get(label, {}).get("names", [])
        r = reg.get(label, {})
        # ours: the one rule (status.py, D123). "found" stays "waiting for its time": it ran to the end.
        v = S.verdict(label, pid, code, cat.get(label)) if kind == "Our agent" else {"state": "", "why": "", "next": ""}
        if pid:
            status = "running"
        elif kind == "Our agent":
            status = {"failed": "failed", "known": "known"}.get(v["state"], "scheduled")
        else:
            status = "loaded"
        if names:
            purpose = ", ".join(dict.fromkeys(names))
        elif r.get("runs"):
            purpose = short(r["runs"], 160)
        elif cmd:
            purpose = program_name(cmd)
        else:
            purpose = label_words(label)
        if kind == "App":
            name = program_name(cmd) or label_words(label)
        else:
            name = label.replace(OURS, "") if kind == "Our agent" else label
        detail = []
        if r.get("trigger"):
            detail.append(f"when: {short(r['trigger'], 120)}")
        if not pid and code is not None:
            detail.append(f"last exit {code}" + (" (fine for this job)" if v["state"] == "found" else ""))
        if v["state"] == "known" or (v["state"] == "failed" and code in (None, 0)):
            detail.append(v["why"])
        wrote = TL.last_activity(TL.load_plist(DR.AGENTS_DIR, label)) if kind in ("Our agent", "Third-party agent") else None
        rows.append({"id": f"launchd:{label}", "kind": kind, "name": name, "purpose": purpose,
                     "status": status, "where": label, "pid": pid, "since": None, "last": None,
                     "last_run": iso(datetime.fromtimestamp(wrote).replace(microsecond=0)) if wrote else None,
                     "status_since": None, "detail": detail, "remote": False,
                     "verdict": v["state"], "why": v["why"], "next": v["next"]})
    # installed (a plist in ~/Library/LaunchAgents) but not loaded
    for plist in sorted(glob.glob(str(Path(DR.AGENTS_DIR) / "*.plist"))):
        label = Path(plist).stem
        if label in seen or lc is None:
            continue
        mine = label.startswith(OURS)
        names = cat.get(label, {}).get("names", [])
        r = reg.get(label, {})
        rows.append({"id": f"launchd:{label}", "kind": "Our agent" if mine else "Third-party agent",
                     "name": label.replace(OURS, "") if mine else label,
                     "purpose": ", ".join(names) or short(r.get("runs") or label_words(label), 160),
                     "status": "not loaded", "where": label, "pid": None, "since": None, "last": None,
                     "status_since": None, "detail": ["plist installed, but launchd has not loaded it"],
                     "remote": False, "verdict": "", "why": "", "next": ""})
    return rows, lc is None


def collect():
    procs = processes()
    live, ended = sessions(procs)
    reg, cat = register(), catalog()
    agents, lc_missing = launch_agents(procs, reg, cat)
    usage = dict(U.collect(now()))
    per_session = usage.pop("sessions")
    for a in live:  # the session id is used for the lookup only; it is not part of the answer
        a["tokens"] = per_session.get(a.pop("session_id")) or None
    rows = live + agents
    rows.sort(key=lambda a: (RANK.get(a["status"], 9), KINDS.index(a["kind"]), a["name"].lower()))
    counts = {}
    for a in rows:
        if a["kind"] in ("App", "Apple"):
            continue
        counts[a["status"]] = counts.get(a["status"], 0) + 1
    by_kind = {k: sum(1 for a in rows if a["kind"] == k) for k in KINDS}
    notes = []
    if not procs:
        notes.append("ps could not be run: no Claude session can be confirmed alive")
    if lc_missing:
        notes.append("launchctl could not be run: no launch agents listed")
    if ended:
        notes.append(f"{ended} session file(s) belong to Claude sessions that have ended")
    return {"generated": now().isoformat(), "counts": counts, "by_kind": by_kind, "agents": rows, "notes": notes, "usage": usage}


# --- page -------------------------------------------------------------------------------------

def ago(t, ref):
    if not t:
        return ""
    return kit.ago((ref - datetime.fromisoformat(t)).total_seconds())


def chip(status):
    return (f'<span class="st s-{re.sub(r"[^a-z]+", "-", status)}">{EMOJI.get(status, "")} '
            f'{E(LABEL.get(status, status))}</span>')


def brk(text):
    """Escaped text that may wrap after a dot or slash (long launchd labels, paths), never mid-word."""
    return re.sub(r"([./])", r"\1<wbr>", E(text))


def card(a, ref):
    meta = [brk(a["where"])] if a["where"] and a["kind"] != "Claude session" else []
    if a["since"]:
        meta.append(f'started {E(ago(a["since"], ref))}')
    if a["last"]:
        meta.append(f'last active {E(ago(a["last"], ref))}')
    if a.get("last_run") and not a["pid"]:
        meta.append(f'last ran {E(ago(a["last_run"], ref))}')
    if a["pid"]:
        meta.append(f'pid {E(str(a["pid"]))}')
    if a.get("tokens"):
        meta.append(f'<span title="{U.full(a["tokens"])} tokens in this session, subagents included">{U.human(a["tokens"])} tokens</span>')
    det = "".join(f"<li>{E(x)}</li>" for x in a.get("card_detail", a["detail"]))
    return (f'<li class="agent k-{E(a["kind"].split()[0].lower())}" data-kind="{E(a["kind"])}">'
            f'<div class="top">{chip(a["status"])}<span class="kind">{"📱 Remote · " if a["remote"] else ""}{E(a["kind"])}</span></div>'
            f'<div class="name">{brk(a["name"])}</div><div class="purpose">{brk(a["purpose"])}</div>'
            f'<div class="meta">{" · ".join(meta)}</div>'
            + (f'<ul class="det">{det}</ul>' if det else "") + "</li>")


CSS = """
:root{--bg:#f7f7f5;--panel:#fff;--ink:#1c1c1a;--muted:#6b6b66;--line:#dcdcd6;--ok:#1f8a4c;--bad:#c62828;
--warn:#a35f00;--busy:#1f5fbf;--ok-bg:#e3f3e9;--bad-bg:#fbe5e5;--warn-bg:#fbefd9;--busy-bg:#e3ecfa;--off-bg:#ececea}
@media (prefers-color-scheme:dark){:root{--bg:#151514;--panel:#1f1f1d;--ink:#ecece8;--muted:#a0a09a;--line:#3a3a36;
--ok:#4cc07e;--bad:#ff6b6b;--warn:#f0a23a;--busy:#6fa2ff;--ok-bg:#183424;--bad-bg:#3d1c1c;--warn-bg:#3a2a12;--busy-bg:#1b2a44;--off-bg:#2a2a27}}
*{box-sizing:border-box}html{-webkit-text-size-adjust:100%}
body{margin:0;background:var(--bg);color:var(--ink);font:16px/1.45 -apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif}
main{max-width:1000px;margin:0 auto;padding:14px 14px calc(40px + env(safe-area-inset-bottom))}
h1{font-size:21px;margin:2px 0}.muted{color:var(--muted)}
.counts{display:flex;flex-wrap:wrap;gap:6px 10px;margin:10px 0}.cnt{white-space:nowrap}
.st{display:inline-block;padding:2px 9px;border-radius:999px;font-size:13px;font-weight:600;white-space:nowrap;background:var(--off-bg);color:var(--muted)}
.st.s-waiting,.st.s-known{background:var(--warn-bg);color:var(--warn)}.st.s-failed{background:var(--bad-bg);color:var(--bad)}
.st.s-busy{background:var(--busy-bg);color:var(--busy)}.st.s-running{background:var(--ok-bg);color:var(--ok)}
.bar{display:flex;flex-wrap:wrap;gap:6px;align-items:center;margin:12px 0}
.bar button{font:inherit;font-size:15px;min-height:44px;padding:8px 12px;border:1px solid var(--line);border-radius:999px;background:var(--panel);color:var(--ink);cursor:pointer}
.bar button[aria-pressed="true"]{background:var(--ink);color:var(--bg);border-color:var(--ink)}
.bar input{font:inherit;font-size:16px;min-height:44px;flex:1 1 180px;padding:8px 12px;border:1px solid var(--line);border-radius:10px;background:var(--panel);color:var(--ink)}
ul.list{list-style:none;margin:0;padding:0;display:grid;grid-template-columns:repeat(auto-fill,minmax(290px,1fr));gap:10px}
.agent{background:var(--panel);border:1px solid var(--line);border-radius:10px;padding:8px 12px;min-width:0}
.agent .top{display:flex;justify-content:space-between;gap:8px;align-items:center}
.kind{font-size:12px;color:var(--muted);text-align:right}
.name{font-weight:650;margin:4px 0 0;overflow-wrap:break-word}.purpose{font-size:14px;overflow-wrap:break-word}
.meta{font-size:13px;color:var(--muted);margin-top:4px;overflow-wrap:break-word}
.det{margin:4px 0 0;padding-left:18px;font-size:13px;color:var(--muted)}
.notes{font-size:13px}.stale{color:var(--bad);font-weight:600}
"""

JS = """
const FILTERS={needs:a=>['waiting','failed'].includes(a.status),claude:a=>a.kind==='Claude session',
 ours:a=>a.kind==='Our agent',third:a=>a.kind==='Third-party agent',agents:a=>!['App','Apple'].includes(a.kind),
 running:a=>['busy','running','waiting'].includes(a.status)&&!['App','Apple'].includes(a.kind),
 apps:a=>a.kind==='App',apple:a=>a.kind==='Apple'};
const EMOJI=%EMOJI%,LABEL=%LABEL%;
let D=JSON.parse(document.getElementById('data').textContent),got=Date.now(),failed=false;
let f=(location.hash.slice(1)in FILTERS)?location.hash.slice(1):'agents',q='';
const esc=s=>String(s??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const brk=s=>esc(s).replace(/([./])/g,'$1<wbr>');
function ago(t){if(!t)return'';const s=Math.floor((Date.now()-Date.parse(t))/1000);
 return s<60?'just now':s<3600?Math.floor(s/60)+' min ago':s<86400?Math.floor(s/3600)+' h ago':s<1209600?Math.floor(s/86400)+' d ago':
  s<5184000?Math.floor(s/604800)+' w ago':s<63072000?Math.floor(s/2592000)+' mo ago':Math.floor(s/31536000)+' y ago'}
function human(n){for(const[l,u]of[[1e9,'B'],[1e6,'M'],[1e3,'k']])if(n>=l){const v=n/l;return(v>=100?v.toFixed(0):v.toFixed(1))+u}return String(n)}
function chip(s){return `<span class="st s-${s.replace(/[^a-z]+/g,'-')}">${EMOJI[s]||''} ${esc(LABEL[s]||s)}</span>`}
function card(a){const m=[];if(a.where&&a.kind!=='Claude session')m.push(brk(a.where));if(a.since)m.push('started '+ago(a.since));
 if(a.last)m.push('last active '+ago(a.last));if(a.last_run&&!a.pid)m.push('last ran '+ago(a.last_run));if(a.pid)m.push('pid '+esc(a.pid));if(a.tokens)m.push(human(a.tokens)+' tokens');
 return `<li class="agent" data-kind="${esc(a.kind)}"><div class="top">${chip(a.status)}<span class="kind">${a.remote?'📱 Remote · ':''}${esc(a.kind)}</span></div>`+
 `<div class="name">${brk(a.name)}</div><div class="purpose">${brk(a.purpose)}</div><div class="meta">${m.join(' · ')}</div>`+
 ((a.card_detail??a.detail).length?`<ul class="det">${(a.card_detail??a.detail).map(x=>'<li>'+esc(x)+'</li>').join('')}</ul>`:'')+'</li>'}
function render(){const want=FILTERS[f],ql=q.toLowerCase();
 const rows=D.agents.filter(want).filter(a=>!ql||[a.name,a.purpose,a.where,a.kind].join(' ').toLowerCase().includes(ql));
 document.getElementById('list').innerHTML=rows.map(card).join('')||'<li class="muted">Nothing matches.</li>';
 document.getElementById('shown').textContent=rows.length+' shown';
 document.querySelectorAll('.bar button').forEach(b=>b.setAttribute('aria-pressed',b.dataset.f===f));
 const age=Math.floor((Date.now()-got)/1000);
 document.getElementById('fresh').innerHTML=failed?`<span class="stale">⚠️ not updating (last data ${age} s old)</span>`:`updated ${age<2?'just now':age+' s ago'} · every 5 s`;
 document.getElementById('counts').innerHTML=['waiting','failed','busy','running','idle','scheduled','loaded','not loaded']
  .filter(s=>D.counts[s]).map(s=>`<span class="cnt">${chip(s)} <b>${D.counts[s]}</b></span>`).join(' ')}
document.querySelectorAll('.bar button').forEach(b=>b.addEventListener('click',()=>{f=b.dataset.f;history.replaceState(null,'','#'+f);render()}));
document.getElementById('q').addEventListener('input',e=>{q=e.target.value;render()});
async function tick(){try{const r=await fetch('/api/agents',{cache:'no-store',credentials:'same-origin'});
 if(!r.ok)throw new Error(r.status);D=await r.json();got=Date.now();failed=false}catch(e){failed=true}render()}
render();setInterval(tick,5000);setInterval(render,1000);
"""


def page(d):
    ref = datetime.fromisoformat(d["generated"])
    counts = " ".join(f'<span class="cnt">{chip(s)} <b>{n}</b></span>' for s, n in sorted(d["counts"].items(), key=lambda kv: RANK.get(kv[0], 9)))
    shown = [a for a in d["agents"] if a["kind"] not in ("App", "Apple")]
    k = d["by_kind"]
    buttons = [("agents", f"All agents ({len(shown)})"), ("needs", "Needs you"), ("running", "Running now"),
               ("claude", f"Claude ({k['Claude session']})"), ("ours", f"Ours ({k['Our agent']})"),
               ("third", f"Third-party ({k['Third-party agent']})"), ("apps", f"Apps ({k['App']})"),
               ("apple", f"Apple ({k['Apple']})")]
    bar = "".join(f'<button type="button" data-f="{key}" aria-pressed="{str(key == "agents").lower()}">{E(t)}</button>'
                  for key, t in buttons)
    notes = "".join(f"<li>{E(n)}</li>" for n in d["notes"])
    data = json.dumps(d).replace("<", "\\u003c")
    js = JS.replace("%EMOJI%", json.dumps(EMOJI)).replace("%LABEL%", json.dumps(LABEL))
    body = f"""<main>
<h1>Agents running now</h1>
<p class="muted"><span id="fresh">as of {E(d["generated"].replace("T", " "))}</span> · local, read-only (D96, D100)</p>
<div class="counts" id="counts">{counts}</div>
{U.jump(d["usage"])}
<div class="bar">{bar}<input id="q" type="search" placeholder="Filter by name, purpose, folder" aria-label="Filter"><span class="muted" id="shown"></span></div>
<ul class="list" id="list">{"".join(card(a, ref) for a in shown)}</ul>
<ul class="notes muted">{notes}</ul>
{U.section(d["usage"])}
</main>
<script type="application/json" id="data">{data}</script>
"""
    return kit.shell("Agents", "agents", body, CSS + U.CSS, js)
