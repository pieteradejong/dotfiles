#!/usr/bin/env bash
#
# test-bin.sh — tests for the executables in bin/.
#
# Two kinds of assertion, because the two scripts differ in what is safe to run:
#
#   llm                     executed, but only via --dry-run / --list, which
#                           decide and print without ever inferring. That makes
#                           the whole routing table testable with no model, no
#                           backend and no network.
#   weekly-disk-cleanup.sh  executed only with --dry-run, against a fake HOME.
#                           A real run empties Trash and prunes caches, so the
#                           rest is static: it parses, and every destructive
#                           form in it is commented out or on an allowlist.
#
# Both are zsh, so neither can join test.sh's shellcheck suite — shellcheck does
# not parse zsh. `zsh -n` is the substitute and runs as its own suite.
#
# Run: ./scripts/test-bin.sh [--verbose]   Exit: 0 all passed, 1 otherwise.
#
# shellcheck disable=SC2015 # `cond && pass || fail` is safe: pass/fail return 0
# shellcheck disable=SC2016 # patterns matching literal $HOME in another file are single-quoted on purpose

set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BIN_DIR="$(cd "$SCRIPT_DIR/.." && pwd)/bin"
LLM="$BIN_DIR/llm"
CLEANUP="$BIN_DIR/weekly-disk-cleanup.sh"
VERBOSE=false
[ "${1:-}" = "--verbose" ] && VERBOSE=true

RED="\033[31m"; GREEN="\033[32m"; CYAN="\033[36m"; BOLD="\033[1m"; NC="\033[0m"
PASS_COUNT=0; FAIL_COUNT=0
SKIP_COUNT=0
pass() { PASS_COUNT=$((PASS_COUNT + 1)); echo -e "  ${GREEN}✓ PASS${NC}: $1"; }
skip() { SKIP_COUNT=$((SKIP_COUNT + 1)); echo -e "  ${CYAN}• SKIP${NC}: $1"; }
fail() {
  FAIL_COUNT=$((FAIL_COUNT + 1)); echo -e "  ${RED}✗ FAIL${NC}: $1"
  if [ -s "$OUT" ]; then if $VERBOSE; then sed 's/^/      | /' "$OUT"; else sed 's/^/      | /' "$OUT" | head -20; fi; fi
}
header() { echo ""; echo -e "${BOLD}${CYAN}── $1 ──${NC}"; }

T="$(mktemp -d "${TMPDIR:-/tmp}/bin-test.XXXXXX")"
trap 'rm -rf "$T"' EXIT
OUT="$T/out"; : > "$OUT"

command -v zsh >/dev/null 2>&1 || { echo "zsh is not installed"; exit 1; }

# llm reads piped stdin as context whenever stdin is not a terminal. Under CI, a
# background job or an agent harness it is not, so every `llm --dry-run` would
# block in `cat` forever. No test here feeds stdin; close it for all of them.
exec < /dev/null

# run_llm <args...> — run llm with a deliberately empty env, capturing both
# streams. No inheritance of a real OLLAMA_HOST or LLM_ENDPOINTS from the
# developer's shell, so results do not depend on this machine.
#
# BIN_TEST_ENDPOINTS overrides the probe list. Its purpose is to make the
# no-backend path reachable on a machine that HAS a backend: point it at a dead
# loopback port and this suite takes the same branch CI does. Without that, the
# skip branch could only ever be exercised by CI itself, which is where an
# untested branch goes wrong unseen.
run_llm() {
  : > "$OUT"
  if [ -n "${BIN_TEST_ENDPOINTS:-}" ]; then
    env -u OLLAMA_HOST -u LLM_MLX_MODEL -u OPENAI_API_KEY -u ANTHROPIC_API_KEY \
        LLM_ENDPOINTS="$BIN_TEST_ENDPOINTS" "$LLM" "$@" > "$OUT" 2>&1
  else
    env -u OLLAMA_HOST -u LLM_ENDPOINTS -u LLM_MLX_MODEL \
        -u OPENAI_API_KEY -u ANTHROPIC_API_KEY \
        "$LLM" "$@" > "$OUT" 2>&1
  fi
}

# ── 1. The scripts are present and executable ────────────────────────────────
header "bin/ layout"

[ -x "$LLM" ] && pass "bin/llm is executable" || fail "bin/llm is executable"
[ -x "$CLEANUP" ] && pass "bin/weekly-disk-cleanup.sh is executable" || fail "bin/weekly-disk-cleanup.sh is executable"

# A second copy is how the stale-duplicate problem started. Assert it cannot
# come back: weekly-disk-cleanup.sh must exist exactly once in the repo.
n="$(find "$(dirname "$BIN_DIR")" -name weekly-disk-cleanup.sh -not -path '*/.git/*' | wc -l | tr -d ' ')"
[ "$n" = 1 ] && pass "weekly-disk-cleanup.sh exists exactly once in the repo" \
             || fail "weekly-disk-cleanup.sh exists $n times — a duplicate has reappeared"

# ── 2. zsh syntax ────────────────────────────────────────────────────────────
header "syntax (zsh -n — shellcheck cannot parse zsh)"

for f in "$LLM" "$CLEANUP"; do
  : > "$OUT"
  zsh -n "$f" > "$OUT" 2>&1 && pass "zsh -n $(basename "$f")" || fail "zsh -n $(basename "$f")"
done

# ── 3. llm routing — the documented table, run for real ──────────────────────
# --dry-run decides and prints without inferring, so these are fast and cost
# nothing. They do still need a reachable backend: llm probes for one before it
# can name a model, so with no backend it exits early with "no local backend
# reachable". CI runners have no Ollama, hence the skip rather than a failure.
#
# Assertions match llm's REASON string, not the model name. Matching /coder/
# would be satisfied by the model `qwen3-coder:30b` whatever the routing did —
# a test that cannot fail. The reasons are distinct and are the actual decision:
#   "forced coder" / "forced reasoner"  the word was taken as a command
#   "code intent" / "general intent"    the heuristic chose, no command
header "llm routing (--dry-run)"

backend_available() { run_llm --dry-run "ping" && return 0 || return 1; }

if ! backend_available; then
  skip "routing table — no local backend reachable (expected on CI)"
  skip "cloud-tag refusal — needs a backend (the guard runs after probing)"
  skip "absent-model refusal — needs a backend to list models against"
else
  # route_is <expected-reason> <description> <llm args...>
  route_is() {
    local want="$1" desc="$2"; shift 2
    run_llm --dry-run "$@"
    if grep -qF "($want)" "$OUT"; then pass "$desc"; else
      fail "$desc — expected reason ($want), got: $(head -1 "$OUT")"
    fi
  }

  route_is 'forced coder'    'llm code "..." → command in first position'      code "fix this regex"
  route_is 'forced coder'    'llm -q code "..." → flags may precede a command' -q code "fix this regex"
  route_is 'forced reasoner' 'llm reason "..." → command in first position'    reason "plan my week"
  route_is 'code intent'     'coding prompt → heuristic picks coder'           "fix this failing regex in my parser"

  # `code` and `reason` must stay usable as ordinary words outside the command
  # position. The proof is the reason string: "code intent"/"general intent"
  # means the heuristic decided, i.e. the word was NOT swallowed as a command.
  route_is 'code intent'    'llm "code review this" → prompt, not command'    "code review this"
  route_is 'code intent'    'llm explain this code → `code` not first, stays a prompt' explain this code
  route_is 'general intent' 'llm "the reason it fails" → prompt, not command' "the reason it fails"

  # A cloud-routed tag is not local inference, whatever the endpoint says.
  : > "$OUT"
  run_llm --dry-run -m "some-model-cloud" "hello"
  rc=$?
  { [ "$rc" != 0 ] && grep -qi 'cloud' "$OUT"; } \
    && pass "a model tag containing 'cloud' is refused" \
    || fail "a model tag containing 'cloud' is refused (rc=$rc)"

  # An explicitly requested model that is not installed must fail loudly and
  # name the tag, never silently fall back to a different model.
  : > "$OUT"
  run_llm --dry-run -m definitely-not-an-installed-model-xyz "hello"
  rc=$?
  { [ "$rc" != 0 ] && grep -q 'definitely-not-an-installed-model-xyz' "$OUT"; } \
    && pass "-m with an absent model exits non-zero and names the tag" \
    || fail "-m with an absent model exits non-zero and names the tag (rc=$rc)"
fi

# ── 4. Zero-cloud guards — the security-relevant assertions ──────────────────
header "llm zero-cloud guards"

# Non-loopback endpoints must be a hard error, not a silent skip.
: > "$OUT"
env -u OLLAMA_HOST LLM_ENDPOINTS="1.2.3.4:11434" "$LLM" --dry-run "hello" > "$OUT" 2>&1
rc=$?
{ [ "$rc" != 0 ] && grep -qi 'loopback' "$OUT"; } \
  && pass "LLM_ENDPOINTS with a routable address is refused" \
  || fail "LLM_ENDPOINTS with a routable address is refused (rc=$rc)"

# A remote OLLAMA_HOST must be an error, NOT a quiet fallback to localhost —
# a fallback would make a misconfigured host look like it worked locally.
: > "$OUT"
env OLLAMA_HOST="http://example.com:11434" "$LLM" --list > "$OUT" 2>&1
rc=$?
{ [ "$rc" != 0 ] && grep -qi 'loopback' "$OUT"; } \
  && pass "a remote OLLAMA_HOST is a hard error, not a silent local fallback" \
  || fail "a remote OLLAMA_HOST is a hard error, not a silent local fallback (rc=$rc)"

# Loopback spellings must all be accepted, or the guard is unusable in practice.
for host in "127.0.0.1:11434" "localhost:11434"; do
  : > "$OUT"
  env -u OLLAMA_HOST LLM_ENDPOINTS="$host" "$LLM" --dry-run "hello" > "$OUT" 2>&1
  grep -qi 'refusing non-loopback' "$OUT" \
    && fail "loopback endpoint $host is accepted" \
    || pass "loopback endpoint $host is accepted"
done

# The canary: no API key may ever be read or forwarded. Asserted structurally,
# because a behavioral assertion would need a live backend to send to.
# The only permitted mentions of *_API_KEY are in the comment saying they are
# deliberately not read.
: > "$OUT"
grep -n 'API_KEY' "$LLM" > "$OUT" 2>&1
if grep -vE '^\s*[0-9]+:\s*#' "$OUT" | grep -q 'API_KEY'; then
  fail "no *_API_KEY is referenced outside comments in bin/llm"
else
  pass "no *_API_KEY is referenced outside comments in bin/llm"
fi

# And the key must not reach the wire even when exported.
: > "$OUT"
env OPENAI_API_KEY="sk-canary-must-never-appear" ANTHROPIC_API_KEY="sk-ant-canary" \
    "$LLM" --dry-run "hello" > "$OUT" 2>&1
grep -q 'canary' "$OUT" \
  && fail "an exported API key never appears in llm's output" \
  || pass "an exported API key never appears in llm's output"

# ── 4b. llm lineup + management commands — against a fake Ollama ─────────────
# A stub HTTP server on a loopback port answers /api/version, /api/tags, /api/ps
# and /api/show with a fixed inventory, so lineup routing and the update plan
# are deterministic on any machine, CI included. Nothing is pulled or removed:
# `update` runs only with --dry-run, and LLM_FREE_GB stands in for df.
header "llm lineup + management (fake Ollama on loopback)"

FAKE="$T/fake-ollama.py"
cat > "$FAKE" <<'PYEOF'
import json, sys
from http.server import BaseHTTPRequestHandler, HTTPServer
GB = 1073741824
TAGS = {"models": [
    {"name": "gamma-coder:1", "size": 5 * GB, "capabilities": ["completion"]},
    {"name": "alpha:1", "size": 18 * GB, "capabilities": ["completion", "tools"]},
    {"name": "beta:1", "size": 19 * GB, "capabilities": ["completion", "thinking"]},
    {"name": "delta:1", "size": 24 * GB, "capabilities": ["completion"]},
]}
ROUTES = {"/api/version": {"version": "9.9.9"}, "/api/tags": TAGS, "/api/ps": {"models": []}}
class H(BaseHTTPRequestHandler):
    def _send(self, body):
        data = json.dumps(body).encode()
        self.send_response(200 if body is not None else 404)
        self.send_header("Content-Type", "application/json"); self.end_headers(); self.wfile.write(data)
    def do_GET(self): self._send(ROUTES.get(self.path))
    def do_POST(self): self._send(ROUTES.get(self.path))
    def log_message(self, *a): pass
srv = HTTPServer(("127.0.0.1", 0), H)
open(sys.argv[1], "w").write(str(srv.server_port))
srv.serve_forever()
PYEOF

FAKE_PORT_FILE="$T/fake-ollama.port"
if command -v python3 >/dev/null 2>&1; then
  python3 -I "$FAKE" "$FAKE_PORT_FILE" & FAKE_PID=$!
  for _ in 1 2 3 4 5 6 7 8 9 10; do [ -s "$FAKE_PORT_FILE" ] && break; sleep 0.3; done
fi

if [ ! -s "$FAKE_PORT_FILE" ]; then
  skip "lineup + management tests — could not start the fake Ollama (python3 missing?)"
else
  FP="$(cat "$FAKE_PORT_FILE")"
  LINEUP="$T/lineup"
  # alpha is the lineup coder even though gamma-coder's NAME says coder: the
  # lineup must win. omega:1 is in the lineup but not installed.
  printf '# test lineup\nreasoner beta:1 19\ncoder alpha:1 18\nfast delta:1 24\ngeneral omega:1 10\n' > "$LINEUP"

  # run_fake <args...> — llm against the fake server and the test lineup only.
  run_fake() {
    : > "$OUT"
    env -u OLLAMA_HOST -u LLM_MLX_MODEL -u OPENAI_API_KEY -u ANTHROPIC_API_KEY \
        LLM_ENDPOINTS="127.0.0.1:$FP" LLM_LINEUP="$LINEUP" LLM_NO_AUTOSTART=1 "$@" > "$OUT" 2>&1
  }
  # model_is <expected-model> <description> <llm args...>
  model_is() {
    local want="$1" desc="$2"; shift 2
    run_fake "$LLM" --dry-run "$@"
    if grep -qE "^model: +$want " "$OUT"; then pass "$desc"; else
      fail "$desc — expected $want, got: $(grep '^model:' "$OUT" || head -1 "$OUT")"
    fi
  }

  model_is 'alpha:1' 'llm code → the lineup coder, not the name-classified one' code "fix this"
  model_is 'delta:1' 'llm fast → the lineup fast model'                          fast "fix this"
  model_is 'beta:1'  'llm reason → the lineup reasoner'                          reason "plan"
  model_is 'beta:1'  'non-code prompt → the reasoner'                            "plan my week"
  model_is 'alpha:1' 'code prompt → the lineup coder'                            "fix this failing regex in my parser"
  model_is 'beta:1'  'llm "status of the build" (one word) is a prompt, not a command' "status of the build"

  run_fake "$LLM" status of the build; rc=$?
  { [ "$rc" != 0 ] && grep -q "takes no prompt" "$OUT"; } \
    && pass "llm status <words> is refused, not silently treated as a prompt" \
    || fail "llm status <words> is refused, not silently treated as a prompt (rc=$rc)"

  run_fake "$LLM" models
  { grep -qE '^  alpha:1 +coder ' "$OUT" && grep -qE '^  gamma-coder:1 +coder ' "$OUT" \
    && grep -qE '^  llm fast \.\.\. +delta:1$' "$OUT"; } \
    && pass "llm models lists roles and the model each command gets" \
    || fail "llm models lists roles and the model each command gets"

  run_fake env LLM_FREE_GB=100 "$LLM" update --dry-run; rc=$?
  { [ "$rc" = 0 ] && grep -qE '^  pull +omega:1 ' "$OUT" && grep -qE '^  remove +gamma-coder:1 ' "$OUT" \
    && ! grep -qE '^  (pull|remove) +(alpha|beta|delta):1 ' "$OUT"; } \
    && pass "update --dry-run plans: pull the missing lineup model, remove the unlisted one, keep the rest" \
    || fail "update --dry-run plans the right pulls and removals (rc=$rc)"

  # 12 free + 5 freed - 10 pulled = 7 GB, under the default 15 GB floor.
  run_fake env LLM_FREE_GB=12 "$LLM" update --dry-run; rc=$?
  { [ "$rc" != 0 ] && grep -q 'not enough disk' "$OUT"; } \
    && pass "update refuses a plan that would leave less than LLM_MIN_FREE_GB free" \
    || fail "update refuses a plan that would leave less than LLM_MIN_FREE_GB free (rc=$rc)"

  printf 'coder some-model:cloud 1\n' > "$T/lineup-cloud"
  run_fake env LLM_LINEUP="$T/lineup-cloud" "$LLM" models; rc=$?
  { [ "$rc" != 0 ] && grep -qi 'cloud' "$OUT"; } \
    && pass "a :cloud tag in the lineup is refused" \
    || fail "a :cloud tag in the lineup is refused (rc=$rc)"

  # Local evidence is the manifest plus every layer blob under the models dir,
  # for GGUF and MLX builds alike (an MLX modelfile has no `FROM /…` line).
  # alpha and beta are complete; delta's manifest names a blob that is absent.
  MD="$T/models"; mkdir -p "$MD/manifests/registry.ollama.ai/library/alpha" \
    "$MD/manifests/registry.ollama.ai/library/beta" "$MD/manifests/registry.ollama.ai/library/delta" "$MD/blobs"
  printf '{"layers":[{"digest":"sha256:a1"},{"digest":"sha256:a2"}]}' > "$MD/manifests/registry.ollama.ai/library/alpha/1"
  printf '{"layers":[{"digest":"sha256:b1"}]}'                        > "$MD/manifests/registry.ollama.ai/library/beta/1"
  printf '{"layers":[{"digest":"sha256:d1"},{"digest":"sha256:d2"}]}' > "$MD/manifests/registry.ollama.ai/library/delta/1"
  for b in a1 a2 b1 d1; do printf 'x' > "$MD/blobs/sha256-$b"; done
  run_fake env OLLAMA_HOST="127.0.0.1:$FP" LLM_MODELS_DIR="$MD" "$LLM" status
  { grep -qE '^  ok  +coder +alpha:1$' "$OUT" && grep -qE '^  ok  +reasoner +beta:1$' "$OUT" \
    && grep -qE '^  !!  +fast +delta:1  \(installed, but its manifest or a layer blob is not under ' "$OUT" \
    && grep -qE '^  !!  +general +omega:1  \(missing' "$OUT"; } \
    && pass "status verifies each installed lineup model by manifest + blobs on disk (MLX-safe), flags a missing layer" \
    || fail "status verifies installed lineup models by manifest + blobs on disk: $(grep -E '^  (ok|!!) ' "$OUT" | tail -4 | tr '\n' '|')"

  # embed role: installed and listed, never routed a prompt (it only makes search vectors).
  printf 'reasoner beta:1 19\ncoder alpha:1 18\nembed delta:1 1\n' > "$T/lineup-embed"
  run_fake env LLM_LINEUP="$T/lineup-embed" "$LLM" models; rc=$?
  { [ "$rc" = 0 ] && grep -qE '^  delta:1 +embed ' "$OUT"; } \
    && pass "an embed lineup role parses and is listed as embed" \
    || fail "an embed lineup role parses and is listed as embed (rc=$rc): $(grep 'delta' "$OUT")"
  run_fake env LLM_LINEUP="$T/lineup-embed" "$LLM" --dry-run fast "fix this"
  grep -qE '^model: +delta:1 ' "$OUT" \
    && fail "llm fast never borrows the embed model (got delta:1)" \
    || pass "llm fast never borrows the embed model ($(grep '^model:' "$OUT" | awk '{print $2}'))"
  printf 'embed alpha:1 1\nembed beta:1 1\nembed delta:1 1\nembed gamma-coder:1 1\n' > "$T/lineup-embed-only"
  run_fake env LLM_LINEUP="$T/lineup-embed-only" "$LLM" --dry-run "plan my week"; rc=$?
  { [ "$rc" != 0 ] && grep -q 'no chat models' "$OUT"; } \
    && pass "with only embed models, a prompt is refused, not sent to one" \
    || fail "with only embed models, a prompt is refused (rc=$rc): $(head -2 "$OUT")"
  printf 'wizard alpha:1 1\n' > "$T/lineup-bad"
  run_fake env LLM_LINEUP="$T/lineup-bad" "$LLM" models; rc=$?
  { [ "$rc" != 0 ] && grep -q "unknown role 'wizard'" "$OUT"; } \
    && pass "an unknown lineup role is a hard error" \
    || fail "an unknown lineup role is a hard error (rc=$rc)"

  run_fake env OLLAMA_HOST="127.0.0.1:$FP" LLM_MODELS_DIR="$MD" "$LLM" status; rc=$?
  { [ "$rc" = 0 ] && grep -q 'daemon running, version 9.9.9' "$OUT" \
    && grep -qE 'coder +alpha:1$' "$OUT" && grep -qE 'general +omega:1 +\(missing' "$OUT"; } \
    && pass "llm status reports the daemon version and which lineup models are missing" \
    || fail "llm status reports the daemon version and which lineup models are missing (rc=$rc)"

  # The shipped lineup must parse and hold no cloud tag.
  run_fake env LLM_LINEUP="$(dirname "$BIN_DIR")/config/llm/lineup" "$LLM" models; rc=$?
  [ "$rc" = 0 ] && pass "the shipped config/llm/lineup parses" || fail "the shipped config/llm/lineup parses (rc=$rc)"

  kill "$FAKE_PID" 2>/dev/null; wait "$FAKE_PID" 2>/dev/null
fi

# ── 5. weekly-disk-cleanup.sh — static assertions, plus --dry-run on a fake HOME
header "weekly-disk-cleanup.sh (static, plus --dry-run on a fake HOME)"

# The aggressive forms are documented as ideas and must stay commented. This is
# the test that catches an accidental uncomment of `docker system prune -a
# --volumes`, which would delete images and volumes on an unattended Sunday run.
: > "$OUT"
# The allowed live `-delete`s are the 30-day maintenance-*.log sweep and the
# 30-day Library-caches file sweep (D27 addendum 2026-11-09).
grep -nE '(prune -a|--volumes|simctl delete|autoremove|-delete)' "$CLEANUP" | grep -vE ':[[:space:]]*#' \
  | grep -vE -e "-name 'maintenance-\*\.log' -mtime \+[0-9]+ -delete" \
            -e '^[0-9]+:  act find "\$entry" -xdev -type f -mtime \+30 -delete 2>/dev/null$' \
            -e '^[0-9]+:  act docker (image|builder) prune -a -f$' > "$OUT" 2>&1
[ -s "$OUT" ] && fail "every aggressive cleanup form is commented out" \
              || pass "every aggressive cleanup form is commented out"

# The live Docker prune (D27 addendum 2026-11-09) takes unused images, build
# cache and networks, never containers or volumes, and stops a Colima it started.
if grep -qE '^  act docker image prune -a -f$' "$CLEANUP" \
   && grep -qE '^  act docker builder prune -a -f$' "$CLEANUP" \
   && ! grep -qE '^[^#]*docker (system|container|volume) prune' "$CLEANUP" \
   && ! grep -qE '^[^#]*docker .*--volumes' "$CLEANUP" \
   && grep -qE '^  if \$colima_started; then$' "$CLEANUP" && grep -qE '^    elif colima stop >/dev/null 2>&1; then echo "Colima stopped again"$' "$CLEANUP"; then
  pass "the live docker prune spares containers and volumes, and stops a Colima it started"
else
  fail "the live docker prune spares containers and volumes, and stops a Colima it started"
fi

# Every live `rm -rf` must hit an allowlisted target (D27): Trash with its age
# filter, or one of the caches that regenerate for free. A new step means a new
# allowlist line here — deliberately, so the list of what gets deleted stays
# reviewable in one place.
ALLOWED_RM='(find "\$HOME/\.Trash" .*-ctime \+[0-9]+ -exec rm -rf \{\} \+'
ALLOWED_RM="$ALLOWED_RM"'|rm -rf "\$HOME/Library/Caches/pip-tools"/\*\(N\)$'
ALLOWED_RM="$ALLOWED_RM"'|rm -rf "\$HOME/Library/Developer/Xcode/DerivedData"/\*\(N\)$'
ALLOWED_RM="$ALLOWED_RM"'|rm -rf "\$HOME/Library/Caches"/\*\.ShipIt\(N/m\+3\) "\$HOME/Library/Caches"/\*-updater\(N/m\+3\) "\$HOME/Library/Caches"/\*/org\.sparkle-project\.Sparkle/Installation/\*\(N/m\+3\)$'
ALLOWED_RM="$ALLOWED_RM"'|^[0-9]+:\(\( \$\{#npx_old\} \)\) && act rm -rf \$npx_old$'
ALLOWED_RM="$ALLOWED_RM"'|^[0-9]+:  \(\( \$\{#hc_old\} \)\) && act rm -rf \$hc_old$'
ALLOWED_RM="$ALLOWED_RM"'|\[\[ "\$nm" == "\$NM_ROOT"/\*/node_modules && ! -L "\$nm" \]\] && act rm -rf "\$nm"$)'
: > "$OUT"
grep -nE '^[^#]*rm -rf' "$CLEANUP" | grep -vE "$ALLOWED_RM" > "$OUT" 2>&1
[ -s "$OUT" ] && fail "every live 'rm -rf' targets an allowlisted path" \
              || pass "every live 'rm -rf' targets an allowlisted path"
# The updater sweep keeps its 3-day guard, so an update staged for the next
# relaunch is never removed.
grep -qE '^[^#]*rm -rf .*\.ShipIt\(N/m\+3\)' "$CLEANUP" \
  && grep -qE '^[^#]*rm -rf .*Sparkle/Installation/\*\(N/m\+3\)' "$CLEANUP" \
  && pass "the updater sweep keeps its 3-day age guard" \
  || fail "the updater sweep keeps its 3-day age guard"
# The npx sweep (D27 addendum 2026-11-08) collects only entries untouched 7+
# days and skips one named on a running process's command line.
grep -qE '^for d in "\$HOME/\.npm/_npx"/\*\(N/m\+7\); do$' "$CLEANUP" \
  && grep -qE '^  if \[\[ "\$npx_procs" == \*"\$d"\* \]\]; then .*continue; fi$' "$CLEANUP" \
  && pass "the npx sweep keeps its 7-day and in-use guards" \
  || fail "the npx sweep keeps its 7-day and in-use guards"
# The headless-Chrome sweep (D27 addendum 2026-11-08) takes only scoped_dir*
# folders untouched 3+ days, and skips the step while a --headless process runs.
grep -qE '^hc_old=\("\$HOME/Library/Caches/Google/Chrome-headless"/scoped_dir\*\(N/m\+3\)\)$' "$CLEANUP" \
  && grep -qE '^if \[\[ "\$\(ps -axo command= 2>/dev/null\)" == \*--headless\* \]\]; then$' "$CLEANUP" \
  && pass "the headless-Chrome sweep keeps its 3-day and running-headless guards" \
  || fail "the headless-Chrome sweep keeps its 3-day and running-headless guards"
# The node_modules sweep (D47) removes only after the lockfile and staleness
# checks have both passed: each `continue`s the loop before the rm is reached.
nm_lock_ln="$(grep -nE '^[^#]*if ! nm_has_lockfile .*continue; fi' "$CLEANUP" | head -1 | cut -d: -f1)"
nm_stale_ln="$(grep -nE '^[^#]*if ! nm_is_stale .*continue; fi' "$CLEANUP" | head -1 | cut -d: -f1)"
nm_rm_ln="$(grep -nE '^[^#]*act rm -rf "\$nm"' "$CLEANUP" | head -1 | cut -d: -f1)"
[ -n "$nm_lock_ln" ] && [ -n "$nm_stale_ln" ] && [ -n "$nm_rm_ln" ] \
  && [ "$nm_lock_ln" -lt "$nm_rm_ln" ] && [ "$nm_stale_ln" -lt "$nm_rm_ln" ] \
  && grep -qE '^NM_STALE_DAYS="\$\{NM_STALE_DAYS:-60\}"' "$CLEANUP" \
  && pass "the node_modules sweep keeps its lockfile and 60-day guards" \
  || fail "the node_modules sweep keeps its lockfile and 60-day guards"
# -ctime, not -mtime: mv into Trash keeps mtime, so an -mtime rule purges an
# old file the moment it is trashed. ctime is set by the move itself.
grep -qE '^[^#]*find "\$HOME/\.Trash".*-ctime \+[0-9]+ -exec' "$CLEANUP" \
  && ! grep -qE '^[^#]*find "\$HOME/\.Trash".*-mtime' "$CLEANUP" \
  && pass "the Trash sweep ages items by time-in-Trash (-ctime)" \
  || fail "the Trash sweep ages items by time-in-Trash (-ctime)"

# The log must live under $HOME, not somewhere a stray relative path lands.
grep -qE '^LOG_FILE="\$HOME/' "$CLEANUP" \
  && pass "LOG_FILE is under \$HOME" \
  || fail "LOG_FILE is under \$HOME"

# --dry-run is the one mode that is safe to execute. Run it against a fake HOME
# seeded with a file in every swept place, then assert nothing was removed and
# no log was written. PATH is reduced to system dirs so npm/brew/uv/docker are
# absent or only probed; every mutating call goes through `act`, which echoes.
DRY_HOME="$T/dryhome"
mkdir -p "$DRY_HOME/Library/Caches/pip-tools" "$DRY_HOME/Library/Developer/Xcode/DerivedData/x" \
         "$DRY_HOME/Library/Caches/com.example.ShipIt" "$DRY_HOME/.Trash/old" \
         "$DRY_HOME/Library/Caches/com.example/org.sparkle-project.Sparkle/Installation/stale"
touch "$DRY_HOME/Library/Caches/pip-tools/wheel" "$DRY_HOME/.Trash/old/f"
touch -t 202001010000 "$DRY_HOME/Library/Caches/com.example.ShipIt" "$DRY_HOME/.Trash/old" \
      "$DRY_HOME/Library/Caches/com.example/org.sparkle-project.Sparkle/Installation/stale" \
      "$DRY_HOME/maintenance-20200101.log"
# A fake ~/dev for the stale-node_modules step (D47): one project that must be
# swept, and one for each guard that must keep a folder.
#   stale   lockfile, everything old               → swept
#   active  lockfile, one recently edited file     → kept (active)
#   nolock  everything old, no lockfile            → kept (no lockfile)
#   mono    git root with a fresh commit; its workspace apps/web is all old → kept,
#           because staleness is judged at the git root
#   linked  node_modules is a symlink to a real folder elsewhere → never found
NMD="$DRY_HOME/dev"
for p in stale active nolock; do mkdir -p "$NMD/$p/node_modules/pkg"; touch "$NMD/$p/package.json" "$NMD/$p/node_modules/pkg/index.js"; done
touch "$NMD/stale/package-lock.json" "$NMD/active/package-lock.json"
mkdir -p "$NMD/mono/apps/web/node_modules/pkg" "$NMD/linked" "$T/elsewhere-nm/pkg"
touch "$NMD/mono/package-lock.json" "$NMD/mono/apps/web/package.json" "$NMD/mono/apps/web/node_modules/pkg/index.js" \
      "$NMD/linked/package-lock.json"
git -C "$NMD/mono" init -q
git -C "$NMD/mono" -c core.hooksPath=/dev/null -c commit.gpgsign=false -c user.name=t -c user.email=t@example.invalid \
  commit -q --allow-empty -m fresh
ln -s "$T/elsewhere-nm" "$NMD/linked/node_modules"
find "$NMD" -not -path '*/.git/*' -exec touch -h -t 202001010000 {} +
touch "$NMD/active/package.json"
# The npx cache: one old entry (swept), one fresh (kept: under 7 days), one old
# but named on a running process's command line (kept: in use).
NPXD="$DRY_HOME/.npm/_npx"
mkdir -p "$NPXD/oldhash/node_modules" "$NPXD/freshhash" "$NPXD/busyhash"
touch -t 202001010000 "$NPXD/oldhash" "$NPXD/busyhash"
# Two commands, so zsh does not exec sleep and its argv (with the path) stays visible to ps.
zsh -c 'sleep 30; :' "$NPXD/busyhash" & npx_busy_pid=$!
# Headless Chrome leftovers: one old profile (swept), one fresh (kept). These
# cases assume no real headless Chrome is running on the test machine.
HCD="$DRY_HOME/Library/Caches/Google/Chrome-headless"
mkdir -p "$HCD/scoped_dirOLD/Default" "$HCD/scoped_dirNEW"
touch -t 202001010000 "$HCD/scoped_dirOLD"
# Library caches 30-day sweep: an app folder with an old file (swept), one with
# only a fresh file (left), and one with an old file a process holds open
# (skipped whole, as in use).
LCD="$DRY_HOME/Library/Caches"
mkdir -p "$LCD/app.old" "$LCD/app.new" "$LCD/app.busy"
touch -t 202001010000 "$LCD/app.old/blob" "$LCD/app.busy/blob"; touch "$LCD/app.new/blob"
zsh -c 'exec 3<"$1"; sleep 30; :' _ "$LCD/app.busy/blob" & lc_busy_pid=$!
sleep 0.3
: > "$OUT"
HOME="$DRY_HOME" PATH="/usr/bin:/bin" zsh "$CLEANUP" --dry-run > "$OUT" 2>&1; rc=$?
kill "$npx_busy_pid" "$lc_busy_pid" 2>/dev/null; wait "$npx_busy_pid" "$lc_busy_pid" 2>/dev/null
cp "$OUT" "$T/weekly-dry.out"   # for the maint-pretty section below
[ ! -e "$DRY_HOME/dev/audit-reports" ] && pass "--dry-run writes no report (D86)" || fail "--dry-run wrote a report"
grep -q '^--- Memory (before) ---' "$OUT" && grep -q '^Memory (after): ' "$OUT" \
  && pass "--dry-run shows the RAM section before and after (bin/mem-report)" || fail "RAM sections before/after"
# Docker: the script puts /opt/homebrew/bin first on PATH, so this dry run sees
# the machine's real docker and colima (only `docker info` runs; the rest is
# echoed). Assert whichever branch this machine is in.
docker_sec="$(sed -n '/^--- Docker (unused images/,/^--- /p' "$OUT")"
if printf '%s\n' "$docker_sec" | grep -q 'would run: colima start$'; then
  printf '%s\n' "$docker_sec" | grep 'would run:' | sed 's/^  would run: //' | tr '\n' '|' \
    | grep -qxF 'colima start|docker image prune -a -f|docker builder prune -a -f|docker network prune -f|colima ssh -- sudo fstrim -a|colima stop|' \
    && pass "Colima stopped: --dry-run plans start, prune images/cache/networks, trim, stop — in that order" \
    || fail "Colima stopped: dry-run Docker plan: $(printf '%s' "$docker_sec" | grep 'would run:' | tr '\n' ';')"
elif printf '%s\n' "$docker_sec" | grep -q 'would run: docker image prune -a -f$'; then
  ! printf '%s\n' "$docker_sec" | grep -q 'would run: colima stop' \
    && pass "Docker already running: --dry-run prunes and leaves it running" \
    || fail "Docker already running: dry run would stop a Colima it did not start"
else
  skip "no docker/colima on this machine: Docker dry-run plan not exercised"
fi
grep -q "would run: find $LCD/app.old -xdev -type f -mtime +30 -delete\$" "$OUT" \
  && ! grep -qE "would run: find $LCD/app\.(new|busy) " "$OUT" \
  && pass "--dry-run sweeps old cache files only, outside folders in use" \
  || fail "--dry-run sweeps old cache files only, outside folders in use: $(grep 'would run: find .*Caches' "$OUT")"
grep -q '^in use, kept: app.busy$' "$OUT" \
  && pass "a cache folder a process holds open is reported as in use" \
  || fail "a cache folder a process holds open is reported as in use"
grep -q "would run: rm -rf $NPXD/oldhash\$" "$OUT" \
  && pass "--dry-run reports the stale npx entry, and only that one" \
  || fail "--dry-run reports the stale npx entry, and only that one: $(grep 'rm -rf .*_npx' "$OUT")"
grep -q '^in use, kept: busyhash$' "$OUT" && ! grep -qE "rm -rf .*_npx/(fresh|busy)hash" "$OUT" \
  && pass "a fresh or in-use npx entry is never targeted" \
  || fail "a fresh or in-use npx entry is never targeted"
grep -q "would run: rm -rf $HCD/scoped_dirOLD\$" "$OUT" \
  && pass "--dry-run reports the stale headless-Chrome profile, and only that one" \
  || fail "--dry-run reports the stale headless-Chrome profile, and only that one: $(grep 'rm -rf .*Chrome-headless' "$OUT")"
# A second dry run with a --headless process alive: the step must skip entirely.
zsh -c 'sleep 30; :' --headless & hc_busy_pid=$!
HOME="$DRY_HOME" PATH="/usr/bin:/bin" zsh "$CLEANUP" --dry-run > "$T/dry-headless.out" 2>&1
kill "$hc_busy_pid" 2>/dev/null; wait "$hc_busy_pid" 2>/dev/null
grep -q '^a --headless process is running — skipped$' "$T/dry-headless.out" \
  && ! grep -q 'rm -rf .*Chrome-headless' "$T/dry-headless.out" \
  && pass "the headless-Chrome step is skipped while a --headless process runs" \
  || fail "the headless-Chrome step is skipped while a --headless process runs"
[ "$rc" = 0 ] && pass "--dry-run exits 0" || fail "--dry-run exits 0 (rc=$rc)"
grep -q 'would run: rm -rf .*pip-tools/wheel' "$OUT" \
  && pass "--dry-run reports the pip-tools sweep" || fail "--dry-run reports the pip-tools sweep"
grep -q 'would run: rm -rf .*com.example.ShipIt' "$OUT" \
  && pass "--dry-run reports a stale updater folder" || fail "--dry-run reports a stale updater folder"
grep -q 'would run: rm -rf .*org.sparkle-project.Sparkle/Installation/stale' "$OUT" \
  && pass "--dry-run reports a stale Sparkle installation folder" || fail "--dry-run reports a stale Sparkle installation folder"
grep -q "would run: rm -rf $NMD/stale/node_modules\$" "$OUT" \
  && pass "--dry-run reports the stale project's node_modules" || fail "--dry-run reports the stale project's node_modules"
grep -qE "would run: rm -rf $NMD/(active|nolock|mono|linked)" "$OUT" \
  && fail "an active, lockfile-less, workspace or symlinked node_modules is never targeted" \
  || pass "an active, lockfile-less, workspace or symlinked node_modules is never targeted"
grep -q '^Stale: 1 · kept (active): 2 · kept (no lockfile): 1$' "$OUT" \
  && pass "the node_modules summary counts each guard (1 stale, 2 active, 1 no lockfile)" \
  || fail "the node_modules summary counts each guard: $(grep '^Stale: ' "$OUT")"
[ -d "$NMD/stale/node_modules/pkg" ] && [ -d "$NMD/mono/apps/web/node_modules/pkg" ] && [ -d "$T/elsewhere-nm/pkg" ] \
  && pass "--dry-run leaves every node_modules in place" || fail "--dry-run leaves every node_modules in place"
n_left="$(find "$DRY_HOME" -mindepth 1 | wc -l | tr -d ' ')"
if [ -e "$DRY_HOME/Library/Caches/pip-tools/wheel" ] && [ -e "$DRY_HOME/.Trash/old/f" ] \
   && [ -d "$DRY_HOME/Library/Caches/com.example.ShipIt" ] && [ -e "$DRY_HOME/maintenance-20200101.log" ] \
   && [ -d "$DRY_HOME/Library/Caches/com.example/org.sparkle-project.Sparkle/Installation/stale" ] \
   && [ -d "$DRY_HOME/Library/Developer/Xcode/DerivedData/x" ] && [ -d "$NPXD/oldhash/node_modules" ] && [ -d "$HCD/scoped_dirOLD/Default" ] && [ -e "$LCD/app.old/blob" ]; then
  pass "--dry-run removed nothing ($n_left paths intact)"
else
  fail "--dry-run removed nothing"
fi
[ ! -e "$DRY_HOME/.weekly-disk-cleanup.log" ] \
  && pass "--dry-run writes no log" || fail "--dry-run writes no log"
grep -q 'would run: find .*/\.Trash .*-ctime +7' "$OUT" \
  && pass "--dry-run reports the Trash sweep when ~/.Trash is readable" \
  || fail "--dry-run reports the Trash sweep when ~/.Trash is readable"
grep -q '^Reclaimed: ' "$OUT" \
  && fail "--dry-run prints no Reclaimed line" || pass "--dry-run prints no Reclaimed line"

# Under launchd ~/.Trash is TCC-protected: without Full Disk Access even `ls`
# fails. The step must say so and skip, not print empty sizes (the old
# behaviour, which the dashboard read as zero reclaimed). Simulated with an
# unreadable fake .Trash; the mode is restored at once so the trap can clean up.
NOFDA_HOME="$T/nofda"; mkdir -p "$NOFDA_HOME/.Trash"; chmod 000 "$NOFDA_HOME/.Trash"
: > "$OUT"
HOME="$NOFDA_HOME" PATH="/usr/bin:/bin" zsh "$CLEANUP" --dry-run > "$OUT" 2>&1; rc=$?
chmod 755 "$NOFDA_HOME/.Trash"
grep -q 'no Full Disk Access to ~/.Trash' "$OUT" && [ "$rc" = 0 ] \
  && pass "an unreadable ~/.Trash is reported as skipped (no Full Disk Access)" \
  || fail "an unreadable ~/.Trash is reported as skipped (rc=$rc)"
grep -q 'would run: find .*/\.Trash' "$OUT" \
  && fail "the Trash sweep is skipped when ~/.Trash is unreadable" \
  || pass "the Trash sweep is skipped when ~/.Trash is unreadable"
# A real run ends with one greppable summary line (static: real runs are never executed here).
grep -qE '^[^#]*echo "Reclaimed: ' "$CLEANUP" \
  && pass "a real run prints a Reclaimed summary line" \
  || fail "a real run prints a Reclaimed summary line"

# Notification. A real run appends its output to the log, then shows a local
# macOS notification through bin/notify-local (overridable with NOTIFY_BIN);
# --dry-run never notifies, and no mail sender is called anywhere (D60).
NOTIFY_STUB="$T/notify-stub"
printf '#!/bin/sh\ntouch "%s/notify-called"\n' "$T" > "$NOTIFY_STUB"; chmod +x "$NOTIFY_STUB"
: > "$OUT"
HOME="$DRY_HOME" PATH="/usr/bin:/bin" NOTIFY_BIN="$NOTIFY_STUB" zsh "$CLEANUP" --dry-run > "$OUT" 2>&1; rc=$?
[ "$rc" = 0 ] && [ ! -e "$T/notify-called" ] \
  && pass "--dry-run shows no notification" || fail "--dry-run notified (rc=$rc)"
: > "$OUT"
HOME="$DRY_HOME" PATH="/usr/bin:/bin" zsh "$CLEANUP" --no-notify --dry-run > "$OUT" 2>&1; rc=$?
[ "$rc" = 0 ] && grep -q 'would run:' "$OUT" \
  && pass "--no-notify is accepted alongside --dry-run" || fail "--no-notify rejected (rc=$rc)"
HOME="$DRY_HOME" PATH="/usr/bin:/bin" zsh "$CLEANUP" --no-mail --dry-run > "$OUT" 2>&1; rc=$?
[ "$rc" = 2 ] && pass "--no-mail is gone: usage, exit 2" || fail "--no-mail rc=$rc"
grep -qE '^[^#]*"\$NOTIFY_BIN" "Weekly disk cleanup"' "$CLEANUP" \
  && pass "the notification goes through \$NOTIFY_BIN (overridable)" \
  || fail "the notification goes through \$NOTIFY_BIN (overridable)"
append_ln="$(grep -nE '^[^#]*cat "\$RUN_OUT" >> "\$LOG_FILE"' "$CLEANUP" | head -1 | cut -d: -f1)"
notify_ln="$(grep -nE '^[^#]*"\$NOTIFY_BIN" "Weekly disk cleanup"' "$CLEANUP" | head -1 | cut -d: -f1)"
[ -n "$append_ln" ] && [ -n "$notify_ln" ] && [ "$append_ln" -lt "$notify_ln" ] \
  && pass "the log is appended before the notification" \
  || fail "the log is appended before the notification (lines $append_ln / $notify_ln)"
notify_txt="$(sed -n "${notify_ln},$((notify_ln + 2))p" "$CLEANUP")"
printf '%s\n' "$notify_txt" | grep -qF "grep -m1 '^Reclaimed: ' \"\$RUN_OUT\"" \
  && printf '%s\n' "$notify_txt" | grep -qF "grep -m1 '^Memory (after): ' \"\$RUN_OUT\"" \
  && printf '%s\n' "$notify_txt" | grep -qF "grep -m1 '^Self-check: ' \"\$CHECK_OUT\"" \
  && printf '%s\n' "$notify_txt" | grep -qF '${REPORT_PATH:-' \
  && pass "the notification carries the Reclaimed, RAM and Self-check lines and the report path" \
  || fail "the notification carries the Reclaimed, RAM and Self-check lines and the report path"
: > "$OUT"; grep -nE '^[^#]*(mail-report|MAIL_REPORT)' "$CLEANUP" > "$OUT"
[ -s "$OUT" ] && fail "no mail sender is called" || pass "no mail sender is called"
# notify-local passes title and message as osascript arguments, never as source.
NO_OSA="$T/osa-stub"
printf '#!/bin/sh\nfor a in "$@"; do printf "%%s\\n" "$a"; done > "%s/osa.args"\n' "$T" > "$NO_OSA"; chmod +x "$NO_OSA"
NOTIFY_OSASCRIPT="$NO_OSA" "$BIN_DIR/notify-local" 'Title "q"' 'it said "hi" & left' ; rc=$?
[ "$rc" = 0 ] && [ "$(sed -n 7p "$T/osa.args")" = 'Title "q"' ] && [ "$(sed -n 8p "$T/osa.args")" = 'it said "hi" & left' ] \
  && ! sed -n 1,6p "$T/osa.args" | grep -q 'hi' \
  && pass "notify-local passes title and message as arguments, quotes intact" \
  || fail "notify-local argument passing: $(tr '\n' '|' < "$T/osa.args")"
"$BIN_DIR/notify-local" only-one > "$OUT" 2>&1; rc=$?
[ "$rc" = 2 ] && grep -q '^usage:' "$OUT" && pass "notify-local with one argument: usage, exit 2" || fail "notify-local usage (rc=$rc)"
NOTIFY_OSASCRIPT=/nonexistent "$BIN_DIR/notify-local" t m; rc=$?
[ "$rc" = 0 ] && pass "notify-local without osascript exits 0 (never fails a caller)" || fail "notify-local no osascript rc=$rc"

# ── 5b. rcdev — the always-on Remote Control agent ───────────────────────────
# Never installs or starts anything: `run` is exercised only with RCDEV_DRY_RUN,
# which prints the resolved command and exits. The plist is checked as data.
header "rcdev + its launchd plists (dry-run only)"

RCDEV="$BIN_DIR/rcdev"
RCDEV_PLIST="$(dirname "$BIN_DIR")/macos/com.pieterdejong.rcdev.plist"
RCDEV_PROJ_PLIST="$(dirname "$BIN_DIR")/macos/com.pieterdejong.rcdev-projects.plist"

[ -x "$RCDEV" ] && pass "bin/rcdev is executable" || fail "bin/rcdev is executable"

: > "$OUT"
"$RCDEV" --help > "$OUT" 2>&1 && grep -q 'rcdev install' "$OUT" \
  && pass "rcdev --help prints usage" || fail "rcdev --help prints usage"

: > "$OUT"
"$RCDEV" no-such-command > "$OUT" 2>&1
[ $? = 2 ] && pass "rcdev rejects an unknown command (exit 2)" || fail "rcdev rejects an unknown command (exit 2)"

: > "$OUT"
"$RCDEV" status no-such-server > "$OUT" 2>&1; rc=$?
[ "$rc" != 0 ] && grep -q "unknown server 'no-such-server'" "$OUT" \
  && pass "rcdev rejects an unknown server name" || fail "rcdev rejects an unknown server name (rc=$rc)"

: > "$OUT"
"$RCDEV" status dev projects > "$OUT" 2>&1; rc=$?
[ "$rc" != 0 ] && grep -q 'one server name at most' "$OUT" \
  && pass "rcdev rejects more than one server name" || fail "rcdev rejects more than one server name (rc=$rc)"

: > "$OUT"
if command -v claude >/dev/null 2>&1 || [ -x "$HOME/.local/bin/claude" ]; then
  RCDEV_DRY_RUN=1 RCDEV_ROOT=/nonexistent/root "$RCDEV" run > "$OUT" 2>&1
  grep -q '^cwd: /nonexistent/root$' "$OUT" && grep -q 'remote-control --name dev --spawn same-dir' "$OUT" \
    && pass "rcdev run (dry) resolves claude and roots the server at RCDEV_ROOT" \
    || fail "rcdev run (dry) resolves claude and roots the server at RCDEV_ROOT"
else
  skip "rcdev run (dry): claude is not installed here (CI)"
fi

if command -v plutil >/dev/null 2>&1; then
  : > "$OUT"
  for pl in "$RCDEV_PLIST:com.pieterdejong.rcdev:dev" "$RCDEV_PROJ_PLIST:com.pieterdejong.rcdev-projects:projects"; do
    f="${pl%%:*}"; rest="${pl#*:}"; label="${rest%%:*}"; name="${rest#*:}"
    : > "$OUT"
    plutil -lint "$f" > "$OUT" 2>&1 && pass "$name plist passes plutil -lint" || fail "$name plist passes plutil -lint"
    for kv in "Label:$label" "RunAtLoad:true" "KeepAlive:true"; do
      : > "$OUT"
      v="$(plutil -extract "${kv%%:*}" raw -o - "$f" 2>"$OUT")"
      [ "$v" = "${kv#*:}" ] && pass "$name plist ${kv%%:*} = ${kv#*:}" || fail "$name plist ${kv%%:*} = ${kv#*:} (got '$v')"
    done
    : > "$OUT"
    plutil -extract ProgramArguments.2 raw -o - "$f" 2>"$OUT" | grep -q "/dev/dotfiles/bin/rcdev\" run $name\$" \
      && pass "$name plist executes bin/rcdev run $name" || fail "$name plist executes bin/rcdev run $name"
  done
else
  skip "rcdev plist checks: plutil is macOS-only"
fi

# ── 5b'. twitterfollowers plist — checked as data, never loaded (D53) ────────
# The job itself is tested in the twittertools repo (`./test.sh followers`).
header "twitterfollowers launchd plist (data only)"
TF_PLIST="$(dirname "$BIN_DIR")/macos/com.pieterdejong.twitterfollowers.plist"
if command -v plutil >/dev/null 2>&1; then
  : > "$OUT"
  plutil -lint "$TF_PLIST" > "$OUT" 2>&1 && pass "twitterfollowers plist passes plutil -lint" \
    || fail "twitterfollowers plist passes plutil -lint"
  for kv in "Label:com.pieterdejong.twitterfollowers" "RunAtLoad:false" \
            "StartCalendarInterval.Weekday:1" "StartCalendarInterval.Hour:9" \
            "StartCalendarInterval.Minute:0"; do
    : > "$OUT"
    v="$(plutil -extract "${kv%%:*}" raw -o - "$TF_PLIST" 2>"$OUT")"
    [ "$v" = "${kv#*:}" ] && pass "twitterfollowers plist ${kv%%:*} = ${kv#*:}" \
      || fail "twitterfollowers plist ${kv%%:*} = ${kv#*:} (got '$v')"
  done
  : > "$OUT"
  plutil -extract ProgramArguments.2 raw -o - "$TF_PLIST" 2>"$OUT" \
    | grep -q 'exec "$HOME/dev/projects/twittertools/scripts/weekly_followers.sh"' \
    && pass "twitterfollowers plist execs scripts/weekly_followers.sh via \$HOME" \
    || fail "twitterfollowers plist execs scripts/weekly_followers.sh via \$HOME"
  grep -q '/Users/' "$TF_PLIST" && fail "twitterfollowers plist publishes an absolute home path" \
    || pass "twitterfollowers plist has no absolute home path"
else
  skip "twitterfollowers plist checks: plutil is macOS-only"
fi

# ── 5c. rcdev lifecycle — against a stub launchctl and a fake HOME ──────────
# install / status / restart / uninstall / run, exercised for real but with
# `launchctl` replaced by a stub that records its calls and keeps "loaded" state
# in a file, and HOME pointing at a temp dir. The real launchd is never touched;
# the stub `claude` in the fake HOME stands in for the server.
header "rcdev lifecycle (stub launchctl, fake HOME)"

FH="$T/rcdev-home"; STUB="$T/rcdev-stub"
mkdir -p "$FH/.local/bin" "$STUB"
CALLS="$T/launchctl.calls"; LOADED="$T/launchctl.loaded"; : > "$CALLS"; mkdir -p "$LOADED"
sleep 300 & RC_PID=$!
# Loaded state is one file per label under $LOADED. bootstrap names the plist path,
# the others name gui/<uid>/<label>; the label is the basename either way.
cat > "$STUB/launchctl" <<STUBEOF
#!/usr/bin/env bash
echo "\$*" >> "$CALLS"
eval "label=\\\${\$#}"; label="\$(basename "\$label" .plist)"
case "\$1" in
  print)     [ -f "$LOADED/\$label" ] || exit 113; echo "	pid = $RC_PID" ;;
  bootstrap) touch "$LOADED/\$label" ;;
  bootout)   rm -f "$LOADED/\$label" ;;
  kickstart) [ -f "$LOADED/\$label" ] || exit 113 ;;
esac
STUBEOF
cat > "$FH/.local/bin/claude" <<'STUBEOF'
#!/usr/bin/env bash
echo "stub-claude cwd=$(pwd) args=$*"
STUBEOF
chmod +x "$STUB/launchctl" "$FH/.local/bin/claude"

rcd() { : > "$OUT"; HOME="$FH" PATH="$STUB:$PATH" RCDEV_SETTLE=0 "$RCDEV" "$@" > "$OUT" 2>&1; }
LIVE="$FH/Library/LaunchAgents/com.pieterdejong.rcdev.plist"
LIVE_PROJ="$FH/Library/LaunchAgents/com.pieterdejong.rcdev-projects.plist"
UIDD="gui/$(id -u)"

rcd status; rc=$?
[ "$rc" = 1 ] && grep -q 'down  dev' "$OUT" && grep -q 'down  projects' "$OUT" \
  && pass "status before install: both down, exit 1" || fail "status before install: both down, exit 1 (rc=$rc)"

rcd restart; rc=$?
[ "$rc" != 0 ] && pass "restart refuses when not loaded" || fail "restart refuses when not loaded"

if command -v plutil >/dev/null 2>&1; then
  : > "$CALLS"
  rcd install; rc=$?
  [ "$rc" = 0 ] && pass "install exits 0" || fail "install exits 0 (rc=$rc)"
  cmp -s "$LIVE" "$RCDEV_PLIST" && pass "install copies the repo plist verbatim into LaunchAgents" \
                                || fail "install copies the repo plist verbatim into LaunchAgents"
  grep -qx "bootstrap $UIDD $LIVE" "$CALLS" && pass "install bootstraps into the gui domain" \
                                           || fail "install bootstraps into the gui domain"
  grep -q "up    dev (pid $RC_PID" "$OUT" && pass "install reports the running pid" || fail "install reports the running pid"
  cmp -s "$LIVE_PROJ" "$RCDEV_PROJ_PLIST" && grep -qx "bootstrap $UIDD $LIVE_PROJ" "$CALLS" \
    && grep -q "up    projects (pid $RC_PID" "$OUT" \
    && pass "install with no name also installs and starts projects" \
    || fail "install with no name also installs and starts projects"

  : > "$CALLS"
  rcd install
  [ "$(sed -n 2p "$CALLS")" = "bootout $UIDD/com.pieterdejong.rcdev" ] && grep -q '^bootstrap' "$CALLS" \
    && pass "re-install boots out the loaded agent first (idempotent)" \
    || fail "re-install boots out the loaded agent first (idempotent)"

  rcd status; rc=$?
  [ "$rc" = 0 ] && grep -q "pid $RC_PID" "$OUT" && pass "status when loaded: up, exit 0" || fail "status when loaded: up, exit 0"

  : > "$CALLS"
  rcd restart
  grep -qx "kickstart -k $UIDD/com.pieterdejong.rcdev" "$CALLS" \
    && grep -qx "kickstart -k $UIDD/com.pieterdejong.rcdev-projects" "$CALLS" \
    && pass "restart kickstarts both with -k" || fail "restart kickstarts both with -k"

  # A name scopes the command to that one server.
  : > "$CALLS"
  rcd uninstall projects
  [ ! -e "$LIVE_PROJ" ] && [ ! -e "$LOADED/com.pieterdejong.rcdev-projects" ] \
    && [ -e "$LIVE" ] && [ -e "$LOADED/com.pieterdejong.rcdev" ] \
    && pass "uninstall projects leaves dev installed" || fail "uninstall projects leaves dev installed"
  rcd status; rc=$?
  [ "$rc" = 1 ] && grep -q 'up    dev' "$OUT" && grep -q 'down  projects' "$OUT" \
    && pass "status with one down: reports each, exit 1" || fail "status with one down: reports each, exit 1 (rc=$rc)"
  rcd status dev; rc=$?
  [ "$rc" = 0 ] && ! grep -q projects "$OUT" && pass "status dev reports only dev" || fail "status dev reports only dev (rc=$rc)"
  : > "$CALLS"
  rcd install projects
  grep -q "bootstrap $UIDD $LIVE_PROJ" "$CALLS" && ! grep -q "rcdev.plist" "$CALLS" \
    && pass "install projects touches only projects" || fail "install projects touches only projects"

  : > "$CALLS"
  rcd uninstall
  grep -q '^bootout' "$CALLS" && [ ! -e "$LIVE" ] && [ ! -e "$LIVE_PROJ" ] && [ -z "$(ls "$LOADED")" ] \
    && pass "uninstall boots out and removes both plists" || fail "uninstall boots out and removes both plists"
else
  skip "rcdev install/uninstall: plutil is macOS-only"
fi

# run under launchd conditions: stdout not a terminal, real exec of (stub) claude.
mkdir -p "$FH/dev" "$FH/Library/Logs/claude-remote-control"
LOGF="$FH/Library/Logs/claude-remote-control/dev.log"
head -c 5000001 /dev/zero > "$LOGF"
rcd run < /dev/null; cp "$OUT" "$T/run.stdout"
FH_DEV="$(cd "$FH/dev" && pwd)"   # normalised: TMPDIR may end in '/', leaving '//' in $FH
[ ! -s "$T/run.stdout" ] && pass "run writes nothing to stdout under launchd" || fail "run writes nothing to stdout under launchd"
[ -s "$LOGF.1" ] && [ "$(wc -c < "$LOGF")" -lt 1000 ] \
  && pass "run rotates a log over 5 MB to dev.log.1" || fail "run rotates a log over 5 MB to dev.log.1"
grep -q "stub-claude cwd=$FH_DEV args=remote-control --name dev --spawn same-dir --no-create-session-in-dir" "$LOGF" \
  && pass "run execs claude remote-control from ~/dev, logging to dev.log" \
  || { cp "$LOGF" "$OUT"; fail "run execs claude remote-control from ~/dev, logging to dev.log"; }

rcd run < /dev/null
[ "$(grep -c '^--- rcdev run' "$LOGF")" = 2 ] && pass "a second run appends (no rotation under 5 MB)" \
                                              || fail "a second run appends (no rotation under 5 MB)"

: > "$OUT"
HOME="$FH" PATH="$STUB:$PATH" RCDEV_ROOT="$FH/missing" "$RCDEV" run < /dev/null > "$OUT" 2>&1; rc=$?
[ "$rc" != 0 ] && grep -q 'no such directory' "$LOGF" && pass "run fails loudly when the root dir is missing" \
                                                       || fail "run fails loudly when the root dir is missing"

mkdir -p "$FH/dev/projects"
rcd run projects < /dev/null
PLOG="$FH/Library/Logs/claude-remote-control/projects.log"
grep -q "stub-claude cwd=$FH_DEV/projects args=remote-control --name projects --spawn same-dir --no-create-session-in-dir" "$PLOG" \
  && pass "run projects execs from ~/dev/projects, logging to projects.log" \
  || { cp "$PLOG" "$OUT" 2>/dev/null; fail "run projects execs from ~/dev/projects, logging to projects.log"; }

kill "$RC_PID" 2>/dev/null

# ── 6. Nothing here leaks personal data into a public repo ───────────────────
# bin/ is published. These are the two findings that motivated the move; assert
# they cannot silently return.
header "vercel-project (stub vercel, throwaway repos; no network)"

VP="$BIN_DIR/vercel-project"
VSTUB="$T/vercel-stub"; VCALLS="$T/vercel.calls"; mkdir -p "$VSTUB"
# The stub answers GETs from canned JSON and logs every call, so a test can assert
# that a dry run or a refusal never wrote anything.
cat > "$VSTUB/vercel" <<STUBEOF
#!/usr/bin/env bash
echo "\$*" >> "$VCALLS"
case "\$*" in
  "api /v9/projects/"*" --raw") cat "$T/vp-project.json" ;;
  "api /v2/projects/"*"/checks --raw") cat "$T/vp-checks.json" ;;
  # What CLI 62's link does besides linking: a token file and two .gitignore lines.
  "link "*) echo 'VERCEL_OIDC_TOKEN="stub"' >> .env.local; printf '.vercel\n.env*\n' >> .gitignore ;;
esac
exit 0
STUBEOF
chmod +x "$VSTUB/vercel"
vp_repo() {  # vp_repo <dir> <owner>: a git repo with origin at github.com/<owner>/cnc-web
  mkdir -p "$1" && git -C "$1" init -q && git -C "$1" remote add origin "git@github.com:$2/cnc-web.git"
  printf '.env\n.env.*\n!.env.example\n.vercel\n' > "$1/.gitignore"
  git -C "$1" add .gitignore   # staged is enough: init compares and restores against the index
}
vp() { : > "$OUT"; ( cd "$VDIR" && PATH="$VSTUB:$PATH" "$VP" "$@" ) > "$OUT" 2>&1; }
cat > "$T/vp-project.json" <<'EOF'
{"id":"prj_1","link":{"type":"github","org":"pieteradejong","repo":"cnc-web","productionBranch":"main"},
 "gitProviderOptions":{"createDeployments":"enabled"},"ssoProtection":{"deploymentType":"all_except_custom_domains"},
 "targets":{"production":{"alias":["cnc-web.vercel.app"]}}}
EOF
cp "$T/vp-project.json" "$T/vp-ok-project.json"
cat > "$T/vp-checks.json" <<'EOF'
{"checks":[{"targets":["production"],"source":{"externalCheckName":"tests"}},
 {"targets":["production"],"source":{"externalCheckName":"security / gitleaks"}},
 {"targets":["production"],"source":{"externalCheckName":"security / gate"}}]}
EOF
cp "$T/vp-checks.json" "$T/vp-ok-checks.json"

/bin/bash -n "$VP" && pass "vercel-project parses under /bin/bash (3.2)" || fail "vercel-project parses under /bin/bash (3.2)"
: > "$OUT"; "$VP" -h > "$OUT" 2>&1; rc=$?
[ "$rc" = 0 ] && grep -q 'vercel-project check' "$OUT" && pass "-h prints the header, exit 0" || fail "-h prints the header, exit 0 (rc=$rc)"
: > "$OUT"; "$VP" > "$OUT" 2>&1; rc=$?
[ "$rc" = 2 ] && pass "no command: exit 2" || fail "no command: exit 2 (rc=$rc)"
: > "$OUT"; "$VP" deploy > "$OUT" 2>&1; rc=$?
[ "$rc" = 2 ] && pass "unknown command: exit 2" || fail "unknown command: exit 2 (rc=$rc)"

VDIR="$T/vp-foreign"; vp_repo "$VDIR" someone-else; : > "$VCALLS"
vp check; rc=$?
[ "$rc" = 2 ] && grep -q 'never reshaped' "$OUT" && [ ! -s "$VCALLS" ] \
  && pass "refuses a repo owned by someone else, before any vercel call" || fail "refuses a repo owned by someone else (rc=$rc)"

VDIR="$T/vp-own"; vp_repo "$VDIR" pieteradejong
vp check; rc=$?
[ "$rc" = 0 ] && grep -q 'production: https://cnc-web.vercel.app' "$OUT" \
  && pass "check: compliant project, exit 0" || fail "check: compliant project, exit 0 (rc=$rc)"

jq '.targets.production.alias = ["cnc-web-team-projects.vercel.app","cnc-web.vercel.app"]' "$T/vp-ok-project.json" > "$T/vp-project.json"
vp check; rc=$?
[ "$rc" = 0 ] && grep -q 'production: https://cnc-web.vercel.app$' "$OUT" \
  && pass "check: the public <name>.vercel.app wins over a team-scoped alias listed first" \
  || fail "check: alias order (rc=$rc): $(grep production: "$OUT")"
jq '.targets.production.alias = ["cnc-web-team-projects.vercel.app","shop.example.org"]' "$T/vp-ok-project.json" > "$T/vp-project.json"
vp check
grep -q 'production: https://shop.example.org$' "$OUT" \
  && pass "check: with no <name>.vercel.app, an alias that is not *-projects.vercel.app is named" \
  || fail "check: non-team alias: $(grep production: "$OUT")"
jq '.targets.production.alias = ["cnc-web-team-projects.vercel.app","cnc-web-git-main-team-projects.vercel.app"]' "$T/vp-ok-project.json" > "$T/vp-project.json"
vp check
grep -q 'production: https://cnc-web.vercel.app$' "$OUT" \
  && pass "check: newest production build held (only team-scoped aliases): still the public <name>.vercel.app" \
  || fail "check: held build's aliases: $(grep production: "$OUT")"
jq 'del(.targets)' "$T/vp-ok-project.json" > "$T/vp-project.json"
vp check; rc=$?
[ "$rc" = 0 ] && grep -q 'production: https://cnc-web.vercel.app (no production deployment yet)' "$OUT" \
  && pass "check: a project never deployed to production still names its production URL (<name>.vercel.app)" \
  || fail "check: no production alias yet (rc=$rc): $(grep production: "$OUT")"
cp "$T/vp-ok-project.json" "$T/vp-project.json"

sed 's/"createDeployments":"enabled"/"createDeployments":"disabled"/' "$T/vp-project.json" > "$T/vp-p2" && mv "$T/vp-p2" "$T/vp-project.json"
vp check; rc=$?
[ "$rc" = 1 ] && grep -q '✗ gitProviderOptions.createDeployments' "$OUT" \
  && pass "check: GitHub deployments disabled is drift, exit 1" || fail "check: deployments disabled is drift (rc=$rc)"

printf '{"checks":[]}\n' > "$T/vp-checks.json"; : > "$VCALLS"
vp init --dry-run; rc=$?
[ "$rc" = 0 ] && grep -q "would add deployment check 'security / gate'" "$OUT" \
  && ! grep -qE -- '-X (PATCH|POST)|project create|git connect|^link' "$VCALLS" \
  && pass "init --dry-run reports and writes nothing" || fail "init --dry-run reports and writes nothing (rc=$rc)"

# --protect all: production behind the login too (a site that must not be public yet).
vp init --dry-run --protect all; rc=$?
[ "$rc" = 0 ] && grep -q '"deploymentType":"all"}' "$OUT" \
  && pass "init --protect all asks for every deployment to be protected" || fail "init --protect all (rc=$rc)"
vp check --protect all; rc=$?
[ "$rc" = 1 ] && grep -q "✗ ssoProtection is 'all_except_custom_domains', want all" "$OUT" \
  && pass "check --protect all: Standard Protection is drift" || fail "check --protect all: Standard is drift (rc=$rc)"
: > "$VCALLS"; vp check --protect public; rc=$?
[ "$rc" = 2 ] && grep -q 'standard or all' "$OUT" && [ ! -s "$VCALLS" ] \
  && pass "an unknown --protect value is refused before any vercel call" || fail "unknown --protect value (rc=$rc)"

mkdir -p "$VDIR/.vercel" && printf '{"projectId":"prj_1","projectName":"cnc-web-padj"}\n' > "$VDIR/.vercel/project.json"
: > "$VCALLS"; vp check
grep -q 'api /v9/projects/cnc-web-padj ' "$VCALLS" && grep -q 'check: cnc-web-padj' "$OUT" \
  && pass "the linked project name in .vercel/ wins over the repo name" || fail "the linked project name in .vercel/ wins over the repo name"
rm -rf "$VDIR/.vercel"

# A name nobody of ours holds, whose <name>.vercel.app answers: someone else's site.
# The stub curl plays that site; the project lookup returns nothing.
printf '#!/usr/bin/env bash\necho 200\n' > "$VSTUB/curl"; chmod +x "$VSTUB/curl"
printf '{"error":{"code":"not_found"}}\n' > "$T/vp-project.json"; : > "$VCALLS"
vp init --dry-run; rc=$?
[ "$rc" = 2 ] && grep -q 'answers (200) and is not one of your projects' "$OUT" && ! grep -q 'project create' "$VCALLS" \
  && pass "init refuses a name whose .vercel.app belongs to someone else" || fail "init refuses a taken .vercel.app name (rc=$rc)"
printf '#!/usr/bin/env bash\necho 404\n' > "$VSTUB/curl"
vp init --dry-run; rc=$?
[ "$rc" = 0 ] && grep -q 'would run: vercel project create cnc-web' "$OUT" \
  && pass "init --dry-run would create a project whose name is free" || fail "init would create a free name (rc=$rc)"
rm -f "$VSTUB/curl"

# A real init against the stub: link's side effects are undone. The stub's POSTs store
# nothing, so the closing check reads the full set of checks again.
cp "$T/vp-ok-project.json" "$T/vp-project.json"; cp "$T/vp-ok-checks.json" "$T/vp-checks.json"
vp init; rc=$?
[ "$rc" = 0 ] && [ ! -e "$VDIR/.env.local" ] && git -C "$VDIR" diff --quiet -- .gitignore \
  && grep -q 'restored .gitignore' "$OUT" && grep -q 'removed the .env.local token file' "$OUT" \
  && pass "init undoes vercel link's token file and .gitignore lines" || fail "init undoes vercel link's side effects (rc=$rc)"
echo 'KEEP=1' > "$VDIR/.env.local"
vp init >/dev/null 2>&1
grep -q 'KEEP=1' "$VDIR/.env.local" 2>/dev/null \
  && pass "init leaves a .env.local that existed before alone" || fail "init leaves an existing .env.local alone"
rm -f "$VDIR/.env.local"

# `.vercel/` (dir-only) counts as ignored before vercel link creates the directory.
cp "$VDIR/.gitignore" "$T/vp-gitignore.bak"; [ -d "$VDIR/.vercel" ] && mv "$VDIR/.vercel" "$T/vp-dotvercel.bak"
printf '.vercel/\n.env\n.env.*\n' > "$VDIR/.gitignore"
vp init --dry-run; rc=$?
! grep -q 'not gitignored' "$OUT" && pass "init accepts .vercel/ in .gitignore before .vercel exists" || fail "init accepts .vercel/ before .vercel exists (rc=$rc)"
cp "$T/vp-gitignore.bak" "$VDIR/.gitignore"; [ -d "$T/vp-dotvercel.bak" ] && mv "$T/vp-dotvercel.bak" "$VDIR/.vercel"

rm -f "$VDIR/.gitignore"
vp init --dry-run; rc=$?
[ "$rc" = 2 ] && grep -q 'not gitignored' "$OUT" && pass "init refuses when .vercel/ is not gitignored" || fail "init refuses when .vercel/ is not gitignored (rc=$rc)"

header "deploy (stub gh, vercel, curl, git push; throwaway repos; no network)"

# Every outside effect is a stub that logs its argv to $DCALLS, so each test can
# assert what ran and, as important, what did not: no push after a refusal, no
# gh repo create --public, no padj rebuild after a red check. Real git runs for
# everything but push and fetch, against real throwaway repos.
DP="$BIN_DIR/deploy"
DSTUB="$T/dp-stub"; DCALLS="$T/dp.calls"; mkdir -p "$DSTUB" "$T/dp-audit"
REAL_GIT="$(command -v git)"
cat > "$DSTUB/git" <<STUBEOF
#!/usr/bin/env bash
case "\$1" in push|fetch) echo "git \$*" >> "$DCALLS"; exit 0 ;; esac
exec "$REAL_GIT" "\$@"
STUBEOF
# gh: canned JSON by API path, with --jq applied by the real jq, as gh does.
cat > "$DSTUB/gh" <<STUBEOF
#!/usr/bin/env bash
echo "gh \$*" >> "$DCALLS"
jqx=""; n=0
while [ \$# -gt 0 ]; do
  case "\$1" in --jq) jqx="\$2"; shift 2 ;; *) n=\$((n + 1)); eval "a\$n=\\"\\\$1\\""; shift ;; esac
done
out() { if [ -n "\$jqx" ]; then jq -r "\$jqx" "\$1"; else cat "\$1"; fi; }
case "\$a1 \$a2" in
  "repo view") printf '{"visibility":"%s"}\n' "\$(cat "$T/dp-vis")" > "$T/dp-vis.json"; out "$T/dp-vis.json" ;;
  "repo create") "$REAL_GIT" remote add origin "git@github.com:\$a3.git" ;;
  "workflow run") exit 0 ;;
  "api "*)
    p="\$a2"; who=proj; case "\$p" in *astropieter*) who=padj ;; esac
    case "\$p" in
      *"/check-runs"*) out "$T/dp-runs.json" ;;
      *"/statuses"*) out "$T/dp-\$who-statuses.json" ;;
      *"/deployments?"*) out "$T/dp-\$who-deps.json" ;;
      *) exit 1 ;;
    esac ;;
esac
STUBEOF
# curl: the project's production page, padj's home page, padj's project page.
cat > "$DSTUB/curl" <<STUBEOF
#!/usr/bin/env bash
for u in "\$@"; do :; done
echo "curl \$u" >> "$DCALLS"
case "\$u" in
  https://padj.test/projects/*) cat "$T/dp-padj-page.html" ;;
  https://padj.test*) cat "$T/dp-padj.html" ;;
  *) cat "$T/dp-prod.html" ;;
esac
STUBEOF
printf '#!/usr/bin/env bash\necho "vercel $*" >> "%s"\n' "$DCALLS" > "$DSTUB/vercel"
printf '#!/usr/bin/env bash\necho "sweep $*" >> "%s"\nexit "$(cat "%s")"\n' "$DCALLS" "$T/dp-sweep-rc" > "$DSTUB/sweep"
printf '#!/usr/bin/env bash\necho "preflight $*" >> "%s"\nprintf "VERDICT REPO\\n%%s   .\\n" "$(cat "%s")"\n' "$DCALLS" "$T/dp-verdict" > "$DSTUB/preflight"
cat > "$DSTUB/vercel-project" <<STUBEOF
#!/usr/bin/env bash
echo "vercel-project \$*" >> "$DCALLS"
case "\$*" in
  check) echo "vercel-project check: demo"; echo "  production: https://demo.vercel.app"; exit "\$(cat "$T/dp-vp-rc")" ;;
  "init --dry-run") echo "  would add deployment check 'tests'" ;;
  init) echo 0 > "$T/dp-vp-rc" ;;
esac
STUBEOF
chmod +x "$DSTUB"/*
printf '# test\nskip:secretrepo:do-not-touch\nfork:upstream:someone else'"'"'s code\n' > "$T/dp-skip.conf"

# Fixture commits go through this machine's real gate (hooks are hook.* config,
# nothing here turns them off), so the fixtures are real-shaped: pinned
# workflows, a noreply author. test.sh reads its exit code from outside the
# repo, so a red test.sh needs no commit the gate would refuse.
fx_git() { git -C "$1" -c commit.gpgsign=false -c user.name=t -c user.email=t@users.noreply.github.com "${@:2}" >/dev/null 2>&1; }
echo 0 > "$T/dp-test-rc"
# dp_repo <dir> [owner]: a ready repo with two commits, origin/main at the first
# (one commit to push). Owner "" means no origin at all.
dp_repo() {
  local d="$1" owner="${2-pieteradejong}"
  rm -rf "$d"; mkdir -p "$d/.github/workflows" && git -C "$d" init -q -b main
  printf 'name: security\non: [push, pull_request]\npermissions:\n  contents: read\njobs:\n  security:\n    uses: pieteradejong/dotfiles/.github/workflows/security-reusable.yml@main\n' > "$d/.github/workflows/security.yml"
  printf 'name: ci\non: [push, deployment_status]\npermissions:\n  contents: read\njobs:\n  tests:\n    runs-on: ubuntu-latest\n    steps:\n      - run: ./test.sh\n  live:\n    uses: pieteradejong/dotfiles/.github/workflows/vercel-live-reusable.yml@main\n    with:\n      site_url: https://demo.vercel.app\n' > "$d/.github/workflows/ci.yml"
  printf '#!/usr/bin/env bash\nexit "$(cat "%s")"\n' "$T/dp-test-rc" > "$d/test.sh"; chmod +x "$d/test.sh"
  printf -- '---\ntitle: "Demo"\npublic: true\n---\nBody.\n' > "$d/portfolio.md"
  fx_git "$d" add -A && fx_git "$d" commit -qm one
  echo change > "$d/app.txt"; fx_git "$d" add -A && fx_git "$d" commit -qm two
  [ -n "$owner" ] && git -C "$d" remote add origin "git@github.com:$owner/$(basename "$d").git"
  [ -n "$owner" ] && git -C "$d" update-ref refs/remotes/origin/main "$(git -C "$d" rev-parse HEAD~1)"
  return 0
}
# dp_reset: every stub back to "all green": public repo, sweep and preflight OK,
# Vercel configured, checks passing (with the duplicate skipped run GitHub makes),
# production serving HEAD, padj serving an older build and then the new SHA.
dp_reset() {
  local head; head="$(git -C "$DDIR" rev-parse HEAD)"
  echo PUBLIC > "$T/dp-vis"; echo 0 > "$T/dp-sweep-rc"; echo READY > "$T/dp-verdict"; echo 0 > "$T/dp-vp-rc"
  printf '{"check_runs":[{"name":"tests","status":"completed","conclusion":"skipped"},{"name":"tests","status":"completed","conclusion":"success"},{"name":"security / gitleaks","status":"completed","conclusion":"success"},{"name":"security / gate","status":"completed","conclusion":"success"},{"name":"live / live","status":"completed","conclusion":"success"}]}\n' > "$T/dp-runs.json"
  printf '<meta name="build-commit" content="%s">\n' "$head" > "$T/dp-prod.html"
  printf '[{"id":5,"sha":"%s","environment":"Production"}]\n' "$head" > "$T/dp-proj-deps.json"
  printf '[{"state":"failure","environment_url":"https://demo-abc-pieteradejongs-projects.vercel.app"}]\n' > "$T/dp-proj-statuses.json"
  printf '<meta name="build-commit" content="%s">\n' aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa > "$T/dp-padj.html"
  printf '[{"id":9,"sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","environment":"Production – padj"}]\n' > "$T/dp-padj-deps.json"
  printf '[{"state":"success","environment_url":"https://padj-old-pieteradejongs-projects.vercel.app"}]\n' > "$T/dp-padj-statuses.json"
  printf '<code data-astro-cid-x>%s</code>\n' "${head:0:7}" > "$T/dp-padj-page.html"
  printf '# audit\n\n## Since last run\n\nNew:\n\n- WARN: something new but not a FAIL\n\nResolved:\n\n- FAIL: an old one, fixed\n' > "$T/dp-audit/security-audit-2026-11-16.md"
}
dp() {
  : > "$DCALLS"; : > "$OUT"
  ( cd "$DDIR" && env PATH="$DSTUB:$PATH" DEPLOY_SKIPLIST="${DP_SKIP-$T/dp-skip.conf}" DEPLOY_SWEEP="$DSTUB/sweep" \
      DEPLOY_AUDIT_DIR="$T/dp-audit" DEPLOY_PREFLIGHT="$DSTUB/preflight" DEPLOY_VERCEL_PROJECT="$DSTUB/vercel-project" \
      DEPLOY_PADJ_URL=https://padj.test DEPLOY_WAIT_SECS="${DP_WAIT:-3}" DEPLOY_POLL_SECS=1 DEPLOY_TODAY="${DP_TODAY:-2026-11-19}" \
      "$DP" "$@" < /dev/null ) > "$OUT" 2>&1
}
called() { grep -qE "$1" "$DCALLS"; }
nothing_outward() { ! called '^git push|^gh repo create|^gh workflow run|^vercel redeploy|^vercel-project init$'; }

/bin/bash -n "$DP" && pass "deploy parses under /bin/bash (3.2)" || fail "deploy parses under /bin/bash (3.2)"
: > "$OUT"; "$DP" -h > "$OUT" 2>&1; rc=$?
[ "$rc" = 0 ] && grep -q 'deploy \[PATH\]' "$OUT" && grep -q 'never this script' "$OUT" \
  && pass "deploy -h prints the header, exit 0" || fail "deploy -h (rc=$rc)"
DDIR="$T/demo"; dp_repo "$DDIR"; dp_reset
dp --frobnicate; rc=$?
[ "$rc" = 2 ] && [ ! -s "$DCALLS" ] && pass "unknown option: exit 2, nothing called" || fail "unknown option (rc=$rc)"
dp --public; rc=$?
[ "$rc" = 2 ] && grep -q 'new repos start private' "$OUT" && [ ! -s "$DCALLS" ] \
  && pass "--public is refused: new repos start private" || fail "--public is refused (rc=$rc)"
DP_SKIP="$T/no-such-skiplist" dp --dry-run; rc=$?
[ "$rc" = 2 ] && grep -q 'skip list not found' "$OUT" && [ ! -s "$DCALLS" ] \
  && pass "missing skip list: exit 2 before any call (fails closed)" || fail "missing skip list fails closed (rc=$rc)"

# ── Refusals: each exits 1 with its reason and nothing outward runs ─────────
dp_refuses() { # <label> <expected text> [dp args...]
  local label="$1" want="$2"; shift 2
  dp "$@"; rc=$?
  if [ "$rc" = 1 ] && grep -q "$want" "$OUT" && nothing_outward && grep -q 'stopped; nothing was created, pushed or rebuilt' "$OUT"; then pass "refuses: $label"
  else fail "refuses: $label (rc=$rc, want '$want')"; fi
}
DDIR="$T/plain"; rm -rf "$DDIR"; mkdir -p "$DDIR"
dp_refuses "not a git repository" "not a git repository" --yes
for n in secretrepo upstream; do
  DDIR="$T/$n"; dp_repo "$DDIR"; dp_reset
  dp_refuses "'$n' is on the skip list" "is on the skip list" --yes
  called '^gh ' && fail "skip-listed '$n': gh was called before the refusal" || pass "skip-listed '$n': refused before any gh call"
done
DDIR="$T/demo"; dp_repo "$DDIR"; dp_reset
git -C "$DDIR" checkout -q -b feature
dp_refuses "not on main" "not main" --yes
git -C "$DDIR" checkout -q main
echo dirty >> "$DDIR/app.txt"
dp_refuses "uncommitted changes" "uncommitted changes" --yes
git -C "$DDIR" checkout -q -- app.txt
DDIR="$T/theirs"; dp_repo "$DDIR" someone-else; dp_reset
dp_refuses "origin owned by someone else" "owned by someone-else" --yes
DDIR="$T/demo"; dp_repo "$DDIR"; rm "$DDIR/.github/workflows/security.yml"; fx_git "$DDIR" commit -qam nosec; dp_reset
dp_refuses "no security.yml" "no .github/workflows/security.yml" --yes
dp_repo "$DDIR"; sed -i.bak 's/^  tests:/  unit:/' "$DDIR/.github/workflows/ci.yml"; rm "$DDIR/.github/workflows/ci.yml.bak"; fx_git "$DDIR" commit -qam notests; dp_reset
dp_refuses "no job named tests" "no workflow job named 'tests'" --yes
dp_repo "$DDIR"; dp_reset; echo 1 > "$T/dp-test-rc"
dp_refuses "a red ./test.sh" "./test.sh failed" --yes
echo 0 > "$T/dp-test-rc"
dp_repo "$DDIR"; dp_reset
echo 1 > "$T/dp-sweep-rc"
dp_refuses "sweep --check fails" "github-security-sweep.sh --check failed" --yes
called '^sweep --check --quiet' && pass "the sweep runs as --check --quiet (never --apply)" || fail "the sweep runs as --check --quiet"
dp_reset; DP_TODAY=2026-11-24 dp_refuses "the newest audit is 8 days old" "8 days old" --yes
DP_TODAY=2026-11-23 dp --dry-run; rc=$?
[ "$rc" = 0 ] && pass "an audit exactly 7 days old is accepted" || fail "an audit 7 days old is accepted (rc=$rc)"
printf 'New:\n\n- FAIL: pieteradejong/x: secret in history\n' > "$T/dp-audit/security-audit-2026-11-18.md"
dp_refuses "the newest audit has a new FAIL" "has new FAIL" --yes
rm "$T/dp-audit/security-audit-2026-11-18.md"
dp --dry-run; rc=$?
[ "$rc" = 0 ] && pass "a FAIL listed under Resolved: (not New:) does not block" || fail "a resolved FAIL does not block (rc=$rc)"
rm "$T/dp-audit"/*.md
dp_refuses "no audit report at all" "no security-audit report" --yes
dp_reset; echo FIX > "$T/dp-verdict"
dp_refuses "ship-preflight predicts a gate block" "ship-preflight: FIX" --yes
dp_reset; echo SKIP > "$T/dp-verdict"
dp_refuses "ship-preflight says SKIP" "ship-preflight: SKIP" --yes

# ── Vercel: drift needs --yes ───────────────────────────────────────────────
dp_reset; echo 1 > "$T/dp-vp-rc"
dp_refuses "Vercel drift without --yes" "rerun with --yes to run vercel-project init"
called '^vercel-project init --dry-run' && ! called '^vercel-project init$' \
  && pass "Vercel drift without --yes shows init --dry-run only" || fail "Vercel drift without --yes shows init --dry-run only"
dp_reset; echo 1 > "$T/dp-vp-rc"
dp --yes; rc=$?
[ "$rc" = 0 ] && called '^vercel-project init$' && [ "$(grep -nE '^vercel-project init$' "$DCALLS" | cut -d: -f1)" -lt "$(grep -n '^git push' "$DCALLS" | cut -d: -f1)" ] \
  && pass "Vercel drift with --yes: init runs, before the push" || fail "Vercel drift with --yes (rc=$rc)"

# ── Dry run and confirmation ────────────────────────────────────────────────
dp_reset; dp --dry-run; rc=$?
[ "$rc" = 0 ] && grep -q 'dry run, nothing changed' "$OUT" && grep -q '1 commit(s) to push' "$OUT" \
  && grep -q "rebuild https://padj.test" "$OUT" && nothing_outward \
  && pass "--dry-run prints the plan (1 to push, padj rebuild) and changes nothing" || fail "--dry-run plan (rc=$rc)"
dp; rc=$?
[ "$rc" = 1 ] && grep -q 'rerun with --yes' "$OUT" && nothing_outward \
  && pass "no --yes and no terminal: refused, nothing pushed" || fail "no --yes and no terminal (rc=$rc)"

# ── The full run ────────────────────────────────────────────────────────────
HEAD7="$(git -C "$DDIR" rev-parse --short=7 HEAD)"
dp_reset; dp --yes; rc=$?
lp() { grep -nE "$1" "$DCALLS" | head -1 | cut -d: -f1; }
if [ "$rc" = 0 ] && called '^git push origin main$' && called '^vercel redeploy https://padj-old-pieteradejongs-projects.vercel.app --target production$' \
  && [ "$(lp '^git push')" -lt "$(lp '^vercel redeploy')" ] && grep -q "padj.test/projects/demo/ shows $HEAD7" "$OUT" \
  && ! called '^gh workflow run'; then
  pass "full run: push, checks (a skipped duplicate run ignored), production serves HEAD, then padj rebuilt and shows $HEAD7"
else fail "full run (rc=$rc): $(tr '\n' '|' < "$DCALLS")"; fi
! grep -q -- '--no-verify' "$DCALLS" && ! called 'vercel promote' \
  && pass "full run: never --no-verify, never vercel promote" || fail "full run used --no-verify or vercel promote"

dp_repo "$DDIR"; printf -- '---\ntitle: "Demo 2"\npublic: true\n---\nNew body.\n' > "$DDIR/portfolio.md"; fx_git "$DDIR" commit -qam page; dp_reset
dp --yes; rc=$?
[ "$rc" = 0 ] && called '^gh workflow run sync-projects.yml -R pieteradejong/astropieter$' && ! called '^vercel redeploy' \
  && pass "portfolio.md changed: starts sync-projects (a PR), no padj rebuild" || fail "portfolio.md changed (rc=$rc)"
dp_repo "$DDIR"; dp_reset; echo PRIVATE > "$T/dp-vis"
dp --yes; rc=$?
[ "$rc" = 0 ] && called '^git push' && ! called '^vercel redeploy|^gh workflow run' && grep -q 'the repo is PRIVATE' "$OUT" \
  && pass "private repo: deployed, padj left alone" || fail "private repo (rc=$rc)"
dp_reset; dp --yes --no-padj; rc=$?
[ "$rc" = 0 ] && ! called '^vercel redeploy|^gh workflow run' && pass "--no-padj: deployed, padj left alone" || fail "--no-padj (rc=$rc)"
sed -i.bak 's/^public: true/public: false/' "$DDIR/portfolio.md"; rm "$DDIR/portfolio.md.bak"; fx_git "$DDIR" commit -qam unlist; dp_reset
dp --yes; rc=$?
[ "$rc" = 0 ] && ! called '^vercel redeploy|^gh workflow run' && grep -q 'no portfolio.md with public: true' "$OUT" \
  && pass "portfolio.md public: false: padj left alone" || fail "public: false (rc=$rc)"

# ── Already pushed ─────────────────────────────────────────────────────────
dp_repo "$DDIR"; git -C "$DDIR" update-ref refs/remotes/origin/main "$(git -C "$DDIR" rev-parse HEAD)"; dp_reset
dp --yes; rc=$?
[ "$rc" = 0 ] && ! called '^git push' && grep -q 'already pushed and live' "$OUT" && ! called 'demo-abc' \
  && pass "HEAD already pushed and live: no push, no project rebuild" || fail "already pushed and live (rc=$rc)"
printf '<meta name="build-commit" content="%s">\n' bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb > "$T/dp-prod.html"
DP_WAIT=2 dp --yes; rc=$?
called '^vercel redeploy https://demo-abc-pieteradejongs-projects.vercel.app --target production$' && ! called '^git push' \
  && pass "HEAD pushed but not live: its own deployment is rebuilt (vercel redeploy), not pushed again" || fail "pushed but not live (rc=$rc)"
printf '[]\n' > "$T/dp-proj-deps.json"
dp_refuses "HEAD pushed, not live, and no deployment to rebuild" "no Vercel production deployment to rebuild" --yes

# ── Waiting ────────────────────────────────────────────────────────────────
dp_repo "$DDIR"; dp_reset
sed -i.bak 's/"name":"security \/ gate","status":"completed","conclusion":"success"/"name":"security \/ gate","status":"completed","conclusion":"failure"/' "$T/dp-runs.json"; rm "$T/dp-runs.json.bak"
dp --yes; rc=$?
[ "$rc" = 1 ] && grep -q "check 'security / gate' failed" "$OUT" && ! called '^vercel redeploy' && grep -q 'stopped; .* was pushed to main$' "$OUT" \
  && pass "a red security / gate: exit 1, padj not rebuilt" || fail "red gate check (rc=$rc)"
dp_reset; printf '{"check_runs":[{"name":"tests","status":"in_progress","conclusion":null}]}\n' > "$T/dp-runs.json"
DP_WAIT=2 dp --yes; rc=$?
[ "$rc" = 1 ] && grep -q 'timed out after 2s' "$OUT" && ! called '^vercel redeploy' \
  && pass "checks still running at the deadline: timed out, exit 1" || fail "timeout (rc=$rc)"
dp_reset; printf '<meta name="build-commit" content="%s">\n' cccccccccccccccccccccccccccccccccccccccc > "$T/dp-prod.html"
DP_WAIT=2 dp --yes; rc=$?
[ "$rc" = 1 ] && grep -q 'serves cccccccccc' "$OUT" && ! called '^vercel redeploy' \
  && pass "production serving another commit (alias held): exit 1, padj not rebuilt" || fail "build-commit mismatch (rc=$rc)"
dp_reset; sed -i.bak 's/"name":"live \/ live","status":"completed","conclusion":"success"/"name":"live \/ live","status":"completed","conclusion":"failure"/' "$T/dp-runs.json"; rm "$T/dp-runs.json.bak"
dp --yes; rc=$?
[ "$rc" = 1 ] && grep -q 'the live check failed' "$OUT" && ! called '^vercel redeploy' \
  && pass "a red live check: exit 1, padj not rebuilt" || fail "red live check (rc=$rc)"
dp_reset; printf '<code>0000000</code>\n' > "$T/dp-padj-page.html"
DP_WAIT=2 dp --yes; rc=$?
[ "$rc" = 1 ] && grep -q "does not show $(git -C "$DDIR" rev-parse --short=7 HEAD)" "$OUT" \
  && grep -q 'stopped; .* was pushed to main, and padj was rebuilt' "$OUT" \
  && pass "padj rebuilt but the page never shows the SHA: exit 1, and the closing line says what already happened" || fail "padj page check (rc=$rc)"

# ── A new repo ─────────────────────────────────────────────────────────────
DDIR="$T/newproj"; dp_repo "$DDIR" ""; dp_reset
dp --dry-run; rc=$?
[ "$rc" = 0 ] && grep -q 'would create github.com/pieteradejong/newproj, PRIVATE' "$OUT" && nothing_outward \
  && pass "no origin, --dry-run: would create a PRIVATE repo, nothing created" || fail "new repo dry run (rc=$rc)"
dp_refuses "no origin without --yes" "needs vercel-project init"
printf '<meta name="build-commit" content="%s">\n' "$(git -C "$DDIR" rev-parse HEAD)" > "$T/dp-prod.html"
dp --yes; rc=$?
[ "$rc" = 0 ] && called '^gh repo create pieteradejong/newproj --private --source \. --remote origin$' && ! grep -q -- '--public' "$DCALLS" \
  && called '^vercel-project init$' && called '^git push -u origin main$' \
  && [ "$(lp '^gh repo create')" -lt "$(lp '^preflight')" ] && [ "$(lp '^preflight')" -lt "$(lp '^git push')" ] \
  && pass "no origin, --yes: gh repo create --private, preflight, vercel-project init, push -u" || fail "new repo (rc=$rc): $(tr '\n' '|' < "$DCALLS")"

# ── Static: what the script must never contain ─────────────────────────────
code="$(grep -vE '^[[:space:]]*#' "$DP")"
! printf '%s\n' "$code" | grep -qE 'git [^"]*--no-verify|vercel promote|repo create[^"]*--public' \
  && pass "deploy never runs --no-verify, vercel promote or repo create --public" || fail "deploy contains a forbidden command"
! printf '%s\n' "$code" | grep -qE '(cat|source|\.|<) +[^ ]*\.env' \
  && pass "deploy never reads a .env file" || fail "deploy reads a .env file"
! printf '%s\n' "$code" | grep -qE -- '--token|GH_TOKEN|VERCEL_TOKEN' \
  && pass "deploy passes no token: gh and vercel use their own logins" || fail "deploy handles a token"

header "media-backup (stub media repo and caffeinate; nothing uploaded)"

MB="$BIN_DIR/media-backup"
MREPO="$T/media-repo"; MCALLS="$T/media-calls"; MLOGS="$T/media-logs"; MSTUB="$T/media-stubbin"
mkdir -p "$MREPO" "$MSTUB"
for s in backup-convos-to-s3.sh backup-media-to-s3.sh; do
  cat > "$MREPO/$s" <<EOF
#!/usr/bin/env bash
echo "$s \$*" >> "$MCALLS"
case "$s" in backup-convos*) exit "\${FAKE_RC_CONVOS:-0}" ;; *) exit "\${FAKE_RC_MEDIA:-0}" ;; esac
EOF
  chmod +x "$MREPO/$s"
done
cat > "$MSTUB/caffeinate" <<EOF
#!/usr/bin/env bash
echo "caffeinate \$1" >> "$MCALLS"; shift; exec "\$@"
EOF
chmod +x "$MSTUB/caffeinate"
mb() { : > "$MCALLS"; env PATH="$MSTUB:$PATH" MEDIA_REPO="$MREPO" LOG_DIR="$MLOGS" "$@" "$MB" ${MB_ARGS:-} > "$OUT" 2>&1; }

MB_ARGS=--help mb env; rc=$?
[ "$rc" = 0 ] && grep -q 'nothing local or in S3 is ever deleted' "$OUT" && pass "--help shows usage and the no-delete rule" || fail "--help (rc=$rc)"
MB_ARGS=--delete mb env; rc=$?
[ "$rc" = 2 ] && [ ! -s "$MCALLS" ] && pass "unknown argument exits 2 and runs nothing" || fail "unknown argument (rc=$rc)"
: > "$MCALLS"; env MEDIA_REPO="$T/nowhere" "$MB" > "$OUT" 2>&1; rc=$?
[ "$rc" = 1 ] && grep -q 'set MEDIA_REPO' "$OUT" && pass "missing media repo exits 1" || fail "missing media repo (rc=$rc)"

MB_ARGS="" mb env; rc=$?
[ "$rc" = 0 ] && [ "$(sed 's/ *$//' "$MCALLS" | tr '\n' '|')" = "backup-convos-to-s3.sh|backup-media-to-s3.sh --kind all|" ] && [ ! -d "$MLOGS" ] \
  && pass "dry run: convos then media --kind all, no flags, no log" || fail "dry run (rc=$rc): $(tr '\n' '|' < "$MCALLS")"
MB_ARGS=--offline mb env; rc=$?
[ "$rc" = 0 ] && [ "$(cat "$MCALLS")" = "backup-media-to-s3.sh --kind all --offline" ] \
  && pass "--offline skips convos and passes --offline" || fail "--offline (rc=$rc): $(tr '\n' '|' < "$MCALLS")"
MB_ARGS=--execute mb env; rc=$?
log="$(find "$MLOGS" -name 'upload-*.log' 2>/dev/null | head -1)"
[ "$rc" = 0 ] && grep -qx 'caffeinate -i' "$MCALLS" && grep -qx 'backup-convos-to-s3.sh --execute' "$MCALLS" \
  && grep -qx 'backup-media-to-s3.sh --kind all --execute' "$MCALLS" && [ -n "$log" ] \
  && grep -q 'convos OK, video + audio OK' "$log" \
  && pass "--execute: both steps under caffeinate -i, logged to LOG_DIR" || fail "--execute (rc=$rc): $(tr '\n' '|' < "$MCALLS")"
MB_ARGS=--execute mb env FAKE_RC_MEDIA=1; rc=$?
[ "$rc" = 1 ] && grep -q 'convos OK, video + audio FAILED' "$OUT" && pass "--execute: a failing media step exits 1" || fail "failing media step (rc=$rc)"
MB_ARGS="" mb env FAKE_RC_CONVOS=1; rc=$?
[ "$rc" = 1 ] && grep -q 'backup-media-to-s3.sh' "$MCALLS" && grep -q 'convos FAILED, video + audio OK' "$OUT" \
  && pass "a failing convos step still runs media, then exits 1" || fail "failing convos step (rc=$rc)"
: > "$OUT"; grep -nE '\brm\b|--delete|delete-object' "$MB" > "$OUT"
[ -s "$OUT" ] && fail "media-backup has no delete" || pass "media-backup has no delete"

header "cloud-check (stub rclone; no network, no real remote)"

CC="$BIN_DIR/cloud-check"
CCS="$T/cc-stub"; CCALLS="$T/cc-calls"; mkdir -p "$CCS"
# The stub answers like rclone. FAKE_CC picks the case: ok, noremote, auth401, nonet, two, empty, ro, and
# nolist (listing all buckets refused), ratelimit, s3key, nobucket, noread, corrupt, notice (stderr noise).
cat > "$CCS/rclone" <<EOF
#!/usr/bin/env bash
echo "rclone \$*" >> "$CCALLS"
m="\${FAKE_CC:-ok}"
[ "\$m" != notice ] || echo "NOTICE: shared client_id" >&2
case "\$1" in
  version) echo "rclone v9.9.9" ;;
  listremotes) [ "\$m" = noremote ] || echo "fake-b2:        b2" ;;
  lsd)
    case "\$m" in
      nolist)  echo 'ERROR: operation error S3: ListBuckets, StatusCode: 403, api error AccessDenied' >&2; exit 1 ;;
      auth401) echo 'CRITICAL: failed to authorize account: Unknown 401 (401 unauthorized)' >&2; exit 1 ;;
      nonet)   echo 'CRITICAL: dial tcp: lookup api.backblazeb2.com: no such host' >&2; exit 1 ;;
      two)     echo "          -1 2026-12-10 00:00:00        -1 bucket-a"; echo "          -1 2026-12-10 00:00:00        -1 bucket-b" ;;
      *)       echo "          -1 2026-12-10 00:00:00        -1 bucket-a" ;;
    esac ;;
  lsf) case "\$m" in
         ratelimit) echo 'CRITICAL: googleapi: Error 403: Quota exceeded for quota metric Queries, rateLimitExceeded' >&2; exit 1 ;;
         s3key)     echo 'ERROR: S3: ListObjectsV2, StatusCode: 403, api error InvalidAccessKeyId' >&2; exit 1 ;;
         auth401)   echo 'CRITICAL: failed to authorize account: Unknown 401 (401 unauthorized)' >&2; exit 1 ;;
         nonet)     echo 'CRITICAL: dial tcp: lookup example: no such host' >&2; exit 1 ;;
         nobucket)  echo 'ERROR: error listing: directory not found' >&2; exit 3 ;;
         odd)       echo 'ERROR: something else, RequestID: X403Y401' >&2; exit 1 ;;
       esac
       [ "\$m" = empty ] || { echo "videos/"; echo "audio/"; } ;;
  size) if [ "\$m" = empty ]; then echo '{"count":0,"bytes":0,"sizeless":0}'; else echo '{"count":3,"bytes":2500000000,"sizeless":0}'; fi ;;
  copyto) [ "\$m" = ro ] && { echo 'ERROR: 401 unauthorized: not entitled' >&2; exit 1; }
          for a in "\$@"; do case "\$a" in -*|copyto|STANDARD|[0-9]*s|[0-9]) ;; *) [ -f "\$a" ] && cp "\$a" "$T/cc-probe" ;; esac; done; true ;;
  cat) case "\$m" in
         noread)  echo 'ERROR: InvalidObjectState: the storage class does not allow it' >&2; exit 1 ;;
         corrupt) echo "not the probe" ;;
         *) cat "$T/cc-probe" ;;
       esac ;;
  *) echo "unexpected: \$*" >&2; exit 3 ;;
esac
EOF
chmod +x "$CCS/rclone"
cc() { : > "$CCALLS"; env NO_COLOR=1 CLOUD_CHECK_REMOTE=fake-b2 RCLONE="$CCS/rclone" "$@" > "$OUT" 2>&1; }

cc "$CC" --help; rc=$?
[ "$rc" = 0 ] && grep -q 'Read-only unless --write' "$OUT" && [ ! -s "$CCALLS" ] && pass "--help shows usage and calls nothing" || fail "--help (rc=$rc)"
cc "$CC" --delete; rc=$?
[ "$rc" = 2 ] && [ ! -s "$CCALLS" ] && pass "unknown argument exits 2 and calls nothing" || fail "unknown argument (rc=$rc)"
cc "$CC" --bucket; rc=$?
[ "$rc" = 2 ] && pass "--bucket without a name exits 2" || fail "--bucket without a name (rc=$rc)"

cc "$CC"; rc=$?
[ "$rc" = 0 ] && grep -q '✓ signed in; 1 bucket(s) visible' "$OUT" && grep -q '✓ bucket-a is readable' "$OUT" \
  && grep -q '3 objects, 2.50 GB; top level: videos/ audio/' "$OUT" && grep -q '▷ skipped (read-only run' "$OUT" \
  && grep -q '✓ 5 passed, 0 failed, 1 skipped' "$OUT" \
  && pass "default run: signs in, finds the one bucket, counts its content, skips the write" || fail "default run (rc=$rc): $(tail -3 "$OUT" | tr '\n' '|')"
! grep -qE '^rclone (copyto|delete|deletefile|purge|rmdir|sync|move)' "$CCALLS" \
  && pass "a default run calls only read commands" || fail "default run wrote: $(tr '\n' '|' < "$CCALLS")"
grep -q -- '--contimeout 15s' "$CCALLS" && pass "network calls carry short timeouts" || fail "no timeouts on rclone calls"

FAKE_CC=noremote cc "$CC"; rc=$?
[ "$rc" = 1 ] && grep -q "no rclone remote 'fake-b2:'" "$OUT" && grep -q '✗ 1 passed, 1 failed, 4 skipped' "$OUT" \
  && pass "missing remote fails and skips the rest" || fail "missing remote (rc=$rc)"
FAKE_CC=auth401 cc "$CC"; rc=$?
[ "$rc" = 1 ] && grep -q 'the provider refused the key (401/403)' "$OUT" && grep -q 'keyID and applicationKey swapped' "$OUT" \
  && pass "a 401 is reported as a refused key, with the likely causes" || fail "401 (rc=$rc)"
FAKE_CC=nonet cc "$CC"; rc=$?
[ "$rc" = 1 ] && grep -q 'could not reach fake-b2:' "$OUT" && pass "a network error is told apart from a bad key" || fail "network error (rc=$rc)"
FAKE_CC=two cc "$CC"; rc=$?
[ "$rc" = 1 ] && grep -q '2 buckets visible; pick one with --bucket' "$OUT" && pass "two buckets and no --bucket asks for one" || fail "two buckets (rc=$rc)"
FAKE_CC=two cc "$CC" --bucket bucket-b; rc=$?
[ "$rc" = 0 ] && grep -q '✓ bucket-b is readable' "$OUT" && grep -q 'lsf .* fake-b2:bucket-b$' "$CCALLS" \
  && pass "--bucket picks the bucket" || fail "--bucket (rc=$rc)"
FAKE_CC=empty cc "$CC"; rc=$?
[ "$rc" = 0 ] && grep -q 'bucket is empty (0 objects)' "$OUT" && pass "an empty bucket passes and says so" || fail "empty bucket (rc=$rc)"
cc "$CC" --no-size; rc=$?
[ "$rc" = 0 ] && ! grep -q '^rclone size' "$CCALLS" && grep -q 'count skipped: --no-size' "$OUT" \
  && pass "--no-size skips the object count" || fail "--no-size (rc=$rc)"

rm -f "$T/cc-probe"; cc "$CC" --write; rc=$?
[ "$rc" = 0 ] && grep -q 'wrote and read back .cloud-check/probe.txt (bytes match)' "$OUT" \
  && grep -q 'copyto .* fake-b2:bucket-a/.cloud-check/probe.txt$' "$CCALLS" && grep -q '✓ 6 passed' "$OUT" \
  && pass "--write writes the probe, reads it back and compares" || fail "--write (rc=$rc): $(tail -3 "$OUT" | tr '\n' '|')"
FAKE_CC=ro cc "$CC" --write; rc=$?
[ "$rc" = 1 ] && grep -q 'probe upload failed (key may be read-only)' "$OUT" && pass "a read-only key fails the write probe" || fail "read-only key (rc=$rc)"
FAKE_CC=noread cc "$CC" --write; rc=$?
[ "$rc" = 1 ] && grep -q 'probe uploaded, but its download failed' "$OUT" && pass "a failed download is told apart from a failed upload" || fail "failed download (rc=$rc)"
FAKE_CC=corrupt cc "$CC" --write; rc=$?
[ "$rc" = 1 ] && grep -q 'came back with different bytes' "$OUT" && pass "a probe that comes back different fails" || fail "corrupt probe (rc=$rc)"
FAKE_CC=notice cc "$CC" --write; rc=$?
[ "$rc" = 0 ] && grep -q 'bytes match' "$OUT" && ! grep -q 'NOTICE' "$OUT" \
  && pass "rclone's notices on stderr are not taken for content (Drive prints one on every call)" || fail "stderr notice (rc=$rc): $(tail -3 "$OUT" | tr '\n' '|')"
cc "$CC" --write
grep -q 'copyto .*--ignore-times --s3-storage-class STANDARD --s3-no-check-bucket' "$CCALLS" \
  && pass "the probe is always sent, and as STANDARD, so it can be read back" || fail "probe flags: $(grep copyto "$CCALLS")"
FAKE_CC=nolist cc "$CC" --bucket bucket-a; rc=$?
[ "$rc" = 0 ] && ! grep -q '^rclone lsd' "$CCALLS" && pass "--bucket works with a key that may not list all buckets" || fail "--bucket, listing refused (rc=$rc)"
FAKE_CC=nobucket cc "$CC" --bucket nope; rc=$?
[ "$rc" = 1 ] && grep -q '✓ signed in' "$OUT" && grep -q 'nope cannot be opened' "$OUT" && pass "a missing bucket is not reported as a bad key" || fail "missing bucket (rc=$rc)"

cc "$CC"; grep -q -- '--low-level-retries 2 ' "$CCALLS"; r1=$?; cc "$CC" --summary
[ "$r1" = 0 ] && grep -q -- '--low-level-retries 10 ' "$CCALLS" && ! grep -q -- '--low-level-retries 2 ' "$CCALLS" \
  && pass "by hand it gives up fast; --summary retries like the nightly backup" || fail "low-level retries"

# --summary: one line, six columns; <case> <expected state upload download reason>.
while read -r mode state up down reason; do
  FAKE_CC=$mode cc "$CC" --bucket bucket-a --write --no-size --summary; rc=$?
  want_rc=1; [ "$state" = ok ] && want_rc=0
  if [ "$rc" = "$want_rc" ] && [ "$(wc -l < "$OUT" | tr -d ' ')" = 1 ] \
     && [ "$(cut -f1-5 "$OUT")" = "$(printf '%s\tfake-b2\t%s\t%s\t%s' "$state" "$up" "$down" "$reason")" ]; then
    pass "--summary $mode: $state, reason $reason"
  else fail "--summary $mode (rc=$rc): $(tr '\t' ' ' < "$OUT")"; fi
done <<'CASES'
ok ok ok ok -
notice ok ok ok -
noremote fail skipped skipped config
nobucket fail skipped skipped config
auth401 fail skipped skipped auth
s3key fail skipped skipped auth
ratelimit fail skipped skipped rate-limit
nonet fail skipped skipped network
odd fail skipped skipped other
ro fail fail skipped write
noread fail ok fail read
corrupt fail ok fail mismatch
CASES
FORCE_COLOR=1 cc env -u NO_COLOR "$CC"; grep -q $'\033\[' "$OUT" && pass "FORCE_COLOR turns colour on" || fail "FORCE_COLOR"
cc "$CC"; ! grep -q $'\033\[' "$OUT" && pass "NO_COLOR and a pipe give plain text" || fail "colour in plain output"
: > "$OUT"; grep -nE 'rclone (delete|deletefile|purge|rmdir|sync|move)|config show|\.config/rclone' "$CC" > "$OUT"
[ -s "$OUT" ] && fail "cloud-check never deletes or reads the rclone config" || pass "cloud-check never deletes or reads the rclone config"

header "mem-report + write-report (stub tools, temp REPORT_DIR; D86)"

MEMR="$BIN_DIR/mem-report"; WREP="$BIN_DIR/write-report"
MS="$T/memstub"; mkdir -p "$MS"
cat > "$MS/sysctl" <<'STUB'
#!/bin/sh
case "$2" in
  kern.memorystatus_vm_pressure_level) echo 2 ;;
  hw.memsize) echo 17179869184 ;;
  vm.swapusage) echo "total = 2048.00M  used = 1536.25M  free = 511.75M  (encrypted)" ;;
esac
STUB
cat > "$MS/memory_pressure" <<'STUB'
#!/bin/sh
echo "System-wide memory free percentage: 41%"
STUB
cat > "$MS/pagesize" <<'STUB'
#!/bin/sh
echo 16384
STUB
cat > "$MS/vm_stat" <<'STUB'
#!/bin/sh
echo "Mach Virtual Memory Statistics: (page size of 16384 bytes)"
echo "Pages free:                                     6400."
echo "Pages inactive:                                 57600."
echo "Pages wired down:                               12800."
echo "Pages occupied by compressor:                   25600."
STUB
cat > "$MS/ps" <<'STUB'
#!/bin/sh
printf '%s\n' "204800 /Applications/Big App.app/Contents/MacOS/Big App" "102400 /usr/bin/small" "1024 /bin/tiny"
STUB
chmod +x "$MS"/*
: > "$OUT"
PATH="$MS:/usr/bin:/bin" "$MEMR" before > "$OUT" 2>&1; rc=$?
[ "$rc" = 0 ] && pass "mem-report exits 0" || fail "mem-report exit $rc"
grep -q '^--- Memory (before) ---$' "$OUT" && pass "mem-report heading carries the label" || fail "mem-report heading"
grep -q '^Pressure:   warn (41% free)$' "$OUT" && pass "pressure level 2 reads as warn, with the free percentage" || fail "pressure line"
grep -q '^Total:      16384 MB$' "$OUT" && pass "total RAM from hw.memsize" || fail "total line"
grep -q '^Available:  1000 MB (free + inactive)$' "$OUT" && grep -q '^Wired:      200 MB$' "$OUT" && grep -q '^Compressed: 400 MB$' "$OUT" \
  && pass "available, wired and compressed from vm_stat x pagesize" || fail "vm_stat lines"
grep -q '^Swap used:  1536 MB$' "$OUT" && pass "swap used from vm.swapusage" || fail "swap line"
grep -q '^     200 MB  Big App$' "$OUT" && grep -q '^     100 MB  small$' "$OUT" && ! grep -q '/Applications' "$OUT" \
  && pass "top processes: largest first, executable name only (no path)" || fail "top processes"
[ "$(tail -1 "$OUT")" = "Memory (before): warn, swap 1536 MB" ] && pass "ends in the labelled verdict line" || fail "verdict line: $(tail -1 "$OUT")"
# Without its tools: a PATH holding only the text tools mem-report itself needs.
EMPTY="$T/emptypath"; mkdir -p "$EMPTY"
for tool in sed awk sort head; do ln -sf "/usr/bin/$tool" "$EMPTY/$tool"; done
: > "$OUT"
PATH="$EMPTY" /bin/bash "$MEMR" > "$OUT" 2>&1; rc=$?
[ "$rc" = 0 ] && grep -q '^Available:  skipped' "$OUT" && grep -q '^Memory: unknown, swap ? MB$' "$OUT" \
  && ! grep -qE 'command not found|^(Error|ERROR|fatal):' "$OUT" \
  && pass "mem-report without its tools: skipped lines, no error lines, exit 0" || fail "mem-report without tools (rc=$rc)"

printf '%s\n' "--- step ---" "Reclaimed: 12 MB" "Free after: 40Gi" "Memory (after): normal, swap 3 MB" "Self-check: OK" > "$T/run.txt"
RD="$T/reports"
: > "$OUT"
REPORT_DIR="$RD" "$WREP" weekly-cleanup "Weekly disk cleanup" "$T/run.txt" > "$OUT" 2>&1; rc=$?
rp="$(cat "$OUT")"
[ "$rc" = 0 ] && [ -f "$rp" ] && pass "write-report exits 0 and prints the path it wrote" || fail "write-report (rc=$rc)"
case "$rp" in
  "$RD"/weekly-cleanup/weekly-cleanup-[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9].md)
    pass "report path is <REPORT_DIR>/JOB/JOB-YYYY-MM-DD-HHMMSS.md" ;;
  *) fail "report path: $rp" ;;
esac
if [ -f "$rp" ]; then
  [ "$(stat -f %Lp "$rp")" = 600 ] && [ "$(stat -f %Lp "$RD/weekly-cleanup")" = 700 ] && pass "report mode 600, folder mode 700" || fail "report modes"
  head -1 "$rp" | grep -q '^# Weekly disk cleanup — ' && pass "report starts with the title and date" || fail "report title"
  grep -qx -- '- Reclaimed: 12 MB' "$rp" && grep -qx -- '- Free after: 40Gi' "$rp" \
    && grep -qx -- '- Memory (after): normal, swap 3 MB' "$rp" && grep -qx -- '- Self-check: OK' "$rp" \
    && pass "summary lists the verdict lines" || fail "report summary"
  sed -n '/^```text$/,/^```$/p' "$rp" | grep -qx -- '--- step ---' && pass "the whole run is in a fenced block" || fail "fenced run"
  [ -z "$(find "$RD" -name '*.tmp.*')" ] && pass "no temp file left behind" || fail "temp file left behind"
fi
: > "$OUT"; REPORT_DIR="$RD" "$WREP" "Bad Job" t "$T/run.txt" > "$OUT" 2>&1; rc=$?
[ "$rc" = 2 ] && pass "write-report rejects a JOB that is not lowercase-dash (exit 2)" || fail "bad JOB rc=$rc"
: > "$OUT"; REPORT_DIR="$RD" "$WREP" weekly-cleanup t "$T/nope" > "$OUT" 2>&1; rc=$?
[ "$rc" = 2 ] && pass "write-report rejects an unreadable run file (exit 2)" || fail "missing run file rc=$rc"
: > "$OUT"; "$WREP" > "$OUT" 2>&1; rc=$?
[ "$rc" = 2 ] && grep -q '^usage:' "$OUT" && pass "write-report without arguments: usage, exit 2" || fail "write-report usage rc=$rc"

header "weekly-cleanup-check (fixture runs and logs)"

WCC="$BIN_DIR/weekly-cleanup-check"
WCD="$T/wcc"; mkdir -p "$WCD"
# good_run — a run with every heading of the real script and every summary line,
# so this fixture follows the script: a new step needs no edit here.
good_run() {
  echo "  Weekly disk cleanup - Sun Nov 15 09:00:00 EST 2026"
  grep -E '^echo "--- ' "$CLEANUP" | sed -E 's/^echo "//; s/"$//'
  printf '%s\n' "Stale: 0" "Old files: 12 · folders in use: 3" "Reclaimed: 100 MB" "Done: Sun"
}
good_run > "$WCD/good"
"$WCC" --run "$WCD/good" > "$OUT" 2>&1; rc=$?
[ "$rc" = 0 ] && grep -q '^Self-check: OK$' "$OUT" && grep -qE '^ok: all [0-9]+ steps ran$' "$OUT" \
  && pass "a complete run passes: every step heading of the script, summaries, no errors" \
  || fail "a complete run passes (rc=$rc): $(grep -E '^(PROBLEM|Self)' "$OUT" | tr '\n' '|')"
grep -v '^--- Library caches' "$WCD/good" > "$WCD/missing"
"$WCC" --run "$WCD/missing" > "$OUT" 2>&1; rc=$?
[ "$rc" = 1 ] && grep -q '^PROBLEM: steps missing from the run: Library caches$' "$OUT" \
  && pass "a run missing a step fails and names the step" || fail "missing step (rc=$rc): $(grep PROBLEM "$OUT")"
{ cat "$WCD/good"; echo "weekly-disk-cleanup.sh:12: command not found: npm"; } > "$WCD/err"
"$WCC" --run "$WCD/err" > "$OUT" 2>&1; rc=$?
[ "$rc" = 1 ] && grep -q '^PROBLEM: error lines in the run:' "$OUT" && grep -q 'command not found: npm' "$OUT" \
  && pass "an error line fails the run and is quoted" || fail "error line (rc=$rc)"
{ cat "$WCD/good"; echo "Colima was stopped: started for the prune"; } > "$WCD/colima-left"
"$WCC" --run "$WCD/colima-left" > "$OUT" 2>&1; rc=$?
[ "$rc" = 1 ] && grep -q 'started for the prune but not stopped again' "$OUT" \
  && pass "a Colima started by the run and left running is a problem" || fail "colima left running (rc=$rc)"
{ cat "$WCD/good"; echo "Colima was stopped: started for the prune"; echo "Colima stopped again"; } > "$WCD/colima-ok"
"$WCC" --run "$WCD/colima-ok" > "$OUT" 2>&1; rc=$?
[ "$rc" = 0 ] && grep -q '^ok: Colima started for the prune and stopped again$' "$OUT" \
  && pass "a Colima started and stopped again passes" || fail "colima stopped (rc=$rc)"
grep -v '^Old files: ' "$WCD/good" > "$WCD/nosummary"
"$WCC" --run "$WCD/nosummary" > "$OUT" 2>&1; rc=$?
[ "$rc" = 1 ] && grep -q '^PROBLEM: Library-caches summary missing$' "$OUT" \
  && pass "a missing summary line is a problem" || fail "missing summary (rc=$rc)"
# Log mode: the last run in the log, and its age from the log's mtime.
{ echo "old run"; echo "  Weekly disk cleanup - Sun Nov 1 09:00:00 EST 2026"; echo "--- npm cache ---"; cat "$WCD/good"; } > "$WCD/log"
LOG_FILE="$WCD/log" "$WCC" > "$OUT" 2>&1; rc=$?
[ "$rc" = 0 ] && grep -q '^ok: last run: Sun Nov 15 09:00:00 EST 2026$' "$OUT" && grep -q '^ok: last run is 0 day(s) old$' "$OUT" \
  && pass "log mode checks only the last run in the log, and its age" || fail "log mode (rc=$rc): $(grep -E '^(ok: last|PROBLEM)' "$OUT" | tr '\n' '|')"
touch -t 202001010000 "$WCD/log"
LOG_FILE="$WCD/log" "$WCC" > "$OUT" 2>&1; rc=$?
[ "$rc" = 1 ] && grep -qE '^PROBLEM: last run is [0-9]+ days old \(limit 8\): is the launchd job loaded\?' "$OUT" \
  && pass "a log older than 8 days means the scheduler is not running" || fail "stale log (rc=$rc)"
LOG_FILE="$WCD/nolog" "$WCC" > "$OUT" 2>&1; rc=$?
[ "$rc" = 1 ] && grep -q 'the weekly cleanup has never run' "$OUT" \
  && pass "no log is a problem: never run" || fail "no log (rc=$rc)"
"$WCC" --bogus > "$OUT" 2>&1; rc=$?
[ "$rc" = 2 ] && grep -q '^usage:' "$OUT" && pass "unknown option: usage, exit 2" || fail "usage (rc=$rc)"
# The weekly script runs the check on its own output, logs it, puts it in the
# notification and exits with its result.
grep -qE '^  "\$CHECK_BIN" --run "\$RUN_OUT" > "\$CHECK_OUT" 2>&1; check_rc=\$\?$' "$CLEANUP" \
  && grep -qE '^\{ echo ""; cat "\$CHECK_OUT"; \} >> "\$RUN_OUT"$' "$CLEANUP" \
  && grep -qE '^exit "\$check_rc"$' "$CLEANUP" \
  && pass "the weekly script self-checks each real run: log, notification, exit code" \
  || fail "the weekly script self-checks each real run: log, notification, exit code"

header "maint-pretty: the terminal view (fixture runs; D93)"

MP="$BIN_DIR/maint-pretty"
MPD="$T/mp"; mkdir -p "$MPD"
ESC="$(printf '\033')"
n_weekly="$(grep -cE '^echo "--- ' "$CLEANUP")"
mp() { MAINT_PRETTY_DF_KB="1000 250" "$MP" "$@" > "$OUT" 2>&1; }

# The plain text is the contract: the log, report, self-check and notification
# read it, so a captured (non-terminal) run must show no trace of the view.
! grep -qE '▶|\[[0-9]+/[0-9]+\]' "$T/weekly-dry.out" && ! grep -q "$ESC" "$T/weekly-dry.out" \
  && pass "a captured weekly run stays plain text: no view, no escape codes" \
  || fail "a captured weekly run carries view output"
# The real dry run, drawn: steps numbered from the script's own headings.
mp --steps-from "$CLEANUP" --no-color < "$T/weekly-dry.out"
grep -q "^▶ \[1/$n_weekly\] npm cache" "$OUT" && grep -q "^▶ \[$n_weekly/$n_weekly\] Trash" "$OUT" \
  && grep -q '^▶ Memory (before)' "$OUT" && grep -q '^▶ Summary$' "$OUT" \
  && grep -qE "^  ✓ [0-9]+ +▷ [0-9]+ +✗ [0-9]+ · dry run, nothing changed · " "$OUT" \
  && ! grep -q "$ESC" "$OUT" \
  && pass "the dry run is drawn: [1/$n_weekly]…[$n_weekly/$n_weekly], unnumbered RAM sections, a summary, no colour with --no-color" \
  || fail "dry run drawn: $(grep -E '^▶' "$OUT" | head -3 | tr '\n' '|')"

{ echo "  Weekly disk cleanup - Sun Nov 15 09:00:00 EST 2026"
  echo "Free before: 1Gi"
  echo "--- npm cache ---"; echo "Before: 1.6G"; echo "After:  310M"
  echo "--- pnpm store prune ---"; echo "pnpm not found on PATH, skipped"
  echo "--- Library caches: files untouched 30+ days (folders in use skipped) ---"
  for c in a b c d e; do echo "in use, kept: $c"; done
  for c in 1 2 3 4 5; do echo "  would run: find $c"; done
  echo "--- Docker (unused images, build cache) ---"
  echo "colima start failed, skipped"
  echo "--- Self-check ---"; echo "ok: all 15 steps ran"; echo "PROBLEM: Done line missing"
  echo "Self-check: 1 problem(s)"
  echo "Reclaimed: 1300 MB"
} > "$MPD/run"
mp --steps-from "$CLEANUP" --no-color < "$MPD/run"
grep -q '^  ✓ 1.6G → 310M · freed 1.3 GB · [0-9]*s$' "$OUT" \
  && pass "Before/After become one result line with the space freed" || fail "before/after: $(grep -n 'npm' -A3 "$OUT" | tr '\n' '|')"
grep -q '^  ▷ pnpm not found on PATH, skipped$' "$OUT" && grep -qE '^  ▷ pnpm store prune +pnpm not found' "$OUT" \
  && pass "a skipped step shows ▷ with its reason, in the step and the summary" || fail "skip: $(grep pnpm "$OUT" | tr '\n' '|')"
grep -q '^  ✗ colima start failed, skipped$' "$OUT" && grep -qE '^  ✗ Docker ' "$OUT" \
  && pass "an error line (weekly-cleanup-check's list) shows ✗ and fails the step" || fail "error line: $(grep -i colima "$OUT" | tr '\n' '|')"
grep -q '^  · kept, in use: 5 — a, b, c, … +2$' "$OUT" && grep -q '^  … +2 more "would run" lines' "$OUT" \
  && pass "long kept and would-run lists collapse to a count" || fail "collapse: $(grep -E 'kept|more' "$OUT" | tr '\n' '|')"
MAINT_PRETTY_FULL=1 mp --steps-from "$CLEANUP" --no-color < "$MPD/run"
[ "$(grep -c '^  · kept, in use: [a-e]$' "$OUT")" = 5 ] && [ "$(grep -c '^  would run: find' "$OUT")" = 5 ] \
  && pass "MAINT_PRETTY_FULL=1 shows every line" || fail "full mode"
mp --steps-from "$CLEANUP" --no-color < "$MPD/run"
grep -q '^  ✓ all 15 steps ran$' "$OUT" && grep -q '^  ✗ Done line missing$' "$OUT" \
  && grep -q '^  ✗ Self-check: 1 problem(s)$' "$OUT" \
  && grep -qE '^  ✓ 2 +▷ 1 +✗ 2 · reclaimed 1300 MB · self-check ✗ · ' "$OUT" \
  && pass "self-check ok:/PROBLEM: lines become ✓/✗, and the summary counts and names it" \
  || fail "self-check view: $(tail -2 "$OUT" | tr '\n' '|')"
grep -q '^  Free before  ███████████████░░░░░  250 KB free of 1000 KB · 75% used$' "$OUT" \
  && pass "Free before is drawn as a bar of the disk in use" || fail "disk bar: $(grep Free "$OUT")"

# Colour is the caller's decision; NO_COLOR wins when no flag is given.
mp --steps-from "$CLEANUP" --color < "$MPD/run"
grep -q "$ESC" "$OUT" && grep -q '📦 npm cache' "$OUT" \
  && pass "--color adds colour and category emoji" || fail "--color: no escape codes or emoji"
NO_COLOR=1 FORCE_COLOR=1 mp --steps-from "$CLEANUP" < "$MPD/run"
! grep -q "$ESC" "$OUT" && ! grep -q '📦' "$OUT" \
  && pass "NO_COLOR turns colour and emoji off" || fail "NO_COLOR still coloured"
printf '   10.0 GB  big\n    5.0 GB  half\n' | mp --no-color
grep -q '^      10.0 GB  ████████████████████  big$' "$OUT" && grep -q '^       5.0 GB  ██████████░░░░░░░░░░  half$' "$OUT" \
  && pass "a sorted size list gets bars scaled to its first row" || fail "size bars: $(cat "$OUT" | tr '\n' '|')"

# Silence prints a heartbeat that names the step and the time.
{ echo "--- npm cache ---"; sleep 2.5; echo "Before: 1M"; } | MAINT_PRETTY_BEAT=1 mp --steps-from "$CLEANUP" --no-color
grep -qE '^  … still on npm cache \([0-9]+s\) · --- npm cache ---$' "$OUT" \
  && pass "10 s of silence (1 s here) prints a heartbeat naming the step" || fail "heartbeat: $(cat "$OUT" | tr '\n' '|')"

# The view sits after the tee that writes the log: if it ever stops early, it
# must still drain its input, or the tee is killed and the log cut short.
seq 1 200000 | tee "$MPD/teed" | "$MP" --bogus > /dev/null 2>&1; rc=$?
[ "$rc" = 2 ] && [ "$(wc -l < "$MPD/teed" | tr -d ' ')" = 200000 ] \
  && pass "a view that exits early still drains stdin: the tee'd log is complete" \
  || fail "early exit cut the tee short (rc=$rc, $(wc -l < "$MPD/teed") lines)"

# Wiring: both scripts decide the view once, before the pipe, and the weekly
# one feeds the run, the self-check and the report line to one view process.
grep -qE '^pretty\(\) \{ "\$PRETTY_BIN" --steps-from "\$SELF_PATH" "\$PRETTY_COLOR"; \}$' "$CLEANUP" \
  && grep -qE '^  run_cleanup 2>&1 \| tee "\$RUN_OUT" >&3$' "$CLEANUP" \
  && grep -qE '^  wait "\$pretty_pid"' "$CLEANUP" \
  && grep -qE '^run_report 2>&1 \| tee "\$RUN_OUT" \| view$' "$(dirname "$BIN_DIR")/scripts/mac-maintenance.sh" \
  && pass "both scripts tee the plain run first and draw only the terminal copy" \
  || fail "view wiring in weekly-disk-cleanup.sh / mac-maintenance.sh"

header "maintenance: the one-screen performance report (stubs on PATH; D93)"

MT="$BIN_DIR/maintenance"
MTD="$T/mt"; mkdir -p "$MTD/stub" "$MTD/home/big" "$MTD/home/small"
head -c 300000 /dev/zero > "$MTD/home/big/f"
# Stubs read their numbers from the environment, so each check sets the state.
cat > "$MTD/stub/sysctl" <<'S'
#!/bin/sh
case "$2" in
  vm.loadavg) echo "{ ${STUB_LOAD:-2.00 1.50 1.00} }" ;;
  hw.ncpu) echo 10 ;;
esac
S
cat > "$MTD/stub/top" <<'S'
#!/bin/sh
echo "CPU usage: 50.0% user, 50.0% sys, 0.0% idle"
echo "CPU usage: 10.00% user, 5.00% sys, ${STUB_IDLE:-85.00}% idle"
S
cat > "$MTD/stub/ps" <<'S'
#!/bin/sh
# comm is the executable path; ps never puts arguments in it.
case "$2" in
  rss*) # KB. "big": one app in two processes, 3.3 GB together; an OS process bigger still.
    case "${STUB_RSS:-}" in
      big) printf ' 2000000 /Applications/Big Browser.app/Contents/MacOS/Big Browser\n'
           printf ' 1500000 /Applications/Big Browser.app/Contents/Frameworks/B.framework/Helpers/Big Browser Helper (Renderer).app/Contents/MacOS/Big Browser Helper (Renderer)\n'
           printf ' 9000000 /System/Library/Fake/kernelthing\n' ;;
      mid) printf ' 1700000 /Applications/Fake App.app/Contents/MacOS/Fake App\n' ;;
      *)   printf ' 512000 /Applications/Fake App.app/Contents/MacOS/Fake App\n 4096 /usr/bin/worker\n' ;;
    esac ;;
  *) printf ' %s /Applications/Fake App.app/Contents/MacOS/Fake App\n 20.0 /usr/bin/worker\n' "${STUB_CPU_TOP:-80.0}" ;;
esac
S
cat > "$MTD/stub/colima" <<'S'
#!/bin/sh
[ "$1" = status ] && [ "${STUB_COLIMA:-}" = running ]
S
printf '#!/bin/sh\n[ -n "${STUB_DOCKER_PS:-}" ] && echo "$STUB_DOCKER_PS"; exit 0\n' > "$MTD/stub/docker"
cat > "$MTD/stub/pmset" <<'S'
#!/bin/sh
if [ "${STUB_THERM:-}" = none ]; then exit 0; elif [ -n "${STUB_THERM:-}" ]; then echo "$STUB_THERM"; else
echo "Note: No thermal warning level has been recorded"; echo "Note: No CPU power status has been recorded"; fi
S
cat > "$MTD/stub/df" <<'S'
#!/bin/sh
echo "Filesystem Size Used Avail Capacity Mounted"; echo "/dev/disk1 100Gi 75Gi ${STUB_AVAIL:-25Gi} 75% /"
S
printf '#!/bin/sh\necho " 9:00  up ${STUB_UPDAYS:-3} days,  2:00, 2 users, load averages: 2.00 1.50 1.00"\n' > "$MTD/stub/uptime"
cat > "$MTD/mem" <<'S'
#!/bin/sh
echo "--- Memory ---"; echo "Pressure:   normal (60% free)"; echo "Total:      32768 MB"
echo "Compressed: ${STUB_COMP:-1000} MB"; echo "Swap used:  ${STUB_SWAP:-0} MB"
echo "Memory: ${STUB_LEVEL:-normal}, swap ${STUB_SWAP:-0} MB"
S
printf '#!/bin/sh\necho "Maintenance: cleanup 1d ago, Self-check OK · ⚠ audit 0d ago: 3 FAIL"\necho "  ✗ secret file: /fake/home/private-key.pem"\n' > "$MTD/status"
printf '#!/bin/sh\necho "${STUB_LLM:-LLM: no model loaded}"\n' > "$MTD/llm"
chmod +x "$MTD/stub/"* "$MTD/mem" "$MTD/status" "$MTD/llm"
# A fresh weekly dir-dupes table, so DUPLICATES is a ✓ step; an older one that must not be shown.
mkdir -p "$MTD/dupes"
printf 'strong\tprojects/alpha · projects/Alpha_\twhy\nweak\tprojects/beta · projects/beta-two\twhy\nweak\tprojects/c1 · projects/c12\twhy\nweak\tprojects/d1 · projects/d12\twhy\nempty\tprojects/nothing\tno files\nworktree\ttool · tool-wt\twhy\n' \
  > "$MTD/dupes/dir-dupes-2030-01-06.tsv"
printf 'strong\tprojects/old · projects/older\twhy\n' > "$MTD/dupes/dir-dupes-2030-01-01.tsv"
mt() { HOME="$MTD/home" PATH="$MTD/stub:/usr/bin:/bin" MEM_REPORT_BIN="$MTD/mem" STATUS_BIN="$MTD/status" \
  LLM_UNLOAD_BIN="$MTD/llm" DIR_DUPES_DIR="${MT_DUPES:-$MTD/dupes}" MAINT_PRETTY_DF_KB="1000 250" "$MT" "$@" > "$OUT" 2>&1; }

mt; rc=$?
[ "$rc" = 0 ] && ! grep -q "$ESC" "$OUT" && ! grep -q '▶' "$OUT" \
  && grep -qx 'Load: 2.00 1.50 1.00 (10 cores)' "$OUT" && grep -qx 'CPU: 15% used (user 10%, sys 5%)' "$OUT" \
  && grep -qx 'Thermal: normal' "$OUT" && grep -qx 'Free: 25Gi' "$OUT" && grep -qx 'Pressure:   normal (60% free)' "$OUT" \
  && pass "piped, it prints the plain sections: load, CPU (second top sample), memory, disk, thermal; exit 0" \
  || fail "plain report (rc=$rc): $(head -12 "$OUT" | tr '\n' '|')"
! grep -q '/Applications' "$OUT" && grep -q '^   80.0%  Fake App$' "$OUT" \
  && ! grep -q 'private-key' "$OUT" && grep -q '1 finding(s) need action — run maintenance-status' "$OUT" \
  && pass "privacy: processes by executable name only (no path), maintenance-status findings counted, not shown" \
  || fail "privacy: $(grep -E 'Fake|finding|key' "$OUT" | tr '\n' '|')"
n_mt="$(grep -cE '^echo "--- ' "$MT")"
MAINT_PRETTY=1 NO_COLOR=1 mt
grep -q "^▶ \[1/$n_mt\] DO NOW" "$OUT" && grep -q "^▶ \[2/$n_mt\] UPTIME & LOAD" "$OUT" && grep -q "^▶ \[$n_mt/$n_mt\] SCHEDULED JOBS" "$OUT" \
  && grep -q '^  Load        ✓ 2.00  ████░░░░░░░░░░░░░░░░  20% of the cores$' "$OUT" \
  && grep -q '^  CPU         ✓ 15%  ███░░░░░░░░░░░░░░░░░  (user 10%, sys 5%)$' "$OUT" \
  && grep -q '^  Thermal     ✓ normal$' "$OUT" && grep -q '^     80.0%  ████████████████████  Fake App$' "$OUT" \
  && grep -qE '^  ⚠ SCHEDULED JOBS ' "$OUT" && grep -qE '^  ✓ 7 +⚠ 2 +▷ 0 +✗ 0 · ' "$OUT" && ! grep -q "$ESC" "$OUT" \
  && pass "drawn: [1/$n_mt]…[$n_mt/$n_mt], load/CPU/thermal bars with ✓, a ⚠ job line and a ⚠ DO NOW line mark their steps ⚠" \
  || fail "drawn report: $(grep -E '^▶|Load|CPU|Thermal|✓ [0-9]' "$OUT" | tr '\n' '|')"
STUB_LOAD="15.00 9.00 8.00" STUB_IDLE="25.00" STUB_THERM="CPU_Speed_Limit = 60" MAINT_PRETTY=1 NO_COLOR=1 mt
grep -q '^  Load        ⚠ 15.00 ' "$OUT" && grep -q '^  CPU         ⚠ 75% ' "$OUT" && grep -q '^  Thermal     ⚠ CPU_Speed_Limit = 60$' "$OUT" \
  && pass "warn band: load ≤ 2× the cores, CPU 70–89%, any thermal note → ⚠" \
  || fail "warn band: $(grep -E 'Load|CPU |Thermal' "$OUT" | tr '\n' '|')"
STUB_LOAD="25.00 9.00 8.00" STUB_IDLE="5.00" MAINT_PRETTY=1 NO_COLOR=1 mt
grep -q '^  Load        ✗ 25.00 ' "$OUT" && grep -q '^  CPU         ✗ 95% ' "$OUT" && grep -qE '^  ✓ [0-9]+ +⚠ 2 +▷ 0 +✗ 2 · ' "$OUT" \
  && pass "fail band: load > 2× the cores, CPU ≥ 90% → ✗, and the steps count as failed" \
  || fail "fail band: $(grep -E 'Load|CPU |✓ [0-9]' "$OUT" | tr '\n' '|')"
STUB_THERM=none HOME="$MTD/home" PATH="$MTD/stub:/usr/bin:/bin" MEM_REPORT_BIN="$MTD/none" STATUS_BIN="$MTD/status" LLM_UNLOAD_BIN="$MTD/llm" \
  MAINT_PRETTY=1 NO_COLOR=1 MAINT_PRETTY_DF_KB="1000 250" "$MT" > "$OUT" 2>&1
grep -q '^  ▷ mem-report not found, skipped$' "$OUT" && grep -qE '^  ▷ THERMAL +Thermal: skipped' "$OUT" \
  && pass "a missing tool is ▷ skipped, never an error" || fail "missing tool: $(grep -E 'skipped|▷' "$OUT" | tr '\n' '|')"
mt --disk
grep -q '^Largest folders in your home folder (top 10):$' "$OUT" && grep -qE '^ +[0-9]+ MB  ~/big$' "$OUT" \
  && pass "--disk adds the largest home folders (top-level names only)" || fail "--disk: $(grep -A3 Largest "$OUT" | tr '\n' '|')"
# DUPLICATES: the newest weekly dir-dupes table, read and never rerun.
dupes() { sed -n '/^--- DUPLICATES ---$/,/^--- /p' "$OUT" | sed '1d;$d'; }
mt
[ "$(dupes | head -1)" = "Look-alike folders (2030-01-06): 1 strong, 3 weak group(s), 1 empty folder(s)" ] \
  && [ "$(dupes | grep -cE '^  (strong|weak  )  ')" = 3 ] && dupes | grep -qx '  strong  projects/alpha · projects/Alpha_' \
  && ! dupes | grep -q 'projects/old' && ! dupes | grep -q 'tool-wt' && ! dupes | grep -q '⚠' \
  && dupes | grep -q 'full report: .*/dir-dupes-2030-01-06.md$' \
  && pass "DUPLICATES shows the newest report: counts, the top 3 groups, strong first, and the report path" \
  || fail "DUPLICATES: $(dupes | tr '\n' '|')"
touch -t 202001010000 "$MTD/dupes/dir-dupes-2030-01-06.tsv"; mt
dupes | grep -q '^  ⚠ the report is over 8 days old — the weekly audit did not run' \
  && pass "a report older than 8 days gets a ⚠ line" || fail "stale DUPLICATES: $(dupes | tr '\n' '|')"
touch "$MTD/dupes/dir-dupes-2030-01-06.tsv"
MT_DUPES="$MTD/no-such-dir" MAINT_PRETTY=1 NO_COLOR=1 mt
grep -q '^  ▷ dir-dupes report not found, skipped' "$OUT" \
  && pass "no report yet → DUPLICATES is ▷ skipped, not an error" || fail "missing DUPLICATES: $(grep -A1 DUPLICATES "$OUT" | tr '\n' '|')"
mt --bogus; rc=$?
[ "$rc" = 2 ] && pass "an unknown option exits 2" || fail "unknown option rc=$rc"
! grep -qE '^(rm|mv|kill|purge|sudo|launchctl|curl) |>> *"?\$' "$MT" \
  && pass "read-only: no rm/mv/kill/purge/sudo/launchctl/curl and no log append in bin/maintenance" \
  || fail "bin/maintenance has a writing command"

header "maintenance: DO NOW, the first section (stubs on PATH; D105)"

# The lines of the DO NOW section only.
donow() { sed -n '/^--- DO NOW ---$/,/^--- /p' "$OUT" | sed '1d;$d'; }
STUB_CPU_TOP=10.0 mt
[ "$(sed -n 2p "$OUT")" = "--- DO NOW ---" ] && [ "$(donow)" = "  ✓ Nothing to do — memory, CPU, disk and heat are fine" ] \
  && pass "DO NOW comes first; a healthy Mac gets one ✓ line" || fail "healthy DO NOW: $(donow | tr '\n' '|')"
STUB_CPU_TOP=10.0 STUB_RSS=big mt
donow | grep -qx '  ⚠ Big Browser holds 3.3 GB in 2 processes — close tabs or windows, or quit it:' \
  && donow | grep -qxF "      \$ osascript -e 'quit app \"Big Browser\"'" \
  && ! grep -q '/Applications' "$OUT" && ! donow | grep -q kernelthing \
  && pass "an app's processes are added up (helpers count for the app), with a gentle quit; OS processes and paths left out" \
  || fail "big app: $(donow | tr '\n' '|')"
STUB_CPU_TOP=10.0 STUB_LEVEL=warn STUB_RSS=mid mt
donow | grep -qx '  ✗ Fake App holds 1.6 GB in 1 processes — close tabs or windows, or quit it:' \
  && pass "under memory pressure the app limit halves and the line is ✗" || fail "pressure: $(donow | tr '\n' '|')"
STUB_CPU_TOP=10.0 STUB_SWAP=9000 STUB_UPDAYS=13 mt
donow | grep -q '^  ✗ Swap 8.8 GB, compressed 3% of RAM, up 13 days — restart when convenient' \
  && pass "heavy swap after ≥ 7 days up → restart, ✗ from 8 GB" || fail "swap restart: $(donow | tr '\n' '|')"
STUB_CPU_TOP=10.0 STUB_SWAP=5000 STUB_RSS=big mt
donow | grep -qx '  ⚠ Swap 4.9 GB, compressed 3% of RAM — it drains as apps quit; the biggest is Big Browser:' \
  && pass "swap on a fresh boot → quit the biggest app" || fail "swap quit: $(donow | tr '\n' '|')"
STUB_CPU_TOP=10.0 STUB_COMP=9000 mt
donow | grep -q '^  ⚠ Swap 0.0 GB, compressed 27% of RAM' \
  && pass "compressed ≥ 25% of RAM alone triggers the swap line" || fail "compressed: $(donow | tr '\n' '|')"
STUB_CPU_TOP=10.0 STUB_COLIMA=running mt; a="$(donow)"
STUB_CPU_TOP=10.0 STUB_COLIMA=running STUB_DOCKER_PS=abc123 mt; b="$(donow)"
printf '%s\n' "$a" | grep -qxF '      $ colima stop' && ! printf '%s\n' "$b" | grep -q colima \
  && pass "Colima running with no container → colima stop; with one running, nothing" || fail "colima: $a | $b"
STUB_LLM="LLM: would unload 1 of 1, 17.2 GB" mt
[ "$(donow | head -1)" = "  ⚠ Ollama holds 17.2 GB in idle models — unload them:" ] && donow | grep -qxF '      $ llm-unload-idle.sh' \
  && pass "loaded Ollama models → llm-unload-idle.sh, ranked by the GB it frees (above a busy process)" \
  || fail "llm: $(donow | tr '\n' '|')"
mt
donow | grep -qx '  ⚠ Fake App at 80% of a core — quit it if you are not using it' \
  && pass "a process at ≥ 80% of one core is named" || fail "cpu hog: $(donow | tr '\n' '|')"
STUB_AVAIL=8Gi STUB_LLM="LLM: would unload 1 of 1, 17.2 GB" mt
donow | head -1 | grep -q '^  ✗ Only 8Gi free — low disk slows swap' && donow | grep -qxF '      $ weekly-disk-cleanup.sh --dry-run' \
  && pass "free disk < 10 GB → ✗ cleanup, ranked first" || fail "disk: $(donow | tr '\n' '|')"
STUB_AVAIL=15Gi STUB_LLM="LLM: would unload 1 of 1, 17.2 GB" STUB_RSS=big STUB_SWAP=9000 STUB_UPDAYS=13 STUB_COLIMA=running \
  STUB_THERM="CPU_Speed_Limit = 60" mt
n="$(donow | grep -c '^  [⚠✗] ')"
[ "$n" = 5 ] && pass "at most 5 actions, even when 7 apply" || fail "max 5: $n | $(donow | tr '\n' '|')"
MT_CODE="$(grep -vE '^[[:space:]]*#' "$MT")"
! printf '%s\n' "$MT_CODE" | grep -qE '^[[:space:]]*(osascript|colima|docker|llm-unload-idle|weekly-disk-cleanup)[[:space:]]' \
  && grep -q 'colima status' "$MT" && ! printf '%s\n' "$MT_CODE" | grep -qE 'colima (stop|start|delete)[^"]*$' \
  && pass "DO NOW only prints its commands; the only probes are colima status and docker ps" \
  || fail "bin/maintenance runs an action"

# Memory per app from memwatch (D120): compressed memory counts; without it, the resident sizes.
printf '#!/bin/sh\n[ "$1" = --apps ] && printf "31000\\t126\\tBig Browser\\tapp\\n900\\t2\\ttool\\tcli\\n"\n[ "$1" = --trend ] && echo "trend args: $*"\nexit 0\n' > "$MTD/mw"; chmod +x "$MTD/mw"
STUB_CPU_TOP=10.0 STUB_RSS=mid MEMWATCH_BIN="$MTD/mw" mt
donow | grep -qx '  ⚠ Big Browser holds 30.3 GB in 126 processes — close tabs or windows, or quit it:' && ! donow | grep -q 'Fake App' \
  && grep -qx '   31000 MB  Big Browser' "$OUT" \
  && pass "app sizes come from memwatch --apps, compressed memory included, also listed under Memory" || fail "memwatch sizes: $(donow | tr '\n' '|')"
STUB_CPU_TOP=10.0 STUB_RSS=big MEMWATCH_BIN="$MTD/none" mt
donow | grep -q '^  ⚠ Big Browser holds 3.3 GB' && ! grep -q '^Top apps' "$OUT" \
  && pass "no memwatch → the resident sizes, as before" || fail "memwatch fallback: $(donow | tr '\n' '|')"
MEMWATCH_BIN="$MTD/mw" mt --trend 3; a="$(cat "$OUT")"; MEMWATCH_BIN="$MTD/mw" mt --trend 3 4; rc=$?
[ "$a" = "trend args: --trend 3" ] && [ "$rc" = 2 ] && pass "--trend [DAYS] hands over to memwatch; extra arguments exit 2" || fail "--trend: $a rc=$rc"

header "dir-dupes: look-alike directory names, read-only (invented fixtures)"

DD="$BIN_DIR/dir-dupes"; TAB="$(printf '\t')"
DDT="$T/dd"; DDV="$DDT/dev"; mkdir -p "$DDT/stub" "$DDT/out"
REAL_GIT="$(command -v git)"
# git on PATH logs every call, so the test can prove which repos were read and how.
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "%s/git.calls"\nexec "%s" "$@"\n' "$DDT" "$REAL_GIT" > "$DDT/stub/git"
chmod +x "$DDT/stub/git"
for d in projects/star-wars projects/starwars projects/testfilter projects/filtertest projects/weather projects/weather-dashboard \
         projects/lighthouse projects/lighthowse "projects/my notes" projects/my_notes projects/react-todo projects/scratch/react-todo \
         projects/scratch/react projects/scratch/react-filter projects/_to_delete/star-wars projects/.hidden templates/star-wars \
         projects/uniqueword; do
  mkdir -p "$DDV/$d"; printf 'x\n' > "$DDV/$d/README.md"
done
mkdir -p "$DDV/projects/empty-one"
dd_repo() { # dir remote-url; every git call names its directory, never the cwd
  mkdir -p "$1"; "$REAL_GIT" -C "$1" init -q; "$REAL_GIT" -C "$1" remote add origin "$2"
  printf 'x\n' > "$1/f"; fx_git "$1" add f; fx_git "$1" commit -qm init
}
dd_repo "$DDV/projects/alpha" git@github.com:someone/thing.git
dd_repo "$DDV/projects/omega" https://github.com/someone/thing
dd_repo "$DDV/tool" git@github.com:someone/tool.git
fx_git "$DDV/tool" worktree add -q "$DDV/tool-wt"
dd_repo "$DDV/projects/memorial" git@github.com:someone/memorial.git
printf 'skip:memorial:never touch\n' > "$DDT/skiplist.conf"
printf '# reviewed\nprojects/weather-dashboard\tprojects/weather\ta dashboard built on the weather data, not a copy\n' > "$DDT/ignore.tsv"
dd() { DEV_ROOT="$DDV" SKIPLIST_FILE="$DDT/skiplist.conf" DIR_DUPES_IGNORE="$DDT/ignore.tsv" PATH="$DDT/stub:$PATH" NO_COLOR=1 "$DD" "$@" > "$OUT" 2>&1; }
dd_state() { (cd "$DDV" && find . -exec stat -f '%N %Sp %z %m' {} + | sort); }
dd_state > "$DDT/before"; : > "$DDT/git.calls"

dd; rc=$?
grp() { sed -n "/^## $1/,/^## /p" "$OUT" | grep '^### ' | sed 's/^### [0-9]*\. //'; }
[ "$rc" = 0 ] && grp Strong | grep -qx 'projects/star-wars · projects/starwars' \
  && grp Strong | grep -qx 'projects/filtertest · projects/testfilter' \
  && grp Strong | grep -qx 'projects/my notes · projects/my_notes' \
  && grp Strong | grep -qx 'projects/alpha · projects/omega' \
  && pass "strong: same name (case, - and _, plural), same letters, same remote (ssh and https), a name with a space" \
  || fail "strong groups (rc=$rc): $(grp Strong | tr '\n' '|')"
grp Weak | grep -qx 'projects/lighthouse · projects/lighthowse' \
  && pass "weak: names one letter apart" || fail "near-name: $(grp Weak | tr '\n' '|')"
grp Strong | grep -qx 'projects/react-todo · projects/scratch/react-todo' \
  && grp Weak | grep -q 'projects/scratch/react ' && ! grp Strong | grep -q 'react-filter' \
  && pass "a short name inside many others is a weak group; it never chains them into the strong one" \
  || fail "chaining: strong $(grp Strong | tr '\n' '|') weak $(grp Weak | tr '\n' '|')"
sed -n '/^## Worktrees/,/^## /p' "$OUT" | grep -qx -- '- tool · tool-wt' && ! grp Strong | grep -q tool \
  && pass "a git worktree is listed as a worktree, not a duplicate" || fail "worktree: $(sed -n '/^## Worktrees/,/^## Empty/p' "$OUT" | tr '\n' '|')"
sed -n '/^## Empty/,/^## /p' "$OUT" | grep -qxF -- '- `projects/empty-one`' \
  && pass "empty folders are listed" || fail "empty: $(sed -n '/^## Empty/,/^## Ign/p' "$OUT" | tr '\n' '|')"
! grep -q 'weather' "$OUT" && grep -q '1 ignored pair(s)' "$OUT" \
  && pass "a pair in the ignore file (either order) is left out and counted" || fail "ignore: $(grep -n weather "$OUT" | tr '\n' '|')"
! grep -qE '_to_delete|\.hidden|templates/|uniqueword' "$OUT" \
  && pass "_ and . folders, templates/ and unmatched names are not reported" || fail "excluded dirs leaked: $(grep -E '_to_delete|hidden|templates|uniqueword' "$OUT" | tr '\n' '|')"
grep -q 'someone/thing · 20[0-9][0-9]-' "$OUT" && grep -q '^| `projects/starwars` | [0-9]* KB | no git | no |$' "$OUT" \
  && pass "each folder in a group gets its size, git remote and last commit as evidence" || fail "evidence: $(grep '^| `' "$OUT" | head -4 | tr '\n' '|')"
! grep -q memorial "$DDT/git.calls" && grep -q 'projects/alpha' "$DDT/git.calls" \
  && ! grep -vE ' (config --get remote\.origin\.url|log -1 --format=%cs)$' "$DDT/git.calls" | grep -q . \
  && pass "git: only read-only config/log calls, and never in a skip-listed repo" || fail "git calls: $(sort -u "$DDT/git.calls" | head -5 | tr '\n' '|')"
dd --all
grep -qF -- '- `projects/weather-dashboard` ↔ `projects/weather` (contains): a dashboard built on the weather data, not a copy' "$OUT" \
  && pass "--all lists the ignored pairs with their reason" || fail "--all: $(sed -n '/^## Ignored/,$p' "$OUT" | tr '\n' '|')"
dd --summary --out "$DDT/out/dir-dupes"; rc=$?
today="$(date +%Y-%m-%d)"
[ "$rc" = 0 ] && ! grep -qv "^INFO$TAB" "$OUT" \
  && grep -q "^INFO${TAB}look-alike directories: [0-9]* strong and [0-9]* weak group(s), 1 empty folder(s), 1 worktree group(s)" "$OUT" \
  && grep -qx "INFO${TAB}possible duplicate: projects/star-wars · projects/starwars" "$OUT" \
  && pass "--summary prints INFO lines only: the counts, then each strong group" || fail "--summary (rc=$rc): $(tr '\n' '|' < "$OUT")"
[ "$(stat -f %Lp "$DDT/out/dir-dupes/dir-dupes-$today.md")" = 600 ] && [ "$(stat -f %Lp "$DDT/out/dir-dupes/dir-dupes-$today.tsv")" = 600 ] \
  && grep -qx "strong${TAB}projects/star-wars · projects/starwars${TAB}projects/star-wars ↔ projects/starwars: same-name" "$DDT/out/dir-dupes/dir-dupes-$today.tsv" \
  && [ "$(find "$DDT/out/dir-dupes" -type f | wc -l | tr -d ' ')" = 2 ] \
  && pass "--out writes the .md and .tsv, mode 600, and no stray temp file" || fail "--out files: $(find "$DDT/out/dir-dupes" -type f | tr '\n' '|')"
dd_state > "$DDT/after"
cmp -s "$DDT/before" "$DDT/after" \
  && pass "read-only: the scanned tree is unchanged (names, sizes, modes, times)" || fail "the scan changed the tree: $(diff "$DDT/before" "$DDT/after" | head -5 | tr '\n' '|')"
dd --out "$DDV/tool"; rc=$?
[ "$rc" = 2 ] && [ -z "$(find "$DDV/tool" -name 'dir-dupes-*')" ] && pass "refuses to write a report into a git repo (exit 2)" || fail "--out into a repo rc=$rc"
dd --bogus; rc=$?
[ "$rc" = 2 ] && pass "an unknown option exits 2" || fail "dir-dupes unknown option rc=$rc"
DD_CODE="$(grep -vE '^[[:space:]]*#' "$DD")"
if ! printf '%s\n' "$DD_CODE" | grep -qE '(^|[;&|[:space:]])(rm|rmdir|trash|osascript|curl|launchctl)[[:space:]]' \
   && ! printf '%s\n' "$DD_CODE" | grep -E '(^|[[:space:]])mv ' | grep -qv 'mv -f "\$OUT/\.dir-dupes-'; then
  pass "no rm/trash/osascript/curl/launchctl, and its only mv renames its own temp report into place"
else
  fail "bin/dir-dupes has a command that acts"
fi

header "maintenance-status (fixture logs, stub launchctl)"

MS="$BIN_DIR/maintenance-status"
MSD="$T/ms"; mkdir -p "$MSD"
good_run > "$MSD/cleanup.log"
printf '2026-11-08 12:25:11\t10 FAIL\t15 WARN\t14 new\t0 resolved\t/x.md\n' > "$MSD/audit.log"
printf '#!/bin/sh\nprintf "PID\\tStatus\\tLabel\\n"\nprintf "4102\\t0\\tcom.pieterdejong.rcdev\\n"\nprintf -- "-\\t1\\tcom.pieterdejong.docsbackup\\n"\nprintf -- "-\\t1\\tcom.pieterdejong.securityaudit\\n"\nprintf -- "-\\t0\\tcom.pieterdejong.weeklycleanup\\n"\nprintf "99\\t15\\tcom.pieterdejong.running\\n"\nprintf -- "-\\t1\\tcom.apple.other\\n"\n' > "$MSD/launchctl"
chmod +x "$MSD/launchctl"
mkdir -p "$MSD/dev"
ms() { CLEANUP_LOG="$MSD/cleanup.log" AUDIT_LOG="$MSD/audit.log" LAUNCHCTL="$MSD/launchctl" CLEANUP_SCRIPT="$CLEANUP" \
  DEV_ROOT="$MSD/dev" SKIPLIST_FILE="$MSD/none" FLOWS_CATALOG="${MS_CATALOG:-$MSD/none}" "$MS" "$@" > "$OUT" 2>&1; }
ms; rc=$?
[ "$rc" = 0 ] && [ "$(wc -l < "$OUT" | tr -d ' ')" = 1 ] \
  && grep -qxF 'Maintenance: cleanup 0d ago, Self-check OK · ⚠ audit 0d ago: 10 FAIL (14 new) · ⚠ docsbackup: last run failed (exit 1)' "$OUT" \
  && pass "one line: cleanup verdict, audit FAILs, and only our stopped jobs with a non-zero exit" \
  || fail "maintenance-status line: $(cat "$OUT")"
# The one rule (scripts/app/status.py, D123): the catalog decides what a non-zero exit means.
printf '{"flows":[{"id":"d","name":"Docs","trigger":{"label":"com.pieterdejong.docsbackup"},"checks":[{"launchd":"com.pieterdejong.docsbackup","ok_exit":[0,1]}]}]}' > "$MSD/found.json"
MS_CATALOG="$MSD/found.json" ms
grep -qxF 'Maintenance: cleanup 0d ago, Self-check OK · ⚠ audit 0d ago: 10 FAIL (14 new)' "$OUT" \
  && pass "an exit code the catalog accepts for a job is not a failed job" || fail "found, not failed: $(cat "$OUT")"
printf '{"flows":[{"id":"d","name":"Docs","trigger":{"label":"com.pieterdejong.docsbackup"},"checks":[{"launchd":"com.pieterdejong.docsbackup","known_issue":{"note":"key rotation","until":"2999-01-01"}}]}]}' > "$MSD/known.json"
MS_CATALOG="$MSD/known.json" ms
grep -qF ' · docsbackup: known issue (exit 1)' "$OUT" && ! grep -q 'docsbackup: last run failed' "$OUT" \
  && pass "a known issue with a date ahead is named, without the ⚠" || fail "known issue: $(cat "$OUT")"
printf '{"flows":[{"id":"d","name":"Docs","trigger":{"label":"com.pieterdejong.docsbackup"},"checks":[{"launchd":"com.pieterdejong.docsbackup","known_issue":{"note":"key rotation","until":"2020-01-01"}}]}]}' > "$MSD/expired.json"
MS_CATALOG="$MSD/expired.json" ms
grep -qF '⚠ docsbackup: last run failed (exit 1)' "$OUT" \
  && pass "a known issue past its date is a failed job again" || fail "expired known issue: $(cat "$OUT")"
MS_CATALOG="$MSD/found.json" STATUS_PY="$MSD/no-status.py" ms
grep -qF '⚠ docsbackup: last run failed (exit 1)' "$OUT" && ! grep -q 'securityaudit: last run' "$OUT" \
  && pass "without status.py the old rule still reports a non-zero exit" || fail "fallback rule: $(cat "$OUT")"
printf '%s\n' "  Weekly disk cleanup - x" "--- npm cache ---" "Self-check: 2 problem(s)" > "$MSD/cleanup.log"
ms
grep -q '⚠ cleanup 0d ago: [0-9]* problem(s) (weekly-cleanup-check)' "$OUT" \
  && pass "a cleanup run with problems is flagged" || fail "cleanup problems: $(cat "$OUT")"
touch -t 202001010000 "$MSD/cleanup.log" "$MSD/audit.log"
ms
grep -q '⚠ cleanup overdue: last run [0-9]*d ago' "$OUT" && grep -q '⚠ audit overdue: last run [0-9]*d ago' "$OUT" \
  && pass "logs older than 8 days are flagged overdue" || fail "overdue: $(cat "$OUT")"
CLEANUP_LOG="$MSD/none" AUDIT_LOG="$MSD/none" LAUNCHCTL=/nonexistent DEV_ROOT="$MSD/dev" "$MS" > "$OUT" 2>&1; rc=$?
[ "$rc" = 0 ] && grep -qxF 'Maintenance: ⚠ cleanup: never run · ⚠ audit: never run' "$OUT" \
  && pass "no logs and no launchctl: says never run, still exits 0" || fail "never run (rc=$rc): $(cat "$OUT")"
grep -q 'maintenance-status' "$(dirname "$BIN_DIR")/claude/hooks/session-start.sh" \
  && pass "the SessionStart hook prints the maintenance line" || fail "the SessionStart hook prints the maintenance line"

# Daily report (D70): its own part of the line; exit 1 ("to act on") is not a failed job.
mkdir -p "$MSD/daily"
printf '#!/bin/sh\nprintf -- "-\\t1\\tcom.pieterdejong.dailyreport\\n"\n' > "$MSD/launchctl-daily"; chmod +x "$MSD/launchctl-daily"
msd() { CLEANUP_LOG="$MSD/none" AUDIT_LOG="$MSD/none" LAUNCHCTL="$MSD/launchctl-daily" DEV_ROOT="$MSD/dev" \
  SKIPLIST_FILE="$MSD/none" DAILY_DIR="$MSD/daily" FLOWS_CATALOG="$MSD/none" "$MS" > "$OUT" 2>&1; }
msd
grep -q 'daily' "$OUT" && fail "no daily report yet, yet a daily part: $(cat "$OUT")" \
  || pass "no daily report yet: no daily part, and dailyreport's exit 1 is not 'last run failed'"
printf '# Daily report\n\n**3 to act on · jobs 5 ok**\n' > "$MSD/daily/daily-2026-11-13.md"
msd
grep -qF '⚠ daily report 0d ago: 3 to act on (control-room)' "$OUT" && ! grep -q 'dailyreport: last run failed' "$OUT" \
  && pass "the daily report's to-act count is shown, and its exit 1 is not a failure" || fail "daily to act: $(cat "$OUT")"
printf '# Daily report\n\n**nothing to act on · jobs 6 ok**\n' > "$MSD/daily/daily-2026-11-14.md"
msd
grep -qF 'daily report 0d ago: nothing to act on' "$OUT" \
  && pass "the newest daily report is the one read" || fail "daily newest: $(cat "$OUT")"
touch -t 202001010000 "$MSD/daily/daily-2026-11-14.md"
msd
grep -q '⚠ daily report overdue: last [0-9]*d ago' "$OUT" \
  && pass "a daily report older than 2 days is overdue" || fail "daily overdue: $(cat "$OUT")"

header "maintenance-status details: live secret-file scan, audit FAILs, colour, --quiet (D62)"

# A clean state: fresh logs, OK verdict, no failed launchd job, nothing on disk.
good_run > "$MSD/cleanup.log"
printf '2026-11-08 12:25:11\t0 FAIL\t0 WARN\t0 new\t0 resolved\t/x.md\n' > "$MSD/audit.log"
printf '#!/bin/sh\nprintf "PID\\tStatus\\tLabel\\n"\n' > "$MSD/launchctl"
ms --quiet; rc=$?
[ "$rc" = 0 ] && [ ! -s "$OUT" ] && pass "--quiet prints nothing when nothing needs action" || fail "--quiet when clean (rc=$rc): $(cat "$OUT")"
ms
[ "$(wc -l < "$OUT" | tr -d ' ')" = 1 ] && grep -q '^Maintenance: cleanup 0d ago, Self-check OK · audit 0d ago: 0 FAIL$' "$OUT" \
  && pass "without --quiet a clean state is one plain line" || fail "clean line: $(cat "$OUT")"

# A loose recovery-codes file outside any repo: FAIL, live, gone once deleted.
printf 'x\n' > "$MSD/dev/github-recovery-codes.txt"
ms --quiet
grep -qxF '  ✗ secret file on disk: outside any repo, no version control and no guard: github-recovery-codes.txt' "$OUT" \
  && grep -q '⚠ 1 secret file(s) on disk' "$OUT" \
  && pass "a loose secret file is a ✗ detail line and counted on the status line" || fail "secret file: $(cat "$OUT")"
ms --quiet
grep -q $'\033' "$OUT" && fail "colour leaked into a non-terminal: $(cat -v "$OUT")" || pass "no colour codes when stdout is not a terminal"
FORCE_COLOR=1 ms --quiet
grep -q $'^\033\\[1;31mMaintenance: ' "$OUT" && grep -q $'^  \033\\[1;31m✗ secret file' "$OUT" \
  && pass "FORCE_COLOR=1: the status line and ✗ lines are bold red" || fail "colour: $(cat -v "$OUT")"
FORCE_COLOR=1 NO_COLOR=1 ms --quiet
grep -q $'\033' "$OUT" && fail "NO_COLOR ignored: $(cat -v "$OUT")" || pass "NO_COLOR wins over FORCE_COLOR"
rm "$MSD/dev/github-recovery-codes.txt"
ms --quiet
[ ! -s "$OUT" ] && pass "deleting the file clears the warning at once, no audit run needed" || fail "after delete: $(cat "$OUT")"

# An untracked, unignored key inside a repo is a ⚠ (yellow) line; a tracked or ignored one is silent.
git init -q "$MSD/dev/repo"
printf 'k\n' > "$MSD/dev/repo/deploy.pem"; printf 'k\n' > "$MSD/dev/repo/ignored.pem"; printf 'ignored.pem\n' > "$MSD/dev/repo/.gitignore"
FORCE_COLOR=1 ms --quiet
grep -q $'^  \033\\[33m⚠ secret file on disk: untracked and NOT ignored .*: repo/deploy.pem' "$OUT" \
  && ! grep -q 'ignored.pem' "$OUT" \
  && pass "untracked key in a repo: yellow ⚠ line; an ignored one is not shown" || fail "in-repo key: $(cat -v "$OUT")"
rm -rf "$MSD/dev/repo"

# Audit FAILs: shown from the report the log points to, section 6 skipped, capped at MAX_DETAIL.
{
  printf '# Security audit\n\n## 3. GitHub repo settings\n\n'
  printf -- '- **FAIL** github fail %s\n' 1 2 3
  printf '\n## 6. Credential-shaped files outside version control\n\n- **FAIL** outside any repo, no version control and no guard: stale.txt\n'
  printf '\n## 7. GitHub account\n\n- **WARN** a warning\n- **FAIL** account fail\n'
} > "$MSD/report.md"
printf '2026-11-08 12:25:11\t5 FAIL\t1 WARN\t0 new\t0 resolved\t%s\n' "$MSD/report.md" > "$MSD/audit.log"
MAX_DETAIL=3 ms
grep -qxF '  ✗ audit: github fail 1' "$OUT" && grep -qxF '  ✗ audit: github fail 3' "$OUT" \
  && ! grep -q 'stale.txt' "$OUT" && ! grep -q 'a warning' "$OUT" \
  && grep -q '^  … 1 more in .*report.md$' "$OUT" \
  && pass "audit FAIL lines are listed (section 6 and WARNs left out), capped with '… N more'" || fail "audit details: $(cat "$OUT")"
ms --bogus; rc=$?
[ "$rc" = 0 ] && pass "an unknown option still exits 0 (it runs in hooks)" || fail "unknown option rc=$rc"
grep -q '_maint_status_once' "$(dirname "$BIN_DIR")/shell/.zshrc" && grep -q 'maintenance-status" --quiet' "$(dirname "$BIN_DIR")/shell/.zshrc" \
  && pass "shell/.zshrc runs maintenance-status --quiet before the first prompt" || fail "zshrc hook missing"

header "control-room open (D100, D123)"

CR_T="$T/cr"; mkdir -p "$CR_T/cfg"; chmod 700 "$CR_T/cfg"
printf '#!/bin/sh\nprintf "%%s\\n" "$1" > "%s/opened"\n' "$CR_T" > "$CR_T/open"; chmod +x "$CR_T/open"
for pair in agents:/agents /maintenance:/maintenance :/; do
  arg="${pair%%:*}"; tab="${pair#*:}"; rm -f "$CR_T/opened"
  # shellcheck disable=SC2086  # an empty arg is no argument, on purpose
  OPEN="$CR_T/open" CONTROL_ROOM_TOKEN="$CR_T/cfg/token" CONTROL_ROOM_PORT=8750 "$BIN_DIR/control-room" open $arg > "$OUT" 2>&1; rc=$?
  tok="$(cat "$CR_T/cfg/token" 2>/dev/null)"
  [ "$rc" = 0 ] && [ -n "$tok" ] && [ "$(cat "$CR_T/opened" 2>/dev/null)" = "http://127.0.0.1:8750$tab?t=$tok" ] \
    && ! grep -qF "$tok" "$OUT" \
    && pass "control-room open ${arg:-(no tab)} opens $tab and prints no token" || fail "control-room open $arg (rc=$rc): $(cat "$CR_T/opened" 2>/dev/null)"
done
rm -f "$CR_T/opened"
OPEN="$CR_T/open" CONTROL_ROOM_TOKEN="$CR_T/cfg/token" "$BIN_DIR/control-room" open nosuchtab > "$OUT" 2>&1; rc=$?
[ "$rc" = 2 ] && [ ! -e "$CR_T/opened" ] && pass "control-room open with an unknown tab exits 2 and opens nothing" \
  || fail "control-room open nosuchtab (rc=$rc)"
OPEN="$CR_T/open" CONTROL_ROOM_TOKEN="$CR_T/cfg/token" "$BIN_DIR/control-room" open agents launchd > "$OUT" 2>&1; rc=$?
[ "$rc" = 2 ] && [ ! -e "$CR_T/opened" ] && pass "control-room open takes at most one tab" || fail "control-room open with two tabs (rc=$rc)"
for name in agents-app maintenance-app flows; do
  [ ! -e "$BIN_DIR/$name" ] && [ -f "$(dirname "$BIN_DIR")/archive/$name" ] \
    && pass "$name is archived, not on PATH (D123, D125)" || fail "$name should be in archive/ only"
done
[ "$(stat -f %Lp "$CR_T/cfg/token")" = 600 ] && pass "the token file control-room open makes is mode 600" || fail "token file mode"
"$BIN_DIR/control-room" --help > "$OUT" 2>&1 && grep -q "Launchd" "$OUT" && grep -q "Models" "$OUT" \
  && pass "control-room --help lists the tabs" || fail "control-room --help"

header "publishability"

for f in "$LLM" "$CLEANUP" "$BIN_DIR/maint-pretty" "$BIN_DIR/maintenance" "$BIN_DIR/dir-dupes" "$BIN_DIR/mem-report" "$BIN_DIR/write-report" "$BIN_DIR/control-room" "$RCDEV" "$RCDEV_PLIST" "$RCDEV_PROJ_PLIST" "$VP" "$MB" "$CC" "$BIN_DIR/README.md"; do
  : > "$OUT"
  grep -nE '/Users/[a-z]' "$f" > "$OUT" 2>&1
  [ -s "$OUT" ] && fail "$(basename "$f") contains no absolute /Users/<name>/ path" \
                || pass "$(basename "$f") contains no absolute /Users/<name>/ path"
done

# The public doc must be self-contained: no links into repos that are private.
: > "$OUT"
grep -rn 'local-llm' "$BIN_DIR" "$(dirname "$BIN_DIR")/docs/llm.md" > "$OUT" 2>&1
[ -s "$OUT" ] && fail "no references to the private local-llm repo in published files" \
              || pass "no references to the private local-llm repo in published files"

# ── Summary ──────────────────────────────────────────────────────────────────
echo ""
echo -e "${BOLD}bin: ${GREEN}$PASS_COUNT passed${NC}${BOLD}, $( [ "$FAIL_COUNT" -gt 0 ] && echo -e "${RED}")$FAIL_COUNT failed${NC}${BOLD}, $SKIP_COUNT skipped${NC}"
[ "$FAIL_COUNT" -eq 0 ]
