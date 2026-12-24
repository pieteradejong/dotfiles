#!/usr/bin/env bash
#
# cloud-canary.sh — prove every week that the cloud backups can be written to and read back (D118).
#
# For each remote in the private list it runs `bin/cloud-check --write`: upload a probe of under
# 100 bytes to <bucket>/.cloud-check/probe.txt, download it, compare the bytes. The probe goes into the
# real backup location, so the key and bucket the backups use are the ones tested. It overwrites
# that one path and nothing here deletes. One failing remote never stops the others.
#
# A rate limit or a network error is tried again (CLOUD_CANARY_TRIES times, CLOUD_CANARY_WAIT s
# apart). A refused key, a missing bucket or wrong bytes fail at once: waiting does not fix those.
#
# The list: one `label|remote|bucket` per line, # for comments. remote is the rclone remote's name;
# bucket may be empty when the key sees exactly one. It is private because it names buckets.
#
# Usage:  scripts/cloud-canary.sh [--dry-run] [--only LABEL] [--no-notify]
#   --dry-run     sign in and list only; upload nothing
#   --only LABEL  one remote from the list
#   --no-notify   no macOS notification on failure
#   A --dry-run or --only run prints its result but writes no report: the daily report reads the
#   newest report as the weekly run.
# Output: ~/dev/audit-reports/cloud-canary/cloud-canary-YYYY-MM-DD.{md,tsv}, mode 600
# Exit:   0 every remote passed · 1 at least one failed · 2 blocked: bad usage, no list, no rclone,
#         or no remote reachable (the Mac is offline) · 3 the output directory is inside a git repo
# Env:    CLOUD_CANARY_CONF (private/registers/cloud-canary.conf) · CLOUD_CANARY_OUT · CLOUD_CANARY_TRIES (3) ·
#         CLOUD_CANARY_WAIT (60) · CLOUD_CHECK (bin/cloud-check) · RCLONE (rclone) ·
#         NOTIFY_BIN (bin/notify-local) · TODAY (YYYY-MM-DD, tests) · NO_COLOR / FORCE_COLOR
#
# bash 3.2 compatible (macOS /bin/bash).

set -u

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SELF_DIR/.." && pwd)"
CONF="${CLOUD_CANARY_CONF:-$REPO_ROOT/private/registers/cloud-canary.conf}"
OUT_DIR="${CLOUD_CANARY_OUT:-$HOME/dev/audit-reports/cloud-canary}"
TRIES="${CLOUD_CANARY_TRIES:-3}"
WAIT="${CLOUD_CANARY_WAIT:-60}"
CLOUD_CHECK="${CLOUD_CHECK:-$REPO_ROOT/bin/cloud-check}"
RCLONE="${RCLONE:-rclone}"; export RCLONE
NOTIFY_BIN="${NOTIFY_BIN:-$REPO_ROOT/bin/notify-local}"
TODAY="${TODAY:-$(date +%Y-%m-%d)}"

DRY=0; ONLY=""; NOTIFY=1
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) DRY=1 ;;
    --only) [ $# -ge 2 ] && [ -n "$2" ] || { echo "--only needs a label (see --help)" >&2; exit 2; }; ONLY="$2"; shift ;;
    --no-notify) NOTIFY=0 ;;
    -h|--help) awk 'NR > 2 && /^#/ { sub(/^# ?/, ""); print; next } NR > 2 { exit }' "$0"; exit 0 ;;
    *) echo "unknown argument: $1 (see --help)" >&2; exit 2 ;;
  esac
  shift
done
REPORT=1; { [ "$DRY" = 1 ] || [ -n "$ONLY" ]; } && REPORT=0

if [ -n "${NO_COLOR:-}" ]; then C=""
elif [ -n "${FORCE_COLOR:-}" ] || [ -n "${GITHUB_ACTIONS:-}" ] || [ -t 1 ]; then C=1
else C=""; fi
if [ -n "$C" ]; then
  B=$'\033[1;36m'; G=$'\033[32m'; R=$'\033[1;31m'; Y=$'\033[33m'; D=$'\033[2m'; N=$'\033[0m'
else B=""; G=""; R=""; Y=""; D=""; N=""; fi

notify() { [ "$NOTIFY" = 1 ] && [ -x "$NOTIFY_BIN" ] && "$NOTIFY_BIN" "Cloud canary" "$1"; return 0; }
blocked() { echo "${R}✗${N} cloud-canary blocked: $1" >&2; notify "blocked: $1"; exit 2; }

inside_git() { # <dir> — true when the dir or an ancestor has .git
  local d="$1"
  while [ -n "$d" ] && [ "$d" != / ]; do
    [ -e "$d/.git" ] && return 0
    d="$(dirname "$d")"
  done
  return 1
}

if [ "$REPORT" = 1 ]; then
  mkdir -p "$OUT_DIR" 2>/dev/null
  OUT_ABS="$(cd "$OUT_DIR" 2>/dev/null && pwd -P)" || blocked "cannot create the output directory"
  if inside_git "$OUT_ABS"; then
    echo "refused: $OUT_ABS is inside a git repo — audit output never goes there" >&2; exit 3
  fi
fi
command -v "$RCLONE" >/dev/null 2>&1 || blocked "rclone is not on PATH"
[ -x "$CLOUD_CHECK" ] || blocked "cloud-check not found"
[ -f "$CONF" ] || blocked "no remote list (private/registers/cloud-canary.conf)"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/cloud-canary.XXXXXX")" || exit 2
trap 'rm -rf "$WORK"' EXIT
LIST="$WORK/list"; RES="$WORK/results.tsv"; : > "$RES"
grep -vE '^[[:space:]]*(#|$)' "$CONF" > "$LIST"
[ -s "$LIST" ] || blocked "the remote list is empty"
if grep -qvE '^[A-Za-z0-9_-]+\|[^|]+\|[^|]*$' "$LIST"; then blocked "a line in the remote list is not label|remote|bucket"; fi
if [ -n "$ONLY" ]; then
  awk -F'|' -v l="$ONLY" '$1 == l' "$LIST" > "$LIST.only"; mv "$LIST.only" "$LIST"
  [ -s "$LIST" ] || blocked "no remote labelled '$ONLY' in the list"
fi
TOTAL="$(wc -l < "$LIST" | tr -d ' ')"

# check <label> <remote> <bucket> — one cloud-check run, its line in $WORK/line; a heartbeat every 10 s.
check() {
  local label="$1" n=0 pid
  set -- --remote "$2" ${3:+--bucket "$3"} --no-size --summary
  [ "$DRY" = 1 ] || set -- "$@" --write
  "$CLOUD_CHECK" "$@" > "$WORK/line" 2> "$WORK/err" < /dev/null &
  pid=$!
  while kill -0 "$pid" 2>/dev/null; do
    sleep 0.2; n=$((n + 1))   # 50 polls = 10 s
    [ $((n % 50)) -ne 0 ] || printf '  %s… %s still running (%ss)%s\n' "$D" "$label" "$((n / 5))" "$N"
  done
  wait "$pid"
}

VERB="upload, download, compare"; [ "$DRY" = 1 ] && VERB="sign in and list (dry run)"
i=0; NOK=0; NNET=0; BAD=""
while IFS='|' read -r label remote bucket; do
  i=$((i + 1)); t0="$(date +%s)"; try=1
  printf '%s[%s/%s] ▶ %s: %s%s\n' "$B" "$i" "$TOTAL" "$label" "$VERB" "$N"
  while :; do
    check "$label" "$remote" "$bucket"; rc=$?
    state=""; up=""; down=""; reason=""
    IFS=$'\t' read -r state _ up down reason _ < "$WORK/line"
    # No usable line, or a line that disagrees with the exit code, is never a pass.
    case "$rc:$state" in 0:ok|1:fail) ;; *) state=fail; up=skipped; down=skipped; reason=other ;; esac
    # Nor is a full run without a completed upload and download.
    if [ "$state" = ok ] && [ "$DRY" = 0 ] && [ "$up:$down" != ok:ok ]; then state=fail; reason=other; fi
    case "$reason" in rate-limit|network) ;; *) break ;; esac
    [ "$try" -lt "$TRIES" ] || break
    printf '  %s… %s, try %s of %s; again in %ss%s\n' "$Y" "$reason" "$try" "$TRIES" "$WAIT" "$N"
    sleep "$WAIT"; try=$((try + 1))
  done
  secs=$(( $(date +%s) - t0 ))
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$label" "$state" "$up" "$down" "$reason" "$try" "$secs" >> "$RES"
  if [ "$state" = ok ]; then
    NOK=$((NOK + 1)); printf '  %s✓ %s ok%s %s(%ss)%s\n' "$G" "$label" "$N" "$D" "$secs" "$N"
  else
    [ "$reason" = network ] && NNET=$((NNET + 1))
    BAD="${BAD:+$BAD, }$label: $reason"
    printf '  %s✗ %s failed: %s%s %s(%ss)%s\n' "$R" "$label" "$reason" "$N" "$D" "$secs" "$N"
  fi
done < "$LIST"

# ── result ───────────────────────────────────────────────────────────────────
LINE="$NOK/$TOTAL ok${BAD:+ · $BAD}"
if [ "$NOK" = "$TOTAL" ]; then STATE=green; RC=0
elif [ "$NNET" = "$TOTAL" ] && [ -z "$ONLY" ]; then STATE=blocked; RC=2; LINE="$LINE (no remote reachable: is the Mac offline?)"
else STATE=red; RC=1; fi

if [ "$REPORT" = 1 ]; then
  umask 077
  MD="$OUT_ABS/cloud-canary-$TODAY.md"; TSV="$OUT_ABS/cloud-canary-$TODAY.tsv"
  { printf 'label\tstate\tupload\tdownload\treason\ttries\tseconds\n'; cat "$RES"; } > "$TSV"
  {
    printf '# Cloud canary — %s\n\n' "$TODAY"
    printf 'A probe uploaded to each cloud backup, downloaded and compared. Made by dotfiles scripts/cloud-canary.sh (D118).\n\n'
    printf '**%s** — %s\n\n' "$STATE" "$LINE"
    printf '| Remote | State | Upload | Download | Reason | Tries | Seconds |\n|---|---|---|---|---|---|---|\n'
    awk -F'\t' '{ printf "| %s | %s | %s | %s | %s | %s | %s |\n", $1, $2, $3, $4, $5, $6, $7 }' "$RES"
    printf '\nWhat each reason means and how to fix it: dotfiles docs/maintenance.md, section Cloud canary.\n'
  } > "$MD"
  chmod 600 "$MD" "$TSV"
fi

printf '\n%s▶ Summary%s\n' "$B" "$N"
printf '    %-10s %-9s %-9s %-11s %s\n' remote upload download reason tries
while IFS=$'\t' read -r label state up down reason try _; do
  if [ "$state" = ok ]; then sym="${G}✓${N}"; else sym="${R}✗${N}"; fi
  printf '  %s %-10s %-9s %-9s %-11s %s\n' "$sym" "$label" "$up" "$down" "$reason" "$try"
done < "$RES"
if [ "$RC" = 0 ]; then printf '%s✓ %s: %s%s\n' "$G" "$STATE" "$LINE" "$N"
else printf '%s✗ %s: %s%s\n' "$R" "$STATE" "$LINE" "$N"; notify "$STATE: $LINE"; fi
[ "$REPORT" = 0 ] || echo "  report: $MD"
exit "$RC"
