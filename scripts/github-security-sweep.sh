#!/bin/bash
#
# github-security-sweep.sh — GitHub-side protection for every repo I own.
#
#   github-security-sweep.sh            dry run: show current state and what would change
#   github-security-sweep.sh --apply    enable what is missing
#   github-security-sweep.sh --check    exit 1 if an enforced setting is missing (weekly audit, deploy)
#
#   --only LIST          comma-separated settings to look at (default: all; --check: the enforced ones)
#   --pushed-since DATE  only repos pushed on or after DATE (YYYY-MM-DD), for a staged rollout
#   --owner NAME         GitHub account to sweep (default: pieteradejong)
#   --out DIR            where the TSV goes (default: ~/dev/audit-reports; never a git repo)
#   --quiet              no table on stdout
#
# Settings, per repo (owned, not a fork, not archived, not on the private skip list):
#   ss       secret scanning + push protection            public (private needs a paid add-on)
#   dep      Dependabot vulnerability alerts              all    (alerts only, never PRs)
#   ext      secret scanning non-provider patterns +      public (recorded "unavailable" when
#            validity checks                                      GitHub does not offer them)
#   pvr      private vulnerability reporting              public
#   codeql   code scanning, CodeQL default setup          public ("not-supported": no language)
#   wfperm   default GITHUB_TOKEN permission = read       all
#   ruleset  ruleset "baseline-main": the default branch  public
#            cannot be deleted or force-pushed
#
# SETTINGS ONLY. This script never commits to, clones, or pushes any repo.
# Why these settings: docs/policy/security-and-privacy.md § GitHub baseline, D13, D106.

set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DOTFILES_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
SKIPLIST_FILE="${SKIPLIST_FILE:-$DOTFILES_DIR/private/audit/skiplist.conf}"

ALL_SETTINGS="ss dep ext pvr codeql wfperm ruleset"
# What --check enforces. Add a setting here only after `--apply --only <it>` has run
# account-wide; otherwise the weekly audit and every deploy go red overnight (D106).
ENFORCED="ss dep"
RULESET_NAME=baseline-main

MODE=dry-run
OWNER=pieteradejong
OUT_DIR="$HOME/dev/audit-reports"
QUIET=0
ONLY=""
PUSHED_SINCE=""

usage() { sed -n '3,13p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; }

while [ $# -gt 0 ]; do
  case "$1" in
    --apply) MODE=apply; shift ;;
    --check) MODE=check; shift ;;
    --only)  ONLY="$(printf '%s' "${2:-}" | tr ',' ' ')"; shift 2 ;;
    --pushed-since) PUSHED_SINCE="${2:-}"; shift 2 ;;
    --owner) OWNER="${2:-}"; shift 2 ;;
    --out)   OUT_DIR="${2:-}"; shift 2 ;;
    --quiet) QUIET=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

for s in $ONLY; do
  case " $ALL_SETTINGS " in *" $s "*) ;; *) echo "unknown setting for --only: $s (known: $ALL_SETTINGS)" >&2; exit 2 ;; esac
done
if [ -n "$PUSHED_SINCE" ] && ! printf '%s' "$PUSHED_SINCE" | grep -qE '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'; then
  echo "--pushed-since wants YYYY-MM-DD, got: $PUSHED_SINCE" >&2; exit 2
fi
# --check never narrows: it always covers every enforced setting on every repo.
if [ "$MODE" = check ] && { [ -n "$ONLY" ] || [ -n "$PUSHED_SINCE" ]; }; then
  echo "--check takes no --only or --pushed-since: it always checks every enforced setting ($ENFORCED) on every repo" >&2; exit 2
fi
if [ "$MODE" = check ]; then ACTIVE="$ENFORCED"
elif [ -n "$ONLY" ]; then ACTIVE="$ONLY"
else ACTIVE="$ALL_SETTINGS"; fi
active() { case " $ACTIVE " in *" $1 "*) return 0 ;; esac; return 1; }

command -v gh >/dev/null 2>&1 || { echo "gh is required" >&2; exit 2; }
gh auth status >/dev/null 2>&1 || { echo "gh is not authenticated (gh auth login)" >&2; exit 2; }

# Fail closed on the skip list: without it a do-not-touch repo would be swept.
if [ ! -f "$SKIPLIST_FILE" ]; then
  echo "skip list not found: $SKIPLIST_FILE (clone the private companion repo into dotfiles/private/)" >&2
  exit 2
fi
SKIP_NAMES=" $(grep -E '^skip:' "$SKIPLIST_FILE" | cut -d: -f2 | tr '\n' ' ') "

mkdir -p "$OUT_DIR" || exit 2
if git --no-optional-locks -C "$OUT_DIR" rev-parse --git-dir >/dev/null 2>&1; then
  echo "refusing to write into a git repo: $OUT_DIR" >&2
  exit 3
fi
TSV="$OUT_DIR/github-security-$(date +%Y-%m-%d).tsv"
# action and result stay the last two columns: security-audit.sh reads them by position from the end.
printf 'repo\tvisibility\tsecret_scanning\tpush_protection\tdependabot_alerts\tss_extras\tprivate_vuln_reporting\tcodeql\tworkflow_token\truleset\taction\tresult\n' > "$TSV"
chmod 600 "$TSV" 2>/dev/null

N_OK=0; N_DRIFT=0; N_FIXED=0; N_ERR=0; N_SKIP=0; N_UNAVAIL=0

row() { # repo vis ss pp dep ext pvr codeql wfperm ruleset action result
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$@" >> "$TSV"
  [ "$QUIET" = 1 ] || printf '%-40s %-8s ss=%-11s pp=%-11s dep=%-8s ext=%-11s pvr=%-8s cq=%-13s wf=%-8s rs=%-8s %-28s %s\n' "$@"
}
state_row() { row "$1" "$2" "$V_ss" "$V_pp" "$V_dep" "$V_ext" "$V_pvr" "$V_codeql" "$V_wfperm" "$V_ruleset" "$3" "$4"; }

# read_state <slug> <visibility>: sets V_<setting> for the active settings, "-" for the rest.
# Values: enabled | disabled | unavailable | not-supported | n/a (public-only setting, private repo) | error
read_state() {
  local slug="$1" vis="$2" j="" np vc st n
  V_ss=-; V_pp=-; V_dep=-; V_ext=-; V_pvr=-; V_codeql=-; V_wfperm=-; V_wfapprove=false; V_ruleset=-
  if active ss || active ext; then
    j="$(gh api "repos/$slug" --jq '[(.security_and_analysis.secret_scanning.status // "unavailable"), (.security_and_analysis.secret_scanning_push_protection.status // "unavailable"), (.security_and_analysis.secret_scanning_non_provider_patterns.status // "unavailable"), (.security_and_analysis.secret_scanning_validity_checks.status // "unavailable")] | @tsv' 2>/dev/null)" \
      || j="$(printf 'error\terror\terror\terror')"
  fi
  if active ss; then V_ss="$(printf '%s' "$j" | cut -f1)"; V_pp="$(printf '%s' "$j" | cut -f2)"; fi
  if active ext; then
    if [ "$vis" != PUBLIC ]; then V_ext=n/a
    else
      np="$(printf '%s' "$j" | cut -f3)"; vc="$(printf '%s' "$j" | cut -f4)"
      case "$np:$vc" in
        enabled:enabled) V_ext=enabled ;;
        *error*)         V_ext=error ;;
        *unavailable*)   V_ext=unavailable ;;
        *)               V_ext=disabled ;;
      esac
    fi
  fi
  if active dep; then
    if gh api "repos/$slug/vulnerability-alerts" --silent >/dev/null 2>&1; then V_dep=enabled; else V_dep=disabled; fi
  fi
  if active pvr; then
    if [ "$vis" != PUBLIC ]; then V_pvr=n/a
    else
      case "$(gh api "repos/$slug/private-vulnerability-reporting" --jq '.enabled' 2>/dev/null)" in
        true) V_pvr=enabled ;; false) V_pvr=disabled ;; *) V_pvr=error ;;
      esac
    fi
  fi
  if active codeql; then
    if [ "$vis" != PUBLIC ]; then V_codeql=n/a
    elif st="$(gh api "repos/$slug/code-scanning/default-setup" --jq '[.state, (.languages | length)] | @tsv' 2>/dev/null)"; then
      n="$(printf '%s' "$st" | cut -f2)"
      case "$(printf '%s' "$st" | cut -f1)" in
        configured) V_codeql=enabled ;;
        *) if [ "$n" = 0 ]; then V_codeql=not-supported; else V_codeql=disabled; fi ;;
      esac
    else V_codeql=error; fi
  fi
  if active wfperm; then
    if st="$(gh api "repos/$slug/actions/permissions/workflow" --jq '[.default_workflow_permissions, .can_approve_pull_request_reviews] | @tsv' 2>/dev/null)"; then
      case "$(printf '%s' "$st" | cut -f1)" in read) V_wfperm=enabled ;; write) V_wfperm=disabled ;; *) V_wfperm=error ;; esac
      [ "$(printf '%s' "$st" | cut -f2)" = true ] && V_wfapprove=true
    else V_wfperm=error; fi
  fi
  if active ruleset; then
    if [ "$vis" != PUBLIC ]; then V_ruleset=n/a
    elif n="$(gh api "repos/$slug/rulesets" --jq "[.[] | select(.name == \"$RULESET_NAME\")] | length" 2>/dev/null)"; then
      if [ "${n:-0}" -ge 1 ] 2>/dev/null; then V_ruleset=enabled; else V_ruleset=disabled; fi
    else V_ruleset=error; fi
  fi
  return 0
}

# needs <setting> <visibility>: 0 when the setting should change on this repo.
needs() {
  local v=""
  active "$1" || return 1
  case "$1" in
    ss)
      case "$V_ss:$V_pp" in
        enabled:enabled) return 1 ;;
        unavailable:*|*:unavailable) [ "$2" = PUBLIC ]; return $? ;;   # private needs the paid add-on
      esac
      return 0 ;;
    ext) v="$V_ext" ;; dep) v="$V_dep" ;; pvr) v="$V_pvr" ;; codeql) v="$V_codeql" ;;
    wfperm) v="$V_wfperm" ;; ruleset) v="$V_ruleset" ;;
  esac
  case "$v" in disabled|error) return 0 ;; esac
  return 1
}

action_name() {
  case "$1" in
    ss) echo enable-secret-scanning ;; dep) echo enable-dependabot-alerts ;;
    ext) echo enable-ss-extras ;; pvr) echo enable-private-vuln-reporting ;;
    codeql) echo enable-codeql ;; wfperm) echo set-token-read ;; ruleset) echo add-ruleset ;;
  esac
}

apply_setting() { # <setting> <slug>: non-zero on failure
  local slug="$2"
  case "$1" in
    ss)  printf '{"security_and_analysis":{"secret_scanning":{"status":"enabled"},"secret_scanning_push_protection":{"status":"enabled"}}}' \
           | gh api -X PATCH "repos/$slug" --input - --silent ;;
    ext) printf '{"security_and_analysis":{"secret_scanning_non_provider_patterns":{"status":"enabled"},"secret_scanning_validity_checks":{"status":"enabled"}}}' \
           | gh api -X PATCH "repos/$slug" --input - --silent ;;
    dep) gh api -X PUT "repos/$slug/vulnerability-alerts" --silent ;;
    pvr) gh api -X PUT "repos/$slug/private-vulnerability-reporting" --silent ;;
    codeql) printf '{"state":"configured","query_suite":"default"}' \
           | gh api -X PATCH "repos/$slug/code-scanning/default-setup" --input - --silent ;;
    # Keep the repo's own "Actions may create/approve PRs" choice; only the token default changes.
    wfperm) printf '{"default_workflow_permissions":"read","can_approve_pull_request_reviews":%s}' "$V_wfapprove" \
           | gh api -X PUT "repos/$slug/actions/permissions/workflow" --input - --silent ;;
    ruleset) printf '{"name":"%s","target":"branch","enforcement":"active","conditions":{"ref_name":{"include":["~DEFAULT_BRANCH"],"exclude":[]}},"rules":[{"type":"deletion"},{"type":"non_fast_forward"}]}' "$RULESET_NAME" \
           | gh api -X POST "repos/$slug/rulesets" --input - --silent ;;
    *) return 1 ;;
  esac
} >/dev/null 2>&1

gh repo list "$OWNER" --limit 1000 --json name,nameWithOwner,visibility,isFork,isArchived,owner,pushedAt \
  --jq '.[] | [.name, .nameWithOwner, .visibility, .isFork, .isArchived, .owner.login, (.pushedAt // "")] | @tsv' > "$OUT_DIR/.sweep-repos.$$" 2>/dev/null \
  || { echo "gh repo list failed" >&2; rm -f "$OUT_DIR/.sweep-repos.$$"; exit 2; }

TOTAL="$(wc -l < "$OUT_DIR/.sweep-repos.$$" | tr -d ' ')"; I=0
HEARTBEAT=0; [ "$QUIET" = 1 ] && [ -t 2 ] && HEARTBEAT=1

while IFS="$(printf '\t')" read -r name slug vis fork archived login pushed; do
  I=$((I + 1))
  [ "$HEARTBEAT" = 1 ] && printf '\r… [%d/%d] %-50s' "$I" "$TOTAL" "$slug" >&2
  [ "$login" = "$OWNER" ] || continue
  if [ "$fork" = true ] || [ "$archived" = true ]; then N_SKIP=$((N_SKIP + 1)); continue; fi
  case "$SKIP_NAMES" in *" $name "*) N_SKIP=$((N_SKIP + 1)); row "$slug" "$vis" - - - - - - - - skipped "on private skip list"; continue ;; esac
  if [ -n "$PUSHED_SINCE" ] && [ "${pushed%%T*}" \< "$PUSHED_SINCE" ]; then N_SKIP=$((N_SKIP + 1)); continue; fi

  read_state "$slug" "$vis"
  todo=""
  for s in $ALL_SETTINGS; do needs "$s" "$vis" && todo="$todo $s"; done

  if [ -z "$todo" ]; then
    if [ "$V_ss" = unavailable ]; then
      N_UNAVAIL=$((N_UNAVAIL + 1)); state_row "$slug" "$vis" none "ok (secret scanning not offered for this private repo)"
    else
      N_OK=$((N_OK + 1)); state_row "$slug" "$vis" none ok
    fi
    continue
  fi

  action=""
  for s in $todo; do action="${action:+$action+}$(action_name "$s")"; done

  if [ "$MODE" != apply ]; then
    N_DRIFT=$((N_DRIFT + 1)); state_row "$slug" "$vis" "$action" "would change"
    continue
  fi

  err=""
  for s in $todo; do apply_setting "$s" "$slug" || err="${err:+$err; }$s failed"; done
  read_state "$slug" "$vis"
  note=""
  # GitHub may accept the extras PATCH on a repo where it does not offer them and leave
  # them off: that is "not offered", not an error.
  case " $todo " in *" ext "*) [ "$V_ext" = disabled ] && { V_ext=unavailable; note=" (ss extras not offered)"; } ;; esac
  if [ -n "$err" ]; then
    N_ERR=$((N_ERR + 1)); state_row "$slug" "$vis" "$action" "ERROR: $err"
  else
    N_FIXED=$((N_FIXED + 1)); state_row "$slug" "$vis" "$action" "applied$note"
  fi
done < "$OUT_DIR/.sweep-repos.$$"
rm -f "$OUT_DIR/.sweep-repos.$$"
[ "$HEARTBEAT" = 1 ] && printf '\r%-70s\r' '' >&2

by_setting="$(awk -F'\t' 'NR > 1 && $(NF-1) != "none" && $(NF-1) != "skipped" { n = split($(NF-1), a, "+"); for (i = 1; i <= n; i++) c[a[i]]++ } END { for (k in c) printf "%s %d, ", k, c[k] }' "$TSV" | sed 's/, $//')"

printf '\n%s [%s]: %d ok, %d not offered (private), %d %s, %d applied, %d error(s), %d skipped (forks/archived/skip list/not pushed since)\n' \
  "$MODE" "$ACTIVE" "$N_OK" "$N_UNAVAIL" "$N_DRIFT" "$([ "$MODE" = apply ] && echo 'drift' || echo 'need changes')" "$N_FIXED" "$N_ERR" "$N_SKIP"
[ -n "$by_setting" ] && printf 'By setting: %s\n' "$by_setting"
printf 'Report: %s\n' "$TSV"

case "$MODE" in
  check) [ "$N_DRIFT" -eq 0 ] ;;
  apply) [ "$N_ERR" -eq 0 ] ;;
  *)     exit 0 ;;
esac
