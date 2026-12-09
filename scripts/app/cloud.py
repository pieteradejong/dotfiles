"""scripts/app/cloud.py — cloud storage health checks for the control room (D100).

A module of scripts/app/control-room.py, not a command. collect() returns one dict with the
health of each configured cloud storage service:

  services   a list of dicts: name, type (rclone/s3), status (ok/failing/not_configured),
             reason, checked_at (ISO), response_ms

Each check is a cheap, read-only probe with a short timeout:
  - rclone remotes: `rclone lsd <remote>:` with --max-depth 0 (lists nothing, just authenticates)
  - S3 buckets: `aws s3api head-bucket --bucket <bucket>` (metadata only, no object listing)

Results are cached with a TTL so loading the dashboard doesn't hammer the services. The cache
is refreshed in the background when it expires, never on the user's page load.

Env:  CLOUD_RCLONE (rclone) · CLOUD_AWS (/opt/homebrew/bin/aws or aws) · CLOUD_CHECK_TTL (300)
      CLOUD_TIMEOUT (10) · CLOUD_REMOTES (gdrive,onedrive,messages-crypt,b2backup) ·
      CLOUD_S3_BUCKETS (pieterdejong-media-archive) · NOW (ISO, for tests)
"""
import json
import os
import shutil
import subprocess
import time
from datetime import datetime
from pathlib import Path

RCLONE = os.environ.get("CLOUD_RCLONE", "rclone")
AWS = os.environ.get("CLOUD_AWS") or (
    "/opt/homebrew/bin/aws" if Path("/opt/homebrew/bin/aws").is_file() else "aws"
)
TTL = int(os.environ.get("CLOUD_CHECK_TTL") or 300)
TIMEOUT = int(os.environ.get("CLOUD_TIMEOUT") or 10)

DEFAULT_REMOTES = "gdrive,onedrive,messages-crypt,b2backup"
DEFAULT_S3_BUCKETS = "pieterdejong-media-archive"

_cache = {"t": 0.0, "data": None}


def now():
    v = os.environ.get("NOW")
    return datetime.fromisoformat(v) if v else datetime.now().replace(microsecond=0)


def _run(cmd, timeout=None):
    """Run a command and return (ok, stdout, stderr, elapsed_ms)."""
    timeout = timeout or TIMEOUT
    start = time.monotonic()
    try:
        r = subprocess.run(
            cmd, capture_output=True, text=True, timeout=timeout, check=False
        )
        elapsed = int((time.monotonic() - start) * 1000)
        return r.returncode == 0, r.stdout, r.stderr, elapsed
    except subprocess.TimeoutExpired:
        elapsed = int((time.monotonic() - start) * 1000)
        return False, "", f"timeout after {timeout}s", elapsed
    except OSError as e:
        elapsed = int((time.monotonic() - start) * 1000)
        return False, "", str(e), elapsed


def _rclone_remotes():
    """List configured rclone remotes -> set of names (without the colon)."""
    ok, out, _, _ = _run([RCLONE, "listremotes"])
    if not ok:
        return set()
    return {line.rstrip(":").strip() for line in out.splitlines() if line.strip()}


def _check_rclone(name):
    """Check an rclone remote. Returns (status, reason, elapsed_ms)."""
    configured = _rclone_remotes()
    if name not in configured:
        return "not_configured", f"rclone remote '{name}:' not found", 0

    ok, out, err, ms = _run([RCLONE, "lsd", f"{name}:", "--max-depth", "0"])
    if ok:
        return "ok", "connected", ms

    err_lower = (err + out).lower()
    if "accessdenied" in err_lower or "access denied" in err_lower.replace("_", " "):
        return "failing", "access denied (account suspended?)", ms
    if "unauthorized" in err_lower or "401" in err:
        return "failing", "unauthorized (re-auth needed?)", ms
    if "token" in err_lower and ("expired" in err_lower or "invalid" in err_lower):
        return "failing", "token expired/invalid", ms
    if "timeout" in err_lower or "timed out" in err_lower:
        return "failing", "timeout", ms
    if "no such host" in err_lower or "could not resolve" in err_lower:
        return "failing", "DNS/network error", ms

    reason = err.strip().split("\n")[0][:80] if err.strip() else "check failed"
    return "failing", reason, ms


def _check_s3(bucket):
    """Check an S3 bucket. Returns (status, reason, elapsed_ms)."""
    if not shutil.which(AWS.split()[0]) and not Path(AWS).is_file():
        return "not_configured", f"aws CLI not found at {AWS}", 0

    ok, out, err, ms = _run([AWS, "s3api", "head-bucket", "--bucket", bucket])
    if ok:
        return "ok", "connected", ms

    err_lower = (err + out).lower()
    if "403" in err or "accessdenied" in err_lower or "access denied" in err_lower.replace("_", " "):
        return "failing", "access denied (account suspended?)", ms
    if "404" in err or "not found" in err_lower or "nosuchbucket" in err_lower:
        return "failing", "bucket not found", ms
    if "401" in err or "unauthorized" in err_lower:
        return "failing", "unauthorized (credentials expired?)", ms
    if "unable to locate credentials" in err_lower:
        return "not_configured", "AWS credentials not configured", ms
    if "timeout" in err_lower:
        return "failing", "timeout", ms

    reason = err.strip().split("\n")[0][:80] if err.strip() else "check failed"
    return "failing", reason, ms


def _do_checks():
    """Run all configured checks. Returns the services list."""
    ref = now()
    services = []

    remotes = [
        r.strip()
        for r in os.environ.get("CLOUD_REMOTES", DEFAULT_REMOTES).split(",")
        if r.strip()
    ]
    for name in remotes:
        status, reason, ms = _check_rclone(name)
        services.append({
            "name": name,
            "type": "rclone",
            "status": status,
            "reason": reason,
            "checked_at": ref.isoformat(),
            "response_ms": ms,
        })

    buckets = [
        b.strip()
        for b in os.environ.get("CLOUD_S3_BUCKETS", DEFAULT_S3_BUCKETS).split(",")
        if b.strip()
    ]
    for bucket in buckets:
        status, reason, ms = _check_s3(bucket)
        services.append({
            "name": bucket,
            "type": "s3",
            "status": status,
            "reason": reason,
            "checked_at": ref.isoformat(),
            "response_ms": ms,
        })

    return services


def collect(force=False):
    """Return cached health data, refreshing if TTL expired or force=True."""
    ref = now()
    if not force and _cache["data"] is not None and time.monotonic() - _cache["t"] < TTL:
        return _cache["data"]

    services = _do_checks()
    totals = {
        "ok": sum(1 for s in services if s["status"] == "ok"),
        "failing": sum(1 for s in services if s["status"] == "failing"),
        "not_configured": sum(1 for s in services if s["status"] == "not_configured"),
        "total": len(services),
    }

    data = {
        "generated": ref.isoformat(),
        "services": services,
        "totals": totals,
    }
    _cache.update(t=time.monotonic(), data=data)
    return data


def needs(d):
    """The Home "Needs you" items for cloud storage: [(emoji text)]."""
    out = []
    for s in d.get("services", []):
        if s["status"] == "failing":
            label = f"{s['name']} (S3)" if s["type"] == "s3" else s["name"]
            out.append(f"🔴 {label}: {s['reason']}")
    return out


def summary(d):
    """One-line summary for the daily report."""
    t = d.get("totals", {})
    if t.get("failing"):
        return f"cloud: {t['failing']} failing, {t['ok']} ok"
    if t.get("ok"):
        return f"cloud: {t['ok']} ok"
    return "cloud: no services configured"
