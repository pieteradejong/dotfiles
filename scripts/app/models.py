"""scripts/app/models.py — the local models on this Mac, for the control room's Models tab (D101).

A module of scripts/app/control-room.py, not a command. collect() returns one dict with:

  ollama   the daemon's version, every installed model (/api/tags) and what is in memory now
           (/api/ps), each with its role from the lineup; {"up": False} when it does not answer
  lineup   config/llm/lineup (docs/llm.md), with the models it names that are not installed
  hf       the Hugging Face hub cache, one row per model repo: size on disk, snapshots, last change
  disk     free space on the home volume against LLM_MIN_FREE_GB, the floor `llm update` keeps

Read-only and local by construction: only GET /api/version, /api/tags and /api/ps, which neither
load, unload nor download a model; OLLAMA_HOST is honoured only when it is loopback (the rule
bin/llm and llm-unload-idle.sh apply); the HF cache is walked with lstat, no file is read, and a
blob symlink is resolved only when it stays inside the cache (blob_size). Only model names, sizes and dates come back. No prompt is ever seen: /api/ps has none.

Env:  OLLAMA_HOST (127.0.0.1:11434) · LLM_LINEUP (config/llm/lineup) · HF_HUB_CACHE
      (HF_HOME/hub, else ~/.cache/huggingface/hub) · LLM_MIN_FREE_GB (15)
"""
import json
import os
import shutil
import time
import urllib.error
import urllib.request
from datetime import UTC, datetime
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
LOOPBACK = {"127.0.0.1", "localhost", "::1", "[::1]", "0.0.0.0"}
PATHS = ("/api/version", "/api/tags", "/api/ps")   # the only requests ever made
TIMEOUT = 2
HF_TTL = 300  # seconds: the cache walk is cheap, but there is no reason to repeat it every refresh
_hf = {"t": 0.0, "key": None, "rows": None}
GB = 1e9
BIG_LOADED_GB = 24  # over this in memory is most of a 32 GB Mac (the 2026-11-24 freeze)


def endpoint():
    """(base URL, None), or (None, reason) when OLLAMA_HOST is not loopback."""
    raw = (os.environ.get("OLLAMA_HOST") or "127.0.0.1:11434").strip()
    hostport = raw.split("://", 1)[-1].rstrip("/")
    if hostport.startswith("["):
        host = hostport.split("]", 1)[0] + "]"
    else:
        host = hostport.rsplit(":", 1)[0] if hostport.count(":") == 1 else hostport
    if host.lower() not in LOOPBACK:
        return None, f"OLLAMA_HOST {raw} is not loopback, so it was not asked"
    if hostport == "::1":
        hostport = "[::1]"
    if ":" not in hostport.replace("[::1]", ""):
        hostport += ":11434"
    return f"http://{hostport}", None


def _get(base, path):
    req = urllib.request.Request(base + path, method="GET")
    with urllib.request.urlopen(req, timeout=TIMEOUT) as r:
        return json.loads(r.read(4_000_000) or b"{}")


def lineup(path=None):
    """[(role, tag)] in file order; a missing file is an empty lineup."""
    p = Path(path or os.environ.get("LLM_LINEUP") or REPO / "config" / "llm" / "lineup")
    out = []
    try:
        text = p.read_text()
    except OSError:
        return out
    for line in text.splitlines():
        parts = line.split("#", 1)[0].split()
        if len(parts) >= 2:
            out.append((parts[0], parts[1]))
    return out


def _until(expires, ref):
    try:
        t = datetime.fromisoformat(expires)
    except (AttributeError, ValueError):
        return None
    if t.year < 2000 or t.year > 2200:   # Ollama uses a far-future time for "never"
        return None
    return int((t - ref).total_seconds())


def ollama(ref, roles):
    base, refused = endpoint()
    if refused:
        return {"up": False, "refused": refused, "installed": [], "loaded": []}
    try:
        version = _get(base, "/api/version").get("version", "")
        tags = _get(base, "/api/tags").get("models") or []
        ps = _get(base, "/api/ps").get("models") or []
    except (OSError, ValueError, urllib.error.URLError) as e:
        return {"up": False, "error": type(e).__name__, "installed": [], "loaded": []}
    installed = []
    for m in tags:
        d = m.get("details") or {}
        name = str(m.get("name", ""))
        installed.append({"name": name, "role": roles.get(name, ""), "family": d.get("family") or "",
                          "params": d.get("parameter_size") or "", "quant": d.get("quantization_level") or "",
                          "runner": d.get("runner") or d.get("format") or "", "context": d.get("context_length"),
                          "size_gb": round((m.get("size") or 0) / GB, 1),
                          "modified": str(m.get("modified_at", ""))[:10],
                          "flags": [] if name in roles or not roles else ["not in the lineup"]})
    loaded = []
    for m in ps:
        name = str(m.get("name", ""))
        loaded.append({"name": name, "role": roles.get(name, ""),
                       "vram_gb": round((m.get("size_vram") or m.get("size") or 0) / GB, 1),
                       "size_gb": round((m.get("size") or 0) / GB, 1),
                       "unloads_in_s": _until(m.get("expires_at"), ref)})
    installed.sort(key=lambda r: (r["role"] == "", r["name"]))
    return {"up": True, "version": version, "installed": installed, "loaded": loaded}


def blob_size(path, real_root):
    """A blob's size from lstat. Newer hub versions store a repo's blob as a symlink into the cache's
    shared blobs/ (deduplicated storage): such a link is resolved only when its target stays inside
    the cache, and the target is lstat'ed too. Contents are never read; a link out of the cache is 0."""
    try:
        st = os.lstat(path)
        if not os.path.islink(path):
            return st.st_size
        target = os.path.realpath(path)
        if os.path.commonpath([target, real_root]) != real_root:
            return 0
        tst = os.lstat(target)
        return tst.st_size if not os.path.islink(target) else 0
    except (OSError, ValueError):
        return 0


def hf_cache():
    root = Path(os.environ.get("HF_HUB_CACHE") or Path(os.environ.get("HF_HOME") or Path.home() / ".cache/huggingface") / "hub")
    if _hf["rows"] is not None and _hf["key"] == str(root) and time.monotonic() - _hf["t"] < HF_TTL:
        return _hf["rows"]
    rows = []
    real_root = os.path.realpath(root)
    try:
        entries = sorted(os.scandir(root), key=lambda e: e.name)
    except OSError:
        entries = []
    for e in entries:
        if not e.name.startswith("models--") or not e.is_dir(follow_symlinks=False):
            continue
        size = 0
        for dp, _dn, fn in os.walk(Path(e.path) / "blobs"):   # os.walk does not follow symlinked dirs
            for f in fn:
                size += blob_size(os.path.join(dp, f), real_root)
        snaps, newest = 0, 0.0
        try:
            for s in os.scandir(Path(e.path) / "snapshots"):
                if s.is_dir(follow_symlinks=False):
                    snaps += 1
                    newest = max(newest, s.stat(follow_symlinks=False).st_mtime)
        except OSError:
            pass
        rows.append({"repo": e.name[len("models--"):].replace("--", "/", 1), "size_gb": round(size / GB, 2),
                     "bytes": size, "snapshots": snaps,
                     "changed": datetime.fromtimestamp(newest).strftime("%Y-%m-%d") if newest else ""})
    _hf.update(t=time.monotonic(), key=str(root), rows=rows)
    return rows


def disk():
    try:
        u = shutil.disk_usage(Path.home())
    except OSError:
        return None
    floor = float(os.environ.get("LLM_MIN_FREE_GB") or 15)
    return {"free_gb": round(u.free / GB, 1), "total_gb": round(u.total / GB, 1), "floor_gb": floor}


def collect(ref=None):
    ref = (ref or datetime.now(UTC)).astimezone()
    lu = lineup()
    roles = {}
    for role, tag in lu:
        roles.setdefault(tag, role)
    o = ollama(ref, roles)
    have = {m["name"] for m in o["installed"]}
    missing = [{"role": r, "name": t} for r, t in lu if o["up"] and t not in have]
    hf = hf_cache()
    loaded_gb = round(sum(m["vram_gb"] for m in o["loaded"]), 1)
    return {"generated": ref.replace(microsecond=0).isoformat(), "ollama": o,
            "lineup": {"models": [{"role": r, "name": t} for r, t in lu], "missing": missing},
            "hf": hf, "disk": disk(),
            "totals": {"installed": len(o["installed"]), "installed_gb": round(sum(m["size_gb"] for m in o["installed"]), 1),
                       "loaded": len(o["loaded"]), "loaded_gb": loaded_gb, "missing": len(missing),
                       "hf": len(hf), "hf_gb": round(sum(r["size_gb"] for r in hf), 1)}}


def needs(d):
    """The Home "Needs you" items for models: [(emoji text)]."""
    out = []
    o, t = d["ollama"], d["totals"]
    if not o["up"]:
        out.append("🔴 Ollama is not answering" + (f" ({o['refused']})" if o.get("refused") else ""))
    for m in d["lineup"]["missing"]:
        out.append(f"🟡 lineup model {m['name']} ({m['role']}) is not installed: `llm update`")
    if t["loaded"] > 1 or t["loaded_gb"] > BIG_LOADED_GB:
        out.append(f"🟡 {t['loaded']} models in memory, {t['loaded_gb']} GB: `llm free`")
    dk = d["disk"]
    if dk and dk["free_gb"] < dk["floor_gb"]:
        out.append(f"🟡 {dk['free_gb']} GB free, under the {dk['floor_gb']:g} GB `llm update` keeps")
    return out
