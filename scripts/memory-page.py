"""memory-page.py — the Maintenance tab's Memory page (D120), drawn from memwatch's samples.

A module, not a command: scripts/maintenance-app.py loads it and serves it at /memory. Three
charts: memory per app now (resident and compressed), swap and compressed memory over 7 days with
restarts marked, and memory by app over the same days. Read-only: it never takes a sample itself.

Colours are a set checked for colour-blind readers in this order, in light and dark; the last band,
"Other", is grey. An app keeps its colour across the page. Every app name is HTML-escaped: a
process can choose its own name.
"""

import html
import itertools
import json
import time

SLOTS = 168                    # points per chart: hourly over 7 days
BANDS = 5
W, H, PL, PR, PT, PB = 720, 250, 44, 12, 24, 26   # PT holds the restart labels, clear of the data

CSS = """
:root{--m1:#257de0;--m2:#f47230;--m3:#00b894;--m4:#f2a600;--m5:#ee7fac;--mo:#a8a29e;--mres:#1757ac;--mcmp:#84b9f3}
@media (prefers-color-scheme:dark){:root{--m1:#338ced;--m2:#e76624;--m3:#00a888;--m4:#d28e05;--m5:#e24d8b;--mo:#78716c;--mres:#9dc8f7;--mcmp:#2370cd}}
.memwrap{position:relative;overflow-x:auto}.memwrap svg{display:block;width:100%;min-width:600px;height:auto}
.memwrap text{fill:var(--mut);font-size:12px}.memwrap .g{stroke:var(--line)}
.memwrap .boot{stroke:var(--fg);stroke-dasharray:3 3;opacity:.6}.memwrap .x{stroke:var(--fg);opacity:.5;visibility:hidden}
.memtip{min-height:44px;font-size:13px;color:var(--mut);padding-top:4px}
.ab{display:grid;grid-template-columns:minmax(80px,150px) 1fr 72px;gap:8px;align-items:center;padding:4px 0;font-size:14px}
.ab b{font-weight:400;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}.ab span:last-child{text-align:right}
.abar{display:flex;gap:2px;height:14px}.abar i{display:block;min-width:1px;border-radius:0 3px 3px 0}
"""

JS = """
document.querySelectorAll('.memwrap[data-pts]').forEach(function(w){
 var p=JSON.parse(w.dataset.pts),s=w.querySelector('svg'),l=s.querySelector('.x'),t=w.nextElementSibling;
 w.scrollLeft=w.scrollWidth;
 function at(e){var r=s.getBoundingClientRect(),x=(e.clientX-r.left)*__W__/r.width,b=0;
  p.forEach(function(q,i){if(Math.abs(q[0]-x)<Math.abs(p[b][0]-x))b=i;});
  l.setAttribute('x1',p[b][0]);l.setAttribute('x2',p[b][0]);l.style.visibility='visible';t.textContent=p[b][1];}
 s.addEventListener('pointermove',at);s.addEventListener('pointerdown',at);});
""".replace("__W__", str(W))


def esc(s):
    return html.escape(str(s), quote=True)


def gb(mb):
    return f"{(mb or 0) / 1024:.1f} GB"


def when(t):
    return time.strftime("%a %d %b %H:%M", time.localtime(t))


def slots(samples, n=SLOTS):
    """At most n groups of samples, by time, so a long history stays light."""
    if not samples:
        return []
    t0, width = samples[0]["t"], max(1, (samples[-1]["t"] - samples[0]["t"]) / n)
    out = {}
    for s in samples:
        out.setdefault(min(n - 1, int((s["t"] - t0) / width)), []).append(s)
    return [out[k] for k in sorted(out)]


def mean(values):
    v = [x for x in values if x is not None]
    return sum(v) / len(v) if v else 0


def top_names(samples, n=BANDS):
    """The apps with the most memory over the whole window, in a fixed order."""
    total = {}
    for s in samples:
        for a in s["apps"]:
            total[a[0]] = total.get(a[0], 0) + a[1]
    return sorted(total, key=lambda k: (-total[k], k))[:n]


def axis(top_mb):
    """(step, number of steps) in MB: round GB steps, at most 5, that reach top_mb."""
    for gb_step in (1, 2, 5, 10, 20, 50, 100):
        n = max(1, -int(-top_mb // (gb_step * 1024)))
        if n <= 5:
            break
    return gb_step * 1024, n


def segments(points, times):
    """Runs of indexes with no hole (the Mac asleep or off): a gap is never drawn over."""
    if not points:
        return []
    gaps = sorted(b - a for a, b in itertools.pairwise(times)) or [0]
    limit = max(45 * 60, 3 * gaps[len(gaps) // 2])
    out = [[0]]
    for i in range(1, len(points)):
        if times[i] - times[i - 1] > limit:
            out.append([])
        out[-1].append(i)
    return out


def chart(samples, series, stacked, label):
    """series: [(name, css var, fn(sample) -> MB)]."""
    groups = slots(samples)
    times = [g[0]["t"] for g in groups]
    values = [[mean([fn(s) for s in g]) for _n, _c, fn in series] for g in groups]
    t0, t1 = times[0], max(times[-1], times[0] + 1)
    step, ticks = axis(max([sum(v) if stacked else max(v) for v in values] + [1024]))
    top = step * ticks

    def x(t):
        return PL + (t - t0) * (W - PL - PR) / (t1 - t0)

    def y(v):
        return PT + (H - PT - PB) * (1 - v / top)

    out = [f'<svg viewBox="0 0 {W} {H}" role="img" aria-label="{esc(label)}">']
    for k in range(ticks + 1):
        v = step * k
        out.append(f'<line class="g" x1="{PL}" x2="{W - PR}" y1="{y(v):.1f}" y2="{y(v):.1f}"/>'
                   f'<text x="{PL - 6}" y="{y(v) + 4:.1f}" text-anchor="end">{v / 1024:.0f}</text>')
    fmt = "%a %d" if t1 - t0 > 2 * 86400 else "%H:%M"
    for k in range(6):
        t = t0 + (t1 - t0) * k / 5
        anchor = "start" if k == 0 else "end" if k == 5 else "middle"
        out.append(f'<text x="{x(t):.1f}" y="{H - 6}" text-anchor="{anchor}">{time.strftime(fmt, time.localtime(t))}</text>')
    for seg in segments(values, times):
        base = [0.0] * len(seg)
        for j, (_name, color, _fn) in enumerate(series):
            tops = [b + values[i][j] for b, i in zip(base, seg)] if stacked else [values[i][j] for i in seg]
            line = [f"{x(times[i]):.1f},{y(v):.1f}" for i, v in zip(seg, tops)]
            if len(seg) == 1:
                out.append(f'<circle cx="{x(times[seg[0]]):.1f}" cy="{y(tops[0]):.1f}" r="4" fill="var({color})"/>')
            elif stacked:
                low = [f"{x(times[i]):.1f},{y(b):.1f}" for i, b in zip(seg, base)]
                out.append(f'<polygon points="{" ".join(line + low[::-1])}" fill="var({color})" stroke="var(--card)" stroke-width="1"/>')
            else:
                out.append(f'<polyline points="{" ".join(line)}" fill="none" stroke="var({color})" stroke-width="2"/>')
            if stacked:
                base = tops
    for a, b in itertools.pairwise(samples):
        # kern.boottime moves by a second or so when the clock is adjusted
        if a.get("boot") and b.get("boot") and b["boot"] - a["boot"] > 60:
            out.append(f'<line class="boot" x1="{x(b["t"]):.1f}" x2="{x(b["t"]):.1f}" y1="{PT}" y2="{H - PB}"/>'
                       f'<text x="{x(b["t"]):.1f}" y="{PT - 8}" text-anchor="{"end" if x(b["t"]) > W - 40 else "middle"}">restart</text>')
    out.append(f'<line class="x" x1="0" x2="0" y1="{PT}" y2="{H - PB}"/></svg>')
    pts = [[round(x(t), 1), f"{when(t)}: " + " · ".join(f"{n} {gb(v)}" for (n, _c, _f), v in zip(series, vals))]
           for t, vals in zip(times, values)]
    legend = "".join(f'<span class="key"><i style="background:var({c})"></i>{esc(n)}</span>' for n, c, _f in series)
    return (f'<div class="legend">{legend}</div><div class="memwrap" data-pts="{esc(json.dumps(pts))}">{"".join(out)}</div>'
            '<div class="memtip" aria-live="polite">GB. Point at or tap the chart for the numbers.</div>')


def app_mb(name):
    return lambda s: next((a[1] for a in s["apps"] if a[0] == name), 0)


def bars(s):
    top = max([a[1] for a in s["apps"]] + [1])
    rows = []
    for name, mem, comp, procs in s["apps"][:12]:
        tip = f"{name}: {gb(mem)} in {procs} processes, {gb(comp)} of it compressed or swapped"
        rows.append(f'<div class="ab" title="{esc(tip)}"><b>{esc(name)}</b><span class="abar">'
                    f'<i style="width:{(mem - comp) * 100 / top:.1f}%;background:var(--mres)"></i>'
                    f'<i style="width:{comp * 100 / top:.1f}%;background:var(--mcmp)"></i></span><span>{gb(mem)}</span></div>')
    return ('<div class="legend"><span class="key"><i style="background:var(--mres)"></i>in RAM</span>'
            '<span class="key"><i style="background:var(--mcmp)"></i>compressed or swapped</span></div>' + "".join(rows))


def table(s):
    rows = "".join(f"<tr><td>{esc(n)}</td><td>{gb(m)}</td><td>{gb(c)}</td><td>{p}</td></tr>" for n, m, c, p in s["apps"])
    return ('<details><summary>As a table</summary><div class="grid-wrap"><table class="plain"><tr><th>App</th><th>Memory</th>'
            f'<th>Compressed</th><th>Processes</th></tr>{rows}</table></div></details>')


def body(samples, now):
    if not samples:
        return ('<section><p>No samples yet. launchd adds one every 10 minutes '
                '(<code>com.pieterdejong.memwatch</code>); <code>memwatch --sample</code> adds one now.</p></section>')
    s = samples[-1]
    level = {1: "🟢 normal", 2: "🟡 warn", 4: "🔴 critical"}.get(s.get("level"), "unknown")
    age = int((now - s["t"]) / 60)
    stale = f' <strong>⚠ {age} minutes old: is memwatch running?</strong>' if age > 45 else ""
    tiles = "".join(f'<div class="tile"><div class="tl">{a}</div><div class="tv">{b}</div><div class="ts">{c}</div></div>' for a, b, c in (
        ("Pressure", level, "the kernel's own level"), ("Swap used", gb(s.get("swap")), "on disk"),
        ("Compressor", gb(s.get("comp")), "of RAM"), ("All processes", gb(s.get("apps_mb")), "compressed included"),
        ("Free disk", f'{s["disk"]:.0f} GB' if s.get("disk") is not None else "—", "swap needs it")))
    over = [("swap", "--m1", lambda r: r.get("swap")), ("compressor", "--m2", lambda r: r.get("comp"))]
    names = top_names(samples)
    by_app = [(n, f"--m{i + 1}", app_mb(n)) for i, n in enumerate(names)]
    by_app.append(("Other", "--mo", lambda r: max(0, (r.get("apps_mb") or 0) - sum(app_mb(n)(r) for n in names))))
    return (f'<p class="mut">Latest sample {esc(when(s["t"]))}.{stale} {len(samples)} samples in the last 7 days.</p>'
            f'<div class="tiles">{tiles}</div>'
            f'<section><h2>Memory by app, latest sample</h2>{bars(s)}{table(s)}</section>'
            f'<section><h2>Swap and compressed memory</h2>{chart(samples, over, False, "Swap and compressor over time, GB")}</section>'
            f'<section><h2>Memory by app over time</h2>{chart(samples, by_app, True, "Memory by app over time, GB, stacked")}</section>')
