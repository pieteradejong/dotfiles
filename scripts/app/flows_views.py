"""flows_views.py — the Scripts graph and the Run history views of the flows page (D95).

A module, not a command: flows.py imports it and adds two views.

Scripts graph — which trigger starts which script, which script calls which, and what each one
writes. Read from:
  - the flows catalog: each flow's trigger, script, destinations and log;
  - <repo>/claude/settings.json: Claude Code hooks are triggers too;
  - the scripts themselves, read as text: a reference to another known script is an edge. Python is
    parsed (docstrings, print() and help=/description= strings don't count), and an `import x`
    of a module x.py beside the script, or in a folder the script puts on sys.path, is an edge
    too; in shell, comment lines and echo/printf/message-function lines don't count. Only
    executable files are scripts, so a sourced library is not a node; the modules of the control
    room (scripts/app/*.py, imported by name, D125) are nodes without the executable bit;
  - <repo>/test.sh: the suite that tests each script (`run_suite NAME … test-<script>`);
  - <repo>/docs/design-decisions.md: the D-numbers whose text names the script.

Run history — every run in the last N days (FLOWS_DAYS, 14), per flow, against its schedule:
  - a catalog `runs` entry: {"glob": "<pattern>" | [patterns], "fail": regex, "ok": regex}. Each
    matching file is one run; its start comes from a YYYYMMDD_HHMMSS or YYYY-MM-DD[-HHMMSS] stamp in
    the file name (else the modification time), its end from the modification time. The result is
    the last ok/fail line in its last 64 KB; a file with neither counts as ok when only `fail` is
    given, else as "ran";
  - a `newest` check's glob: each matching file is one run that wrote its output (ok);
  - the daily reports (<DAILY_OUT>/daily-*.json): each day's last_run and last_exit per launchd
    label, used for a flow with no `runs` entry;
  - the schedule: a slot with no run from 1 h before it until the next slot is "missed". Slots
    are judged from the first per-run file (else the first evidence at all), and never before the
    trigger's optional "since" (YYYY-MM-DD, when the schedule took effect).

Read-only: files are opened for reading, nothing is written, renamed or touched. A log line or a
file name is never put on the page (the D70 rule) — only times, durations and the flow's own name.
"""

import ast
import glob
import html
import json
import os
import re
from datetime import datetime, timedelta
from pathlib import Path

E = html.escape
TAIL_BYTES = 65536
READ_CAP = 512 * 1024
MERGE = timedelta(minutes=15)
WEEKDAYS = {"mon": 0, "tue": 1, "wed": 2, "thu": 3, "fri": 4, "sat": 5, "sun": 6}
DAY_NAMES = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
SH_MESSAGE = re.compile(r"^\s*(echo|printf|[a-z]+_|say|log|die|usage)\b")
SKIP_CALLS = {"print"}
SKIP_KWARGS = {"help", "description", "epilog", "usage"}
STAMP_RES = [
    (re.compile(r"(\d{8})T(\d{6})Z"), "utc"),
    (re.compile(r"(\d{8})_(\d{6})"), "%Y%m%d%H%M%S"),
    (re.compile(r"(\d{4}-\d{2}-\d{2})-(\d{6})"), "%Y-%m-%d%H%M%S"),
]
RUN_RANK = {"failing": 3, "missed": 2, "ran": 1, "ok": 0}


def slug(s):
    return re.sub(r"[^a-z0-9]+", "-", str(s).lower()).strip("-")


def short(s, n):
    s = str(s)
    return s if len(s) <= n else s[: n - 1] + "…"


def chip(status):
    return f'<span class="chip s-{slug(status)}">{E(status)}</span>'


def expand(p, home):
    p = str(p or "")
    if p.startswith("~"):
        return str(home) + p[1:]
    return p.replace("$HOME", str(home)).replace("${HOME}", str(home))


def tilde(p, home):
    p = str(p)
    h = os.path.realpath(home)
    return "~" + p[len(h):] if p == h or p.startswith(h + "/") else p


def read_text(path, cap=READ_CAP):
    try:
        with open(path, "rb") as fh:
            return fh.read(cap).decode(errors="replace")
    except OSError:
        return ""


def read_tail(path):
    try:
        with open(path, "rb") as fh:
            fh.seek(0, os.SEEK_END)
            fh.seek(max(0, fh.tell() - TAIL_BYTES))
            return fh.read().decode(errors="replace")
    except OSError:
        return ""


def mtime(path):
    try:
        return datetime.fromtimestamp(os.stat(path).st_mtime).replace(microsecond=0)
    except OSError:
        return None


def is_exec_file(p):
    return os.path.isfile(p) and os.access(p, os.X_OK)


# --- scripts graph ---------------------------------------------------------------------------


def command_path(cmd, home):
    """The script file a catalog or hook command runs, or None for a plain command (git push)."""
    s = expand(cmd, home).strip().strip('"')
    if not s or s == "-":
        return None
    tok = s.split()[0].strip('"')
    if tok in ("bash", "sh", "/bin/bash", "/bin/sh", "python3", "/usr/bin/env") and len(s.split()) > 1:
        tok = s.split()[1].strip('"')
        if tok == "python3" and len(s.split()) > 2:
            tok = s.split()[2].strip('"')
    return tok if "/" in tok else None


def known_scripts(repo, extra):
    """Every executable script in the repo's bin/, scripts/ (no tests) and claude/hooks/, plus the
    flows' own scripts wherever they live."""
    found = set()
    for pat in ("bin/*", "scripts/*", "scripts/audit/*", "claude/hooks/*", "security/*.sh"):
        for p in glob.glob(str(repo / pat)):
            name = os.path.basename(p)
            if name.startswith(("test-", ".")) or name.endswith(".md"):
                continue
            if is_exec_file(p):
                found.add(os.path.realpath(p))
    for p in glob.glob(str(repo / "scripts" / "app" / "*.py")):  # modules: imported, not executed
        if not os.path.basename(p).startswith(("test-", ".")) and os.path.isfile(p):
            found.add(os.path.realpath(p))
    for p in extra:
        if p and is_exec_file(p):
            found.add(os.path.realpath(p))
    return found


def _is_python(path, text):
    return path.endswith(".py") or text.startswith("#!") and "python" in text.split("\n", 1)[0]


def _py_strings(text):
    """String constants that are code, not docs: no docstrings, no print(), no help= text."""
    try:
        tree = ast.parse(text)
    except (SyntaxError, ValueError):
        return [text]
    skip = set()
    for node in ast.walk(tree):
        if isinstance(node, (ast.Module, ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef)):
            body = getattr(node, "body", [])
            if body and isinstance(body[0], ast.Expr) and isinstance(getattr(body[0], "value", None), ast.Constant):
                skip.add(id(body[0].value))
        if isinstance(node, ast.Call):
            fn = node.func
            name = fn.id if isinstance(fn, ast.Name) else fn.attr if isinstance(fn, ast.Attribute) else ""
            if name in SKIP_CALLS:
                for sub in ast.walk(node):
                    skip.add(id(sub))
            for kw in node.keywords:
                if kw.arg in SKIP_KWARGS:
                    for sub in ast.walk(kw.value):
                        skip.add(id(sub))
    return [n.value for n in ast.walk(tree)
            if isinstance(n, ast.Constant) and isinstance(n.value, str) and id(n) not in skip]


HEREDOC = re.compile(r"<<-?\s*['\"]?(\w+)['\"]?")


def _sh_lines(text):
    """Code lines only: no comments, no echo/printf/message lines, no heredoc bodies (usage text,
    report templates)."""
    out, end = [], None
    for line in text.splitlines():
        s = line.strip()
        if end is not None:
            if s == end:
                end = None
            continue
        m = HEREDOC.search(line)
        if m and not s.startswith("#"):
            end = m.group(1)
        if not s or s.startswith("#") or SH_MESSAGE.match(s):
            continue
        out.append(_sh_code(line))
    return out


def _sh_code(line):
    """A shell line without its trailing comment: a # that starts a word, outside quotes
    (`x=1  # see dev-audit.sh` names nothing; `${#a}`, `$#` and "a # b" are code)."""
    quote, escaped = None, False
    for i, c in enumerate(line):
        if escaped:
            escaped = False
        elif c == "\\" and quote != "'":
            escaped = True
        elif quote:
            if c == quote:
                quote = None
        elif c in "'\"":
            quote = c
        elif c == "#" and (i == 0 or line[i - 1] in " \t;"):
            return line[:i].rstrip()
    return line


def _py_imports(text):
    """The top-level module names a Python script imports: `import a, b as c`, `from a import x`."""
    try:
        tree = ast.parse(text)
    except (SyntaxError, ValueError):
        return set()
    out = set()
    for node in ast.walk(tree):
        if isinstance(node, ast.Import):
            out.update(a.name.split(".")[0] for a in node.names)
        elif isinstance(node, ast.ImportFrom) and node.module and not node.level:
            out.add(node.module.split(".")[0])
    return out


def _distinctive(name):
    return "." in name or "-" in name or "_" in name


def _ref_re(path):
    """How a reference to the script at `path` looks in code."""
    name = os.path.basename(path)
    b = re.escape(name)
    if "." in name:  # flows-map.py, gate.sh: the name itself is distinctive, but not as a folder
        return re.compile(rf"(?<![\w.-]){b}(?![\w/-])")
    if "-" in name or "_" in name:  # notify-local: as the last part of a path
        return re.compile(rf"/{b}(?![\w./-])")
    parent = re.escape(os.path.basename(os.path.dirname(path)))
    return re.compile(rf"{parent}/{b}(?![\w./-])")  # bin/flows, tools/notes: never ~/notes


def _stem(path):
    return os.path.splitext(os.path.basename(path))[0]


def references(path, universe, repo=None):
    """The known scripts that `path` calls, imports or runs.

    A Python string that is exactly a hyphenated name (REPO / "bin" / "notify-local") counts only
    inside one repo; across trees a name must appear as a path. A script never points back at
    its own wrapper (maintenance-app.py naming maintenance-app)."""
    text = read_text(path)
    if not text:
        return set()
    root = os.path.realpath(repo) + "/" if repo else None  # the universe holds real paths
    by_name = {}
    for k in universe:
        if k != path and os.path.basename(k) != _stem(path):
            by_name.setdefault(os.path.basename(k), []).append(k)
    out = set()
    if _is_python(path, text):
        chunks = _py_strings(text)
        exact = set(chunks)
        # `import daily` is a call of daily.py when that file sits beside the script, or in a
        # folder of the same repo whose name the script holds as a string (its sys.path line).
        mods = {m + ".py" for m in _py_imports(text)}
        for k in universe:
            folder = os.path.dirname(k)
            if k != path and os.path.basename(k) in mods and (
                    folder == os.path.dirname(path)
                    or (root and path.startswith(root) and k.startswith(root) and os.path.basename(folder) in exact)):
                out.add(k)
    else:
        chunks = _sh_lines(text)
        exact = set()
    hay = "\n".join(chunks)
    for name, paths in by_name.items():
        same_tree = [k for k in paths if root and path.startswith(root) and k.startswith(root)]
        hit = any(_ref_re(k).search(hay) for k in paths)
        if not hit and _distinctive(name) and name in exact and same_tree:
            paths, hit = same_tree, True
        if hit:
            if len(paths) == 1:
                out.add(paths[0])
            else:  # same basename twice: prefer the one in the caller's own tree
                near = [k for k in paths if os.path.dirname(k) == os.path.dirname(path)]
                out.update(near or paths)
    return out


def claude_hooks(repo, home):
    try:
        s = json.loads((repo / "claude" / "settings.json").read_text())
    except (OSError, ValueError):
        return []
    out = []
    for event, groups in (s.get("hooks") or {}).items():
        for g in groups or []:
            for h in g.get("hooks") or []:
                p = command_path(h.get("command", ""), home)
                if p:
                    out.append((event, g.get("matcher", ""), os.path.realpath(p)))
    return out


def test_suites(repo):
    """{script basename: suite} from test.sh's run_suite lines."""
    text = read_text(repo / "test.sh")
    out = {}
    for m in re.finditer(r"^\s*run_suite\s+(\S+)\s+(.*)$", text, re.MULTILINE):
        suite, rest = m.group(1), m.group(2)
        for t in re.findall(r"test-([\w.-]+?)\.(?:py|sh)\b", rest):
            for ext in (".py", ".sh", ""):
                out.setdefault(t + ext, suite)
    return out


def decisions(repo, names):
    """{basename: [D-numbers]} for the decision entries whose text names the script."""
    text = read_text(repo / "docs" / "design-decisions.md", cap=16 * 1024 * 1024)
    parts = re.split(r"^## (D\d+)\b", text, flags=re.MULTILINE)
    out = {n: [] for n in names}
    pats = {n: (re.compile(rf"(?<![\w.-]){re.escape(n)}(?![\w-])") if "." in n
                else re.compile(rf"(bin/{re.escape(n)}|`{re.escape(n)}`)(?![\w.-])")) for n in names}
    for i in range(1, len(parts) - 1, 2):
        num, body = parts[i], parts[i + 1]
        for n, pat in pats.items():
            if pat.search(body):
                out[n].append(num)
    return out


def collect_graph(catalog, flows, repo, home):
    """Nodes (trigger, script, command, output) and edges for the Scripts graph."""
    repo = Path(repo)
    by_id = {f["id"]: f for f in flows}
    nodes, edges = {}, set()
    dests = catalog.get("destinations") or {}

    def add(key, kind, label, **kw):
        n = nodes.setdefault(key, {"key": key, "kind": kind, "label": label, "flows": [], "statuses": []})
        for k, v in kw.items():
            n.setdefault(k, v)
        return n

    roots = set()
    for raw in catalog.get("flows") or []:
        f = by_id.get(raw["id"], {})
        trig = raw.get("trigger") or {}
        ttype = trig.get("type", "manual")
        if trig.get("label"):
            tkey, tlabel = "trig:" + trig["label"], trig["label"].replace("com.pieterdejong.", "launchd: ")
        else:
            tkey, tlabel = "trig:" + ttype, {"manual": "by hand", "once": "one-time", "watch": "watcher",
                                             "schedule": "scheduled"}.get(ttype, ttype)
        tn = add(tkey, "trigger", tlabel, ttype=ttype)
        path = command_path(raw.get("script", ""), home)
        if path and os.path.exists(path):
            skey = "script:" + os.path.realpath(path)
            sn = add(skey, "script", os.path.basename(path), path=os.path.realpath(path))
            roots.add(os.path.realpath(path))
        else:
            skey = "cmd:" + raw["id"]
            cmd = (raw.get("script") or "").strip()
            label = cmd if cmd and cmd != "-" else raw.get("name", raw["id"])
            sn = add(skey, "command", short(label, 40), path=cmd if cmd != "-" else "")
        for n in (tn, sn):
            n["flows"].append(f.get("name", raw["id"]))
            n["statuses"].append(f.get("status", "unknown"))
        edges.add((tkey, skey, "starts"))
        outs = [("dst:" + d, (dests.get(d) or {}).get("label", d) if isinstance(dests.get(d), dict) else str(dests.get(d, d)))
                for d in raw.get("dests") or []]
        if raw.get("log"):
            outs.append(("out:" + raw["log"], short(raw["log"].rstrip("/").split("/")[-1] or raw["log"], 30)
                         + ("/" if raw["log"].endswith("/") else "")))
        for okey, olabel in outs:
            on = add(okey, "output", olabel, path=raw.get("log", "") if okey.startswith("out:") else "")
            on["flows"].append(f.get("name", raw["id"]))
            edges.add((skey, okey, "writes"))

    for event, matcher, p in claude_hooks(repo, home):
        if not os.path.exists(p):
            continue
        tkey = "trig:claude:" + event
        add(tkey, "trigger", f"Claude Code: {event}", ttype="hook")
        skey = "script:" + p
        add(skey, "script", os.path.basename(p), path=p)
        edges.add((tkey, skey, "starts"))
        roots.add(p)

    universe = known_scripts(repo, roots)
    depth = {r: 0 for r in roots}
    queue = sorted(roots)
    while queue:  # breadth first: a script's column is its shortest distance from a trigger
        cur = queue.pop(0)
        for ref in sorted(references(cur, universe, repo)):
            rkey = "script:" + ref
            add(rkey, "script", os.path.basename(ref), path=ref)
            edges.add(("script:" + cur, rkey, "calls"))
            if ref not in depth:
                depth[ref] = depth[cur] + 1
                queue.append(ref)

    suites = test_suites(repo)
    names = sorted({os.path.basename(n["path"]) for n in nodes.values() if n["kind"] == "script"})
    dec = decisions(repo, names)
    for n in nodes.values():
        if n["kind"] == "script":
            name = os.path.basename(n["path"])
            n["depth"] = depth.get(n["path"], 0)
            in_repo = n["path"].startswith(os.path.realpath(repo) + "/")
            n["suite"] = suites.get(name) or ("bin" if in_repo and "/bin/" in n["path"] else "")
            n["decisions"] = dec.get(name, [])
            n["where"] = tilde(n["path"], home)
        elif n["kind"] == "command":
            n["depth"] = 0
        n["status"] = _worst(n.pop("statuses")) if n.get("statuses") else ("helper" if n["kind"] == "script" else "")
        n.pop("statuses", None)
    edge_list = [{"from": a, "to": b, "kind": k} for a, b, k in sorted(edges)]
    return {"nodes": sorted(nodes.values(), key=lambda n: n["key"]), "edges": edge_list}


FLOW_RANK = {"failing": 7, "stale": 6, "never run": 5, "not installed": 4, "unknown": 3,
             "manual": 2, "one-time": 1, "ok": 0}


def _worst(statuses):
    statuses = [s for s in statuses if s]
    return max(statuses, key=lambda s: FLOW_RANK.get(s, 3)) if statuses else ""


def _place(ideal, h, gap, top):
    out, y = {}, top
    for key, want in sorted(ideal.items(), key=lambda kv: (kv[1], kv[0])):
        y = max(want, y)
        out[key] = y
        y += h + gap
    return out


def render_graph(g):
    nodes = {n["key"]: n for n in g["nodes"]}
    if not nodes:
        return '<p class="muted">No scripts found.</p>'
    max_depth = max([n.get("depth", 0) for n in nodes.values() if n["kind"] in ("script", "command")] or [0])
    col = {}
    for k, n in nodes.items():
        col[k] = 0 if n["kind"] == "trigger" else max_depth + 2 if n["kind"] == "output" else 1 + n.get("depth", 0)
    ncols = max_depth + 3
    w, cg, h, gap, top = 176, 62, 44, 6, 34  # 44 px: a tap target on a phone
    width = 8 + ncols * w + (ncols - 1) * cg
    xcol = [4 + c * (w + cg) for c in range(ncols)]
    # rows: the script columns first, in order; triggers and outputs then sit beside what they touch
    ys = {}
    starter = {}
    for e in g["edges"]:
        if e["kind"] == "starts":
            starter.setdefault(e["to"], []).append(nodes[e["from"]]["label"].lower())
    # group scripts under the trigger that starts them, so trigger lines run nearly straight
    order_keys = sorted((k for k in nodes if col[k] == 1),
                        key=lambda k: (min(starter.get(k, ["~"])), nodes[k]["kind"] != "script", nodes[k]["label"]))
    for i, k in enumerate(order_keys):
        ys[k] = top + i * (h + gap)
    adj = {}
    for e in g["edges"]:
        adj.setdefault(e["from"], []).append(e["to"])
        adj.setdefault(e["to"], []).append(e["from"])

    def ideal(k):
        near = [ys[o] for o in adj.get(k, []) if o in ys]
        return sum(near) / len(near) if near else top

    for c in range(2, ncols - 1):
        ys.update(_place({k: ideal(k) for k in nodes if col[k] == c}, h, gap, top))
    ys.update(_place({k: ideal(k) for k in nodes if col[k] == 0}, h, gap, top))
    ys.update(_place({k: ideal(k) for k in nodes if col[k] == ncols - 1}, h, gap, top))
    height = max(ys.values()) + h + 14
    heads = ["Trigger", "Script"] + ["Calls"] * max_depth + ["Writes"]
    p = [(f'<svg class="graph" viewBox="0 0 {width} {height:.0f}" style="min-width:{min(width, 1400)}px" '
         f'role="img" aria-label="Scripts graph: triggers, scripts, calls and outputs">')]
    for c, label in enumerate(heads):
        p.append(f'<text class="colhead" x="{xcol[c]}" y="18">{E(label)}</text>')
    for e in g["edges"]:
        a, b = e["from"], e["to"]
        if a not in ys or b not in ys:
            continue
        ya, yb = ys[a] + h / 2, ys[b] + h / 2
        st = slug(nodes[a].get("status") or nodes[b].get("status") or "")
        if col[b] > col[a]:
            x0, x1 = xcol[col[a]] + w, xcol[col[b]]
            d = f"M{x0} {ya:.1f} C{x0 + 40} {ya:.1f} {x1 - 40} {yb:.1f} {x1} {yb:.1f}"
        else:  # a call back to a column on the left, or within the same column: an arc above
            x0, x1 = xcol[col[a]] + w / 2, xcol[col[b]] + w / 2
            lift = min(ya, yb) - 26
            d = f"M{x0} {ya:.1f} C{x0} {lift:.1f} {x1} {lift:.1f} {x1} {yb:.1f}"
        dash = ' stroke-dasharray="4 3"' if e["kind"] == "calls" else ""
        p.append(f'<path class="edge gk-{e["kind"]} s-{st}"{dash} data-a="{E(a)}" data-b="{E(b)}" d="{d}"/>')
    for k, n in nodes.items():
        x, y = xcol[col[k]], ys[k]
        st = n.get("status") or ""
        cls = f'node gn-{n["kind"]}' + (f" s-{slug(st)}" if st else "")
        dot = f'<circle cx="{x + 11}" cy="{y + h / 2:.1f}" r="4" class="dot s-{slug(st)}"/>' if st else ""
        tx = x + (20 if st else 8)
        sub = n.get("where") or n.get("path") or ""
        sub = "" if sub == n["label"] else sub
        p.append(f'<g class="{cls}" tabindex="0" role="button" data-key="{E(k)}">'
                 f'<title>{E(n["label"])}{" — " + E(sub) if sub else ""}</title>'
                 f'<rect x="{x}" y="{y:.1f}" width="{w}" height="{h}" rx="6"/>{dot}'
                 f'<text x="{tx}" y="{y + h / 2 + 4:.1f}">{E(short(n["label"], int((w - (tx - x)) / 6.6)))}</text></g>')
    p.append("</svg>")
    return "".join(p)


# --- run history -----------------------------------------------------------------------------


def stamp(name):
    """The start time a file name carries, or None. A date-only stamp gives None: the file's
    modification time is then the better guess."""
    for rx, fmt in STAMP_RES:
        m = rx.search(name)
        if m and m.group(2):
            try:
                if fmt == "utc":
                    t = datetime.strptime(m.group(1) + m.group(2) + "+0000", "%Y%m%d%H%M%S%z")
                    return t.astimezone().replace(tzinfo=None)
                return datetime.strptime(m.group(1) + m.group(2), fmt)
            except ValueError:
                continue
    return None


def _file_result(path, spec):
    text = read_tail(path)
    fail = re.compile(spec["fail"], re.IGNORECASE) if spec.get("fail") else None
    ok = re.compile(spec["ok"], re.IGNORECASE) if spec.get("ok") else None
    for line in reversed(text.splitlines()):
        if ok and ok.search(line):
            return "ok"
        if fail and fail.search(line):
            return "failing"
    if fail and not ok:
        return "ok"
    return "ran"


def runs_from_globs(spec, home, since, until):
    pats = spec["glob"] if isinstance(spec.get("glob"), list) else [spec.get("glob")]
    out = []
    for pat in pats:
        if not pat:
            continue
        for f in glob.glob(expand(pat, home)):
            end = mtime(f)
            start = stamp(os.path.basename(f)) or end
            if not start or start < since or start > until:
                continue
            dur = (end - start).total_seconds() if end and start and end >= start else None
            out.append({"start": start, "secs": dur, "status": _file_result(f, spec), "source": "log"})
    return out


def runs_from_newest(pattern, home, since, until):
    out = []
    for f in glob.glob(expand(pattern, home)):
        t = mtime(f)
        if t and since <= t <= until:
            out.append({"start": t, "secs": None, "status": "ok", "source": "output"})
    return out


def daily_history(daily_dir, since):
    """{label: [(time, exit)]} from the daily reports' job table."""
    out = {}
    for f in sorted(glob.glob(str(Path(daily_dir) / "daily-*.json"))):
        try:
            d = json.loads(read_text(f, cap=8 * 1024 * 1024))
        except ValueError:
            continue
        for j in d.get("jobs") or []:
            try:
                t = datetime.strptime(str(j.get("last_run")), "%Y-%m-%d %H:%M:%S")
            except ValueError:
                continue
            if t >= since and j.get("label"):
                out.setdefault(j["label"], set()).add((t, j.get("last_exit")))
    return {k: sorted(v) for k, v in out.items()}


def expected_slots(trig, since, until):
    if trig.get("type") != "schedule" or not trig.get("times"):
        return []
    days = trig.get("days", "daily")
    out = []
    d = since.replace(hour=0, minute=0, second=0)
    while d <= until:
        if (days == "daily" or (days in WEEKDAYS and d.weekday() == WEEKDAYS[days])
                or (days == "monthly" and d.day == trig.get("day", 1))):
            for tm in trig["times"]:
                try:
                    hh, mm = (int(v) for v in tm.split(":"))
                except ValueError:
                    continue
                s = d.replace(hour=hh, minute=mm)
                if since <= s <= until:
                    out.append(s)
        d += timedelta(days=1)
    return sorted(out)


def merge_runs(runs):
    """Evidence within 15 min of each other is one run: the worst result wins, a log's duration
    and source win over a daily-report row."""
    out = []
    for r in sorted(runs, key=lambda r: r["start"]):
        if out and r["start"] - out[-1]["start"] < MERGE:
            prev = out[-1]
            if RUN_RANK[r["status"]] > RUN_RANK[prev["status"]]:
                prev["status"] = r["status"]
            if prev["secs"] is None:
                prev["secs"] = r["secs"]
            if r["source"] == "log":
                prev["source"] = "log"
            continue
        out.append(dict(r))
    return out


def missed_slots(slots, runs, until, judged_from, coarse=False):
    """Scheduled slots with no run. A slot is missed when no run starts from 1 h before it until
    the next slot (or now). Slots before `judged_from` (the job's first evidence) and slots less
    than 1 h old are not judged. `coarse` (only the daily reports' one-run-per-day record): a day
    is missed when it has no run at all, and it counts once, at its first slot."""
    out = []
    slots = [s for s in slots if s >= judged_from - timedelta(hours=1) and until - s >= timedelta(hours=1)]
    if coarse:
        ran = {r["start"].date() for r in runs}
        seen = set()
        for s in slots:
            if s.date() not in ran and s.date() not in seen:
                seen.add(s.date())
                out.append(s)
        return out
    for i, s in enumerate(slots):
        hi = slots[i + 1] if i + 1 < len(slots) else until
        if not any(s - timedelta(hours=1) <= r["start"] < max(hi, s + timedelta(hours=1)) for r in runs):
            out.append(s)
    return out


EPOCH = datetime(1970, 1, 2)


def flow_evidence(raw, home, hist, until):
    """Every run of one flow ever found (not only in the window), and whether the evidence is only
    the daily reports' coarse record."""
    trig = raw.get("trigger") or {}
    spec = raw.get("runs") or {}
    runs = []
    if spec.get("glob"):
        runs += runs_from_globs(spec, home, EPOCH, until)
    for c in raw.get("checks") or []:
        if "newest" in c and not c.get("info"):
            runs += runs_from_newest(c["newest"], home, EPOCH, until)
    fine = bool(runs)
    first_fine = min((r["start"] for r in runs), default=None)
    if (not spec.get("glob") or spec.get("daily")) and trig.get("label") in hist:
        ok_exit = next((c.get("ok_exit") for c in raw.get("checks") or [] if c.get("launchd")), None) or [0]
        for t, code in hist[trig["label"]]:
            st = "ok" if code is None or code in ok_exit else "failing"
            runs.append({"start": t, "secs": None, "status": st, "source": "daily report"})
    return merge_runs(runs), not fine and bool(runs), first_fine


def parse_day(s):
    try:
        return datetime.strptime(str(s), "%Y-%m-%d")
    except ValueError:
        return None


def collect_runs(catalog, flows, home, daily_dir, now, days=14):
    by_id = {f["id"]: f for f in flows}
    until = now
    since = (now - timedelta(days=days - 1)).replace(hour=0, minute=0, second=0, microsecond=0)
    hist = daily_history(daily_dir, EPOCH)
    rows = []
    for raw in catalog.get("flows") or []:
        trig = raw.get("trigger") or {}
        allruns, coarse, first_fine = flow_evidence(raw, home, hist, until)
        runs = [r for r in allruns if r["start"] >= since]
        slots = expected_slots(trig, since, until)
        if not runs and not slots:
            continue
        # per-run files are the evidence that can show a gap; a daily-report row from before them
        # (an older job under the same label) adds results but doesn't move the start
        first = first_fine or (allruns[0]["start"] if allruns else None)
        judged_from = max(since, first) if first else until  # no evidence at all: nothing to judge
        installed = parse_day(trig.get("since"))  # the schedule took effect then (launchd register)
        if installed and installed > judged_from:
            judged_from = installed
        missed = missed_slots(slots, runs, until, judged_from, coarse)
        secs = sorted(r["secs"] for r in runs if r["secs"] is not None)
        note = ""
        if not first and slots:
            note = "no run found anywhere: not judged"
        elif judged_from > since and judged_from < until:
            note = f"judged from {judged_from.strftime('%Y-%m-%d')}"
        if coarse:
            note = (note + " · " if note else "") + "only the daily reports' one-run-a-day record"
        rows.append({
            "id": raw["id"], "name": by_id.get(raw["id"], {}).get("name", raw.get("name", raw["id"])),
            "kind": raw.get("kind", "backup"), "status": by_id.get(raw["id"], {}).get("status", ""),
            "runs": [{"start": r["start"].strftime("%Y-%m-%d %H:%M"), "secs": r["secs"], "status": r["status"],
                      "source": r["source"]} for r in runs],
            "missed": [s.strftime("%Y-%m-%d %H:%M") for s in missed],
            "expected": len(slots),
            "failed": sum(1 for r in runs if r["status"] == "failing"),
            "median_secs": secs[len(secs) // 2] if secs else None,
            "last": runs[-1]["start"].strftime("%Y-%m-%d %H:%M") if runs else "",
            "note": note,
        })
    order = {"maintenance": 1, "backup": 0}
    rows.sort(key=lambda r: (order.get(r["kind"], 2), -len(r["missed"]) - r["failed"], r["name"]))
    return {"since": since.strftime("%Y-%m-%d"), "until": until.strftime("%Y-%m-%d %H:%M"), "days": days, "rows": rows}


def dur(secs):
    if secs is None:
        return "—"
    secs = int(secs)
    if secs < 90:
        return f"{secs} s"
    if secs < 5400:
        return f"{round(secs / 60)} min"
    return f"{secs / 3600:.1f} h"


def render_runs(r):
    rows = r["rows"]
    if not rows:
        return '<p class="muted">No runs recorded in the window.</p>'
    since = datetime.strptime(r["since"], "%Y-%m-%d")
    days = r["days"]
    lw, x0, x1, rh = 140, 8, 912, 26  # the labels sit in their own column that doesn't scroll
    span = (x1 - x0)
    height = 44 + rh * len(rows)

    def x(t):
        return x0 + span * (t - since).total_seconds() / (days * 86400)

    labels = [f'<svg class="runlabels" viewBox="0 0 {lw} {height}" width="{lw}" height="{height}" aria-hidden="true">']
    p = [(f'<svg class="runs" viewBox="0 0 920 {height}" width="920" height="{height}" role="img" '
         f'aria-label="Runs per job, last {days} days">')]
    for i in range(days + 1):
        d = since + timedelta(days=i)
        xx = x(d)
        p.append(f'<line class="grid" x1="{xx:.1f}" y1="30" x2="{xx:.1f}" y2="{height - 4}"/>')
        if i < days:
            p.append(f'<text class="tick" x="{xx + span / days / 2:.1f}" y="14" text-anchor="middle">{DAY_NAMES[d.weekday()]}</text>'
                     f'<text class="tick sm" x="{xx + span / days / 2:.1f}" y="26" text-anchor="middle">{d.strftime("%d")}</text>')
    for i, row in enumerate(rows):
        cy = 44 + i * rh
        labels.append(f'<text class="rowlabel" x="{lw - 8}" y="{cy + 4}" text-anchor="end"><title>{E(row["name"])}</title>'
                      f'{E(short(row["name"], 19))}</text>')
        p.append(f'<line class="lane" x1="{x0}" y1="{cy}" x2="{x1}" y2="{cy}"/>')
        for m in row["missed"]:
            t = datetime.strptime(m, "%Y-%m-%d %H:%M")
            p.append(f'<circle class="run missed" cx="{x(t):.1f}" cy="{cy}" r="5"><title>{E(row["name"])} · {E(m)} · missed (scheduled, no run)</title></circle>')
        for run in row["runs"]:
            t = datetime.strptime(run["start"], "%Y-%m-%d %H:%M")
            tip = f'{row["name"]} · {run["start"]} · {run["status"]} · {dur(run["secs"])} · from {run["source"]}'
            if run["secs"] and run["secs"] > 1800:
                wpx = max(4, span * run["secs"] / (days * 86400))
                p.append(f'<rect class="run s-{slug(run["status"])}" x="{x(t):.1f}" y="{cy - 4}" width="{wpx:.1f}" height="8" rx="4"><title>{E(tip)}</title></rect>')
            else:
                p.append(f'<circle class="run s-{slug(run["status"])}" cx="{x(t):.1f}" cy="{cy}" r="4.5"><title>{E(tip)}</title></circle>')
    p.append("</svg>")
    labels.append("</svg>")
    strip = f'<div class="runwrap">{"".join(labels)}<div class="scroll">{"".join(p)}</div></div>'
    trs = []
    for row in rows:
        bad = row["failed"] + len(row["missed"])
        trs.append(f'<tr class="{"bad" if bad else ""}"><th scope="row">{E(row["name"])}</th>'
                   f'<td>{len(row["runs"])}{"/" + str(row["expected"]) if row["expected"] else ""}</td>'
                   f'<td>{row["failed"] or ""}</td><td>{len(row["missed"]) or ""}</td>'
                   f'<td>{E(dur(row["median_secs"]))}</td><td>{E(row["last"] or "—")}</td>'
                   f'<td class="muted">{E(row["note"])}</td></tr>')
    table = ('<div class="scroll"><table class="cov runs-t"><thead><tr><th>Job</th><th>Runs / scheduled</th><th>Failed</th>'
             f'<th>Missed</th><th>Typical time</th><th>Last run</th><th>Note</th></tr></thead><tbody>{"".join(trs)}</tbody></table></div>')
    return f'{strip}<h3>Per job, {E(r["since"])} to {E(r["until"])}</h3>{table}'


CSS = """
svg.graph{min-width:1008px}
.runwrap{display:flex;border:1px solid var(--line);border-radius:8px;background:var(--panel);overflow:hidden}
.runwrap .scroll{border:0;border-radius:0;flex:1;min-width:0}
svg.runlabels{flex:none;width:140px;min-width:0;border-right:1px solid var(--line)}
svg.runs{width:920px;min-width:920px}
.gn-trigger rect{fill:var(--manual-bg);stroke:var(--line)}.gn-output rect{fill:var(--bg)}
.gn-command rect{fill:var(--off-bg)}.dot.s-helper{fill:var(--edge)}
.gk-calls{stroke:var(--manual)!important;opacity:.75}.gk-writes{opacity:.55}
.graph.focus .edge{opacity:.08}.graph.focus .edge.hl{opacity:1;stroke-width:2.6}
.graph.focus .node{opacity:.35}.graph.focus .node.hl{opacity:1}
.lane{stroke:var(--line);stroke-dasharray:2 4}.tick.sm{font-size:11px;font-weight:400}
.run.s-ok{fill:var(--ok)}.run.s-failing{fill:var(--fail)}.run.s-ran{fill:var(--manual)}
.run.missed{fill:none;stroke:var(--fail);stroke-width:2;stroke-dasharray:2 2}
.runs-t tr.bad th{color:var(--fail)}
.chip.s-ran{background:var(--manual-bg);color:var(--manual)}.chip.s-helper{background:var(--off-bg);color:var(--off)}
.btn{font:inherit;min-height:44px;padding:8px 14px;border:1px solid var(--line);border-radius:8px;background:var(--panel);color:var(--ink);cursor:pointer}
#gdetail{background:var(--panel);border:1px solid var(--line);border-radius:8px;padding:12px 14px;margin-top:10px;min-height:54px}
"""

JS = """
(function(){const strip=document.querySelector('#runs .scroll');
function newest(){if(strip)requestAnimationFrame(()=>{strip.scrollLeft=strip.scrollWidth})}
const rb=document.querySelector('nav.tabs button[data-view="runs"]');if(rb)rb.addEventListener('click',newest);
addEventListener('hashchange',newest);newest();})();
(function(){const G=JSON.parse(document.getElementById('graph-data').textContent);
const nodes=Object.fromEntries(G.nodes.map(n=>[n.key,n]));const svg=document.querySelector('svg.graph'),out=document.getElementById('gdetail');
if(!svg)return;
function esc(s){return String(s??'').replace(/[&<>"]/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;'}[c]))}
function chip(s){return s?`<span class="chip s-${s.replace(/[^a-z0-9]+/g,'-')}">${esc(s)}</span>`:''}
function reach(k,dir){const seen=new Set([k]),q=[k];while(q.length){const c=q.shift();
 G.edges.forEach(e=>{const [a,b]=dir>0?[e.from,e.to]:[e.to,e.from];if(a===c&&!seen.has(b)){seen.add(b);q.push(b)}})}return seen}
function lab(k){return esc(nodes[k]?nodes[k].label:k)}
function pick(g){const k=g.dataset.key,n=nodes[k];const keep=new Set([...reach(k,1),...reach(k,-1)]);
 svg.classList.add('focus');svg.querySelectorAll('.node').forEach(x=>x.classList.toggle('hl',keep.has(x.dataset.key)));
 svg.querySelectorAll('.edge').forEach(e=>e.classList.toggle('hl',keep.has(e.dataset.a)&&keep.has(e.dataset.b)));
 const ins=G.edges.filter(e=>e.to===k).map(e=>lab(e.from)),outs=G.edges.filter(e=>e.from===k).map(e=>lab(e.to));
 let h=`<p>${chip(n.status)} <b>${esc(n.label)}</b> <span class="muted">${esc(n.kind)}</span></p><p>`;
 if(n.where||n.path)h+=`<span class="muted">Path</span> <code>${esc(n.where||n.path)}</code><br>`;
 if(ins.length)h+=`<span class="muted">Started or called by</span> ${ins.join(', ')}<br>`;
 if(outs.length)h+=`<span class="muted">${n.kind==='trigger'?'Starts':'Calls / writes'}</span> ${outs.join(', ')}<br>`;
 if(n.flows&&n.flows.length)h+=`<span class="muted">Flows</span> ${n.flows.map(esc).join(', ')}<br>`;
 if(n.kind==='script')h+=`<span class="muted">Tests</span> ${n.suite?'<code>./test.sh '+esc(n.suite)+'</code>':'none found'}<br>`+
  `<span class="muted">Decisions</span> ${n.decisions&&n.decisions.length?esc(n.decisions.join(' · ')):'none found'}`;
 out.innerHTML=h+'</p>'}
svg.querySelectorAll('.node').forEach(g=>{g.addEventListener('click',()=>pick(g));
 g.addEventListener('keydown',e=>{if(e.key==='Enter'||e.key===' '){e.preventDefault();pick(g)}})});
const clear=document.getElementById('gclear');if(clear)clear.addEventListener('click',()=>{svg.classList.remove('focus');
 svg.querySelectorAll('.hl').forEach(x=>x.classList.remove('hl'));out.textContent='Tap a box to trace what starts it and what it calls and writes.'});})();
"""


def section_graph(g):
    legend = (chip("ok") + chip("failing") + chip("stale") + chip("helper")
              + ' <span class="muted">solid line = starts or writes · dashed blue = calls, imports or runs</span>')
    return (f'<section class="view" id="graph"><h3>Which trigger starts which script, and what it calls and writes</h3>'
            f'<div class="legend">{legend}</div><p class="hint muted">Swipe sideways for the later columns.</p>'
            f'<div class="scroll">{render_graph(g)}</div>'
            f'<p><button id="gclear" class="btn" type="button">Clear selection</button></p>'
            f'<div id="gdetail" class="muted">Tap a box to trace what starts it and what it calls and writes.</div></section>')


def section_runs(r):
    legend = (chip("ok") + chip("failing") + '<span class="chip s-ran">ran, result unknown</span>'
              + ' <span class="muted">dashed red ring = scheduled but no run · a bar = a run longer than 30 min</span>')
    return (f'<section class="view" id="runs"><h3>Every run, last {r["days"]} days</h3>'
            f'<div class="legend">{legend}</div><p class="hint muted">Opens at today; scroll back for older days. The job names stay put.</p>'
            f'{render_runs(r)}</section>')


def data_json(g):
    return json.dumps({"nodes": g["nodes"], "edges": g["edges"]}).replace("<", "\\u003c")
