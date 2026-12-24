#!/usr/bin/env bash
#
# test-cloud-canary.sh — test suite for scripts/cloud-canary.sh (D118).
#
# Hermetic: the real bin/cloud-check over a stub rclone whose "cloud" is a folder in a temp dir. The
# stub reads each remote's behaviour from $T/behave/<remote>, one word per call to `lsf` (the last
# one repeats), so a remote can fail twice and then pass. No network, no real remote, no waiting.
#
# Run: ./scripts/test-cloud-canary.sh [--verbose]      Exit: 0 all passed, 1 otherwise.
#
# shellcheck disable=SC2015 # `cond && pass || fail` is safe here: pass/fail always return 0

set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/.." && pwd)"
CANARY="${CANARY_SCRIPT:-$REPO/scripts/cloud-canary.sh}"
VERBOSE=false
[ "${1:-}" = "--verbose" ] && VERBOSE=true

RED="\033[31m"; GREEN="\033[32m"; BOLD="\033[1m"; CYAN="\033[36m"; NC="\033[0m"
PASS_COUNT=0; FAIL_COUNT=0
pass() { PASS_COUNT=$((PASS_COUNT + 1)); echo -e "  ${GREEN}✓ PASS${NC}: $1"; }
fail() { FAIL_COUNT=$((FAIL_COUNT + 1)); echo -e "  ${RED}✗ FAIL${NC}: $1"; [ ! -s "$OUT" ] || sed 's/^/      | /' "$OUT" | head -40; }
header() { echo ""; echo -e "${BOLD}${CYAN}── $1 ──${NC}"; }

T="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/cloud-canary-test.XXXXXX")" && pwd -P)"
trap 'rm -rf "$T"' EXIT
OUT="$T/out"; CALLS="$T/calls"; CONF="$T/remotes.conf"; REP="$T/reports"
mkdir -p "$T/bin"

cat > "$T/bin/rclone" <<EOF
#!/usr/bin/env bash
echo "rclone \$*" >> "$CALLS"
cmd="\$1"; path=""; src=""
for a in "\$@"; do case "\$a" in *:*) path="\$a" ;; /*) src="\$a" ;; esac; done
remote="\${path%%:*}"; b="$T/behave/\$remote"; f="$T/cloud/\$(echo "\$path" | tr ':' '/')"
mode="\$(head -1 "\$b" 2>/dev/null)"; mode="\${mode:-ok}"
case "\$cmd" in
  version) echo "rclone v9.9.9"; exit 0 ;;
  listremotes) printf 'one: s3\ntwo: drive\nthree: b2\n'; exit 0 ;;
  lsd) echo "   -1 2026-01-01 00:00:00   -1 only-bucket"; exit 0 ;;
  lsf)
    if [ -f "\$b" ] && [ "\$(wc -l < "\$b")" -gt 1 ]; then sed 1d "\$b" > "\$b.n"; mv "\$b.n" "\$b"; fi
    case "\$mode" in
      auth) echo 'S3: ListObjectsV2, StatusCode: 403, api error InvalidAccessKeyId' >&2; exit 1 ;;
      rate) echo 'googleapi: Error 403: Quota exceeded, rateLimitExceeded' >&2; exit 1 ;;
      net)  echo 'dial tcp: lookup example: no such host' >&2; exit 1 ;;
    esac
    echo "files/" ;;
  copyto) [ "\$mode" = readonly ] && { echo '401 unauthorized: not entitled' >&2; exit 1; }
    mkdir -p "\$(dirname "\$f")" && cp "\$src" "\$f" ;;
  cat) [ "\$mode" = corrupt ] && { echo "other bytes"; exit 0; }; cat "\$f" ;;
  *) echo "unexpected: \$*" >&2; exit 9 ;;
esac
EOF
# shellcheck disable=SC2016 # the stub expands its own $1 and $2
printf '#!/bin/sh\nprintf "%%s | %%s\\n" "$1" "$2" >> "%s"\n' "$T/notes" > "$T/bin/notify"
chmod +x "$T/bin/rclone" "$T/bin/notify"

fresh() {
  rm -rf "$T/behave" "$T/cloud" "$REP"; mkdir -p "$T/behave"; : > "$CALLS"; : > "$T/notes"
  printf '# a comment\n\ns3|one|bucket-a\ndrive|two|Backups\nb2|three|\n' > "$CONF"
}
behave() { local r="$1"; shift; printf '%s\n' "$@" > "$T/behave/$r"; }
run() { # [VAR=value ...] [-- args]
  local -a e a; e=(X=1); a=()
  while [ $# -gt 0 ]; do [ "$1" = -- ] && { shift; a=("$@"); break; }; e+=("$1"); shift; done
  env NO_COLOR=1 RCLONE="$T/bin/rclone" NOTIFY_BIN="$T/bin/notify" CLOUD_CANARY_CONF="$CONF" \
    CLOUD_CANARY_OUT="$REP" CLOUD_CANARY_WAIT=0 TODAY=2026-01-05 "${e[@]}" \
    /bin/bash "$CANARY" ${a[@]+"${a[@]}"} > "$OUT" 2>&1; RC=$?
  $VERBOSE && sed 's/^/      | /' "$OUT"
  return 0
}
TSV="$REP/cloud-canary-2026-01-05.tsv"; MD="$REP/cloud-canary-2026-01-05.md"
row() { awk -F'\t' -v l="$1" '$1 == l { print $2, $3, $4, $5, $6 }' "$TSV" 2>/dev/null; }
uploads() { grep -c '^rclone copyto' "$CALLS"; }
mode_of() { stat -f %Lp "$1" 2>/dev/null || stat -c %a "$1"; }

header "results"
fresh; run
[ "$RC" = 0 ] && [ "$(row s3)" = "ok ok ok - 1" ] && [ "$(row drive)" = "ok ok ok - 1" ] && [ "$(row b2)" = "ok ok ok - 1" ] \
  && grep -q '3/3 ok' "$OUT" && grep -q '^\*\*green\*\* — 3/3 ok$' "$MD" && pass "all three pass: exit 0, green report" || fail "all pass rc=$RC"
[ -s "$T/cloud/one/bucket-a/.cloud-check/probe.txt" ] && [ -s "$T/cloud/two/Backups/.cloud-check/probe.txt" ] \
  && [ -s "$T/cloud/three/only-bucket/.cloud-check/probe.txt" ] && [ "$(find "$T/cloud" -type f | wc -l | tr -d ' ')" = 3 ] \
  && pass "one probe per remote, at .cloud-check/probe.txt, an empty bucket column included" || fail "probe paths"
[ "$(mode_of "$MD")" = 600 ] && [ "$(mode_of "$TSV")" = 600 ] && pass "both report files are mode 600" || fail "report modes"
[ ! -s "$T/notes" ] && pass "a green run sends no notification" || fail "notified on green"
grep -q 'bucket-a\|only-bucket' "$MD" "$TSV" && fail "bucket name in report" || pass "the report names no bucket"

fresh; behave one auth; run
[ "$RC" = 1 ] && [ "$(row s3)" = "fail skipped skipped auth 1" ] && [ "$(row drive)" = "ok ok ok - 1" ] && [ "$(row b2)" = "ok ok ok - 1" ] \
  && pass "a refused key fails at once, and the other remotes still run" || fail "auth rc=$RC: $(row s3)"
grep -q '^Cloud canary | red: 2/3 ok · s3: auth$' "$T/notes" && pass "a failure is notified, with the reason" || fail "notification: $(cat "$T/notes")"
fresh; behave one auth; run -- --no-notify
[ "$RC" = 1 ] && [ ! -s "$T/notes" ] && pass "--no-notify is quiet" || fail "--no-notify rc=$RC"

fresh; behave three readonly; run
[ "$RC" = 1 ] && [ "$(row b2)" = "fail fail skipped write 1" ] && pass "a read-only key: upload fails" || fail "readonly rc=$RC: $(row b2)"
fresh; behave two corrupt; run
[ "$RC" = 1 ] && [ "$(row drive)" = "fail ok fail mismatch 1" ] && pass "wrong bytes back: download fails" || fail "corrupt rc=$RC: $(row drive)"

header "retries"
fresh; behave two rate rate ok; run
[ "$RC" = 0 ] && [ "$(row drive)" = "ok ok ok - 3" ] && pass "a rate limit is tried again and can pass on try 3" || fail "retry rc=$RC: $(row drive)"
fresh; behave two rate; run
[ "$RC" = 1 ] && [ "$(row drive)" = "fail skipped skipped rate-limit 3" ] && pass "a lasting rate limit fails after 3 tries" || fail "lasting rate rc=$RC: $(row drive)"

header "blocked"
fresh; behave one net; behave two net; run
[ "$RC" = 1 ] && pass "two unreachable of three is a failure, not offline" || fail "two net rc=$RC"
fresh; printf 's3|one|bucket-a\ndrive|two|Backups\n' > "$CONF"; behave one net; behave two net; run
[ "$RC" = 2 ] && grep -q '^\*\*blocked\*\*' "$MD" && pass "no remote reachable: blocked, exit 2" || fail "offline rc=$RC"
fresh; rm "$CONF"; run
[ "$RC" = 2 ] && grep -q 'no remote list' "$OUT" && [ ! -s "$CALLS" ] && grep -q blocked "$T/notes" && pass "a missing list is blocked and notified, nothing called" || fail "no conf rc=$RC"
fresh; printf '# nothing\n' > "$CONF"; run
[ "$RC" = 2 ] && [ ! -s "$CALLS" ] && pass "an empty list is blocked, not a pass" || fail "empty conf rc=$RC"
fresh; printf 's3 one bucket\n' >> "$CONF"; run
[ "$RC" = 2 ] && [ ! -s "$CALLS" ] && pass "a malformed line is blocked, nothing called" || fail "malformed rc=$RC"
fresh; run RCLONE="$T/none"
[ "$RC" = 2 ] && grep -q 'rclone is not on PATH' "$OUT" && pass "no rclone is blocked" || fail "no rclone rc=$RC"
fresh; mkdir -p "$T/gitrepo/.git"; run CLOUD_CANARY_OUT="$T/gitrepo/r"
[ "$RC" = 3 ] && [ ! -s "$CALLS" ] && pass "an output dir inside a git repo is refused" || fail "git out rc=$RC"

header "options and a broken checker"
fresh; run -- --dry-run
[ "$RC" = 0 ] && [ "$(uploads)" = 0 ] && [ ! -e "$T/cloud" ] && [ ! -e "$MD" ] && pass "--dry-run uploads nothing and writes no report" || fail "dry run rc=$RC"
fresh; run -- --only drive
[ "$RC" = 0 ] && [ "$(uploads)" = 1 ] && [ ! -e "$MD" ] && grep -q '1/1 ok' "$OUT" && pass "--only runs one remote and leaves the weekly report alone" || fail "--only rc=$RC"
fresh; run -- --only nope; r1=$RC; run -- --only; r2=$RC; run -- --bogus
[ "$r1$r2$RC" = 222 ] && [ ! -s "$CALLS" ] && pass "unknown label, missing label and unknown option exit 2" || fail "usage $r1 $r2 $RC"
printf '#!/bin/sh\nexit 0\n' > "$T/bin/silent"
printf '#!/bin/sh\nprintf "ok\\tone\\tskipped\\tskipped\\t-\\t1\\n"\n' > "$T/bin/lazy"
chmod +x "$T/bin/silent" "$T/bin/lazy"
fresh; run CLOUD_CHECK="$T/bin/silent"; r1=$RC; run CLOUD_CHECK="$T/bin/lazy"
[ "$r1$RC" = 11 ] && [ "$(row s3)" = "fail skipped skipped other 1" ] && pass "a checker that says nothing, or skips the transfer, is never a pass" || fail "broken checker $r1 $RC"

header "static"
grep -nE '(rclone|RCLONE[}"]*) +(delete|deletefile|purge|rmdir|rmdirs|sync|move|moveto|cleanup)|config show|\.config/rclone' "$CANARY" > "$OUT"
[ ! -s "$OUT" ] && pass "the canary never deletes, syncs or reads the rclone config" || fail "forbidden call"
PL="$REPO/macos/com.pieterdejong.cloudcanary.plist"
python3 - "$PL" > "$OUT" 2>&1 <<'PY' && pass "the plist parses and runs the canary Mondays at 12:00" || fail "plist"
import plistlib
import sys
p = plistlib.load(open(sys.argv[1], "rb"))
s = p["StartCalendarInterval"]
assert (s["Weekday"], s["Hour"], s["Minute"]) == (1, 12, 0), s
assert "scripts/cloud-canary.sh" in p["ProgramArguments"][2]
assert not p["RunAtLoad"]
PY

echo ""
echo -e "${BOLD}── Summary ──${NC}"
echo -e "  ${GREEN}Passed${NC}: $PASS_COUNT"
echo -e "  ${RED}Failed${NC}: $FAIL_COUNT"
[ "$FAIL_COUNT" = 0 ]
