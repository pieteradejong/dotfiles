#!/usr/bin/env bash
#
# test-hf-models.sh — tests for scripts/hf-models.sh.
#
# Hermetic: each case writes a watch file and fixture Hugging Face API responses (the JSON shape
# the live API returns with expand[]=createdAt,downloads,likes,pipeline_tag,safetensors,tags) to a
# temp dir, and points the script at them with file:// HF_API and OLLAMA_WEB bases. A curl stub
# first on PATH records any call, so a test that reached the network would fail.
#
# Run: ./scripts/test-hf-models.sh [--verbose]   Exit: 0 all passed, 1 otherwise.
#
# shellcheck disable=SC2015 # `cond && pass || fail` is safe here: pass/fail always return 0
# shellcheck disable=SC2016 # backticks in expected strings are markdown code spans, not expansions

set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$SCRIPT_DIR/hf-models.sh"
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

T="$(mktemp -d "${TMPDIR:-/tmp}/hf-models-test.XXXXXX")"
trap 'rm -rf "$T"' EXIT
OUT="$T/out"; : > "$OUT"
RUN_BASH="${BASH:-$(command -v bash)}"

mkdir -p "$T/bin"
printf '#!/bin/sh\necho "$@" >> "%s/curl-called"\nexit 7\n' "$T" > "$T/bin/curl"
chmod +x "$T/bin/curl"

repo() { # <id> <created YYYY-MM-DD> <pipeline_tag|null> <likes> <params|null> [tags-json]
  local tag='null' st='null'
  [ "$3" = null ] || tag="\"$3\""
  [ "$5" = null ] || st="{\"total\": $5}"
  printf '{"id":"%s","createdAt":"%sT10:00:00.000Z","downloads":1234,"likes":%s,"pipeline_tag":%s,"safetensors":%s,"tags":%s}' \
    "$1" "$2" "$4" "$tag" "$st" "${6:-[]}"
}

reset() { # fresh fixtures: org Lab with one repo per rule, org Quiet with nothing new
  rm -rf "$T/hf" "$T/ollama" "$T/watch" "$T/reports" "$T/curl-called"
  mkdir -p "$T/hf" "$T/ollama/library"
  printf '# test watch list\nLab\nQuiet   # a lab with nothing new\n' > "$T/watch"
  {
    echo "["
    repo Lab/Good-27B          2026-11-15 text-generation    100 27000000000; echo ","
    repo Lab/Good-27B-Instruct 2026-11-15 text-generation     90 27000000000 '["base_model:finetune:Lab/Good-27B"]'; echo ","
    repo Lab/Vec-0.6B          2026-11-14 feature-extraction  40 600000000; echo ","
    repo Lab/Mystery           2026-11-13 image-text-to-text  50 null; echo ","
    repo Lab/Good-27B-GGUF     2026-11-15 text-generation    500 null; echo ","
    repo Lab/Good-27B-NVFP4    2026-11-15 text-generation    500 27000000000; echo ","
    repo Lab/Repack-8B         2026-11-15 text-generation    500 8000000000 '["base_model:quantized:Lab/Good-8B"]'; echo ","
    repo Lab/Picture-1         2026-11-15 text-to-image      500 8000000000; echo ","
    repo Lab/Unliked-8B        2026-11-15 text-generation      3 8000000000; echo ","
    repo Lab/Big-70B           2026-11-15 text-generation    500 70000000000; echo ","
    repo Lab/Huge-1T-A50B      2026-11-15 text-generation    500 null; echo ","
    repo Lab/Old-8B            2026-10-01 text-generation    500 8000000000
    echo "]"
  } > "$T/hf/Lab.json"
  echo "[$(repo Quiet/Old-4B 2026-09-01 text-generation 500 4000000000)]" > "$T/hf/Quiet.json"
  : > "$T/ollama/library/good"
}

run() { # [args...] — runs the script against the fixtures; output in $OUT, exit code in $rc
  env PATH="$T/bin:$PATH" HF_WATCH="$T/watch" HF_API="file://$T/hf" OLLAMA_WEB="file://$T/ollama" \
    TODAY=2026-11-20 "$RUN_BASH" "$SCRIPT" "$@" > "$OUT" 2>&1
  rc=$?
}
has() { grep -qF -- "$1" "$OUT"; }
lacks() { ! grep -qF -- "$1" "$OUT"; }
no_network() { [ ! -e "$T/curl-called" ] && pass "no network: curl was never called" || fail "curl was called: $(head -1 "$T/curl-called")"; }

header "The rules: what counts as a new release"
reset; run
[ "$rc" = 1 ] && pass "exit 1 when there is a release" || fail "exit $rc, expected 1"
for id in Lab/Good-27B Lab/Good-27B-Instruct Lab/Vec-0.6B Lab/Mystery; do
  has "\`$id\`" && pass "reported: $id" || fail "not reported: $id"
done
for pair in "Lab/Good-27B-GGUF:a GGUF re-package" "Lab/Good-27B-NVFP4:an NVFP4 re-package" \
            "Lab/Repack-8B:a base_model:quantized: repo" "Lab/Picture-1:an image-generation model" \
            "Lab/Unliked-8B:a repo under the likes floor" "Lab/Big-70B:a 70B model (safetensors count)" \
            "Lab/Huge-1T-A50B:a 1T model (size from the name)" "Lab/Old-8B:a repo older than 14 days" \
            "Quiet/Old-4B:another org's old repo"; do
  id="${pair%%:*}"; why="${pair#*:}"
  lacks "\`$id\`" && pass "left out: $why" || fail "reported $id ($why)"
done
has "| 27 |" && pass "params from the safetensors count (27)" || fail "no 27B params cell"
has "| [\`Lab/Mystery\`](https://huggingface.co/Lab/Mystery) | 2026-11-13 | ? |" \
  && pass "a repo with no size anywhere is kept and shown as ?" || fail "Mystery row wrong"
has "yes (\`good\`)" && pass "on Ollama: a library page under the derived name" || fail "no 'yes (good)'"
grep -F 'Lab/Mystery' "$OUT" | grep -qF 'not yet' && pass "on Ollama: not yet when no page exists" || fail "Mystery not marked 'not yet'"
has "Nothing new: Quiet." && pass "orgs with nothing new are named" || fail "no 'Nothing new: Quiet.'"
has "created since 2026-11-06" && pass "the 14-day cutoff is computed from TODAY" || fail "cutoff wrong"
no_network

header "--summary"
reset; run --summary
[ "$rc" = 1 ] && pass "exit 1 with --summary" || fail "exit $rc"
has "$(printf 'WARN\tHF Lab: 4 new release(s) in 14 days: Lab/Good-27B (27B, 2026-11-15, Ollama: yes (good))')" \
  && pass "one WARN line per org with releases, backticks stripped" || fail "WARN line wrong"
lacks "Quiet" && pass "no line for an org with nothing new" || fail "Quiet appears in the summary"
[ "$(wc -l < "$OUT" | tr -d ' ')" = 1 ] && pass "exactly one line" || fail "expected 1 line"
printf 'Quiet\n' > "$T/watch"; run --summary
[ "$rc" = 0 ] && pass "exit 0 when nothing is new" || fail "exit $rc, expected 0"
has "$(printf 'INFO\tHF: nothing new from 1 orgs in 14 days that fits 40B parameters')" \
  && pass "a single INFO line when nothing is new" || fail "INFO line wrong"

header "Thresholds from the environment"
reset; HF_MAX_PARAMS_B=100 run
has "\`Lab/Big-70B\`" && pass "HF_MAX_PARAMS_B=100 admits the 70B" || fail "70B still left out"
reset; HF_DAYS=60 run
has "\`Lab/Old-8B\`" && pass "HF_DAYS=60 admits the older repo" || fail "Old-8B still left out"
reset; HF_MIN_LIKES=1 run
has "\`Lab/Unliked-8B\`" && pass "HF_MIN_LIKES=1 admits the low-likes repo" || fail "Unliked-8B still left out"

header "--out writes a private report"
reset; run --summary --out "$T/reports"
f="$T/reports/hf-models-2026-11-20.md"
[ -f "$f" ] && pass "writes hf-models-2026-11-20.md" || fail "no report at $f"
[ "$(stat -f %Lp "$f" 2>/dev/null || stat -c %a "$f")" = 600 ] && pass "mode 600" || fail "mode is not 600"
grep -qF '`Lab/Good-27B`' "$f" && pass "the file holds the full table while stdout has the summary" || fail "report body missing"

header "Failures say the check is incomplete"
reset; printf 'Lab\nMissing\n' > "$T/watch"; run --summary
[ "$rc" = 2 ] && pass "exit 2 when an org cannot be fetched" || fail "exit $rc, expected 2"
has "$(printf 'WARN\tHF check incomplete: Missing fetch failed')" && pass "WARN names the org" || fail "no incomplete WARN"
has "HF Lab: 4 new" && pass "the other orgs are still reported" || fail "Lab lost after a failure"
reset; echo '{"error":"rate limited"' > "$T/hf/Quiet.json"; run --summary
[ "$rc" = 2 ] && has "Quiet unreadable response" && pass "bad JSON: exit 2, 'unreadable response'" || fail "bad JSON not reported (exit $rc)"
reset; echo '{"error":"Invalid"}' > "$T/hf/Quiet.json"; run --summary
[ "$rc" = 2 ] && has "Quiet unreadable response: jq: error" && pass "an error object is not an empty result" || fail "error object not reported (exit $rc)"
reset; echo '[]' > "$T/hf/Quiet.json"; run --summary
[ "$rc" = 2 ] && has "Quiet returned no repos" && pass "an org with no repos (a typo) is flagged" || fail "empty org not flagged (exit $rc)"
reset; "$(command -v jq)" -n '[range(100) | {id: "Lab/M\(.)-1B", createdAt: "2026-11-19T00:00:00.000Z", likes: 1, pipeline_tag: "text-generation", safetensors: {total: 1000000000}}]' > "$T/hf/Lab.json"
run --summary
has "Lab all 100 repos fetched are inside the window" && pass "a full page inside the window says older ones were not seen" || fail "truncation not flagged"
no_network

header "Usage"
reset; run --bogus
[ "$rc" = 2 ] && has "unknown argument" && pass "unknown argument: exit 2" || fail "exit $rc"
run --out; [ "$rc" = 2 ] && pass "--out without a directory: exit 2" || fail "exit $rc"
HF_DAYS=abc run; [ "$rc" = 2 ] && has "HF_DAYS must be a number" && pass "a non-number threshold: exit 2" || fail "exit $rc"
env PATH="$T/bin:$PATH" HF_WATCH="$T/watch" HF_API="file://$T/hf" TODAY=yesterday "$RUN_BASH" "$SCRIPT" > "$OUT" 2>&1
[ $? = 2 ] && pass "a malformed TODAY: exit 2" || fail "malformed TODAY accepted"
rm "$T/watch"; run; [ "$rc" = 2 ] && has "no watch file" && pass "no watch file: exit 2" || fail "exit $rc"
reset; printf '# only comments\n\n' > "$T/watch"; run; [ "$rc" = 2 ] && has "lists no orgs" && pass "an empty watch list: exit 2" || fail "exit $rc"
run --help; [ "$rc" = 0 ] && has "Usage:" && lacks "set -u" && pass "--help prints the header, exit 0" || fail "--help wrong"

header "Check only"
if grep -nE 'curl[^#]*(-X|--request|-d |--data|-F |--form|-T |--upload)' "$SCRIPT" > "$OUT"; then fail "curl sends something other than a GET"; else pass "curl is only used for GETs"; fi
if grep -nE 'ollama (pull|run|create|rm)|huggingface-cli|hf download|git clone|git lfs' "$SCRIPT" > "$OUT"; then fail "the script can download or change a model"; else pass "nothing downloads a model"; fi
if grep -nE '>>? *"?\$?[A-Za-z_{]*(WATCH|lineup)' "$SCRIPT" > "$OUT"; then fail "the script writes the watch file or the lineup"; else pass "the watch file and the lineup are never written"; fi
: > "$OUT"

header "bash 3.2"
if [ -x /bin/bash ] && [ "$(/bin/bash -c 'echo ${BASH_VERSINFO[0]}')" = 3 ]; then
  saved="$RUN_BASH"; RUN_BASH=/bin/bash
  reset; run --summary
  [ "$rc" = 1 ] && has "HF Lab: 4 new" && pass "same result under /bin/bash $(/bin/bash -c 'echo "$BASH_VERSION"')" || fail "differs under /bin/bash (exit $rc)"
  RUN_BASH="$saved"
else
  pass "no bash 3.2 at /bin/bash on this machine; the runs above cover $BASH_VERSION"
fi

echo ""
if [ "$FAIL_COUNT" -eq 0 ]; then
  echo -e "${BOLD}${GREEN}hf-models: all $PASS_COUNT tests passed${NC}"
else
  echo -e "${BOLD}${RED}hf-models: $FAIL_COUNT of $((PASS_COUNT + FAIL_COUNT)) tests failed${NC}"
fi
[ "$FAIL_COUNT" -eq 0 ]
