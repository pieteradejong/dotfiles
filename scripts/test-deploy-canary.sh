#!/usr/bin/env bash
#
# test-deploy-canary.sh — test suite for scripts/deploy-canary.sh (D103).
#
# Hermetic: a fixture global git config that registers the REAL security gate as ~/.gitconfig
# does, a local bare repo standing in for GitHub (its path contains github.com/pieteradejong/ so
# the gate treats it as an own repo), the REAL canary site source (so the gate also proves the
# site commits cleanly), and stubs for `deploy`, `gh` and `curl`:
#   - deploy reads the phase from the clone's canary.txt (run=<id>-<phase>) and behaves as
#     $T/behave/<phase> says; on behaviours that push, it really pushes to the bare repo;
#   - curl serves <meta name="build-commit" content="$(cat $T/served)">: "production";
#   - gh answers visibility from $T/vis and the deployments count from $T/deps.
# Nothing here touches a real repo, the real ~/.gitconfig, GitHub, Vercel or the network.
#
# Run: ./scripts/test-deploy-canary.sh [--verbose]      Exit: 0 all passed, 1 otherwise.
#
# shellcheck disable=SC2015 # `cond && pass || fail` is safe here: pass/fail always return 0

set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DOTFILES_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
CANARY="${CANARY_SCRIPT:-$DOTFILES_DIR/scripts/deploy-canary.sh}"
GATE="$DOTFILES_DIR/security/gate.sh"
VERBOSE=false
[ "${1:-}" = "--verbose" ] && VERBOSE=true

RED="\033[31m"; GREEN="\033[32m"; BOLD="\033[1m"; CYAN="\033[36m"; NC="\033[0m"
PASS_COUNT=0; FAIL_COUNT=0
pass() { PASS_COUNT=$((PASS_COUNT + 1)); echo -e "  ${GREEN}✓ PASS${NC}: $1"; }
fail() { FAIL_COUNT=$((FAIL_COUNT + 1)); echo -e "  ${RED}✗ FAIL${NC}: $1"; $VERBOSE || [ ! -s "$OUT" ] || sed 's/^/      | /' "$OUT" | head -40; }
header() { echo ""; echo -e "${BOLD}${CYAN}── $1 ──${NC}"; }

# --- sandbox --------------------------------------------------------------------------------------
T="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/deploy-canary-test.XXXXXX")" && pwd -P)"
trap 'rm -rf "$T"' EXIT
OUT="$T/out"; : > "$OUT"
export HOME="$T/home"
export GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL="$HOME/.gitconfig"
export SECURITY_GATE_CACHE_DIR="$T/cache"
export SECURITY_GATE_BYPASS_LOG="$T/state/bypass.log"
export NO_COLOR=1
export CI=true   # the script must unset it for deploy; the stub records what it saw
unset SECURITY_GATE_BYPASS GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
mkdir -p "$HOME" "$T/bin" "$T/behave" "$T/state"

cat > "$GIT_CONFIG_GLOBAL" <<EOF
[user]
    name = Test
    email = test@users.noreply.github.com
[init]
    defaultBranch = main
[commit]
    gpgsign = false
[hook "security-gate-commit"]
    event = pre-commit
    command = $GATE pre-commit
[hook "security-gate-push"]
    event = pre-push
    command = $GATE pre-push
EOF

BARE="$T/remotes/github.com/pieteradejong/deploy-canary.git"
CALLS="$T/calls"

# deploy: the phase comes from canary.txt. Behaviours:
#   ok          push, production serves HEAD, exit 0
#   lie         push, production unchanged, exit 0
#   tests-red   push, "check 'tests' failed", production unchanged, exit 1
#   leak        push, "check 'tests' failed", production serves HEAD anyway, exit 1
#   deployed    push, production serves HEAD, exit 0 (a red commit that went live)
#   blocked     refuse before anything outward, exit 1
#   usage       exit 2
#   late        push, then refuse on a timeout, exit 1
cat > "$T/bin/deploy" <<EOF
#!/bin/bash
for a in "\$@"; do dir="\$a"; done
phase="\$(sed -n 's/^run=.*-//p' "\$dir/canary.txt")"
echo "deploy \$* phase=\$phase CI=\${CI:-unset}" >> "$CALLS"
if [ "\$1" = --dry-run ]; then echo "deploy: dry run, nothing changed"; exit 0; fi
b="\$(cat "$T/behave/\$phase" 2>/dev/null || echo ok)"
sha="\$(git -C "\$dir" rev-parse HEAD)"
push() { git -C "\$dir" push -q origin main >> "$T/push.log" 2>&1 || { echo "  ✗ git push failed"; echo "deploy: stopped; nothing was created, pushed or rebuilt"; exit 1; }; }
case "\$b" in
  ok)        push; echo "\$sha" > "$T/served"; echo "deploy: https://canary.test serves pieteradejong/deploy-canary@\${sha:0:7}"; exit 0 ;;
  lie)       push; echo "deploy: https://canary.test serves pieteradejong/deploy-canary@\${sha:0:7}"; exit 0 ;;
  tests-red) push; echo "  ✗ check 'tests' failed on \${sha:0:7}: production keeps the previous deployment"; echo "deploy: stopped; \${sha:0:7} was pushed to main"; exit 1 ;;
  leak)      push; echo "\$sha" > "$T/served"; echo "  ✗ check 'tests' failed on \${sha:0:7}"; echo "deploy: stopped; \${sha:0:7} was pushed to main"; exit 1 ;;
  deployed)  push; echo "\$sha" > "$T/served"; echo "deploy: https://canary.test serves pieteradejong/deploy-canary@\${sha:0:7}"; exit 0 ;;
  blocked)   echo "  ✗ newest security audit is 9 days old"; echo "deploy: stopped; nothing was created, pushed or rebuilt"; exit 1 ;;
  usage)     echo "deploy: jq is not on PATH" >&2; exit 2 ;;
  late)      push; echo "  ✗ timed out after 900s"; echo "deploy: stopped; \${sha:0:7} was pushed to main"; exit 1 ;;
esac
EOF
cat > "$T/bin/gh" <<EOF
#!/bin/bash
echo "gh \$*" >> "$CALLS"
case "\$1 \$2" in
  "repo view")
    v="\$(cat "$T/vis" 2>/dev/null)"; [ "\$v" = fail ] && { echo "HTTP 404" >&2; exit 1; }
    echo "\${v:-PRIVATE}"; exit 0 ;;
  "api "*) cat "$T/deps" 2>/dev/null || echo 1; exit 0 ;;
esac
exit 0
EOF
cat > "$T/bin/curl" <<EOF
#!/bin/bash
printf '<html><head><meta name="build-commit" content="%s"></head></html>\n' "\$(cat "$T/served" 2>/dev/null)"
EOF
# vercel: the canary only asks for --version (the real CLI is a node script).
printf '#!/bin/bash\necho "Vercel CLI 0.0.0-test"\n' > "$T/bin/vercel"
# a vercel whose interpreter is missing: the launchd failure of 2026-12-06 (node not on PATH).
printf '#!/nonexistent/node\n' > "$T/vercel-no-node"
chmod +x "$T/bin"/*
export PATH="$T/bin:$PATH"

# fresh [seed] — a new bare remote (seeded with one good commit unless "empty"), a fresh
# CANARY_HOME, no behaviours, production serving the seed commit.
fresh() {
  rm -rf "$T/remotes" "$T/canary-home" "$T/reports" "$T/logs" "$T/seed" "$CALLS" "$T/behave" "$T/served" "$T/deps" "$T/vis" "$T/push.log"
  mkdir -p "$(dirname "$BARE")" "$T/behave" "$T/reports"
  git init -q --bare "$BARE"
  if [ "${1:-seed}" = seed ]; then
    git init -q "$T/seed"
    rsync -a "$DOTFILES_DIR/canary/deploy-site/" "$T/seed/"
    git -C "$T/seed" add -A && git -C "$T/seed" commit -q -m seed >/dev/null 2>&1
    git -C "$T/seed" remote add origin "$BARE"
    git -C "$T/seed" push -q origin main >/dev/null 2>&1
    git -C "$T/seed" rev-parse HEAD > "$T/served"
  fi
  : > "$CALLS"
}
run() { # [env assignments…] — runs the canary into $OUT, sets RC
  env CANARY_REMOTE="$BARE" CANARY_URL=https://canary.test CANARY_HOME="$T/canary-home" \
      CANARY_OUT="$T/reports" CANARY_LOGS="$T/logs" CANARY_SETTLE=2 CANARY_POLL=1 DEPLOY="$T/bin/deploy" TODAY=2026-11-29 \
      "$@" bash "$CANARY" > "$OUT" 2>&1
  RC=$?
}
run_args() { # <args…> — as run, with script arguments
  env CANARY_REMOTE="$BARE" CANARY_URL=https://canary.test CANARY_HOME="$T/canary-home" \
      CANARY_OUT="$T/reports" CANARY_LOGS="$T/logs" CANARY_SETTLE=2 CANARY_POLL=1 DEPLOY="$T/bin/deploy" TODAY=2026-11-29 \
      bash "$CANARY" "$@" > "$OUT" 2>&1
  RC=$?
}
remote_count() { git --git-dir="$BARE" rev-list --count main 2>/dev/null || echo 0; }
remote_mode() { git --git-dir="$BARE" show main:canary.txt 2>/dev/null | sed -n 's/^mode=//p'; }
deploys() { grep -c '^deploy ' "$CALLS" 2>/dev/null || true; }
TSV="$T/reports/deploy-canary-2026-11-29.tsv"; MD="$T/reports/deploy-canary-2026-11-29.md"
verdict() { awk -F'\t' -v p="$1" '$1 == p { print $2 }' "$TSV" 2>/dev/null; }
CLONE="$T/canary-home/deploy-canary"

# --- usage ----------------------------------------------------------------------------------------
header "usage"
bash "$CANARY" -h > "$OUT" 2>&1; RC=$?
[ "$RC" = 0 ] && grep -q 'deploy-canary.sh \[--dry-run\]' "$OUT" && pass "-h prints the header, exit 0" || fail "-h rc=$RC"
bash "$CANARY" --bogus > "$OUT" 2>&1; RC=$?
[ "$RC" = 2 ] && pass "an unknown argument exits 2" || fail "unknown arg rc=$RC"
/bin/bash -n "$CANARY" && pass "parses under /bin/bash (3.2)" || fail "does not parse under /bin/bash"

# --- the full run ---------------------------------------------------------------------------------
header "good green, bad held, fix green"
fresh
echo tests-red > "$T/behave/bad"
run
[ "$RC" = 0 ] && pass "exit 0 when all three phases behave" || fail "happy rc=$RC"
[ "$(verdict good)/$(verdict bad)/$(verdict fix)" = green/held/green ] && pass "verdicts: good green, bad held, fix green" \
  || fail "verdicts: $(verdict good)/$(verdict bad)/$(verdict fix)"
grep -q '^\*\*green\*\* — good green · bad held · fix green' "$MD" && pass "the report's state line" || fail "report line: $(grep '^\*\*' "$MD")"
[ "$(deploys)" = 3 ] && [ "$(grep -c -- '--yes --no-padj' "$CALLS")" = 3 ] && pass "deploy ran 3 times, each --yes --no-padj" \
  || fail "deploy calls: $(grep '^deploy' "$CALLS")"
grep -q 'CI=true' "$CALLS" && fail "deploy saw CI set: the site's test.sh would fail locally" || pass "deploy runs with CI unset"
[ "$(remote_count)" = 4 ] && pass "main gained 3 commits on the stand-in remote" || fail "remote commits: $(remote_count)"
[ "$(remote_mode)" = pass ] && pass "main ends on mode=pass" || fail "main ends on mode=$(remote_mode)"
[ "$(cat "$T/served")" = "$(git --git-dir="$BARE" rev-parse main)" ] && pass "production serves main's head" || fail "production serves another commit"
p1="$(stat -f %Lp "$MD" 2>/dev/null || stat -c %a "$MD")"; p2="$(stat -f %Lp "$TSV" 2>/dev/null || stat -c %a "$TSV")"
[ "$p1" = 600 ] && [ "$p2" = 600 ] && pass "both reports are mode 600" || fail "report modes $p1 $p2"
n="$(find "$T/logs" -name 'deploy-*.log' 2>/dev/null | grep -c '/deploy-\(good\|bad\|fix\)\.log$')"
p3="$(stat -f %Lp "$T/logs"/*/deploy-good.log 2>/dev/null || stat -c %a "$T/logs"/*/deploy-good.log 2>/dev/null)"
[ "$n" = 3 ] && [ "$p3" = 600 ] \
  && pass "deploy's log per phase is kept in CANARY_LOGS/<run>/, mode 600" || fail "kept logs: n=$n mode=$p3"
[ "$(git -C "$CLONE" config --get-all credential.helper | tr '\n' '|')" = '|!gh auth git-credential|' ] \
  && pass "the clone resets the helper list and uses gh's login only" || fail "helpers: $(git -C "$CLONE" config --get-all credential.helper | tr '\n' '|')"
[ -z "$(git -C "$CLONE" status --porcelain)" ] && pass "the clone ends clean" || fail "clone dirty"
run_args --summary
[ "$RC" = 0 ] && [ "$(cat "$OUT")" = "$(printf 'INFO\tdeploy canary: good green · bad held · fix green')" ] \
  && pass "--summary: one INFO line on green, and a second run reuses the clone" || fail "summary rc=$RC: $(cat "$OUT")"

header "first run on an empty repo"
fresh empty
echo tests-red > "$T/behave/bad"
run
[ "$RC" = 0 ] && [ "$(remote_count)" = 3 ] && [ "$(verdict bad)" = held ] && pass "an empty canary repo gets main on the first run" \
  || fail "empty rc=$RC commits=$(remote_count) bad=$(verdict bad)"

# --- red: the pipeline did the wrong thing --------------------------------------------------------
header "red phases"
fresh; echo leak > "$T/behave/bad"; run
[ "$RC" = 1 ] && [ "$(verdict bad)" = red ] && grep -q 'production moved to the red commit' "$TSV" \
  && pass "production moving to the red commit is red, exit 1" || fail "leak rc=$RC bad=$(verdict bad)"
[ "$(verdict fix)" = green ] && [ "$(remote_mode)" = pass ] && pass "after a red bad phase the fix still runs; main ends mode=pass" \
  || fail "leak fix=$(verdict fix) mode=$(remote_mode)"

fresh; echo deployed > "$T/behave/bad"; run
[ "$RC" = 1 ] && [ "$(verdict bad)" = red ] && grep -q 'the red commit was deployed' "$TSV" && [ "$(verdict fix)" = green ] \
  && pass "deploy exiting 0 on the red commit is red; the fix runs" || fail "deployed rc=$RC bad=$(verdict bad) fix=$(verdict fix)"

fresh; echo tests-red > "$T/behave/bad"; echo 0 > "$T/deps"; run
[ "$RC" = 1 ] && [ "$(verdict bad)" = red ] && grep -q 'the hold was not exercised' "$TSV" \
  && pass "no Vercel deployment of the red commit is red (the hold was never tested)" || fail "no-deps rc=$RC bad=$(verdict bad)"

fresh; echo late > "$T/behave/bad"; run
[ "$RC" = 1 ] && [ "$(verdict bad)" = red ] && grep -q 'not on the tests check' "$TSV" && [ "$(verdict fix)" = green ] \
  && pass "a refusal on something other than tests, after the push, is red; the fix runs" || fail "late rc=$RC bad=$(verdict bad)"
grep -q 'not on the tests check: timed out after 900s' "$TSV" \
  && pass "a red row names deploy's ✗ reason, not its closing 'stopped' line" || fail "red reason: $(grep '^bad' "$TSV")"

fresh; echo lie > "$T/behave/good"; run
[ "$RC" = 1 ] && [ "$(verdict good)" = red ] && [ "$(verdict bad)" = skipped ] && [ "$(deploys)" = 1 ] \
  && pass "deploy exiting 0 while production serves another commit is red; nothing after it runs" \
  || fail "lie rc=$RC good=$(verdict good) bad=$(verdict bad) deploys=$(deploys)"

fresh; echo late > "$T/behave/good"; run
[ "$RC" = 1 ] && [ "$(verdict good)" = red ] && [ "$(deploys)" = 1 ] && pass "a good commit refused after its push is red" \
  || fail "good late rc=$RC good=$(verdict good)"

run_args --summary
grep -q "^WARN	deploy canary red: " "$OUT" && pass "--summary: a WARN line on red" || fail "red summary: $(cat "$OUT")"

# --- blocked: deploy's own preconditions refused ----------------------------------------------------
header "blocked, not red"
fresh; echo blocked > "$T/behave/good"; before="$(remote_count)"; run
[ "$RC" = 2 ] && [ "$(verdict good)" = blocked ] && [ "$(verdict bad)" = skipped ] && [ "$(deploys)" = 1 ] \
  && pass "a refused precondition is blocked (exit 2), not red, and nothing after it runs" || fail "blocked rc=$RC good=$(verdict good)"
[ "$(remote_count)" = "$before" ] && [ "$(git -C "$CLONE" rev-parse HEAD)" = "$(git --git-dir="$BARE" rev-parse main)" ] \
  && pass "nothing pushed, and the unpushed commit is reset away" || fail "blocked left a commit behind"
grep -q 'newest security audit is 9 days old' "$T/logs"/*/deploy-good.log 2>/dev/null \
  && pass "a blocked run keeps deploy's log, with deploy's own reason" || fail "blocked run kept no log with the reason"
# shellcheck disable=SC2016 # the backticks are markdown code spans
grep -q '| good | blocked | `[0-9a-f]\{12\}` | [0-9]* | deploy refused: newest security audit is 9 days old |' "$MD" \
  && pass "a blocked row names deploy's reason (its ✗ line), not its closing line" || fail "blocked reason: $(grep '| good |' "$MD")"
# shellcheck disable=SC2016 # the backticks are markdown code spans
grep -q '| bad | skipped | `-` | 0 | not run: the good phase is blocked |' "$MD" \
  && pass "a skipped row keeps its columns (an empty commit does not shift them)" || fail "skipped row: $(grep '| bad |' "$MD")"

fresh; echo tests-red > /dev/null; echo blocked > "$T/behave/bad"; run
[ "$RC" = 2 ] && [ "$(verdict good)" = green ] && [ "$(verdict bad)" = blocked ] && [ "$(verdict fix)" = skipped ] && [ "$(deploys)" = 2 ] \
  && pass "a blocked bad phase skips the fix (nothing was pushed)" || fail "bad blocked rc=$RC fix=$(verdict fix) deploys=$(deploys)"

fresh; echo usage > "$T/behave/good"; run
[ "$RC" = 2 ] && [ "$(verdict good)" = blocked ] && pass "deploy exiting 2 is blocked" || fail "usage rc=$RC good=$(verdict good)"

# --- dry run ----------------------------------------------------------------------------------------
header "dry run"
fresh; before="$(remote_count)"; run_args --dry-run
[ "$RC" = 0 ] && [ "$(deploys)" = 1 ] && grep -q -- '--dry-run --no-padj' "$CALLS" && [ "$(remote_count)" = "$before" ] \
  && pass "--dry-run runs deploy --dry-run once and pushes nothing" || fail "dry rc=$RC deploys=$(deploys) remote=$(remote_count)"
grep -q 'dry run: nothing pushed' "$MD" && [ "$(verdict good)" = built ] && pass "the report says dry run" || fail "dry report"
[ "$(git -C "$CLONE" rev-parse HEAD)" = "$(git --git-dir="$BARE" rev-parse main)" ] && pass "the dry run's commit is reset away" \
  || fail "dry run left its commit"

# --- refusals before anything runs -----------------------------------------------------------------
header "refusals"
fresh; echo PUBLIC > "$T/vis"; run
[ "$RC" = 2 ] && [ "$(deploys)" = 0 ] && grep -q 'not PRIVATE' "$OUT" && pass "a PUBLIC canary repo is refused before any deploy" \
  || fail "public rc=$RC deploys=$(deploys)"
fresh; echo fail > "$T/vis"; run
[ "$RC" = 2 ] && [ "$(deploys)" = 0 ] && grep -q 'create it first' "$OUT" && pass "an unreachable repo is a setup error" || fail "unreachable rc=$RC"

fresh; mkdir -p "$CLONE"; git init -q "$CLONE"; git -C "$CLONE" remote add origin "$T/elsewhere.git"
printf 'keep\n' > "$CLONE/marker"; git -C "$CLONE" add marker; git -C "$CLONE" commit -q -m marker >/dev/null 2>&1
run
[ "$RC" = 2 ] && [ "$(deploys)" = 0 ] && grep -q 'it is not reset' "$OUT" && [ -f "$CLONE/marker" ] \
  && pass "a clone whose origin is not the canary is refused and left alone" || fail "foreign clone rc=$RC"

fresh; run VERCEL="$T/nope"
[ "$RC" = 2 ] && [ "$(deploys)" = 0 ] && grep -q 'vercel CLI does not run' "$OUT" \
  && pass "no vercel CLI on PATH is a setup error before any deploy" || fail "no vercel rc=$RC deploys=$(deploys)"
chmod +x "$T/vercel-no-node"; fresh; run VERCEL="$T/vercel-no-node"
[ "$RC" = 2 ] && [ "$(deploys)" = 0 ] && grep -q 'vercel CLI does not run' "$OUT" \
  && pass "a vercel CLI that cannot find node is a setup error (2026-12-06)" || fail "no node rc=$RC deploys=$(deploys)"

fresh; mkdir -p "$T/canary-home/run.lock"; run
[ "$RC" = 2 ] && [ "$(deploys)" = 0 ] && grep -q 'another run holds' "$OUT" && pass "a held lock stops a second run" || fail "lock rc=$RC"
rmdir "$T/canary-home/run.lock"

fresh; mkdir -p "$T/gitrepo/.git"; run CANARY_OUT="$T/gitrepo/reports"
[ "$RC" = 3 ] && [ ! -s "$CALLS" ] && pass "an output dir inside a git repo is refused before anything runs" || fail "git out rc=$RC"

# --- static ------------------------------------------------------------------------------------------
header "static"
grep -nE 'git[^#]* push|--no-verify|vercel promote|SECURITY_GATE_BYPASS' "$CANARY" | grep -vE '^[0-9]+: *#' > "$OUT"
[ ! -s "$OUT" ] && pass "the script never pushes itself, never skips hooks, never promotes" || fail "forbidden lines: $(cat "$OUT")"
grep -q '^CANARY_REPO="pieteradejong/deploy-canary"$' "$CANARY" && ! grep -q 'CANARY_REPO:-' "$CANARY" \
  && pass "the canary repo is fixed, not taken from the environment" || fail "CANARY_REPO is overridable"

echo ""
echo -e "${BOLD}── Summary ──${NC}"
echo -e "  ${GREEN}Passed${NC}: $PASS_COUNT"
echo -e "  ${RED}Failed${NC}: $FAIL_COUNT"
[ "$FAIL_COUNT" = 0 ]
