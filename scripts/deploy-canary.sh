#!/usr/bin/env bash
#
# deploy-canary.sh — prove the deploy pipeline for real, both ways, on a throwaway site (D103).
#
# `deploy` (bin/deploy, D102) is tested against stubs; this runs it for real, weekly, against the
# private canary repo pieteradejong/deploy-canary and its Vercel project. One run, three phases,
# each a real commit pushed by `deploy --yes --no-padj`:
#
#   good  mode=pass   expect: deploy exits 0 and production serves the commit       → green
#   bad   mode=fail   the site's test.sh fails only on CI, so `deploy` pushes it and then sees
#                     `tests` go red. expect: deploy refuses on that check, Vercel builds the
#                     commit, and production keeps serving the good commit for CANARY_SETTLE
#                     seconds (Deployment Checks held the alias)                     → held
#   fix   mode=pass   expect: as good; main ends green again                         → green
#
# A phase is `blocked` when one of deploy's own preconditions refused before anything was
# pushed (stale audit, a new FAIL, a red sweep, a missing login): that is not a pipeline fault,
# and the later phases don't run. A phase is `red` when the pipeline did the wrong thing. After a
# bad phase that pushed (held or red), the fix phase always runs, so main never stays red.
#
# The site's source is dotfiles canary/deploy-site/, copied into the clone on every run. The clone
# is persistent ($CANARY_HOME/deploy-canary), because .vercel/project.json, gitignored, links it to
# the Vercel project. Each run resets it to origin/main after checking that its origin is the
# canary repo. It clones over HTTPS with gh as the credential helper of that clone only: launchd
# has no SSH agent.
#
# Usage:  scripts/deploy-canary.sh [--dry-run] [--summary]
#   --dry-run   commit the good phase in the clone and run `deploy --dry-run`; push nothing
#   --summary   LEVEL<TAB>text lines (for the audit and the daily report), not the report
# Exit:   0 good green, bad held, fix green · 1 at least one phase red · 2 blocked, or a setup
#         error (no repo, not PRIVATE, clone or fetch failed, the vercel CLI does not run, run
#         already in progress) ·
#         3 the output directory is inside a git repo
# Env:    CANARY_REMOTE (https://github.com/pieteradejong/deploy-canary.git; tests use a local
#         bare repo) · CANARY_URL (https://deploy-canary-padj.vercel.app) · CANARY_HOME
#         (~/Library/Caches/deploy-canary) · CANARY_SITE (canary/deploy-site next to this repo) ·
#         CANARY_OUT (~/dev/audit-reports/deploy-canary) · CANARY_SETTLE (300 s) ·
#         CANARY_POLL (15 s) · DEPLOY (bin/deploy next to this script) · GH (gh) ·
#         VERCEL (vercel) · CANARY_LOGS (~/Library/Logs/deploy-canary: deploy's log per phase,
#         kept in <run id>/, mode 600) · TODAY (YYYY-MM-DD, tests)
#
# The repo is fixed: pieteradejong/deploy-canary, and only while gh says it is PRIVATE. Pieter's
# standing OK for these weekly pushes (2026-11-28, D103) covers that repo and no other. Pushes
# happen only inside `deploy`, through the gate; this script never pushes, promotes or bypasses.
#
# bash 3.2 compatible (macOS /bin/bash).

set -u

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SELF_DIR/.." && pwd)"
CANARY_REPO="pieteradejong/deploy-canary"
DEFAULT_REMOTE="https://github.com/$CANARY_REPO.git"
CANARY_REMOTE="${CANARY_REMOTE:-$DEFAULT_REMOTE}"
CANARY_URL="${CANARY_URL:-https://deploy-canary-padj.vercel.app}"
CANARY_HOME="${CANARY_HOME:-$HOME/Library/Caches/deploy-canary}"
CANARY_SITE="${CANARY_SITE:-$REPO_ROOT/canary/deploy-site}"
CANARY_OUT="${CANARY_OUT:-$HOME/dev/audit-reports/deploy-canary}"
CANARY_SETTLE="${CANARY_SETTLE:-300}"
CANARY_POLL="${CANARY_POLL:-15}"
DEPLOY="${DEPLOY:-$REPO_ROOT/bin/deploy}"
GH="${GH:-gh}"
VERCEL="${VERCEL:-vercel}"   # deploy and vercel-project call `vercel`; checked here so launchd's PATH fails early
CANARY_LOGS="${CANARY_LOGS:-$HOME/Library/Logs/deploy-canary}"
TODAY="${TODAY:-$(date +%Y-%m-%d)}"

DRY=0; SUMMARY=0
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) DRY=1 ;;
    --summary) SUMMARY=1 ;;
    -h|--help) awk 'NR > 2 && /^#/ { sub(/^# ?/, ""); print; next } NR > 2 { exit }' "$0"; exit 0 ;;
    *) echo "unknown argument: $1 (see --help)" >&2; exit 2 ;;
  esac
  shift
done

say() { [ "$SUMMARY" = 1 ] && return 0; printf '%s\n' "$*" >&2; }
setup_fail() { # <text> — no phase ran; the summary still says so
  if [ "$SUMMARY" = 1 ]; then printf 'WARN\tdeploy canary blocked: %s\n' "$1"; else echo "deploy-canary: $1" >&2; fi
  exit 2
}

inside_git() { # <dir> — true when the dir or an ancestor has .git
  local d="$1"
  while [ -n "$d" ] && [ "$d" != / ]; do
    [ -e "$d/.git" ] && return 0
    d="$(dirname "$d")"
  done
  return 1
}

mkdir -p "$CANARY_OUT" 2>/dev/null
OUT_ABS="$(cd "$CANARY_OUT" 2>/dev/null && pwd -P)" || { echo "cannot create $CANARY_OUT" >&2; exit 2; }
if inside_git "$OUT_ABS"; then
  echo "refused: $OUT_ABS is inside a git repo — audit output never goes there" >&2; exit 3
fi
for t in git jq curl rsync "$GH"; do command -v "$t" >/dev/null 2>&1 || setup_fail "$t is not on PATH"; done
# `vercel --version`, not `command -v`: the CLI is a node script, so a PATH without node fails too.
"$VERCEL" --version >/dev/null 2>&1 || setup_fail "the vercel CLI does not run (not on PATH, or no node): PATH=$PATH"
[ -x "$DEPLOY" ] || setup_fail "deploy not found at $DEPLOY"
[ -f "$CANARY_SITE/canary.txt" ] && [ -x "$CANARY_SITE/test.sh" ] || setup_fail "no canary site at $CANARY_SITE"

mkdir -p "$CANARY_HOME" || setup_fail "cannot create $CANARY_HOME"
LOCK="$CANARY_HOME/run.lock"
mkdir "$LOCK" 2>/dev/null || setup_fail "another run holds $LOCK (remove it if no run is going)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/deploy-canary.XXXXXX")"
RUN_ID="$(date +%Y%m%d-%H%M%S)"
# keep_logs — deploy's own output, per phase, outlives the run: a blocked row names the reason,
# the log shows why (2026-12-06 lost it).
# shellcheck disable=SC2329  # called from the EXIT trap below
keep_logs() {
  ls "$WORK"/deploy-*.log >/dev/null 2>&1 || return 0
  mkdir -p "$CANARY_LOGS/$RUN_ID" 2>/dev/null && chmod 700 "$CANARY_LOGS/$RUN_ID" \
    && cp "$WORK"/deploy-*.log "$CANARY_LOGS/$RUN_ID/" 2>/dev/null && chmod 600 "$CANARY_LOGS/$RUN_ID"/*.log
}
trap 'keep_logs; rm -rf "$WORK"; rmdir "$LOCK" 2>/dev/null' EXIT

# ── the repo: the canary, PRIVATE, and nothing else ─────────────────────────
if ! "$GH" repo view "$CANARY_REPO" --json visibility -q .visibility > "$WORK/vis" 2> "$WORK/vis.err"; then
  setup_fail "cannot reach $CANARY_REPO ($(head -1 "$WORK/vis.err")): create it first (docs/maintenance.md § Deploy canary)"
fi
[ "$(cat "$WORK/vis")" = PRIVATE ] || setup_fail "refused: $CANARY_REPO is $(cat "$WORK/vis"), not PRIVATE"

REPO_DIR="$CANARY_HOME/deploy-canary"
if [ -d "$REPO_DIR/.git" ]; then
  url="$(git -C "$REPO_DIR" remote get-url origin 2>/dev/null)"
  [ "$url" = "$CANARY_REMOTE" ] || setup_fail "refused: $REPO_DIR's origin is '$url', not $CANARY_REMOTE; it is not reset"
  git -C "$REPO_DIR" fetch -q origin > "$WORK/fetch.log" 2>&1 || setup_fail "git fetch failed: $(tail -1 "$WORK/fetch.log")"
else
  # The helper list is reset first, so this clone uses gh's login and nothing else.
  git clone -q -c credential.helper= -c 'credential.helper=!gh auth git-credential' \
    "$CANARY_REMOTE" "$REPO_DIR" > "$WORK/clone.log" 2>&1 || setup_fail "git clone failed: $(tail -1 "$WORK/clone.log")"
fi
if git -C "$REPO_DIR" rev-parse -q --verify refs/remotes/origin/main >/dev/null; then
  if ! { git -C "$REPO_DIR" checkout -q -B main origin/main && git -C "$REPO_DIR" reset -q --hard origin/main; }; then
    setup_fail "cannot reset the clone to origin/main"
  fi
else
  git -C "$REPO_DIR" symbolic-ref HEAD refs/heads/main   # an empty repo: the first run pushes main
fi
git -C "$REPO_DIR" clean -fdq   # untracked, not ignored: .vercel/ and dist/ stay

# ── phases ───────────────────────────────────────────────────────────────────
RES="$WORK/results.tsv"; : > "$RES"
# An empty commit is written as '-': read with IFS=tab merges empty fields and shifts the rest.
row() { printf '%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "${3:--}" "$4" "$(printf '%s' "$5" | tr '\t\n' '  ' | cut -c1-300)" >> "$RES"; }
served() { curl -s --max-time 15 "$CANARY_URL" | sed -nE 's/.*<meta name="build-commit" content="([0-9a-f]{7,40})".*/\1/p' | head -1; }

# commit_phase <phase> <mode> — the site source plus canary.txt, one commit through the gate.
commit_phase() {
  rsync -a --delete --exclude .git --exclude .vercel --exclude dist --exclude canary.txt "$CANARY_SITE/" "$REPO_DIR/" \
    && printf 'run=%s-%s\nmode=%s\n' "$RUN_ID" "$1" "$2" > "$REPO_DIR/canary.txt" \
    && git -C "$REPO_DIR" add -A \
    && git -C "$REPO_DIR" commit -q -m "canary $RUN_ID: $1 (mode=$2)" > "$WORK/commit-$1.log" 2>&1
}

# run_deploy <phase> — deploy's exit code; its output in $WORK/deploy-<phase>.log. CI is unset so
# the site's test.sh passes locally in every mode.
run_deploy() {
  local flag=--yes
  [ "$DRY" = 1 ] && flag=--dry-run
  env -u CI "$DEPLOY" "$flag" --no-padj "$REPO_DIR" > "$WORK/deploy-$1.log" 2>&1
}
last_line() { grep -v '^ *$' "$WORK/deploy-$1.log" | tail -1; }
# reason <phase> — deploy's own ✗ line (why it stopped), else its last line.
reason() { local r; r="$(grep '✗' "$WORK/deploy-$1.log" | tail -1 | sed 's/^ *✗ *//')"; if [ -n "$r" ]; then echo "$r"; else last_line "$1"; fi; }
# why_refused <phase> — the same, prefixed "deploy refused:" for a blocked row.
why_refused() { if grep -q '✗' "$WORK/deploy-$1.log"; then echo "deploy refused: $(reason "$1")"; else last_line "$1"; fi; }
# Refused before anything left the machine: deploy's own preconditions, not the pipeline.
refused_early() { [ "$2" = 2 ] || { [ "$2" = 1 ] && grep -q 'stopped; nothing was created, pushed or rebuilt' "$WORK/deploy-$1.log"; }; }

# good_phase <phase> — prints the verdict; records the row.
good_phase() {
  local p="$1" t0 rc sha s
  t0="$(date +%s)"
  if ! commit_phase "$p" pass; then
    row "$p" red "" 0 "commit refused: $(grep -E 'BLOCK|error' "$WORK/commit-$p.log" | head -2 | tr '\n' ' ')"; echo red; return
  fi
  sha="$(git -C "$REPO_DIR" rev-parse HEAD)"
  say "── $p: ${sha:0:12}, deploy $( [ "$DRY" = 1 ] && echo --dry-run || echo --yes )"
  run_deploy "$p"; rc=$?
  if refused_early "$p" "$rc"; then
    row "$p" blocked "$sha" $(( $(date +%s) - t0 )) "$(why_refused "$p")"; echo blocked; return
  fi
  if [ "$DRY" = 1 ]; then
    if [ "$rc" = 0 ]; then row "$p" built "$sha" $(( $(date +%s) - t0 )) "dry run: $(last_line "$p")"; echo built
    else row "$p" red "$sha" $(( $(date +%s) - t0 )) "$(last_line "$p")"; echo red; fi
    return
  fi
  s="$(served)"
  if [ "$rc" = 0 ] && [ "$s" = "$sha" ]; then
    row "$p" green "$sha" $(( $(date +%s) - t0 )) "production serves ${sha:0:12}"; echo green
  elif [ "$rc" = 0 ]; then
    row "$p" red "$sha" $(( $(date +%s) - t0 )) "deploy exited 0, but $CANARY_URL serves ${s:-no build-commit}"; echo red
  else
    row "$p" red "$sha" $(( $(date +%s) - t0 )) "deploy exit $rc: $(reason "$p")"; echo red
  fi
}

# bad_phase <good sha> — prints the verdict; records the row.
bad_phase() {
  local good="$1" t0 rc sha s n seen=0 moved=0 deadline
  t0="$(date +%s)"
  if ! commit_phase bad fail; then
    row bad red "" 0 "commit refused: $(grep -E 'BLOCK|error' "$WORK/commit-bad.log" | head -2 | tr '\n' ' ')"; echo unpushed; return
  fi
  sha="$(git -C "$REPO_DIR" rev-parse HEAD)"
  say "── bad: ${sha:0:12}, deploy --yes (CI must go red, Vercel must hold it)"
  run_deploy bad; rc=$?
  if refused_early bad "$rc"; then
    row bad blocked "$sha" $(( $(date +%s) - t0 )) "$(why_refused bad)"; echo blocked; return
  fi
  if [ "$rc" = 0 ]; then
    row bad red "$sha" $(( $(date +%s) - t0 )) "the red commit was deployed: $(last_line bad)"; echo red; return
  fi
  if ! grep -q "check 'tests' failed" "$WORK/deploy-bad.log"; then
    row bad red "$sha" $(( $(date +%s) - t0 )) "deploy refused, but not on the tests check: $(reason bad)"; echo red; return
  fi
  say "   tests is red, as meant; watching production for ${CANARY_SETTLE}s"
  deadline=$(( $(date +%s) + CANARY_SETTLE ))
  while :; do
    s="$(served)"
    [ "$s" = "$sha" ] && { moved=1; break; }
    if [ "$seen" = 0 ]; then
      n="$("$GH" api "repos/$CANARY_REPO/deployments?sha=$sha&per_page=5" --jq 'length' 2>/dev/null || echo 0)"
      [ "${n:-0}" -gt 0 ] 2>/dev/null && seen=1
    fi
    [ "$(date +%s)" -lt "$deadline" ] || break
    sleep "$CANARY_POLL"
  done
  s="$(served)"
  if [ "$moved" = 1 ] || [ "$s" = "$sha" ]; then
    row bad red "$sha" $(( $(date +%s) - t0 )) "production moved to the red commit: Deployment Checks did not hold it"; echo red
  elif [ "$seen" = 0 ]; then
    row bad red "$sha" $(( $(date +%s) - t0 )) "no Vercel deployment of the red commit within ${CANARY_SETTLE}s: the hold was not exercised"; echo red
  elif [ "$s" != "$good" ]; then
    row bad red "$sha" $(( $(date +%s) - t0 )) "production serves ${s:-no build-commit}, not the good commit ${good:0:12}"; echo red
  else
    row bad held "$sha" $(( $(date +%s) - t0 )) "tests red; Vercel built it; production kept ${good:0:12} for ${CANARY_SETTLE}s"; echo held
  fi
}

G="$(good_phase good)"
if [ "$G" = green ]; then
  GOOD_SHA="$(awk -F'\t' '$1 == "good" { print $3 }' "$RES")"
  B="$(bad_phase "$GOOD_SHA")"
  case "$B" in
    held|red) good_phase fix >/dev/null ;;       # the bad commit is on main: always make it green again
    *) row fix skipped "" 0 "not run: the bad phase pushed nothing" ;;
  esac
elif [ "$G" = built ]; then
  row bad skipped "" 0 "dry run"; row fix skipped "" 0 "dry run"
else
  row bad skipped "" 0 "not run: the good phase is $G"; row fix skipped "" 0 "not run: the good phase is $G"
fi
# A dry run's commit, or one a refusal left unpushed, never outlives the run.
git -C "$REPO_DIR" rev-parse -q --verify refs/remotes/origin/main >/dev/null \
  && git -C "$REPO_DIR" fetch -q origin 2>/dev/null; true
git -C "$REPO_DIR" rev-parse -q --verify refs/remotes/origin/main >/dev/null \
  && git -C "$REPO_DIR" reset -q --hard origin/main

# ── report ───────────────────────────────────────────────────────────────────
verdict_of() { awk -F'\t' -v p="$1" '$1 == p { print $2 }' "$RES"; }
LINE="good $(verdict_of good) · bad $(verdict_of bad) · fix $(verdict_of fix)"
N_RED="$(awk -F'\t' '$2 == "red"' "$RES" | wc -l | tr -d ' ')"
N_BLOCKED="$(awk -F'\t' '$2 == "blocked"' "$RES" | wc -l | tr -d ' ')"
if [ "$N_RED" != 0 ]; then STATE=red; elif [ "$N_BLOCKED" != 0 ]; then STATE=blocked; elif [ "$DRY" = 1 ]; then STATE=dry-run; else STATE=green; fi

MD="$OUT_ABS/deploy-canary-$TODAY.md"; TSV="$OUT_ABS/deploy-canary-$TODAY.tsv"
umask 077
{ printf 'phase\tverdict\tsha\tseconds\tdetail\n'; cat "$RES"; } > "$TSV"
{
  printf '# Deploy canary — %s\n\n' "$TODAY"
  # shellcheck disable=SC2016 # the backticks are markdown code spans
  printf '`deploy` run for real against `%s` → %s, run `%s`%s. Made by `dotfiles/scripts/deploy-canary.sh` (D103).\n\n' \
    "$CANARY_REPO" "$CANARY_URL" "$RUN_ID" "$([ "$DRY" = 1 ] && echo ' — **dry run: nothing pushed**')"
  printf '**%s** — %s\n\n' "$STATE" "$LINE"
  printf '| Phase | Verdict | Commit | Seconds | Detail |\n|---|---|---|---|---|\n'
  while IFS="$(printf '\t')" read -r p v sha secs detail; do
    # shellcheck disable=SC2016 # the backticks are markdown code spans
    printf '| %s | %s | `%s` | %s | %s |\n' "$p" "$v" "${sha:0:12}" "$secs" "$(printf '%s' "$detail" | sed 's/|/\\|/g')"
  done < "$RES"
} > "$MD"
chmod 600 "$MD" "$TSV"

if [ "$SUMMARY" = 1 ]; then
  case "$STATE" in
    green)   printf 'INFO\tdeploy canary: %s\n' "$LINE" ;;
    dry-run) printf 'INFO\tdeploy canary dry run: %s\n' "$LINE" ;;
    *)       printf 'WARN\tdeploy canary %s: %s — %s\n' "$STATE" "$LINE" "$MD" ;;
  esac
else
  cat "$MD"
fi
[ "$N_RED" = 0 ] || exit 1
[ "$N_BLOCKED" = 0 ] || exit 2
exit 0
