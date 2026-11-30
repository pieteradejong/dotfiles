#!/usr/bin/env bash
#
# test-security-tools.sh — tests for everything around the gate:
#
#   claude/hooks/guard-git-bypass.sh    the assistant cannot switch the gate off
#   claude/hooks/guard-github-write.sh  the assistant cannot write content past it
#                                       through the GitHub API
#   scripts/github-security-sweep.sh    GitHub settings sweep (stub gh, no network)
#   scripts/security-audit.sh           the weekly audit (--quick, stub gh)
#   scripts/audit-dashboard.py          the local HTML dashboard over the audit output
#   scripts/audit/50-gate.sh            dotaudit's gate module
#   scripts/sync-dotfiles.sh            the sanitizers that keep personal values
#                                       out of this PUBLIC repo on the way in
#
# Run: ./scripts/test-security-tools.sh [--verbose]     Exit: 0 all passed, 1 otherwise.
#
# shellcheck disable=SC2015 # `cond && pass || fail` is safe here: pass/fail always return 0

set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DOTFILES_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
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

T="$(mktemp -d "${TMPDIR:-/tmp}/security-tools-test.XXXXXX")"
trap 'rm -rf "$T"' EXIT
OUT="$T/out"; : > "$OUT"
REAL_PATH="$PATH"
first() { local f; for f in "$@"; do [ -e "$f" ] && { printf '%s' "$f"; return 0; }; done; return 1; }

# ================================================================================
header "guard-git-bypass.sh (Claude Code PreToolUse hook)"
GUARD="$DOTFILES_DIR/claude/hooks/guard-git-bypass.sh"
guard() { # <expected exit> <command string>
  local want="$1" c="$2" rc json
  if command -v jq >/dev/null 2>&1; then json="$(jq -n --arg c "$c" '{tool_name: "Bash", tool_input: {command: $c}}')"
  else json="{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"$c\"}}"; fi
  printf '%s' "$json" | "$GUARD" > "$OUT" 2>&1; rc=$?
  if [ "$rc" = "$want" ]; then pass "$([ "$want" = 2 ] && echo denies || echo allows): $c"
  else fail "$([ "$want" = 2 ] && echo 'should deny' || echo 'should allow'): $c (exit $rc)"; fi
}
guard 2 'git commit --no-verify -m x'
guard 2 'git push --no-verify origin main'
guard 2 'git commit --no-veri -m x'
guard 2 "git commit '--no-verify' -m x"
guard 2 'git commit -nm "msg"'
guard 2 'git commit -n'
guard 2 'git -C repo commit -an -m x'
guard 2 'cd repo && git commit -m x -n'
guard 2 'SECURITY_GATE_BYPASS="because" git push'
guard 2 'export SECURITY_GATE_BYPASS=x'
guard 2 'SECURITY_GATE_CACHE_DIR=/tmp git push'
guard 2 'git config --global core.hooksPath /tmp/h'
guard 2 'git -c core.hooksPath=/dev/null commit -m x'
guard 2 'git config hook.security-gate-commit.enabled false'
guard 2 'git -c hook.security-gate-push.enabled=false push'
guard 2 'git config --global --unset-all hook.security-gate-commit.command'
guard 2 'git config --global --remove-section hook.security-gate-commit'
guard 2 'GIT_CONFIG_GLOBAL=/dev/null git commit -m x'
guard 2 'GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=x GIT_CONFIG_VALUE_0=y git push'
guard 2 'HOME=/tmp git commit -m x'
guard 2 '/usr/bin/git commit -m x'
guard 0 'git commit -m "fix -n flag parsing"'
guard 0 "git commit -m 'document --no-verify in the policy'"
guard 0 'git commit -m x'
guard 0 'git commit --amend --no-edit'
guard 0 'git push origin main'
guard 0 'git log --oneline -n 5'
guard 0 'git status'
guard 0 'git hook list pre-commit'
guard 0 'git commit-tree HEAD^{tree} -m x'
guard 0 '/opt/homebrew/bin/git commit -m x'
guard 0 'grep -rn -- --no-verify docs'
guard 0 'npm run build -- -n'
guard 0 'ls -la'
printf '{"tool_name":"Read","tool_input":{"file_path":"/x"}}' | "$GUARD" > "$OUT" 2>&1 && pass "allows non-Bash tool input" || fail "non-Bash tool input was denied"
printf '%s' '{"tool_name":"Bash","tool_input":{"command":"git commit --no-verify"}}' | "$GUARD" > "$OUT" 2>&1
grep -q 'Blocked by guard-git-bypass' "$OUT" && pass "denial explains itself on stderr" || fail "denial message missing"

# ================================================================================
header "guard-github-write.sh (Claude Code PreToolUse hook)"
WGUARD="$DOTFILES_DIR/claude/hooks/guard-github-write.sh"
wguard() { # <expected exit> <command string>
  local want="$1" c="$2" rc json
  json="$(jq -n --arg c "$c" '{tool_name: "Bash", tool_input: {command: $c}}')"
  printf '%s' "$json" | "$WGUARD" > "$OUT" 2>&1; rc=$?
  if [ "$rc" = "$want" ]; then pass "$([ "$want" = 2 ] && echo denies || echo allows): $c"
  else fail "$([ "$want" = 2 ] && echo 'should deny' || echo 'should allow'): $c (exit $rc)"; fi
}
wmcp() { # <expected exit> <tool name>
  local want="$1" t="$2" rc
  jq -n --arg t "$t" '{tool_name: $t, tool_input: {owner: "o", repo: "r", path: "f", content: "x"}}' \
    | "$WGUARD" > "$OUT" 2>&1; rc=$?
  if [ "$rc" = "$want" ]; then pass "$([ "$want" = 2 ] && echo denies || echo allows) MCP: $t"
  else fail "$([ "$want" = 2 ] && echo 'should deny' || echo 'should allow') MCP: $t (exit $rc)"; fi
}
wguard 2 'gh api -X PUT repos/o/r/contents/README.md -f message=x -f content=eA=='
wguard 2 'gh api --method PUT repos/o/r/contents/a/b.txt --input body.json'
wguard 2 'gh api repos/o/r/contents/f.txt -f message=x -f content=eA=='
wguard 2 'gh api -X POST repos/o/r/git/blobs -f content=x'
wguard 2 'gh api -X POST repos/o/r/git/trees --input t.json'
wguard 2 'gh api -X POST repos/o/r/git/commits --input c.json'
wguard 2 'gh api -X PATCH repos/o/r/git/refs/heads/main -f sha=abc'
wguard 2 'gh api -X POST repos/o/r/git/tags --input t.json'
wguard 2 'gh api -X POST repos/o/r/releases -f tag_name=v1'
wguard 2 'gh api -X POST gists --input g.json'
wguard 2 'gh api -X DELETE repos/o/r/contents/f.txt -f sha=abc -f message=x'
wguard 2 'gh gist create notes.md --public'
wguard 2 'gh gist edit abc123 -a more.md'
wguard 2 'gh release create v1.0 dist/app.zip'
wguard 2 'gh release upload v1.0 dist/app.zip'
wguard 2 'curl -X PUT -H "Accept: application/json" https://api.github.com/repos/o/r/contents/f -d @body.json'
wguard 2 'curl --data @b.json https://api.github.com/gists'
wguard 2 'curl -T app.zip "https://uploads.github.com/repos/o/r/releases/1/assets?name=app.zip"'
wguard 2 'wget --method=PUT --body-file=b.json https://api.github.com/repos/o/r/contents/f'
wguard 0 'gh api repos/o/r'
wguard 0 'gh api -X GET repos/o/r/contents/README.md'
wguard 0 'gh api repos/o/r/contents/README.md --jq .sha'
wguard 0 'gh api -X GET search/code -f q=needle'
wguard 0 'gh pr view 12'
wguard 0 'gh repo create x --private --source . --push'
wguard 0 'gh api -X PATCH repos/o/r --input - <<< {"security_and_analysis":{"secret_scanning":{"status":"enabled"}}}'
wguard 0 'curl -s https://api.github.com/repos/o/r'
wguard 0 'git push origin main'
wguard 0 'ls -la'
wmcp 2 'mcp__plugin_engineering_github__create_or_update_file'
wmcp 2 'mcp__github__push_files'
wmcp 2 'mcp__github__create_gist'
wmcp 2 'mcp__github__create_release'
wmcp 2 'mcp__github__update_ref'
wmcp 0 'mcp__github__get_file_contents'
wmcp 0 'mcp__github__list_pull_requests'
wmcp 0 'mcp__claude_ai_Google_Drive__create_file'
printf '{"tool_name":"Read","tool_input":{"file_path":"/x"}}' | "$WGUARD" > "$OUT" 2>&1 && pass "allows non-Bash tool input" || fail "non-Bash tool input was denied"
printf '%s' '{"tool_name":"Bash","tool_input":{"command":"gh gist create x"}}' | "$WGUARD" > "$OUT" 2>&1
grep -q 'Blocked by guard-github-write' "$OUT" && pass "denial explains itself on stderr" || fail "denial message missing"
SET="$DOTFILES_DIR/claude/settings.json"
jq -e '[.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[].command] | any(test("guard-github-write\\.sh$"))' "$SET" >/dev/null \
  && pass "settings.json registers guard-github-write for Bash" || fail "guard-github-write not registered for Bash"
jq -e '[.hooks.PreToolUse[] | select(.matcher == "mcp__.*github.*") | .hooks[].command] | any(test("guard-github-write\\.sh$"))' "$SET" >/dev/null \
  && pass "settings.json registers guard-github-write for GitHub MCP tools" || fail "guard-github-write not registered for GitHub MCP tools"

# ================================================================================
header "github-security-sweep.sh (stub gh)"
SWEEP="$DOTFILES_DIR/scripts/github-security-sweep.sh"
S="$T/sweep"; mkdir -p "$S/bin" "$S/state" "$S/out"
printf 'skip:do-not-touch:fixture\n' > "$S/skiplist.conf"
# State per repo: ss (secret scanning+push protection) and dep (alerts).
printf 'enabled\tenabled\n'         > "$S/state/pub-ok.ss";      echo enabled  > "$S/state/pub-ok.dep"
printf 'disabled\tdisabled\n'       > "$S/state/pub-drift.ss";   echo disabled > "$S/state/pub-drift.dep"
printf 'unavailable\tunavailable\n' > "$S/state/priv.ss";        echo disabled > "$S/state/priv.dep"
printf 'unavailable\tunavailable\n' > "$S/state/do-not-touch.ss"; echo disabled > "$S/state/do-not-touch.dep"
cat > "$S/bin/gh" <<EOF
#!/bin/bash
echo "\$*" >> "$S/calls"
st="$S/state"
case "\$*" in
  "auth status"*) exit 0 ;;
  "repo list"*)
    printf 'pub-ok\towner/pub-ok\tPUBLIC\tfalse\tfalse\towner\n'
    printf 'pub-drift\towner/pub-drift\tPUBLIC\tfalse\tfalse\towner\n'
    printf 'priv\towner/priv\tPRIVATE\tfalse\tfalse\towner\n'
    printf 'a-fork\towner/a-fork\tPUBLIC\ttrue\tfalse\towner\n'
    printf 'old\towner/old\tPUBLIC\tfalse\ttrue\towner\n'
    printf 'do-not-touch\towner/do-not-touch\tPRIVATE\tfalse\tfalse\towner\n'
    printf 'theirs\tsomeone/theirs\tPUBLIC\tfalse\tfalse\tsomeone\n'
    exit 0 ;;
  "api -X PATCH repos/owner/"*) r="\${4#repos/owner/}"; printf 'enabled\tenabled\n' > "\$st/\$r.ss"; exit 0 ;;
  "api -X PUT repos/owner/"*"/vulnerability-alerts"*) r="\${4#repos/owner/}"; r="\${r%/vulnerability-alerts}"; echo enabled > "\$st/\$r.dep"; exit 0 ;;
  "api repos/owner/"*"/vulnerability-alerts"*) r="\${2#repos/owner/}"; r="\${r%/vulnerability-alerts}"; [ "\$(cat "\$st/\$r.dep")" = enabled ]; exit \$? ;;
  "api repos/owner/"*) r="\${2#repos/owner/}"; cat "\$st/\$r.ss"; exit 0 ;;
esac
exit 1
EOF
chmod +x "$S/bin/gh"
sweep() { PATH="$S/bin:$REAL_PATH" SKIPLIST_FILE="$S/skiplist.conf" "$SWEEP" --owner owner --out "$S/out" "$@" > "$OUT" 2>&1; }

: > "$S/calls"; sweep; rc=$?
[ "$rc" = 0 ] && pass "dry run exits 0" || fail "dry run exit $rc"
grep -q 'owner/pub-drift.*would change' "$OUT" && pass "dry run reports the drifted public repo" || fail "dry run missed pub-drift"
grep -q 'owner/priv.*enable-dependabot-alerts' "$OUT" && pass "private repo: only Dependabot alerts planned" || fail "private repo plan wrong"
grep -q 'owner/priv.*enable-secret-scanning' "$OUT" && fail "private repo should not get a secret-scanning change" || pass "secret scanning not attempted on private repo"
grep -qE 'PATCH|PUT' "$S/calls" && fail "dry run made changes" || pass "dry run makes no changes"
grep -q 'a-fork\|owner/old\|someone/theirs' "$S/calls" && fail "forks/archived/other owners were queried" || pass "forks, archived and other owners' repos are never touched"
grep -q 'repos/owner/do-not-touch' "$S/calls" && fail "skip-listed repo was queried" || pass "skip-listed repo is never queried"
tsv="$(first "$S"/out/github-security-*.tsv)"
[ -n "$tsv" ] && pass "TSV report written" || fail "no TSV report"
perm="$(stat -f %Lp "$tsv" 2>/dev/null || stat -c %a "$tsv" 2>/dev/null)"
[ "$perm" = 600 ] && pass "TSV report is mode 600" || fail "TSV mode $perm"

sweep --check; rc=$?
[ "$rc" = 1 ] && pass "--check exits 1 on drift" || fail "--check exit $rc"

: > "$S/calls"; sweep --apply; rc=$?
[ "$rc" = 0 ] && pass "--apply exits 0" || fail "--apply exit $rc"
grep -q 'api -X PATCH repos/owner/pub-drift' "$S/calls" && pass "--apply PATCHes the drifted public repo" || fail "no PATCH for pub-drift"
[ "$(grep -c 'api -X PATCH' "$S/calls")" = 1 ] && pass "--apply PATCHes nothing else" || fail "unexpected PATCH calls"
grep -q 'api -X PUT repos/owner/priv/vulnerability-alerts' "$S/calls" && pass "--apply enables alerts on the private repo" || fail "no alerts PUT for priv"
grep -q 'pub-ok.*-X\|-X.*pub-ok' "$S/calls" && fail "compliant repo was modified" || pass "compliant repo is left alone"

sweep --check; rc=$?
[ "$rc" = 0 ] && pass "--check exits 0 after --apply" || fail "--check after apply exit $rc"

PATH="$S/bin:$REAL_PATH" SKIPLIST_FILE="$S/missing.conf" "$SWEEP" --owner owner --out "$S/out" > "$OUT" 2>&1; rc=$?
[ "$rc" = 2 ] && pass "missing skip list fails closed (exit 2)" || fail "missing skip list exit $rc"
git init -q "$S/repo-out"
sweep --out "$S/repo-out"; rc=$?
[ "$rc" = 3 ] && pass "refuses to write its report into a git repo" || fail "report into git repo exit $rc"

# ================================================================================
header "security-audit.sh --quick (stub gh, fixture workspace)"
A="$T/audit"; mkdir -p "$A/bin" "$A/home" "$A/dev/projects" "$A/out"
cat > "$A/bin/gh" <<'EOF'
#!/bin/bash
case "$*" in
  "auth status"*)   echo "  - Token scopes: 'repo'"; exit 0 ;;
  "api user/keys --jq length"*) echo 2; exit 0 ;;
  "api user/keys"*) echo "2024-01-01T00:00:00Z"; exit 0 ;;
  "repo list"*)     exit 0 ;;
esac
exit 1
EOF
# A previous full report to diff against: one finding this run will repeat
# (the loose recovery-codes file), one it will not (resolved), and one under
# section 4, which --quick skips and so must not count as resolved. The dated
# path inside it must be masked, not compared.
cat > "$A/out/security-audit-2020-01-01.md" <<'EOF2'
# Weekly security & privacy audit — 2020-01-01

**3 FAIL · 0 WARN · 0 info** · generated 2020-01-01 10:00 by `dotfiles/scripts/security-audit.sh`

## Since last run (2019-12-25)

- **1 new** · 0 resolved · 2 unchanged

New:

- FAIL: this line is in the delta section and must never be compared

## 1. Commit/push gate

- gate installed and intact

## 2. Local repos (dotaudit)

- **FAIL** dotaudit: 99 FAIL, 9 WARN — see /x/audit-2020-01-01.md

## 4. GitHub repos with no local clone

- **FAIL** example/skipped-section (PUBLIC): gitleaks reports 1 secret(s) in history — rotate, then decide on the repo

## 6. Credential-shaped files outside version control

- **FAIL** outside any repo, no version control and no guard: github-recovery-codes.txt
- **FAIL** outside any repo, no version control and no guard: a-file-that-was-removed.pem
EOF2
# A newer --quick report must not be picked as the baseline.
printf '# Weekly security & privacy audit — 2020-02-02\n\n**0 FAIL · 0 WARN · 0 info** · generated 2020-02-02 (--quick)\n\n## 1. Commit/push gate\n\n- ok\n' > "$A/out/security-audit-2020-02-02.md"
chmod +x "$A/bin/gh"
# Stub template-versions.py: one template with drift, one current, a fetch that failed (exit 2).
cat > "$A/bin/template-versions" <<'EOF2'
#!/bin/bash
[ "$1" = --summary ] && [ "$2" = --out ] || exit 9
printf 'WARN\tweb: 1 major · 2 minor · 0 patch to take (1 held) — template-versions.py --apply --template web\n'
printf 'INFO\tpy: packages current (0 held)\n'
echo "fetch failed: example" >&2
exit 2
EOF2
chmod +x "$A/bin/template-versions"
# Stub model-versions.py: one role with a newer candidate, one without. Every audit run below
# uses it, so section 9 never reaches ollama.com from a test.
cat > "$A/bin/model-versions" <<'EOF2'
#!/bin/bash
[ "$1" = --summary ] && [ "$2" = --out ] || exit 9
printf 'WARN\tembed `vec:0.6b`: newer local candidate(s): vec-2:740m (1 GB, 2026-10-15)\n'
printf 'INFO\treasoner `big:27b`: nothing newer fits 24 GB\n'
exit 1
EOF2
chmod +x "$A/bin/model-versions"
export MODEL_VERSIONS="$A/bin/model-versions"
# Stub hf-models.sh: one org with a new release, exit 1. Section 9 never reaches huggingface.co.
cat > "$A/bin/hf-models" <<'EOF2'
#!/bin/bash
[ "$1" = --summary ] && [ "$2" = --out ] || exit 9
printf 'WARN\tHF Lab: 1 new release(s) in 14 days: Lab/Good-27B (27B, 2030-01-01, Ollama: not yet)\n'
exit 1
EOF2
chmod +x "$A/bin/hf-models"
export HF_MODELS="$A/bin/hf-models"
# Stub latest-deps.py: section 10 only reads the newest report, so --summary is all it is asked.
cat > "$A/bin/latest-deps" <<'EOF2'
#!/bin/bash
[ "$1" = --summary ] || exit 9
printf 'WARN\tweb: broken-by-latest (see latest-deps-2030-01-05.tsv)\n'
printf 'INFO\tlatest-deps 2030-01-05: 1 broken-by-latest · 3 ok\n'
EOF2
chmod +x "$A/bin/latest-deps"
export LATEST_DEPS="$A/bin/latest-deps"
# Stub ci-status.py: section 11 asks for --summary --out <dir>; one security red (FAIL), one
# other red (WARN), the counts (INFO). Logs its args so the test can check the out dir.
cat > "$A/bin/ci-status" <<EOF2
#!/bin/bash
echo "\$*" >> "$A/ci-status.calls"
[ "\$1" = --summary ] && [ "\$2" = --out ] || exit 9
printf 'FAIL\tCI red: leaky — security (failure: security / gitleaks → Scan full history)\n'
printf 'WARN\tCI red: webapp — CI (failure: tests → Test suite)\n'
printf 'INFO\tCI: 2 red · 5 green (of 7 own repos)\n'
exit 1
EOF2
chmod +x "$A/bin/ci-status"
export CI_STATUS="$A/bin/ci-status"
printf 'recovery\n' > "$A/dev/github-recovery-codes.txt"
git init -q "$A/dev/projects/app"
printf 'x\n' > "$A/dev/projects/app/deploy.key"
printf 'KEY=\n' > "$A/dev/projects/app/.env.example"
mkdir -p "$A/dev/templates/stack/variant" "$A/dev/templates/loose"
printf '.env\n.env.*\n!.env.template\n' > "$A/dev/templates/stack/.gitignore"
printf 'SECRET=x\n' > "$A/dev/templates/stack/variant/.env.production"
printf 'SECRET=x\n' > "$A/dev/templates/loose/.env"
cat > "$A/home/.gitconfig" <<EOF
[user]
    email = t@users.noreply.github.com
[hook "security-gate-commit"]
    event = pre-commit
    command = $DOTFILES_DIR/security/gate.sh pre-commit
[hook "security-gate-push"]
    event = pre-push
    command = $DOTFILES_DIR/security/gate.sh pre-push
EOF
HOME="$A/home" GIT_CONFIG_GLOBAL="$A/home/.gitconfig" GIT_CONFIG_NOSYSTEM=1 DEV_ROOT="$A/dev" \
  SKIPLIST_FILE="$S/skiplist.conf" SECURITY_GATE_BYPASS_LOG="$A/bypass.log" PATH="$A/bin:$REAL_PATH" \
  TEMPLATE_VERSIONS="$A/bin/template-versions" \
  "$DOTFILES_DIR/scripts/security-audit.sh" --quick --templates --no-notify --out "$A/out" > "$OUT" 2>&1
rc=$?
report="$(find "$A/out" -name 'security-audit-*.md' -newer "$A/out/security-audit-2020-02-02.md" | head -1)"
[ -n "$report" ] && pass "report written" || fail "no report written"
grep -q '^## Since last run (2020-01-01)$' "$report" 2>/dev/null \
  && pass "delta section names the newest full report as its baseline (skips the --quick one)" \
  || fail "delta baseline wrong or missing"
# This run's FAIL/WARN lines, minus the one repeated from the baseline, are the new ones.
n_now="$(grep -cE '^- \*\*(FAIL|WARN)\*\* ' "$report" 2>/dev/null | tr -d ' ')"
grep -qE "^- \*\*$((n_now - 1)) new\*\* · 1 resolved · 1 unchanged \(sections 2 and 4 not compared: --quick\)$" "$report" 2>/dev/null \
  && pass "delta counts: $((n_now - 1)) new, 1 resolved, 1 unchanged, sections 2 and 4 excluded under --quick" \
  || fail "delta counts wrong (expected $((n_now - 1)) new · 1 resolved · 1 unchanged)"
grep -q '^- FAIL: outside any repo, no version control and no guard: a-file-that-was-removed.pem$' "$report" 2>/dev/null \
  && pass "resolved finding is listed without the **FAIL** marker" || fail "resolved finding not listed"
grep -q 'skipped-section' "$report" 2>/dev/null && fail "a section-4 finding counted as resolved under --quick" \
  || pass "a section-4 finding from the baseline is not counted as resolved under --quick"
grep -q 'must never be compared' "$report" 2>/dev/null && fail "the baseline's own delta list leaked into the comparison" \
  || pass "the baseline's own delta list is not compared"
grep -q 'FAIL (.* new, 1 resolved)' "$OUT" && pass "terminal summary carries the new/resolved counts" || fail "terminal summary lacks new/resolved"
[ "$rc" = 1 ] && pass "exits 1 when there is a FAIL" || fail "exit $rc, expected 1"
[ -s "$A/out/dashboard.html" ] && grep -q '^Dashboard: ' "$OUT" && pass "audit run regenerates the dashboard" || fail "no dashboard after the audit run"
grep -q 'FAIL\*\* outside any repo.*github-recovery-codes.txt' "$report" 2>/dev/null && pass "loose credential file outside any repo is a FAIL" || fail "loose file outside repo not reported"
grep -q 'WARN\*\* untracked and NOT ignored.*projects/app/deploy.key' "$report" 2>/dev/null && pass "untracked, unignored key inside a repo is a WARN" || fail "untracked key not reported"
grep -q '\.env\.example' "$report" 2>/dev/null && fail ".env.example was reported" || pass ".env.example is not reported"
grep -q '^- outside any repo, but ignored by templates/stack/.gitignore.*templates/stack/variant/.env.production' "$report" 2>/dev/null \
  && pass "env file outside a repo but covered by an ancestor .gitignore is info, not FAIL" || fail "covered env file not reported as info"
grep -q 'FAIL\*\* outside any repo.*templates/loose/.env' "$report" 2>/dev/null \
  && pass "env file outside a repo with no covering .gitignore is a FAIL" || fail "uncovered env file not a FAIL"
[ -z "$(find "$A/dev/templates" -name '.git' 2>/dev/null)" ] && pass "gitignore coverage check writes nothing into the scanned tree" || fail "a .git appeared under the scanned tree"
grep -q '## 3. GitHub repo settings' "$report" 2>/dev/null && pass "report has the GitHub settings section" || fail "GitHub section missing"
grep -q 'skipped (--quick)' "$report" 2>/dev/null && pass "--quick skips the slow steps and says so" || fail "--quick not reflected"
grep -q 'SSH keys on the account: 2' "$report" 2>/dev/null && pass "account section lists SSH key count" || fail "account section missing SSH keys"
grep -q '^## 8. Template dependency drift$' "$report" 2>/dev/null && pass "report has the template drift section (--templates under --quick)" || fail "section 8 missing"
grep -q '^- \*\*WARN\*\* web: 1 major · 2 minor' "$report" 2>/dev/null && pass "a template with drift is a WARN" || fail "template drift WARN missing"
grep -q '^- py: packages current (0 held)$' "$report" 2>/dev/null && pass "a current template is info" || fail "current template not info"
grep -q 'WARN\*\* template-versions.py exit 2 — the check is incomplete: fetch failed: example' "$report" 2>/dev/null \
  && pass "a failed fetch makes the section say it is incomplete" || fail "incomplete check not reported"
grep -q '^## 9. Local model lineup$' "$report" 2>/dev/null && pass "report has the model lineup section, under --quick too" || fail "section 9 missing"
grep -q '^## 10. Projects against latest stable$' "$report" 2>/dev/null && pass "report has the latest-stable section, under --quick too" || fail "section 10 missing"
grep -q '^- \*\*WARN\*\* web: broken-by-latest' "$report" 2>/dev/null && pass "a project broken by latest stable is a WARN" || fail "latest-deps WARN missing"
grep -q '^## 11. CI status$' "$report" 2>/dev/null && pass "report has the CI status section, under --quick too" || fail "section 11 missing"
grep -q '^- \*\*FAIL\*\* CI red: leaky — security' "$report" 2>/dev/null && pass "a red security workflow is a FAIL" || fail "CI security FAIL missing"
grep -q '^- \*\*WARN\*\* CI red: webapp — CI' "$report" 2>/dev/null && pass "another red repo is a WARN" || fail "CI red WARN missing"
grep -q '^- CI: 2 red · 5 green (of 7 own repos)$' "$report" 2>/dev/null && pass "CI counts are info" || fail "CI counts missing"
grep -q -- "--summary --out $A/out/ci-status" "$A/ci-status.calls" 2>/dev/null && pass "ci-status writes under the audit's out dir" || fail "ci-status out dir: $(cat "$A/ci-status.calls" 2>/dev/null)"
# shellcheck disable=SC2016 # the backticks are literal markdown
grep -q '^- \*\*WARN\*\* embed `vec:0.6b`: newer local candidate(s): vec-2:740m' "$report" 2>/dev/null \
  && pass "a newer local model candidate is a WARN" || fail "model candidate WARN missing"
# shellcheck disable=SC2016 # the backticks are literal markdown
grep -q '^- reasoner `big:27b`: nothing newer fits 24 GB$' "$report" 2>/dev/null \
  && pass "a role with nothing newer is info" || fail "model info line missing"
grep -q 'model-versions.py exit' "$report" 2>/dev/null && fail "exit 1 (candidates found) was reported as an incomplete check" \
  || pass "exit 1 (candidates found) is not an incomplete check"
grep -q '^- \*\*WARN\*\* HF Lab: 1 new release(s) in 14 days: Lab/Good-27B' "$report" 2>/dev/null \
  && pass "a new open-weight release on Hugging Face is a WARN in section 9" || fail "HF release WARN missing"
grep -q 'hf-models.sh exit' "$report" 2>/dev/null && fail "hf-models exit 1 (releases found) was reported as an incomplete check" \
  || pass "hf-models exit 1 (releases found) is not an incomplete check"
# shellcheck disable=SC2016 # the backticks are literal markdown
grep -q '^- full table: `hf-models-' "$report" 2>/dev/null && pass "section 9 points to the HF table" || fail "HF table pointer missing"
perm="$(stat -f %Lp "$report" 2>/dev/null || stat -c %a "$report" 2>/dev/null)"
[ "$perm" = 600 ] && pass "report is mode 600" || fail "report mode $perm"
mkdir -p "$A/plain"; cp "$A/out/security-audit-2020-01-01.md" "$A/plain/"
HOME="$A/home" DEV_ROOT="$A/dev" PATH="$A/bin:$REAL_PATH" TEMPLATE_VERSIONS=/nonexistent \
  "$DOTFILES_DIR/scripts/security-audit.sh" --quick --no-notify --out "$A/plain" > "$OUT" 2>&1
plain="$(find "$A/plain" -name 'security-audit-*.md' ! -name '*2020-01-01*' | head -1)"
grep -A2 '^## 8. Template dependency drift$' "$plain" 2>/dev/null | grep -q 'skipped (--quick)' \
  && grep -q 'sections 2, 4 and 8 not compared: --quick' "$plain" \
  && pass "plain --quick skips section 8 and leaves it out of the delta" || fail "section 8 not skipped under plain --quick"
mkdir -p "$A/first"
HOME="$A/home" DEV_ROOT="$A/dev" PATH="$A/bin:$REAL_PATH" "$DOTFILES_DIR/scripts/security-audit.sh" --quick --no-notify --out "$A/first" > "$OUT" 2>&1
grep -q 'first full report in' "$(first "$A"/first/security-audit-*.md)" 2>/dev/null \
  && pass "a run with no previous report says so instead of diffing" || fail "first-run delta message missing"
git init -q "$A/repo-out"
HOME="$A/home" DEV_ROOT="$A/dev" PATH="$A/bin:$REAL_PATH" "$DOTFILES_DIR/scripts/security-audit.sh" --quick --no-notify --out "$A/repo-out" > "$OUT" 2>&1; rc=$?
[ "$rc" = 3 ] && pass "refuses to write its report into a git repo" || fail "report into git repo exit $rc"

# ================================================================================
header "gitleaks-ack.sh (acknowledged history hits, step 4)"
# Invented fingerprints and repo names; no git, no real report.
# shellcheck source-path=SCRIPTDIR
# shellcheck source=../security/lib/gitleaks-ack.sh
. "$DOTFILES_DIR/security/lib/gitleaks-ack.sh"
G="$T/gack"; mkdir -p "$G"
printf '[{"RuleID":"generic-api-key","Fingerprint":"aaaa1111:js/app.js:generic-api-key:2"},{"RuleID":"generic-api-key","Fingerprint":"bbbb2222:README.md:generic-api-key:9"},{"RuleID":"twitter-api-key","Fingerprint":"cccc3333:.bashrc:twitter-api-key:4"}]' > "$G/r.json"
printf '# comment\n\nowner/demo\taaaa1111:js/app.js:generic-api-key:2\tXX-1\t2020-01-01\nowner/demo\tbbbb2222:README.md:generic-api-key:9\tXX-2\t2020-01-01\nowner/other\tcccc3333:.bashrc:twitter-api-key:4\tXX-3\t2020-01-01\n' > "$G/ack.tsv"
out="$(gitleaks_ack_split "$G/r.json" "$G/ack.tsv" owner/demo)"
[ "$out" = "1 2 XX-1,XX-2" ] && pass "two acknowledged, one new hit still counted as new" || fail "split gave '$out', want '1 2 XX-1,XX-2'"
out="$(gitleaks_ack_split "$G/r.json" "$G/ack.tsv" owner/third)"
[ "$out" = "3 0 -" ] && pass "rows for another repo acknowledge nothing" || fail "other-repo split gave '$out'"
out="$(gitleaks_ack_split "$G/r.json" "$G/missing.tsv" owner/demo)"
[ "$out" = "3 0 -" ] && pass "missing ack file: every hit is new" || fail "missing-file split gave '$out'"
: > "$G/empty.json"; out="$(gitleaks_ack_split "$G/empty.json" "$G/ack.tsv" owner/demo)"
[ "$out" = "0 0 -" ] && pass "empty report: nothing to count" || fail "empty-report split gave '$out'"
printf 'not json' > "$G/bad.json"
gitleaks_ack_split "$G/bad.json" "$G/ack.tsv" owner/demo >/dev/null && fail "unreadable report should return 1" || pass "unreadable report returns 1 (audit falls back to counting every hit)"

# ================================================================================
header "audit-dashboard.py (fixture reports)"
DB="$T/dash"; mkdir -p "$DB/reports" "$DB/home"
DASH="$DOTFILES_DIR/scripts/audit-dashboard.py"
for d in 2026-01-04:2:1 2026-01-11:3:0; do
  day="${d%%:*}"; rest="${d#*:}"; nf="${rest%%:*}"; nw="${rest#*:}"
  {
    printf '# Weekly security & privacy audit — %s\n\n' "$day"
    printf '**%s FAIL · %s WARN · 4 info** · generated %s 10:00\n\n## 1. Commit/push gate\n\n- gate installed and intact\n\n' "$nf" "$nw" "$day"
    printf '## 2. Local repos (dotaudit)\n\n- **FAIL** dotaudit: 3 FAIL, 1 WARN\n\n'
    printf '## 4. GitHub repos with no local clone\n\n- **FAIL** owner/old-thing (PUBLIC): gitleaks reports 2 secret(s) in history\n'
  } > "$DB/reports/security-audit-$day.md"
done
printf 'FAIL\tprivacy\talpha\taws-access-key\tsrc/a.py:3\nWARN\tgit\talpha\tdirty-tree\t1 path\nINFO\tgit\tbeta\tdirty-tree\tx\n' > "$DB/reports/findings-2026-01-04.tsv"
printf 'FAIL\tprivacy\talpha\taws-access-key\tsrc/a.py:3\nFAIL\tpolicy\tbeta\tno-security-ci\tno workflow\nFAIL\tgit\tgamma\tmade-up-check\t<script>alert(1)</script>\nWARN\tpolicy\tbeta\tunpinned-deps\tpackage.json\n' > "$DB/reports/findings-2026-01-11.tsv"
# A newer partial run (D98): if the dashboard counted it, the dotaudit tile below would read 0, not 3.
printf 'INFO\tlaunchd\tcom.example.job\tlaunchd-source-drift\tdiffers\n' > "$DB/reports/findings-2026-01-12-launchd.tsv"
cat > "$DB/cleanup.log" <<'EOF'
  Weekly disk cleanup - Sun Jan  4 09:00:05 EST 2026
--- npm cache ---
Before: 2.0G
After:  512M
--- Trash (items older than 7 days) ---
Before:
After:
  Weekly disk cleanup - Sun Jan 11 09:00:05 EST 2026  [DRY RUN]
--- npm cache ---
Before: 9.0G
  Weekly disk cleanup - Sun Jan 11 09:00:05 EST 2026
--- npm cache ---
Before: 1.0G
After:  0B
--- pip cache ---
Before: 300M
After:  100M

--- Self-check ---
PROBLEM: steps missing from the run: Library caches <x>
Self-check: 1 problem(s)
EOF
dash() { HOME="$DB/home" python3 "$DASH" --reports "$DB/reports" --cleanup-log "$DB/cleanup.log" "$@" > "$OUT" 2>&1; }
dash; rc=$?; H="$DB/reports/dashboard.html"
[ "$rc" = 0 ] && [ -s "$H" ] && pass "writes dashboard.html next to the reports" || fail "exit $rc, no dashboard"
perm="$(stat -f %Lp "$H" 2>/dev/null || stat -c %a "$H" 2>/dev/null)"
[ "$perm" = 600 ] && pass "dashboard is mode 600" || fail "dashboard mode $perm"
grep -q '<div class="tl">Audit FAIL</div><div class="tv">3</div><div class="ts"><span class="dup">+1</span>' "$H" \
  && pass "audit tile shows latest FAIL count and week-over-week delta" || fail "audit tile wrong"
grep -q '<div class="tl">dotaudit FAIL</div><div class="tv">3</div><div class="ts"><span class="dup">+2</span>' "$H" \
  && pass "dotaudit tile counts FAIL rows of the latest findings file" || fail "dotaudit tile wrong"
grep -q '<div class="tl">Last cleanup</div><div class="tv">1.2G</div>' "$H" \
  && pass "disk tile sums reclaimed space; dry runs and blank sizes are skipped" || fail "disk tile wrong"
grep -q 'reclaimed · 2026-01-11 · Self-check 1 problem(s)</div>' "$H" \
  && pass "disk tile carries the last run's Self-check verdict" || fail "disk tile Self-check missing"
grep -q '<h3>Self-check per run</h3>' "$H" && grep -q '<th>2026-01-11</th><td><b>1 problem(s)</b></td><td>steps missing from the run: Library caches &lt;x&gt;</td>' "$H" \
  && ! grep -q '<th>2026-01-04</th><td><b>' "$H" \
  && pass "Self-check table: verdict and escaped PROBLEM lines per run; runs without one are left out" || fail "Self-check table wrong"
grep -q '<b>Rotate exposed credentials</b> <span class="cnt">1</span>' "$H" && grep -q '<b>Security CI missing</b> <span class="cnt">1</span>' "$H" \
  && grep -q '<b>Other</b> <span class="cnt">1</span>' "$H" && pass "FAILs are grouped by fix; unknown checks land in Other" || fail "action groups wrong"
grep -q '<b>Weekly audit FAILs</b> <span class="cnt">1</span>' "$H" \
  && pass "top-level audit FAILs are listed, the dotaudit summary line is not" || fail "audit FAILs wrong"
grep -q '<script>alert' "$H" && fail "finding text is not HTML-escaped" || pass "finding text is HTML-escaped"
grep -qE '(src|href)="?(https?:)?//' "$H" && fail "page references an external resource" || pass "page loads nothing from outside"
grep -q "Content-Security-Policy\" content=\"default-src 'none'" "$H" && pass "CSP blocks network loads" || fail "CSP missing"
mkdir -p "$DB/empty"
HOME="$DB/home" python3 "$DASH" --reports "$DB/empty" --cleanup-log "$DB/missing.log" > "$OUT" 2>&1; rc=$?
[ "$rc" = 0 ] && grep -q 'No security-audit reports yet' "$DB/empty/dashboard.html" && pass "empty reports directory renders, with empty states" || fail "empty dir exit $rc"
HOME="$DB/home" python3 "$DASH" --reports "$DB/nope" > "$OUT" 2>&1; rc=$?
[ "$rc" = 2 ] && pass "missing reports directory exits 2" || fail "missing dir exit $rc"
git init -q "$DB/repo"
dash --out "$DB/repo/dashboard.html"; rc=$?
[ "$rc" = 3 ] && [ ! -e "$DB/repo/dashboard.html" ] && pass "refuses to write the dashboard into a git repo" || fail "dashboard into git repo exit $rc"

# ================================================================================
header "dotaudit gate module (50-gate.sh)"
D="$T/dotaudit"; mkdir -p "$D/dev/projects" "$D/out" "$D/home"
git init -q "$D/dev/projects/r1"; git init -q "$D/dev/projects/r2"
git -C "$D/dev/projects/r2" config hook.security-gate-commit.enabled false
runaudit() { HOME="$D/home" GIT_CONFIG_GLOBAL="$1" GIT_CONFIG_NOSYSTEM=1 DEV_ROOT="$D/dev" SKIPLIST_FILE="$S/skiplist.conf" \
  SECURITY_GATE_BYPASS_LOG="$D/bypass.log" "$DOTFILES_DIR/scripts/dev-audit.sh" --only gate --quiet --out "$D/out" > "$OUT" 2>&1; }
: > "$D/empty.gitconfig"
runaudit "$D/empty.gitconfig"; rc=$?
tsv="$(first "$D"/out/findings-*.tsv)"
grep -q $'^FAIL\tgate\t-\tgate-not-registered' "$tsv" && pass "unregistered gate is a FAIL" || fail "unregistered gate not reported"
[ "$rc" = 1 ] && pass "dotaudit exits 1 when the gate is not registered" || fail "exit $rc"
grep -q $'^WARN\tgate\tr2\tgate-disabled' "$tsv" && pass "repo disabling the gate is a WARN" || fail "disabled gate not reported"
grep -q $'\tr1\tgate-disabled' "$tsv" && fail "r1 wrongly reported" || pass "repo with the gate enabled is silent"
printf '%s\t/x\tpre-push\temail\tfixture reason\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$D/bypass.log"
runaudit "$A/home/.gitconfig"
grep -q 'gate-not-registered' "$tsv" && fail "registered gate still reported" || pass "registered gate is silent"
grep -q $'^WARN\tgate\t-\tgate-bypassed' "$tsv" && pass "recent bypass is a WARN" || fail "recent bypass not reported"

# ================================================================================
# The sanitizers are the reason a backup of a live config can be committed to a
# public repo at all. They run on the way IN, so a regression here republishes a
# real value on the next `dotbackup` — with nothing to notice it but the gate.
header "sync-dotfiles.sh sanitizers"

# Extract ONLY the sanitizer function bodies. Sourcing the script's whole
# prologue instead would also define its log/success/warn/fail helpers, and its
# fail() calls `exit 1` — which silently replaces this suite's fail(), so the
# first failing assertion would abort the run before the summary instead of
# being counted. Its log() also writes to the real ~/.dotfiles-backup/sync.log.
awk '/^(sanitize|desanitize|expand|merge)_[a-z_]+\(\) \{/,/^\}/' \
  "$DOTFILES_DIR/scripts/sync-dotfiles.sh" > "$T/sanitizers.sh"
# shellcheck source=/dev/null
. "$T/sanitizers.sh"

n_fn="$(grep -c '^\(sanitize\|desanitize\|expand\)_[a-z_]*() {' "$T/sanitizers.sh")"
[ "$n_fn" -ge 6 ] && pass "extracted $n_fn sanitizers from sync-dotfiles.sh" \
                  || fail "expected at least 6 sanitizers, extracted $n_fn"
# The extraction must not have dragged in the script's own fail(), which exits.
grep -q '^fail()' "$T/sanitizers.sh" \
  && fail "the extraction pulled in sync-dotfiles.sh's fail() and would abort this suite" \
  || pass "the extraction defines sanitizers only, not the script's helpers"

# --- gitconfig: absolute home paths become ~/ --------------------------------
printf 'excludesfile = /Users/someone/.gitignore_global\n' > "$T/gc"
out="$(sanitize_gitconfig < "$T/gc")"
case "$out" in
  *"/Users/"*) fail "sanitize_gitconfig rewrites an absolute home path" ;;
  *"~/.gitignore_global"*) pass "sanitize_gitconfig rewrites an absolute home path" ;;
  *) fail "sanitize_gitconfig rewrites an absolute home path (got: $out)" ;;
esac

# --- ssh config: host, user and port are replaced by placeholders ------------
printf 'Host h\n  HostName real.example.net\n  User someone\n  Port 2222\n' > "$T/ssh"
out="$(sanitize_ssh_config < "$T/ssh")"
case "$out" in
  *real.example.net*|*someone*|*2222*) fail "sanitize_ssh_config removes host, user and port" ;;
  *) pass "sanitize_ssh_config removes host, user and port" ;;
esac

# --- npmrc: literal auth values dropped, env-var references and settings kept -
# The token is built at runtime so no token-shaped literal is ever committed.
tok="npm_$(printf 'a%.0s' 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36)"
{
  printf '//registry.npmjs.org/:_authToken=%s\n' "$tok"
  printf '_auth=%s\n' "$(printf 'someone:pw' | base64)"
  # shellcheck disable=SC2016 # ${GITHUB_TOKEN} is a literal reference, not an expansion
  printf '//npm.pkg.github.com/:_authToken=${GITHUB_TOKEN}\n'
  printf '@someorg:registry=https://npm.pkg.github.com\n'
  printf 'save-exact=true\n'
} > "$T/npmrc"
out="$(sanitize_npmrc < "$T/npmrc")"
# shellcheck disable=SC2016 # matching the literal reference
case "$out" in
  *"$tok"*|*"_auth="*|*someorg*) fail "sanitize_npmrc drops literal auth values and scoped registries (got: $out)" ;;
  *'_authToken=${GITHUB_TOKEN}'*save-exact=true*) pass "sanitize_npmrc drops literal auth values and scoped registries, keeps references" ;;
  *) fail "sanitize_npmrc keeps env-var references and settings (got: $out)" ;;
esac

# --- docker config: auth entries emptied, registry names and credsStore kept -
b64="$(printf 'someone:pw' | base64)"
printf '{"auths":{"ghcr.io":{"auth":"%s"}},"credsStore":"osxkeychain"}\n' "$b64" > "$T/docker.json"
out="$(sanitize_docker_config < "$T/docker.json" 2>/dev/null)"
case "$out" in
  *"$b64"*) fail "sanitize_docker_config drops auth values" ;;
  *ghcr.io*osxkeychain*) pass "sanitize_docker_config drops auth values, keeps registries and credsStore" ;;
  *) fail "sanitize_docker_config output unexpected (got: $out)" ;;
esac

# --- ~/.claude.json: only per-project approvals survive, paths become $HOME ---
# Invented fixture. The token-shaped value is built at runtime, as above.
ctok="sk-$(printf 'b%.0s' 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24)"
cat > "$T/claude.json" <<CJ
{"oauthAccount":{"emailAddress":"someone@example.com"},"userID":"u-1",
 "mcpServers":{"x":{"env":{"TOKEN":"$ctok"}}},
 "projects":{
  "/Users/someone/work":{"hasTrustDialogAccepted":true,"allowedTools":["Bash(ls)","Bash(ls)"],
     "lastCost":1.5,"mcpServers":{"y":{"env":{"K":"$ctok"}}},"lastSessionId":"s-1"},
  "/Users/someone/declined":{"hasTrustDialogAccepted":false,"allowedTools":[],"lastCost":0},
  "/Users/someone":{"hasClaudeMdExternalIncludesApproved":true}}}
CJ
out="$(sanitize_claude_json < "$T/claude.json" 2>/dev/null)"
case "$out" in
  *"$ctok"*|*someone*|*lastCost*|*lastSessionId*|*oauthAccount*|*userID*|*mcpServers*|*declined*)
     fail "sanitize_claude_json keeps only approvals and no home path (got: $out)" ;;
  *) if [ "$(printf '%s' "$out" | jq -c '.projects["$HOME/work"]')" = '{"allowedTools":["Bash(ls)"],"hasTrustDialogAccepted":true}' ] \
        && [ "$(printf '%s' "$out" | jq -c '.projects["$HOME"]')" = '{"hasClaudeMdExternalIncludesApproved":true}' ]; then
       pass "sanitize_claude_json keeps only true/non-empty approvals, drops state and tokens, stores \$HOME"
     else
       fail "sanitize_claude_json output unexpected (got: $out)"
     fi ;;
esac
# Merge: exported approvals land, every other live key survives, lists union.
printf '%s' "$out" | HOME=/Users/other expand_home_paths > "$T/cj-export"
printf '{"userID":"u-2","projects":{"/Users/other/work":{"allowedTools":["Bash(pwd)"],"lastCost":2}}}' > "$T/cj-live"
merged="$(merge_claude_json "$T/cj-export" < "$T/cj-live" 2>/dev/null)"
if [ "$(printf '%s' "$merged" | jq -c '[.userID, .projects["/Users/other/work"].lastCost, .projects["/Users/other/work"].hasTrustDialogAccepted, .projects["/Users/other/work"].allowedTools, .projects["/Users/other"].hasClaudeMdExternalIncludesApproved]')" \
     = '["u-2",2,true,["Bash(ls)","Bash(pwd)"],true]' ]; then
  pass "merge_claude_json adds the approvals and keeps the live file's own keys"
else
  fail "merge_claude_json output unexpected (got: $merged)"
fi

# --- sanitize_copy: a failing sanitizer keeps the old copy, not a truncated one
printf 'ORIGINAL\n' > "$T/sc-dst"
# shellcheck disable=SC2034,SC2329 # DRY_RUN, success and log are read by sanitize_copy
out="$(DRY_RUN=false; success() { :; }; log() { :; }
       sanitize_copy "$T/docker.json" "$T/sc-dst" false; echo "rc=$?")"
if [ "$out" = "rc=1" ] && [ "$(cat "$T/sc-dst")" = ORIGINAL ] && ! ls "$T"/sc-dst.tmp.* >/dev/null 2>&1; then
  pass "sanitize_copy keeps the existing copy when the sanitizer fails"
else
  fail "sanitize_copy keeps the existing copy when the sanitizer fails (got: $out, $(cat "$T/sc-dst"))"
fi

# --- home-path sanitizer: XML and JSON, both round-tripping losslessly -------
# The stored marker is a literal $HOME, not ~. That is the correctness argument:
# iTerm2's real prefs already contain a genuine ~/Library/... value, and a
# ~-based marker cannot tell a tilde the sanitizer produced from one that was
# always there. The first version of this did exactly that and silently
# rewrote a real value on the way out.
cat > "$T/agent.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0">
<dict>
	<key>ProgramArguments</key>
	<array>
		<string>/Users/someone/dev/dotfiles/bin/weekly-disk-cleanup.sh</string>
	</array>
	<key>StandardOutPath</key>
	<string>/Users/someone/.weekly-disk-cleanup.launchd.log</string>
	<key>Working Directory</key>
	<string>/Users/someone</string>
	<key>PreExistingTilde</key>
	<string>~/Library/Application Support/Thing/Scripts</string>
</dict>
</plist>
PLIST

cat > "$T/settings.json" <<'JSON'
{
    "projectManager.git.baseFolders": [
        "/Users/someone/dev"
    ],
    "some.tildePath": "~/already/a/tilde"
}
JSON

for fixture in agent.plist settings.json; do
  sanitize_home_paths < "$T/$fixture" > "$T/$fixture.san"
  grep -qE '/Users/[a-z]' "$T/$fixture.san" \
    && fail "sanitize_home_paths leaves no absolute home path ($fixture)" \
    || pass "sanitize_home_paths leaves no absolute home path ($fixture)"

  # Lossless round-trip against what the live file would be on THIS machine.
  sed -e "s#/Users/someone#$HOME#g" "$T/$fixture" > "$T/$fixture.expected"
  expand_home_paths < "$T/$fixture.san" > "$T/$fixture.rt"
  diff -q "$T/$fixture.expected" "$T/$fixture.rt" >/dev/null \
    && pass "sanitize | expand round-trips losslessly ($fixture)" \
    || { cp "$T/$fixture.rt" "$OUT"; fail "sanitize | expand round-trips losslessly ($fixture)"; }
done

# The bare form: a home path with nothing after it is still a home path. A
# trailing-slash-only rule misses iTerm2's "Working Directory" entirely.
# shellcheck disable=SC2016 # $HOME is the literal marker being asserted, not an expansion
grep -q '<string>$HOME</string>' "$T/agent.plist.san" \
  && pass "sanitize_home_paths catches a bare /Users/<name> with no trailing slash" \
  || fail "sanitize_home_paths catches a bare /Users/<name> with no trailing slash"

# A tilde that was ALREADY in the file must survive untouched, in both directions.
grep -q '<string>~/Library/Application Support/Thing/Scripts</string>' "$T/agent.plist.rt" \
  && pass "a pre-existing ~ is not rewritten by the round-trip (XML)" \
  || fail "a pre-existing ~ is not rewritten by the round-trip (XML)"
grep -q '"~/already/a/tilde"' "$T/settings.json.rt" \
  && pass "a pre-existing ~ is not rewritten by the round-trip (JSON)" \
  || fail "a pre-existing ~ is not rewritten by the round-trip (JSON)"

# Both formats must still parse after expansion, or restore installs a broken file.
if command -v plutil >/dev/null 2>&1; then
  plutil -lint "$T/agent.plist.rt" > "$OUT" 2>&1 \
    && pass "the round-tripped plist is still valid" \
    || fail "the round-tripped plist is still valid"
fi
if command -v python3 >/dev/null 2>&1; then
  python3 -m json.tool "$T/settings.json.rt" > "$OUT" 2>&1 \
    && pass "the round-tripped JSON is still valid" \
    || fail "the round-tripped JSON is still valid"
fi

# Every sanitize_copy call must name a function that exists — the check that
# catches a rename orphaning a caller.
miss=0
: > "$OUT"
grep -oE 'sanitize_copy [^|]*[[:space:]](sanitize_[a-z_]+)' "$DOTFILES_DIR/scripts/sync-dotfiles.sh" \
  | awk '{print $NF}' | sort -u > "$T/called-fns"
while read -r fn; do
  [ -n "$fn" ] || continue
  grep -q "^${fn}() {" "$T/sanitizers.sh" || { miss=1; echo "missing: $fn" >> "$OUT"; }
done < "$T/called-fns"
[ "$miss" = 0 ] && pass "every sanitize_copy call names a sanitizer that exists" \
                || fail "every sanitize_copy call names a sanitizer that exists"

# --- THE regression guard ----------------------------------------------------
# No tracked file in this PUBLIC repo may contain this machine's real home path.
# Fixtures using /Users/alice, /Users/someone and /Users/somebody stay allowed —
# they are the inputs to the rules above. The real $USER is not.
#
# Without this, the next `dotbackup` of an editor settings or prefs file
# silently republishes it and only the weekly audit notices. It is the same idea
# as the per-file plist check it replaces, applied to the whole tree.
: > "$OUT"
( cd "$DOTFILES_DIR" && git grep -lE "/Users/$(id -un)([/\"<]|$)" -- . ) > "$OUT" 2>/dev/null
[ -s "$OUT" ] \
  && fail "no tracked file contains this machine's real home path" \
  || pass "no tracked file contains this machine's real home path"

# iTerm2's prefs are stored as XML so they are diffable AND scannable. That
# visibility is the point: as an opaque binary the file was skipped by text
# scanners entirely. It also means its machine-local `NoSync*` state must be
# stripped — a saved-window UUID under NoSyncSavedWindowPositions reads as a
# high-entropy string and gitleaks' generic-api-key rule calls it a secret.
ITERM="$DOTFILES_DIR/macos/com.googlecode.iterm2.plist"
if [ -f "$ITERM" ]; then
  head -1 "$ITERM" | grep -q '<?xml' \
    && pass "the committed iTerm2 prefs are XML, not an opaque binary" \
    || fail "the committed iTerm2 prefs are XML, not an opaque binary"
  grep -q '<key>NoSync' "$ITERM" \
    && fail "machine-local NoSync* state is stripped from the committed iTerm2 prefs" \
    || pass "machine-local NoSync* state is stripped from the committed iTerm2 prefs"
fi

# The whole tree must survive the scan dotaudit actually runs: default rules,
# --no-git (so untracked files count too). The gate's own narrow ruleset passing
# is not the same assurance — it was clean while this was failing.
if command -v gitleaks >/dev/null 2>&1; then
  : > "$OUT"
  gitleaks detect --redact --no-banner --no-git --exit-code 0 --report-format json \
    --report-path "$T/gl.json" --source "$DOTFILES_DIR" >/dev/null 2>&1
  # grep -c prints 0 AND exits 1 when nothing matches, so `|| echo 0` would
  # append a second zero and make "0" compare unequal to 0.
  n="$(grep -c '"RuleID"' "$T/gl.json" 2>/dev/null)" || n=0
  [ -n "$n" ] || n=0
  if [ "$n" = 0 ]; then
    pass "gitleaks default rules over the working tree: no findings"
  else
    grep -o '"File": "[^"]*"' "$T/gl.json" | sort -u > "$OUT"
    fail "gitleaks default rules over the working tree: $n finding(s)"
  fi
fi

# ================================================================================
header "claude/settings.json auto-allow list (ai-and-external-services.md §5, D23)"
# Auto-allowed commands must neither print a secret nor run arbitrary code. An entry
# is unsafe when its command is on this list or it is a bare-program wildcard for one
# (e.g. Bash(git:*) covers push, config and diff --no-index).
UNSAFE_CMDS='cat head tail less more bat env printenv echo printf ps git git diff git show git config node python python3 npx npm pnpm yarn bun deno brew pip pip3 grep rg find fd xargs time cp mv rm sh bash zsh eval exec curl wget ./run.sh ./run.sh build open osascript security'
SETTINGS="$DOTFILES_DIR/claude/settings.json"
bad=""
while IFS= read -r entry; do
  cmd="$(printf '%s' "$entry" | sed -nE 's/^Bash\(([^:)]*)(:\*)?\)$/\1/p')"
  [ -n "$cmd" ] || continue
  case " $UNSAFE_CMDS " in
    *" $cmd "*) bad="$bad $entry" ;;
  esac
done < <(jq -r '(.permissions.allow // .allow // [])[]' "$SETTINGS")
if [ -z "$bad" ]; then
  pass "no auto-allowed command can print a secret or run arbitrary code"
else
  fail "unsafe auto-allow entries in claude/settings.json:$bad"
fi

# The deny list backs up the credential and force-push rules (D25); a deny wins over any allow.
missing=""
for d in 'Read(~/.ssh/**)' 'Read(~/.aws/**)' 'Read(**/.env)' 'Read(**/.env.*)' \
         'Bash(git push --force:*)' 'Bash(git push -f:*)'; do
  jq -e --arg d "$d" '(.permissions.deny // []) | index($d)' "$SETTINGS" >/dev/null || missing="$missing $d"
done
if [ -z "$missing" ]; then
  pass "deny list covers credential reads and force pushes"
else
  fail "claude/settings.json deny list is missing:$missing"
fi

# ================================================================================
header "Summary"
echo -e "  ${GREEN}Passed${NC}: $PASS_COUNT"
echo -e "  ${RED}Failed${NC}: $FAIL_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
