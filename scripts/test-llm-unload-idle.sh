#!/usr/bin/env bash
#
# test-llm-unload-idle.sh — tests for scripts/llm-unload-idle.sh.
#
# Hermetic: curl and lsof are stubs (CURL, LSOF), so no test reaches a real
# Ollama or unloads a real model. The curl stub answers /api/ps from
# $T/ps.json (or fails when $T/ps.rc exists) and records each /api/generate
# body in $T/generate.log; a model named in $T/gen.fail makes that call fail.
# The lsof stub prints $T/lsof.out.
#
# Run: ./scripts/test-llm-unload-idle.sh [--verbose]   Exit: 0 all passed, 1 otherwise.
#
# shellcheck disable=SC2015 # `cond && pass || fail` is safe here: pass/fail always return 0

set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
S="$SCRIPT_DIR/llm-unload-idle.sh"
VERBOSE=false
[ "${1:-}" = "--verbose" ] && VERBOSE=true

RED="\033[31m"; GREEN="\033[32m"; CYAN="\033[36m"; BOLD="\033[1m"; NC="\033[0m"
PASS_COUNT=0; FAIL_COUNT=0
pass() { PASS_COUNT=$((PASS_COUNT + 1)); echo -e "  ${GREEN}✓ PASS${NC}: $1"; }
fail() {
  FAIL_COUNT=$((FAIL_COUNT + 1)); echo -e "  ${RED}✗ FAIL${NC}: $1"
  if [ -s "$OUT" ]; then if $VERBOSE; then sed 's/^/      | /' "$OUT"; else sed 's/^/      | /' "$OUT" | head -20; fi; fi
}
header() { echo ""; echo -e "${BOLD}${CYAN}── $1 ──${NC}"; }

T="$(mktemp -d "${TMPDIR:-/tmp}/llm-unload-idle-test.XXXXXX")"
trap 'rm -rf "$T"' EXIT
OUT="$T/out"; : > "$OUT"

cat > "$T/curl" <<'EOF'
#!/bin/sh
d="$(dirname "$0")"
url=""; body=""
while [ $# -gt 0 ]; do
  case "$1" in
    -d) body="$2"; shift ;;
    http*) url="$1" ;;
  esac
  shift
done
echo "$url" >> "$d/urls.log"
case "$url" in
  */api/ps) [ -f "$d/ps.rc" ] && exit 7; cat "$d/ps.json"; exit 0 ;;
  */api/generate)
    echo "$body" >> "$d/generate.log"
    if [ -f "$d/gen.fail" ] && printf '%s' "$body" | grep -qF "\"$(cat "$d/gen.fail")\""; then exit 22; fi
    echo '{"done":true,"done_reason":"unload"}'; exit 0 ;;
esac
exit 3
EOF
cat > "$T/lsof" <<'EOF'
#!/bin/sh
d="$(dirname "$0")"
[ -f "$d/lsof.out" ] && cat "$d/lsof.out"
exit 0
EOF
chmod +x "$T/curl" "$T/lsof"
export CURL="$T/curl" LSOF="$T/lsof"
unset OLLAMA_HOST

TWO='{"models":[{"name":"big:27b","size":17000000000},{"name":"embed:0.6b","size":639000000}]}'
reset() { rm -f "$T/ps.json" "$T/ps.rc" "$T/generate.log" "$T/gen.fail" "$T/lsof.out" "$T/urls.log"; : > "$OUT"; }
unloads() { [ -f "$T/generate.log" ] && grep -c . "$T/generate.log" || echo 0; }
run() { "$S" "$@" > "$OUT" 2>&1; rc=$?; }

# ── 1. static ────────────────────────────────────────────────────────────────
header "llm-unload-idle.sh (static)"
[ -x "$S" ] && pass "is executable" || fail "is executable"
head -1 "$S" | grep -q '^#!/usr/bin/env bash$' && pass "shebang is #!/usr/bin/env bash" || fail "shebang"
/bin/bash -n "$S" > "$OUT" 2>&1 && pass "parses under /bin/bash (3.2 on macOS)" || fail "parses under /bin/bash"
grep -qE '^[^#]*(kill |pkill|killall)' "$S" && fail "no process kills (unloads go through the API)" \
                                        || pass "no process kills (unloads go through the API)"

# ── 2. usage ─────────────────────────────────────────────────────────────────
header "usage and endpoint"
reset; run --bogus
[ "$rc" = 2 ] && grep -q '^usage:' "$OUT" && pass "unknown option: usage, exit 2" || fail "unknown option (rc=$rc)"
reset; run --help
[ "$rc" = 0 ] && grep -q -- '--force' "$OUT" && pass "--help prints the header, exit 0" || fail "--help (rc=$rc)"
reset; echo "$TWO" > "$T/ps.json"; OLLAMA_HOST=192.168.1.9:11434 run
[ "$rc" = 2 ] && [ "$(unloads)" = 0 ] && [ ! -f "$T/urls.log" ] \
  && pass "a non-loopback OLLAMA_HOST is refused before any call, exit 2" || fail "non-loopback (rc=$rc)"
reset; echo "$TWO" > "$T/ps.json"; OLLAMA_HOST=http://localhost:12345 run
grep -q '^http://localhost:12345/api/ps$' "$T/urls.log" 2>/dev/null \
  && pass "OLLAMA_HOST with scheme and port is honoured" || fail "OLLAMA_HOST honoured"

# ── 3. nothing to do ────────────────────────────────────────────────────────
header "nothing to do"
reset; touch "$T/ps.rc"; run
[ "$rc" = 0 ] && grep -q '^LLM: Ollama not running' "$OUT" && pass "daemon down: says so, exit 0" || fail "daemon down (rc=$rc)"
reset; echo '{"models":[]}' > "$T/ps.json"; run
[ "$rc" = 0 ] && grep -q '^LLM: no model loaded$' "$OUT" && [ "$(unloads)" = 0 ] \
  && pass "nothing loaded: says so, no unload call" || fail "nothing loaded (rc=$rc)"

# ── 4. idle: unload ─────────────────────────────────────────────────────────
header "idle models are unloaded"
reset; echo "$TWO" > "$T/ps.json"; run --dry-run
[ "$rc" = 0 ] && [ "$(unloads)" = 0 ] && grep -q 'would unload: big:27b' "$OUT" \
  && grep -q '^LLM: would unload 2 of 2, 17.6 GB$' "$OUT" \
  && pass "--dry-run lists both, sums the size, makes no unload call" || fail "--dry-run (rc=$rc)"
reset; echo "$TWO" > "$T/ps.json"; run
[ "$rc" = 0 ] && [ "$(unloads)" = 2 ] && grep -q '^LLM: unloaded 2 model(s), 17.6 GB freed$' "$OUT" \
  && pass "no client connected: both unloaded, exit 0" || fail "unload both (rc=$rc)"
grep -q '"model":"big:27b","keep_alive":0' "$T/generate.log" 2>/dev/null \
  && pass "the unload call is keep_alive 0 on /api/generate" || fail "unload body"
reset; echo "$TWO" > "$T/ps.json"; printf 'p1\ncollama\nn127.0.0.1:11434->127.0.0.1:50001\n' > "$T/lsof.out"; run
[ "$(unloads)" = 2 ] && pass "the server's own end of a connection does not count as a client" || fail "server end counted (rc=$rc)"
reset; echo "$TWO" > "$T/ps.json"; echo "embed:0.6b" > "$T/gen.fail"; run
[ "$rc" = 1 ] && grep -q 'could not unload: embed:0.6b' "$OUT" && grep -q '1 failed$' "$OUT" \
  && pass "a failed unload is named, the rest still go, exit 1" || fail "failed unload (rc=$rc)"

# ── 5. busy: leave loaded ───────────────────────────────────────────────────
header "a connected client keeps models loaded"
reset; echo "$TWO" > "$T/ps.json"
printf 'p42\ncpython3\nn127.0.0.1:50002->127.0.0.1:11434\np1\ncollama\nn127.0.0.1:11434->127.0.0.1:50002\n' > "$T/lsof.out"
run
[ "$rc" = 0 ] && [ "$(unloads)" = 0 ] && grep -q 'left loaded — a request may be in flight (connected: python3;' "$OUT" \
  && pass "client connected: nothing unloaded, the client is named, exit 0" || fail "busy (rc=$rc)"
reset; echo "$TWO" > "$T/ps.json"
printf 'p42\ncpython3\nn127.0.0.1:50002->127.0.0.1:11434\n' > "$T/lsof.out"; run --dry-run
[ "$(unloads)" = 0 ] && grep -q 'left loaded' "$OUT" && ! grep -q 'would unload' "$OUT" \
  && pass "--dry-run also reports busy instead of would-unload" || fail "busy dry-run"
reset; echo "$TWO" > "$T/ps.json"
printf 'p42\ncpython3\nn127.0.0.1:50002->127.0.0.1:11434\n' > "$T/lsof.out"; run --force
[ "$rc" = 0 ] && [ "$(unloads)" = 2 ] && pass "--force unloads while a client is connected" || fail "--force (rc=$rc)"
reset; echo "$TWO" > "$T/ps.json"; LSOF="$T/no-such-lsof" run
[ "$rc" = 0 ] && [ "$(unloads)" = 0 ] && grep -q 'lsof not found' "$OUT" \
  && pass "without lsof nothing is unloaded (cannot tell idle from busy)" || fail "no lsof (rc=$rc)"

echo ""
echo -e "${BOLD}llm-unload-idle: ${GREEN}$PASS_COUNT passed${NC}${BOLD}, $FAIL_COUNT failed${NC}"
[ "$FAIL_COUNT" = 0 ]
