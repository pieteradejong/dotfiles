"""flows-dags.py — the flows page's DAGs tab: every backup job drawn as an Airflow-style DAG (D114).

Loaded by flows-map.py, the way flows-views.py is. It reads the `dags` section of the private flows
catalog (private/registers/flows.json) and each job's own result files, and returns one evaluated
DAG per job: tasks, their upstream edges, trigger rules, pools and connections, and the state of
every task in the latest run and in the last runs (Graph view and Grid view, as in Airflow).

This module holds no private data: every name, path and target comes from the catalog. It is
read-only toward every input, never prints a log line (the D70 rule) and sends nothing anywhere.

Catalog shape (`dags` section):
  dags.dags[]      id, description, flows (flow ids it draws), schedule (cron), trigger
                   (launchd | fswatch | manual), label (launchd label), catchup, script, docs,
                   state {kind, ...} (which reader fills in task states, below),
                   drift {file, dict, suffix} (optional: compare a Python dict's keys with tasks),
                   tasks[] {id, operator, upstream[], trigger_rule, pool, conn_id, retries,
                            doc, status (live | planned | manual), map (mapped over N items)}
  dags.pools       {name: {slots, doc}}
  dags.datasets[]  {id, label, producers[], consumers[]} ("<dag>.<task>" refs)

State readers (state.kind):
  backup_report   backup_docs.py's markdown reports: `latest` (file) or the newest of `history`
                  (glob). Rows map to `<target>.sync` / `<target>.check`, plus the run-level tasks.
  messages_daily  the messages job's daily logs (`glob`): one `## HH:MM run (...): RESULT` section
                  per run, a Source/Result table and a Ledger line.
  runs_log        a key=value line per run (`path`, lines containing `match`): git-mirror's runs.log.
  summary_log     newest of `glob`; a line `== <name> (<mode>): a OK, b FAILED`; `steps` maps each
                  name in that line to a task id.

Task states, Airflow's names: success, failed, upstream_failed, skipped, no_status; plus planned
(not wired up yet). A reader sets what its files say; the rest is inferred by trigger rule:
a task that ran implies its all_success/none_failed upstreams succeeded, and a failed task makes its
all_success/none_failed descendants upstream_failed.
"""

import glob
import html
import os
import re
from datetime import datetime

E = html.escape
STATES = ["success", "failed", "upstream_failed", "skipped", "no_status", "planned"]
SYMBOL = {"success": "✓", "failed": "✗", "upstream_failed": "⊘", "skipped": "▷",
          "no_status": "○", "planned": "◇"}
RULES = ("all_success", "all_done", "none_failed", "one_failed", "one_success")
GRID_RUNS = 14
READ_CAP = 1 << 20


def expand(p, home):
    p = str(p or "")
    return str(home) + p[1:] if p.startswith("~") else p


def read(path):
    try:
        with open(path, "rb") as f:
            return f.read(READ_CAP).decode("utf-8", "replace")
    except OSError:
        return ""


def newest(pattern, home, n=1):
    files = [p for p in glob.glob(expand(pattern, home)) if os.path.isfile(p)]
    files.sort(key=lambda p: (os.path.getmtime(p), p))
    return files[-n:][::-1]


# --- graph helpers ----------------------------------------------------------------------------


def validate(dag):
    """Problems with one DAG's definition: unknown upstream, duplicate id, bad rule, a cycle."""
    probs, ids = [], [t.get("id") for t in dag.get("tasks") or []]
    seen = set()
    for i in ids:
        if i in seen:
            probs.append(f"duplicate task id {i}")
        seen.add(i)
    for t in dag.get("tasks") or []:
        for u in t.get("upstream") or []:
            if u not in seen:
                probs.append(f"{t['id']}: unknown upstream {u}")
        if t.get("trigger_rule", "all_success") not in RULES:
            probs.append(f"{t['id']}: unknown trigger_rule {t.get('trigger_rule')}")
    if not probs and topo(dag) is None:
        probs.append("cycle in task dependencies")
    return probs


def topo(dag):
    """Task ids in topological order (catalog order breaks ties), or None on a cycle."""
    tasks = dag.get("tasks") or []
    up = {t["id"]: list(t.get("upstream") or []) for t in tasks}
    order, done = [], set()
    while len(order) < len(tasks):
        ready = [t["id"] for t in tasks if t["id"] not in done and all(u in done for u in up[t["id"]])]
        if not ready:
            return None
        for r in ready:
            order.append(r)
            done.add(r)
    return order


def downstream(dag):
    down = {t["id"]: [] for t in dag.get("tasks") or []}
    for t in dag.get("tasks") or []:
        for u in t.get("upstream") or []:
            down.setdefault(u, []).append(t["id"])
    return down


def infer(dag, states):
    """Fill in states the files did not give, by trigger rule (see the module docstring)."""
    by_id = {t["id"]: t for t in dag.get("tasks") or []}
    order = topo(dag) or []
    for t in by_id.values():
        if t.get("status") == "planned":
            states[t["id"]] = "planned"
    ran = {"success", "failed", "skipped"}  # skipped is only ever set by a reader: the step ran and chose to skip
    # Backward: a task that ran under all_success/none_failed implies its upstreams succeeded.
    for tid in reversed(order):
        t = by_id[tid]
        if states.get(tid) in ran and t.get("trigger_rule", "all_success") in ("all_success", "none_failed"):
            for u in t.get("upstream") or []:
                if u not in states:
                    states[u] = "success"
    # Forward: failure propagates as upstream_failed through all_success/none_failed.
    for tid in order:
        t = by_id[tid]
        if tid in states:
            continue
        ups = [states.get(u) for u in t.get("upstream") or []]
        if t.get("trigger_rule", "all_success") in ("all_success", "none_failed") and \
                any(s in ("failed", "upstream_failed") for s in ups):
            states[tid] = "upstream_failed"
    for tid in order:
        states.setdefault(tid, "no_status")
    return states


def run_state(states, dag):
    """success / failed / no_status for a whole run, from its live tasks."""
    live = [states.get(t["id"]) for t in dag.get("tasks") or [] if t.get("status", "live") == "live"]
    if any(s in ("failed", "upstream_failed") for s in live):
        return "failed"
    if live and all(s in ("success", "skipped") for s in live):
        return "success"
    return "no_status"


# --- readers ----------------------------------------------------------------------------------

REPORT_TIME = re.compile(r"^# Backup run (\d{4}-\d\d-\d\d \d\d:\d\d)", re.MULTILINE)


def parse_backup_report(text):
    """{target: (result, check, errors)} from a backup_docs.py report table, and the run time."""
    rows, header = {}, None
    m = REPORT_TIME.search(text)
    when = datetime.strptime(m.group(1), "%Y-%m-%d %H:%M") if m else None
    for line in text.splitlines():
        cells = [c.strip() for c in line.strip().strip("|").split("|")] if line.startswith("|") else []
        if not cells:
            continue
        if cells[0] == "Target":
            header = cells
            continue
        if header is None or set(cells[0]) <= set("-: "):
            continue
        row = dict(zip(header, cells))
        rows[row["Target"]] = (row.get("Result", ""), row.get("Check", ""), row.get("Errors", ""))
    return when, rows


def backup_states(dag, text):
    when, rows = parse_backup_report(text)
    states, notes = {}, {}
    ids = {t["id"] for t in dag.get("tasks") or []}
    any_fail = False
    for target, (result, check, errors) in rows.items():
        sync, chk = f"{target}.sync", f"{target}.check"
        if sync not in ids:
            continue
        note = re.sub(r"^\w+\s*\(?|\)$", "", result).strip()
        if result.startswith("OK"):
            states[sync] = "success"
            if chk in ids:
                states[chk] = "skipped" if "skipped" in result else "success"
        elif result.startswith("FAIL"):
            any_fail = True
            # backup_docs.py checks only after a sync with rc 0: a check result means the sync passed.
            if check and check not in ("—", "-"):
                states[sync] = "success"
                if chk in ids:
                    states[chk] = "failed"
                    notes[chk] = check + (f", {errors} errors" if errors not in ("", "0") else "")
            else:
                states[sync] = "failed"
                if note:
                    notes[sync] = note
    if rows:
        for tid in ids:
            t = next(x for x in dag["tasks"] if x["id"] == tid)
            role = t.get("role")
            if role == "preflight" or role == "report":
                states[tid] = "success"
            elif role == "notify":
                states[tid] = "success" if any_fail else "skipped"
    return when, states, notes


MSG_SECTION = re.compile(r"^## (\d\d:\d\d) run \(([^)]*\)?)\): (.+)$", re.MULTILINE)


def messages_runs(dag, home):
    """Every run in the newest daily logs, newest first: (when, states, notes)."""
    out = []
    for path in newest(dag["state"]["glob"], home, n=GRID_RUNS):
        day = re.search(r"(\d{4}-\d\d-\d\d)", os.path.basename(path))
        if not day:
            continue
        text = read(path)
        parts = list(MSG_SECTION.finditer(text))
        for i, m in enumerate(parts):
            body = text[m.end(): parts[i + 1].start() if i + 1 < len(parts) else len(text)]
            when = datetime.strptime(f"{day.group(1)} {m.group(1)}", "%Y-%m-%d %H:%M")
            out.append((when, *messages_states(dag, m.group(3), body)))
    out.sort(key=lambda r: r[0], reverse=True)
    return out[:GRID_RUNS]


def messages_states(dag, result, body):
    ids = {t["id"] for t in dag.get("tasks") or []}
    states, notes = {}, {}
    for line in body.splitlines():
        cells = [c.strip().strip("*") for c in line.strip().strip("|").split("|")] if line.startswith("|") else []
        if len(cells) < 2 or cells[0] in ("Source", "Area") or set(cells[0]) <= set("-: "):
            continue
        tid, res = f"archive.{cells[0]}", cells[1].lower()
        if tid not in ids:
            continue
        if res.startswith(("archived", "unchanged", "ok")):
            states[tid] = "success"
        elif res.startswith("skipped"):
            states[tid] = "skipped"
        elif res.startswith("failed"):
            states[tid] = "failed"
    ledger = re.search(r"^- Ledger: (.+)$", body, re.MULTILINE)
    if ledger and "ledger" in ids and "not reached" not in ledger.group(1):
        warned = ledger.group(1).startswith("WARNING")  # daily_log.py: "no loss reported" or "WARNING: a source lost ..."
        states["ledger"] = "failed" if warned else "success"
        if warned:
            notes["ledger"] = "a source lost messages since an earlier archive (exit 3)"
    stop = re.match(r"STOPPED: (.+?) failed", result)
    if stop:
        tid = re.sub(r"^archive ", "archive.", stop.group(1).strip()).replace(" ", "_")
        if tid in ids:
            states[tid] = "failed"
        else:
            notes["_run"] = "stopped at a step the catalog does not name"
    elif result.startswith("OK"):
        for t in dag["tasks"]:
            if t.get("status", "live") == "live":
                states.setdefault(t["id"], "success")
    for t in dag["tasks"]:  # all_done tasks run whatever happened: the section exists, so they ran
        if t.get("trigger_rule") == "all_done" and t.get("status", "live") == "live":
            states.setdefault(t["id"], "success")
    return states, notes


def kv(line):
    return dict(re.findall(r"(\w+)=(\S+)", line))


def runs_log_runs(dag, home):
    st = dag["state"]
    lines = [ln for ln in read(expand(st["path"], home)).splitlines() if st.get("match", "") in ln]
    out = []
    for line in reversed(lines[-GRID_RUNS:]):
        try:
            when = datetime.fromisoformat(line.split()[0])
        except (IndexError, ValueError):
            continue
        out.append((when, *runs_log_states(dag, kv(line))))
    return out


def runs_log_states(dag, f):
    """git-mirror's run line: repos, ok, failed, empty, canary, exit, report."""
    states, notes = {}, {}
    by_role = {t.get("role"): t["id"] for t in dag.get("tasks") or [] if t.get("role")}
    code = f.get("exit", "")
    if code == "2" or f.get("repos", "0") == "0":
        if "list" in by_role:
            states[by_role["list"]] = "failed"
            notes[by_role["list"]] = "setup error (exit 2)" if code == "2" else "no repos in scope"
        return states, notes
    if "list" in by_role:
        states[by_role["list"]] = "success"
    if "map" in by_role:
        failed = int(f.get("failed", "0") or 0)
        states[by_role["map"]] = "failed" if failed else "success"
        notes[by_role["map"]] = f"{f.get('ok', '?')} ok, {failed} failed, {f.get('empty', '0')} empty"
    canary = f.get("canary")
    for role in ("canary_commit", "canary_restore"):
        if role in by_role and canary:
            states[by_role[role]] = {"ok": "success", "fail": "failed"}.get(canary, "skipped")
    if "report" in by_role:
        states[by_role["report"]] = "success" if f.get("report", "-") != "-" else "failed"
    return states, notes


SUMMARY = re.compile(r"^== (\S+) \((\w+)\): (.+)$", re.MULTILINE)


def summary_runs(dag, home):
    st, out = dag["state"], []
    for path in newest(st["glob"], home, n=GRID_RUNS):
        m = re.search(r"(\d{8})-(\d{6})", os.path.basename(path))
        found = [x for x in SUMMARY.finditer(read(path))]
        if not m or not found:
            continue
        when = datetime.strptime(m.group(1) + m.group(2), "%Y%m%d%H%M%S")
        states = {}
        for part in found[-1].group(3).split(","):
            name, _, res = part.strip().rpartition(" ")
            tid = (st.get("steps") or {}).get(name)
            if tid:
                states[tid] = {"OK": "success", "FAILED": "failed"}.get(res, "skipped")
        for t in dag["tasks"]:
            if t.get("trigger_rule") == "all_done":
                states.setdefault(t["id"], "success")
        out.append((when, states, {}))
    return out


def backup_runs(dag, home):
    st = dag["state"]
    if st.get("latest") and not st.get("history"):
        files = [expand(st["latest"], home)]
    else:
        files = newest(st["history"], home, n=GRID_RUNS)
    out = []
    for path in files:
        text = read(path)
        if text:
            out.append(backup_states(dag, text))
    out.sort(key=lambda r: r[0] or datetime.min, reverse=True)
    return out


READERS = {"backup_report": backup_runs, "messages_daily": messages_runs,
           "runs_log": runs_log_runs, "summary_log": summary_runs}


# --- drift ------------------------------------------------------------------------------------


def dict_keys(path, name):
    """Top-level string keys of `NAME = {...}` in a Python file, commented-out lines skipped."""
    text = read(path)
    m = re.search(rf"^{re.escape(name)}\s*=\s*\{{(.*?)^\}}", text, re.MULTILINE | re.DOTALL)
    if not m:
        return None
    return [k for k in re.findall(r'^\s*"([^"]+)"\s*:', m.group(1), re.MULTILINE)]


def drift(dag, home):
    d = dag.get("drift")
    if not d:
        return None
    path = expand(d["file"], home)
    if not os.path.isfile(path):
        return {"checked": False, "file": d["file"]}
    keys = dict_keys(path, d["dict"])
    if keys is None:
        return {"checked": False, "file": d["file"]}
    suffix = d.get("suffix", "")
    have = {t["id"][: -len(suffix)] for t in dag["tasks"] if suffix and t["id"].endswith(suffix)}
    return {"checked": True, "file": d["file"], "dict": d["dict"], "count": len(keys),
            "missing": sorted(set(keys) - have), "extra": sorted(have - set(keys))}


# --- collect ----------------------------------------------------------------------------------


def collect_dags(catalog, home, now):
    sec = catalog.get("dags") or {}
    out = []
    for dag in sec.get("dags") or []:
        probs = validate(dag)
        runs = []
        if not probs:
            reader = READERS.get((dag.get("state") or {}).get("kind"))
            for when, states, notes in (reader(dag, home) if reader else []):
                runs.append({"when": when.strftime("%Y-%m-%d %H:%M") if when else None,
                             "states": infer(dag, dict(states)), "notes": notes,
                             "state": None})
            for r in runs:
                r["state"] = run_state(r["states"], dag)
        latest = runs[0] if runs else {"when": None, "states": infer(dag, {}) if not probs else {},
                                       "notes": {}, "state": "no_status"}
        out.append({
            "id": dag["id"], "description": dag.get("description", ""), "flows": dag.get("flows") or [],
            "schedule": dag.get("schedule"), "trigger": dag.get("trigger", "manual"),
            "label": dag.get("label"), "catchup": bool(dag.get("catchup")), "script": dag.get("script", ""),
            "docs": dag.get("docs", ""), "tasks": dag.get("tasks") or [], "problems": probs,
            "latest": latest, "runs": runs, "drift": drift(dag, home),
        })
    return {"dags": out, "pools": sec.get("pools") or {}, "datasets": sec.get("datasets") or [],
            "generated": now.strftime("%Y-%m-%d %H:%M") if now else ""}


# --- render -----------------------------------------------------------------------------------


def label_of(t):
    return t["id"] + (f" [{t['map']}]" if t.get("map") else "")


def node_w(label):
    return max(120, min(300, 34 + 7.3 * len(label)))  # symbol + padding + monospace 12 px


def layout(dag):
    """Left-to-right layers by longest path; order inside a layer by the mean row of upstreams."""
    order = topo(dag) or []
    by_id = {t["id"]: t for t in dag["tasks"]}
    layer = {}
    for tid in order:
        layer[tid] = 1 + max((layer[u] for u in by_id[tid].get("upstream") or []), default=-1)
    cols = {}
    for tid in order:
        cols.setdefault(layer[tid], []).append(tid)
    row = {}
    for c in sorted(cols):
        ids = cols[c]
        def bary(tid):
            ups = [row[u] for u in by_id[tid].get("upstream") or [] if u in row]
            return sum(ups) / len(ups) if ups else order.index(tid)
        ids.sort(key=lambda t: (bary(t), order.index(t)))
        for i, tid in enumerate(ids):
            row[tid] = i
    widths = {c: max(node_w(label_of(by_id[t])) for t in cols[c]) for c in cols}
    x, xs = 10, {}
    for c in sorted(cols):
        xs[c] = x
        x += widths[c] + 56
    rows = max((len(v) for v in cols.values()), default=1)
    pos = {}
    for c, ids in cols.items():
        top = (rows - len(ids)) * 19  # centre short columns
        for i, tid in enumerate(ids):
            pos[tid] = (xs[c], 10 + top + i * 38, widths[c])
    return pos, x, 20 + rows * 38


def tooltip(t, state, note):
    bits = [f"{t['id']} · {t.get('operator', 'Operator')}", f"state: {state}",
            f"trigger_rule: {t.get('trigger_rule', 'all_success')}"]
    for k in ("pool", "conn_id", "retries", "map"):
        if t.get(k) not in (None, ""):
            bits.append(f"{k}: {t[k]}")
    if note:
        bits.append(note)
    if t.get("doc"):
        bits.append(t["doc"])
    return "\n".join(bits)


def render_graph(d):
    if d["problems"] or not d["tasks"]:
        return ""
    pos, w, h = layout(d)
    st, notes = d["latest"]["states"], d["latest"]["notes"]
    edges, nodes = [], []
    for t in d["tasks"]:
        x2, y2, _ = pos[t["id"]]
        for u in t.get("upstream") or []:
            x1, y1, w1 = pos[u]
            sx, sy, ey = x1 + w1, y1 + 14, y2 + 14
            dash = ' stroke-dasharray="4 3"' if t.get("trigger_rule", "all_success") != "all_success" else ""
            edges.append(f'<path class="dag-edge" d="M{sx},{sy} C{sx + 28},{sy} {x2 - 28},{ey} {x2},{ey}"{dash}/>')
    for t in d["tasks"]:
        x, y, nw = pos[t["id"]]
        s = st.get(t["id"], "no_status")
        label = label_of(t)
        nodes.append(
            f'<g class="dag-node st-{s}"><title>{E(tooltip(t, s, notes.get(t["id"], "")))}</title>'
            f'<rect x="{x}" y="{y}" width="{nw}" height="28" rx="6"/>'
            f'<text x="{x + 8}" y="{y + 18}">{SYMBOL[s]} {E(label)}</text></g>')
    return (f'<svg class="dag" viewBox="0 0 {w} {h}" width="{w}" height="{h}" style="width:{w}px;min-width:{w}px" role="img" '
            f'aria-label="DAG {E(d["id"])}">{"".join(edges)}{"".join(nodes)}</svg>')


def chip(state):
    return f'<span class="dchip st-{state}">{SYMBOL.get(state, "")} {E(state)}</span>'


def render_grid(d):
    runs = d["runs"][:GRID_RUNS][::-1]
    if not runs:
        return '<p class="muted">No run recorded yet.</p>'
    head = "".join(f'<th title="{E(r["when"] or "")}">{E((r["when"] or "?")[5:10])}<br>'
                   f'{E((r["when"] or "")[11:16])}</th>' for r in runs)
    run_row = "".join(f'<td class="cell st-{r["state"]}" title="{E(r["state"])}">{SYMBOL.get(r["state"], "")}</td>'
                      for r in runs)
    rows = [f'<tr><th class="tid">DAG run</th>{run_row}</tr>']
    for t in d["tasks"]:
        cells = []
        for r in runs:
            s = r["states"].get(t["id"], "no_status")
            note = r["notes"].get(t["id"], "")
            cells.append(f'<td class="cell st-{s}" title="{E(s + (" · " + note if note else ""))}">{SYMBOL[s]}</td>')
        rows.append(f'<tr><th class="tid">{E(t["id"])}</th>{"".join(cells)}</tr>')
    return f'<div class="scroll"><table class="grid"><thead><tr><th></th>{head}</tr></thead><tbody>{"".join(rows)}</tbody></table></div>'


def render_dag(d):
    latest = d["latest"]
    sched = d["schedule"] or "none (manual trigger)"
    meta = [f'<span class="muted">schedule</span> <code>{E(sched)}</code>',
            f'<span class="muted">trigger</span> {E(d["trigger"])}' + (f' <code>{E(d["label"])}</code>' if d["label"] else ""),
            f'<span class="muted">catchup</span> {"yes" if d["catchup"] else "no"}',
            f'<span class="muted">last run</span> {E(latest["when"] or "never seen")}']
    if d["script"]:
        meta.append(f'<span class="muted">runs</span> <code>{E(d["script"])}</code>')
    if d["docs"]:
        meta.append(f'<span class="muted">docs</span> {E(d["docs"])}')
    warn = ""
    if d["problems"]:
        warn += '<p class="dag-warn">✗ Catalog error: ' + E("; ".join(d["problems"])) + "</p>"
    dr = d["drift"]
    if dr and dr["checked"] and (dr["missing"] or dr["extra"]):
        bits = []
        if dr["missing"]:
            bits.append("in the script, not in the DAG: " + ", ".join(dr["missing"]))
        if dr["extra"]:
            bits.append("in the DAG, not in the script: " + ", ".join(dr["extra"]))
        warn += f'<p class="dag-warn">⚠ Drift against <code>{E(dr["dict"])}</code>: {E("; ".join(bits))}</p>'
    elif dr and dr["checked"]:
        warn += f'<p class="muted">✓ All {dr["count"]} entries of <code>{E(dr["dict"])}</code> are tasks here.</p>'
    if latest["notes"].get("_run"):
        warn += f'<p class="dag-warn">⚠ {E(latest["notes"]["_run"])}</p>'
    counts = {}
    for s in latest["states"].values():
        counts[s] = counts.get(s, 0) + 1
    tally = " ".join(f'{chip(s)}<span class="muted">{counts[s]}</span>' for s in STATES if s in counts)
    return (f'<details class="dagbox" open id="dag-{E(d["id"])}"><summary><b>{E(d["id"])}</b> {chip(latest["state"])} '
            f'<span class="muted">{len(d["tasks"])} tasks · {E(d["description"])}</span></summary>'
            f'<p class="dag-meta">{" · ".join(meta)}</p>{warn}<div class="summary">{tally}</div>'
            f'<h4>Graph · latest run</h4><div class="scroll">{render_graph(d)}</div>'
            f'<h4>Grid · last {GRID_RUNS} runs</h4>{render_grid(d)}</details>')


def render_pools(g):
    users = {}
    for d in g["dags"]:
        for t in d["tasks"]:
            if t.get("pool"):
                users.setdefault(t["pool"], []).append(f'{d["id"]}.{t["id"]}')
    shared = {p: u for p, u in users.items() if len({x.split(".")[0] for x in u}) > 1 or p in g["pools"]}
    if not shared:
        return ""
    rows = "".join(
        f'<tr><td><code>{E(p)}</code></td><td>{E(str((g["pools"].get(p) or {}).get("slots", 1)))}</td>'
        f'<td>{E(", ".join(u))}</td><td class="muted">{E((g["pools"].get(p) or {}).get("doc", ""))}</td></tr>'
        for p, u in sorted(shared.items()))
    return ('<h3>Pools</h3><p class="muted">A pool caps how many tasks hold it at once. Here it is the per-target lock: '
            'two runs never sync into the same folder together.</p><div class="scroll"><table class="cov"><thead><tr>'
            f'<th>Pool</th><th>Slots</th><th>Tasks</th><th>Why</th></tr></thead><tbody>{rows}</tbody></table></div>')


def render_datasets(g):
    if not g["datasets"]:
        return ""
    rows = "".join(
        f'<tr><td>{E(ds.get("label") or ds["id"])}</td><td>{E(", ".join(ds.get("producers") or ["(people)"]))}</td>'
        f'<td>{E(", ".join(ds.get("consumers") or []))}</td></tr>' for ds in g["datasets"])
    return ('<h3>Datasets between DAGs</h3><p class="muted">What one job writes and another reads, as Airflow '
            'datasets. Nothing waits on these today: each job runs on its own clock.</p><div class="scroll">'
            f'<table class="cov"><thead><tr><th>Dataset</th><th>Written by</th><th>Read by</th></tr></thead>'
            f'<tbody>{rows}</tbody></table></div>')


def section_dags(g):
    if not g or not g["dags"]:
        return ('<section class="view" id="dags"><h3>Backup jobs as DAGs</h3><p class="muted">The catalog has no '
                '<code>dags</code> section yet.</p></section>')
    failed = [(d["id"], t["id"]) for d in g["dags"] for t in d["tasks"]
              if d["latest"]["states"].get(t["id"]) == "failed"]
    attn = ""
    if failed:
        items = "".join(f"<li>✗ <b>{E(a)}</b>.{E(b)}</li>" for a, b in failed)
        attn = f'<div class="attn"><b>Failed tasks in the latest runs ({len(failed)})</b><ul>{items}</ul></div>'
    legend = " ".join(chip(s) for s in STATES) + \
        ' <span class="muted">dashed edge = trigger rule other than all_success (hover a box for details)</span>'
    return (f'<section class="view" id="dags"><h3>Backup jobs as DAGs</h3>'
            f'<p class="muted">Each job drawn as an Airflow-style DAG: tasks, the order they depend on, and how the '
            f'latest run went. launchd is the scheduler; nothing here runs a task. Concepts: '
            f'<code>docs/backups-dag.md</code>.</p>{attn}<div class="legend">{legend}</div>'
            f'{"".join(render_dag(d) for d in g["dags"])}{render_pools(g)}{render_datasets(g)}</section>')


CSS = """
.dagbox{background:var(--panel);border:1px solid var(--line);border-radius:8px;padding:8px 12px;margin:12px 0}
.dagbox summary{cursor:pointer;min-height:44px;display:flex;align-items:center;gap:8px;flex-wrap:wrap}
.dag-meta{font-size:13px;margin:6px 0}.dag-warn{color:var(--stale);margin:6px 0}
svg.dag{max-width:none;height:auto;display:block}  /* width per graph, inline: the page's svg rule is 100% */
svg.dag text{font:12px ui-monospace,Menlo,monospace;fill:var(--ink)}
svg.dag .dag-edge{fill:none;stroke:var(--edge);stroke-width:1.3}
svg.dag .dag-node rect{stroke-width:1.5;fill:var(--panel);stroke:var(--off)}
.st-success rect,td.st-success,.dchip.st-success{fill:var(--ok-bg);stroke:var(--ok);background:var(--ok-bg);color:var(--ok)}
.st-failed rect,td.st-failed,.dchip.st-failed{fill:var(--fail-bg);stroke:var(--fail);background:var(--fail-bg);color:var(--fail)}
.st-upstream_failed rect,td.st-upstream_failed,.dchip.st-upstream_failed{fill:var(--stale-bg);stroke:var(--stale);background:var(--stale-bg);color:var(--stale)}
.st-skipped rect,td.st-skipped,.dchip.st-skipped{fill:var(--never-bg);stroke:var(--never);background:var(--never-bg);color:var(--never)}
.st-no_status rect,td.st-no_status,.dchip.st-no_status{fill:var(--off-bg);stroke:var(--off);background:var(--off-bg);color:var(--off)}
.st-planned rect,td.st-planned,.dchip.st-planned{fill:var(--manual-bg);stroke:var(--manual);background:var(--manual-bg);color:var(--manual);stroke-dasharray:5 3}
.dchip{display:inline-block;padding:1px 8px;border-radius:999px;font-size:12px;font-weight:600;white-space:nowrap}
table.grid{border-collapse:separate;border-spacing:2px;font-size:12px}
table.grid th{font-weight:400;color:var(--muted);text-align:center;padding:0 2px}
table.grid th.tid{text-align:left;font:12px ui-monospace,Menlo,monospace;color:var(--ink);white-space:nowrap;padding-right:8px}
table.grid td.cell{width:28px;height:24px;text-align:center;border-radius:4px}
"""
