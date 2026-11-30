#!/usr/bin/env bash
#
# llm-unload-idle.sh — unload every Ollama model that is loaded but not answering a request.
#
# Usage: llm-unload-idle.sh [--dry-run] [--force]
#
#   (no args)   list the models Ollama holds in memory (/api/ps). If no client
#               has a connection open to the Ollama port, unload each one
#               (keep_alive 0 through /api/generate, the call `llm free` uses;
#               it unloads embedding models too). If a client does have one
#               open, a request may be in flight, so every model stays loaded
#               and the clients are named. Ollama cannot say which model a
#               request is for, so this is all or nothing.
#   --dry-run   print what would be unloaded; change nothing.
#   --force     unload even while a client connection is open. Cuts off a
#               request in flight.
#
# Why: idle models stay in memory for OLLAMA_KEEP_ALIVE (5m here). On a 32 GB
# Mac one 17-23 GB model is most of the RAM, and on 2026-11-24 three of them
# stayed loaded together (57 GB) and froze the UI. local-llm docs/DECISIONS.md
# 2026-11-24 has the one-model limit; this script frees the memory that limit
# still leaves held. mac-maintenance.sh runs it as its LLM MODELS section.
#
# The last line is the verdict, starting `LLM: `, for reports and notifications.
# Only names and sizes are printed, never prompts.
#
# Env:  OLLAMA_HOST  the daemon (default 127.0.0.1:11434). Loopback only; a
#                    remote value is refused, as in bin/llm.
#       CURL, LSOF   override the binaries (tests use stubs).
#
# Exit: 0 done (also when Ollama is not running or nothing is loaded, or when
#       models were left loaded because a client was connected), 1 an unload
#       failed or jq is missing, 2 bad usage or a non-loopback OLLAMA_HOST.

set -u

DRY_RUN=false
FORCE=false
for arg in "$@"; do
  case "$arg" in
    -n|--dry-run) DRY_RUN=true ;;
    --force) FORCE=true ;;
    -h|--help) sed -n '2,/^$/s/^# \{0,1\}//p' "$0"; exit 0 ;;
    *) echo "usage: llm-unload-idle.sh [--dry-run] [--force]" >&2; exit 2 ;;
  esac
done

CURL="${CURL:-curl}"
LSOF="${LSOF:-/usr/sbin/lsof}"

# --- endpoint: loopback only -------------------------------------------------
hostport="${OLLAMA_HOST:-127.0.0.1:11434}"
hostport="${hostport#http://}"; hostport="${hostport%/}"
case "$hostport" in
  \[*\]:*) host="${hostport%:*}"; port="${hostport##*:}" ;;
  \[*\])   host="$hostport"; port=11434 ;;
  *:*)     host="${hostport%:*}"; port="${hostport##*:}" ;;
  *)       host="$hostport"; port=11434 ;;
esac
case "$host" in
  127.0.0.1|localhost|\[::1\]) ;;
  *) echo "llm-unload-idle: OLLAMA_HOST=$hostport is not loopback — refusing" >&2; exit 2 ;;
esac
case "$port" in ''|*[!0-9]*) echo "llm-unload-idle: bad port in OLLAMA_HOST=$hostport" >&2; exit 2 ;; esac
BASE="http://$host:$port"

command -v jq >/dev/null 2>&1 || { echo "LLM: jq not found — skipped"; exit 1; }

gb() { awk -v b="$1" 'BEGIN { printf "%.1f GB", b / 1e9 }'; }

# --- what is loaded ----------------------------------------------------------
if ! ps_json="$("$CURL" -sf --max-time 5 "$BASE/api/ps" 2>/dev/null)"; then
  echo "LLM: Ollama not running at $host:$port — nothing to unload"
  exit 0
fi
loaded="$(printf '%s' "$ps_json" | jq -r '.models[]? | "\(.name)\t\(.size // 0)"' 2>/dev/null)"
if [ -z "$loaded" ]; then
  echo "LLM: no model loaded"
  exit 0
fi
n_loaded="$(printf '%s\n' "$loaded" | grep -c .)"
echo "Loaded ($n_loaded):"
printf '%s\n' "$loaded" | while IFS="$(printf '\t')" read -r name bytes; do
  echo "  $name  $(gb "$bytes")"
done

# --- is a request in flight? -------------------------------------------------
# Client ends of established connections to the port: lsof prints them as
# `n<local>-><remote>`, with the remote end on the Ollama port. Our own /api/ps
# call above has closed by now. The server's ends (`n…:PORT->…`) do not match.
clients=""
check_ok=true
if [ -x "$LSOF" ] || command -v "$LSOF" >/dev/null 2>&1; then
  clients="$("$LSOF" -nP -iTCP:"$port" -sTCP:ESTABLISHED -Fcn 2>/dev/null | awk -v p=":$port" '
    /^c/ { cmd = substr($0, 2) }
    /^n/ { if (index($0, "->") && substr($0, length($0) - length(p) + 1) == p) print cmd }' | sort -u | paste -sd, - | sed 's/,/, /g')"
else
  check_ok=false
fi

if ! $FORCE; then
  if ! $check_ok; then
    echo "LLM: $n_loaded loaded, left loaded — lsof not found, cannot check for requests in flight (--force to unload anyway)"
    exit 0
  fi
  if [ -n "$clients" ]; then
    echo "LLM: $n_loaded loaded, left loaded — a request may be in flight (connected: $clients; --force to unload anyway)"
    exit 0
  fi
fi

# --- unload ------------------------------------------------------------------
rc=0
done_n=0
done_bytes=0
while IFS="$(printf '\t')" read -r name bytes; do
  [ -n "$name" ] || continue
  if $DRY_RUN; then
    echo "  would unload: $name"
    done_n=$((done_n + 1)); done_bytes=$((done_bytes + bytes)); continue
  fi
  body="$(jq -nc --arg m "$name" '{model: $m, keep_alive: 0}')"
  if "$CURL" -sf --max-time 30 "$BASE/api/generate" -H 'Content-Type: application/json' -d "$body" >/dev/null 2>&1; then
    echo "  unloaded: $name"
    done_n=$((done_n + 1)); done_bytes=$((done_bytes + bytes))
  else
    echo "  could not unload: $name"
    rc=1
  fi
done <<EOF
$loaded
EOF

if $DRY_RUN; then
  echo "LLM: would unload $done_n of $n_loaded, $(gb "$done_bytes")"
elif [ "$rc" = 0 ]; then
  echo "LLM: unloaded $done_n model(s), $(gb "$done_bytes") freed"
else
  echo "LLM: unloaded $done_n of $n_loaded, $(gb "$done_bytes") freed — $((n_loaded - done_n)) failed"
fi
exit "$rc"
