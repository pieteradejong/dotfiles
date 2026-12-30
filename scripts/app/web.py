"""web.py — the Maintenance, Audit and Flows tabs of the control room (D71, D100, D125): the pages
over the daily reports and the routes for every page that is drawn from files. A module, not a
command: the server is scripts/app/control-room.py; the guards and the shell are kit.py.

Reads ~/dev/audit-reports/daily/daily-*.json (written by scripts/daily-report.py) and serves:

  /maintenance       today's tiles and Needs action, the job grid (jobs x last 30 days), the
                     backup targets (table + grid, D72),
                     administrative work and activity per day, the list of days
  /day/YYYY-MM-DD    one day's report, its markdown rendered (escape first, then a small subset)
  /day/YYYY-MM-DD.md that day's markdown, as text
  /live              "today so far": the daily report's collector run in memory; writes nothing
  /memory            memory per app now and over 7 days, from bin/memwatch's samples (D120,
                     memory_page.py)
  /dashboard         the Audit tab: the weekly audit and cleanup output (dashboard.py), drawn
                     from the reports on each request
  /flows             the Flows tab: flow map, Scripts graph, Run history, DAGs (flows.py; D89, D95),
                     drawn from the catalog and live job state, kept for a minute
  /api/days, /api/day/YYYY-MM-DD   the same data as JSON

Read-only, like every page here (kit.py has the guards). On top of those:
  - a day is matched against ^\\d{4}-\\d{2}-\\d{2}$, so no path reaches outside the reports;
  - all report text is HTML-escaped (commit subjects and TODO lines are untrusted text).
"""

import json
import os
import re
import time
from pathlib import Path

import daily as DR
import dashboard as DASH
import flows as FLOWS
import kit
import memory_page as MEM
import memwatch as MW
from kit import esc, soft

DEV_ROOT = Path(os.environ.get("DEV_ROOT") or Path.home() / "dev")
DAY_RE = re.compile(r"^\d{4}-\d{2}-\d{2}$")
GRID_DAYS = 30
STATUS_CLASS = {"ok": "s-ok", "running": "s-ok", "idle": "s-idle", "not due": "s-idle",
                "pending": "s-pend", "failed": "s-bad", "missing": "s-bad",
                "stale": "s-bad", "manual": "s-idle", "once": "s-idle", "dry run": "s-pend",
                "known": "s-pend"}


CSS = DASH.CSS + """
.grid-wrap{overflow:auto;border:1px solid var(--line);border-radius:6px}
table.jobs td.c{width:18px;height:18px;padding:0;border:1px solid var(--card)}
table.jobs td.c a{display:block;width:100%;height:18px}
table.jobs th.d{font-weight:400;color:var(--mut);font-size:12px;writing-mode:vertical-rl;transform:rotate(180deg)}
.s-ok{background:var(--down)}.s-bad{background:var(--fail)}.s-idle{background:var(--line)}
.s-pend{background:var(--warnbg)}.s-none{background:transparent}
.pill{display:inline-block;border-radius:9px;padding:0 8px;font-size:12px;color:#fff}
ul.act{padding-left:0}.act li{list-style:none;padding:4px 0;border-bottom:1px solid var(--line)}.act li:last-child{border-bottom:0}.act label{display:flex;align-items:flex-start;gap:10px;min-height:44px;padding-top:8px;cursor:pointer;overflow-wrap:break-word}.act input{margin:2px 0 0;width:20px;height:20px;flex:0 0 auto}.act span{min-width:0}.act li.done{opacity:.45;text-decoration:line-through}
.md table{margin:6px 0}.md td,.md th{text-align:left;vertical-align:top}.md code{font-size:12px}
table.bk{width:100%}table.bk td,table.bk th{text-align:left;vertical-align:top;padding:4px 8px;font-size:13px}
.days a{margin-right:10px}.live{float:right;font-size:13px}
"""

JS = """
(function(){var KEY='maintenance-app:done',done={};
try{done=JSON.parse(localStorage.getItem(KEY)||'{}')||{};}catch(e){done={};}
document.querySelectorAll('.act input[data-k]').forEach(function(b){var k=b.dataset.k;
 if(done[k]){b.checked=true;b.parentNode.classList.add('done');}
 b.addEventListener('change',function(){if(b.checked){done[k]=1;}else{delete done[k];}
  b.parentNode.classList.toggle('done',b.checked);try{localStorage.setItem(KEY,JSON.stringify(done));}catch(e){}});});
})();
"""


# --- data -------------------------------------------------------------------------------------

def days(reports):
    out = []
    for f in sorted(reports.glob("daily-*.json")):
        day = f.stem[len("daily-"):]
        if not DAY_RE.match(day):
            continue
        try:
            out.append(json.loads(f.read_text()))
        except (OSError, ValueError):
            continue
    return out


def day_data(reports, day):
    if not DAY_RE.match(day):
        return None
    f = reports / f"daily-{day}.json"
    try:
        return json.loads(f.read_text())
    except (OSError, ValueError):
        return None


# --- markdown (escape first, then a small subset) ---------------------------------------------

def inline(s):
    s = soft(esc(s))
    # CommonMark: a code span that starts and ends with a space loses one of each (` ⚠ ` is "⚠")
    s = re.sub(r"`([^`]+)`", lambda m: "<code>" + (m.group(1)[1:-1] if len(m.group(1)) > 2 and m.group(1)[0] == " "
                                                  and m.group(1)[-1] == " " and m.group(1).strip() else m.group(1)) + "</code>", s)
    return re.sub(r"\*\*([^*]+)\*\*", r"<strong>\1</strong>", s)


def render_markdown(text):
    out, para, table, in_list = [], [], [], False

    def flush():
        nonlocal para, table, in_list
        if para:
            out.append("<p>" + inline(" ".join(para)) + "</p>")
            para = []
        if table:
            rows = [r for r in table if not re.fullmatch(r"\|[\s\-:|]+\|", r)]
            cells = [[c.strip() for c in re.split(r"(?<!\\)\|", r.strip().strip("|"))] for r in rows]
            body = "".join("<tr>" + "".join(f"<{'th' if i == 0 else 'td'}>{inline(c.replace(chr(92) + '|', '|'))}"
                                            f"</{'th' if i == 0 else 'td'}>" for c in row) + "</tr>"
                           for i, row in enumerate(cells))
            out.append(f'<div class="grid-wrap"><table class="plain">{body}</table></div>')
            table = []
        if in_list:
            out.append("</ul>")
            in_list = False

    for line in text.splitlines():
        m = re.match(r"^(#{1,4}) (.+)$", line)
        if m:
            flush()
            n = min(len(m.group(1)) + 1, 4)
            out.append(f"<h{n}>{inline(m.group(2))}</h{n}>")
        elif line.startswith("|"):
            if para or in_list:
                flush()
            table.append(line)
        elif re.match(r"^\s*- ", line):
            if para or table:
                flush()
            if not in_list:
                out.append("<ul>")
                in_list = True
            out.append(f"<li>{inline(re.sub(r'^\s*- ', '', line))}</li>")
        elif not line.strip():
            flush()
        else:
            if table or in_list:
                flush()
            para.append(line)
    flush()
    return '<div class="md">' + "\n".join(out) + "</div>"


# --- pages ------------------------------------------------------------------------------------

def page(title, body):
    sub = ('<nav class="sub"><div><a href="/maintenance">Overview</a><a href="/live">Today so far</a>'
           '<a href="/memory">Memory</a></div></nav>')
    return kit.shell(title, "maintenance", f"<header><h1>{esc(title)}</h1></header>{sub}<main>{body}</main>", CSS, JS)


def tiles(d):
    c = d["counts"]
    items = [("To act on", c["needs_action"], ""), ("Jobs ok", c["jobs_ok"], f"{c['jobs_bad']} failed or missing"),
             ("Backups ok", c.get("backups_ok", 0), f"{c.get('backups_bad', 0)} failed, missing or stale"),
             ("Decisions", c["decisions"], f"{c['changelog']} CHANGELOG lines"),
             ("TODO ticked", c["todo_ticked"], f"{c['todo_opened']} opened"),
             ("Commits", c["commits"], f"{len(d['git'])} repos"),
             ("Claude sessions", c["claude_sessions"], f"{c['session_logs']} log entries")]
    return '<div class="tiles">' + "".join(
        f'<div class="tile"><div class="tl">{esc(a)}</div><div class="tv">{esc(b)}</div>'
        f'<div class="ts">{esc(s)}</div></div>' for a, b, s in items) + "</div>"


def needs_action(d):
    if not d["needs_action"]:
        return '<p class="mut">Nothing to act on.</p>'
    return '<ul class="act">' + "".join(
        f'<li><label><input type="checkbox" data-k="{esc(d["date"] + ":" + a)}"><span>{soft(esc(a))}</span></label></li>'
        for a in d["needs_action"]) + "</ul>"


def job_grid(all_days, key="jobs"):
    """Rows x last GRID_DAYS days for d[key]: "jobs" (launchd) or "backups" (targets, D72)."""
    recent = all_days[-GRID_DAYS:]
    names = []
    for d in recent:
        names += [j["name"] for j in d.get(key, []) if j["name"] not in names]
    if not names:
        return '<p class="mut">None recorded yet.</p>'
    head = "<tr><th></th>" + "".join(f'<th class="d">{esc(d["date"][5:])}</th>' for d in recent) + "</tr>"
    rows = []
    for n in names:
        cells = []
        for d in recent:
            j = next((x for x in d.get(key, []) if x["name"] == n), None)
            st = j["status"] if j else "none"
            tip = f'{d["date"]} {n}: {st}' + (f' — {j["result"]}' if j and j["result"] else "")
            cells.append(f'<td class="c {STATUS_CLASS.get(st, "s-none")}" title="{esc(tip)}">'
                         f'<a href="/day/{esc(d["date"])}" aria-label="{esc(tip)}"></a></td>')
        rows.append(f"<tr><th>{esc(n)}</th>{''.join(cells)}</tr>")
    legend = "".join(f'<span class="key"><i class="{c}"></i>{esc(s)}</span>'
                     for s, c in (("ok / running", "s-ok"), ("failed / missing", "s-bad"),
                                  ("not due / idle / manual", "s-idle"), ("pending / dry run", "s-pend")))
    return (f'<div class="legend">{legend}</div><div class="grid-wrap"><table class="jobs">{head}'
            f'{"".join(rows)}</table></div>')


def backup_table(d):
    rows = d.get("backups", [])
    if not rows:
        return '<p class="mut">No backup targets in this report (register: private/registers/backup-state.md § Targets).</p>'
    head = "".join(f"<th>{h}</th>" for h in ("Target", "Source → destination", "Encrypted", "Schedule", "Verify",
                                               "Status", "Last run", "Result"))
    body = "".join(
        f'<tr><td><code>{esc(b["name"])}</code></td><td>{esc(b["source"])} → {esc(b["dest"])}</td>'
        f'<td>{esc(b["encrypted"])}</td><td>{esc(b["schedule"])}</td><td>{esc(b["verify"])}</td>'
        f'<td><span class="key"><i class="{STATUS_CLASS.get(b["status"], "s-none")}"></i>{esc(b["status"])}</span></td>'
        f'<td>{esc(b["last_run"] or "—")}</td><td>{esc(b["result"])}</td></tr>' for b in rows)
    return f'<div class="grid-wrap"><table class="bk"><tr>{head}</tr>{body}</table></div>'


def trends(all_days):
    labels = [d["date"] for d in all_days]
    c = [d["counts"] for d in all_days]
    if len(labels) < 2:
        return '<p class="mut">Trends appear from the second daily report on.</p>'
    admin = DASH.line_chart(labels, [("decisions", "--c1", [x["decisions"] for x in c]),
                                     ("TODO ticked", "--c5", [x["todo_ticked"] for x in c]),
                                     ("TODO opened", "--c4", [x["todo_opened"] for x in c]),
                                     ("CHANGELOG lines", "--c3", [x["changelog"] for x in c]),
                                     ("register changes", "--c7", [x["registers"] for x in c])])
    activity = DASH.line_chart(labels, [("commits", "--c2", [x["commits"] for x in c]),
                                        ("Claude sessions", "--c6", [x["claude_sessions"] for x in c]),
                                        ("to act on", "--fail", [x["needs_action"] for x in c])])
    return f"<h3>Administrative work per day</h3>{admin}<h3>Activity per day</h3>{activity}"


def overview(reports):
    all_days = days(reports)
    if not all_days:
        return page("Maintenance", "<section><p>No daily report yet. Run "
                    "<code>~/dev/dotfiles/scripts/daily-report.py</code>, or open "
                    '<a href="/live">today so far</a>.</p></section>')
    d = all_days[-1]
    links = " ".join(f'<a href="/day/{esc(x["date"])}">{esc(x["date"])}</a>' for x in reversed(all_days))
    body = (f'<p class="mut">Latest report {esc(d["date"])} (window {esc(d["window"]["since"])} → '
            f'{esc(d["window"]["until"])}).</p>{tiles(d)}'
            f'<section><h2>Needs action</h2>{needs_action(d)}</section>'
            f'<section><h2>Scheduled jobs, last {GRID_DAYS} days</h2>{job_grid(all_days)}</section>'
            f'<section><h2>Backups</h2>{backup_table(d)}<h3>Last {GRID_DAYS} days</h3>'
            f'{job_grid(all_days, "backups")}</section>'
            f'<section><h2>Trends</h2>{trends(all_days)}</section>'
            f'<section class="days"><h2>Days</h2>{links}</section>')
    return page("Maintenance", body)


def memory_page():
    now = time.time()
    return page("Memory", f"<style>{MEM.CSS}</style>{MEM.body(MW.read_samples(now - 7 * 86400), now)}<script>{MEM.JS}</script>")


def day_page(d, md_text, live=False):
    title = "Today so far" if live else f"Daily report {d['date']}"
    raw = "" if live else f'<a class="live" href="/day/{esc(d["date"])}.md">raw markdown</a>'
    return page(title, f"{tiles(d)}<section>{raw}{render_markdown(md_text)}</section>")


# --- routes -----------------------------------------------------------------------------------

class Pages(kit.App):
    """The routes of every page drawn from files. self.server.cfg["reports"] is the daily reports folder."""

    def route(self, path, query):
        reports = self.server.cfg["reports"]
        if path == "/maintenance":
            return self.send(200, overview(reports))
        if path == "/api/days":
            body = [{"date": d["date"], "counts": d["counts"]} for d in days(reports)]
            return self.send(200, json.dumps(body), "application/json")
        m = re.fullmatch(r"/api/day/([^/]+)", path)
        if m:
            d = day_data(reports, m.group(1))
            return self.send(200, json.dumps(d), "application/json") if d else self.send(404, "not found\n", "text/plain")
        m = re.fullmatch(r"/day/([^/]+?)(\.md)?", path)
        if m:
            d = day_data(reports, m.group(1))
            md = reports / f"daily-{m.group(1)}.md"
            if not d or not md.is_file():
                return self.send(404, "not found\n", "text/plain; charset=utf-8")
            if m.group(2):
                return self.send(200, md.read_text(errors="replace"), "text/plain; charset=utf-8")
            return self.send(200, day_page(d, md.read_text(errors="replace")))
        if path == "/live":
            d, _ = DR.collect(None, DR.load_state())  # in memory: no file and no state written
            return self.send(200, day_page(d, DR.render_md(d), live=True))
        if path == "/memory":
            return self.send(200, memory_page())
        if path == "/dashboard":  # the Audit tab (D125)
            if not reports.parent.is_dir():
                return self.send(404, "no audit reports folder yet (scripts/security-audit.sh)\n", "text/plain")
            return self.send(200, DASH.page(reports.parent, DR.CLEANUP_LOG, DR.now().strftime("%Y-%m-%d %H:%M")))
        if path == "/api/flows/live":  # which flows have a process now (D129)
            return self.send(200, json.dumps(FLOWS.live()), "application/json")
        if path == "/flows":  # the Flows tab: map, Scripts graph, Run history, DAGs (D89, D95, D125)
            return self.send(200, FLOWS.page())
        return None
