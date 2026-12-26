#!/usr/bin/env bash
#
# test-git-mirror.sh — test suite for bin/git-mirror (D112).
#
# Hermetic: local bare repos stand in for GitHub ($T/github/<owner>/<name>.git) and for GitLab's
# git side ($T/gitlab/<group>/<name>.git); stubs on PATH stand in for
#   - gh        `repo list` answers from $T/repos.json;
#   - security  prints the fixture token (or fails when $T/no-token exists);
#   - curl      a tiny GitLab API: refuses without the PRIVATE-TOKEN header on stdin, records
#               every argv in $T/curl.argv, creates the bare repo on POST /projects and keeps
#               each project's visibility in $T/api/<name>.vis.
# Nothing here touches GitHub, GitLab, the Keychain, the real HOME or the network.
#
# Run: ./scripts/test-git-mirror.sh [--verbose]      Exit: 0 all passed, 1 otherwise.
#
# shellcheck disable=SC2015 # `cond && pass || fail` is safe here: pass/fail always return 0

set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DOTFILES_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
GM="${GM_SCRIPT:-$DOTFILES_DIR/bin/git-mirror}"
VERBOSE=false
[ "${1:-}" = "--verbose" ] && VERBOSE=true

RED="\033[31m"; GREEN="\033[32m"; BOLD="\033[1m"; CYAN="\033[36m"; NC="\033[0m"
PASS_COUNT=0; FAIL_COUNT=0
pass() { PASS_COUNT=$((PASS_COUNT + 1)); echo -e "  ${GREEN}✓ PASS${NC}: $1"; }
fail() { FAIL_COUNT=$((FAIL_COUNT + 1)); echo -e "  ${RED}✗ FAIL${NC}: $1"; $VERBOSE || [ ! -s "$OUT" ] || sed 's/^/      | /' "$OUT" | head -40; }
header() { echo ""; echo -e "${BOLD}${CYAN}── $1 ──${NC}"; }

# --- sandbox --------------------------------------------------------------------------------------
T="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/git-mirror-test.XXXXXX")" && pwd -P)"
trap 'rm -rf "$T"' EXIT
OUT="$T/out"; : > "$OUT"
TOKEN="fixture-token-0000-not-real"
export HOME="$T/home"
export GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL="$HOME/.gitconfig"
export NO_COLOR=1
export TMPDIR="$T/tmp"; mkdir -p "$TMPDIR"   # the script's mktemp stays inside the sandbox
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
mkdir -p "$HOME" "$T/bin" "$T/api" "$T/github/pieteradejong" "$T/gitlab/pieteradejong-mirror" "$T/reports"
cat > "$GIT_CONFIG_GLOBAL" <<'EOF'
[user]
    name = Test
    email = test@users.noreply.github.com
[init]
    defaultBranch = main
[commit]
    gpgsign = false
EOF

# A git that refuses to run outside the sandbox (feedback: fixture git once ran in the real repo).
REAL_GIT="$(command -v git)"
cat > "$T/bin/git" <<EOF
#!/bin/sh
case "\$(pwd -P)" in "$T"*) ;; *) echo "test git refused outside sandbox: \$(pwd -P)" >&2; exit 97 ;; esac
for a in "\$@"; do case "\$a" in /*) case "\$a" in "$T"*) ;; *) [ -e "\$a" ] && { echo "test git refused path \$a" >&2; exit 97; } ;; esac ;; esac; done
exec "$REAL_GIT" "\$@"
EOF

cat > "$T/bin/gh" <<EOF
#!/bin/sh
[ "\$1 \$2" = "repo list" ] && { cat "$T/repos.json"; exit 0; }
[ "\$1 \$2" = "auth git-credential" ] && exit 0
echo "gh stub: unexpected \$*" >&2; exit 1
EOF

cat > "$T/bin/security" <<EOF
#!/bin/sh
[ -e "$T/no-token" ] && exit 44
[ "\$1" = find-generic-password ] && { printf '%s\n' "$TOKEN"; exit 0; }
exit 1
EOF

cat > "$T/bin/curl" <<EOF
#!/usr/bin/env bash
# tiny GitLab API stub
printf '%s\n' "\$*" >> "$T/curl.argv"
method=GET out=/dev/null url="" data=""
while [ \$# -gt 0 ]; do
  case "\$1" in
    -X) method="\$2"; shift ;;
    -o) out="\$2"; shift ;;
    -w|--config) shift ;;
    --data-urlencode) data="\$data&\$2"; shift ;;
    -*) ;;
    *) url="\$1" ;;
  esac
  shift
done
cfg="\$(cat)"
case "\$cfg" in *"PRIVATE-TOKEN: $TOKEN"*) ;; *) echo '{"message":"401"}' > "\$out"; printf 401; exit 0 ;; esac
path="\${url#*/api/v4}"; path="\$(printf '%s' "\$path" | sed 's/%2F/\//g')"
case "\$method \$path" in
  "GET /groups/pieteradejong-mirror") echo '{"id":42}' > "\$out"; printf 200 ;;
  "GET /projects/pieteradejong-mirror/"*)
    n="\${path##*/}"
    if [ -f "$T/api/\$n.vis" ]; then printf '{"visibility":"%s"}\n' "\$(cat "$T/api/\$n.vis")" > "\$out"; printf 200
    else echo '{"message":"404"}' > "\$out"; printf 404; fi ;;
  "POST /projects")
    n="\$(printf '%s' "\$data" | tr '&' '\n' | sed -n 's/^path=//p')"
    vis="\$(printf '%s' "\$data" | tr '&' '\n' | sed -n 's/^visibility=//p')"
    printf '%s\n' "\$data" >> "$T/api/posts"
    printf '%s' "\$vis" > "$T/api/\$n.vis"
    "$REAL_GIT" init --bare --quiet "$T/gitlab/pieteradejong-mirror/\$n.git"
    printf '{"visibility":"%s"}\n' "\$vis" > "\$out"; printf 201 ;;
  "PUT /projects/pieteradejong-mirror/"*) printf '%s\n' "\$path \$data" >> "$T/api/puts"; echo '{}' > "\$out"; printf 200 ;;
  *) echo '{}' > "\$out"; printf 400 ;;
esac
EOF
chmod +x "$T/bin/"*
export PATH="$T/bin:$PATH"

export GH="$T/bin/gh" CURL="$T/bin/curl" SECURITY="$T/bin/security"
export GM_EXCLUDE="$T/exclude.txt" GM_CACHE="$T/cache" GM_LOG_DIR="$T/logs" GM_REPORT_DIR="$T/reports"
export GITHUB_GIT_BASE="$T/github" GITLAB_GIT_BASE="$T/gitlab" GITLAB_URL="https://gitlab.test"
export GM_TRIGGER=test GITLAB_GROUP=pieteradejong-mirror   # the stub API serves this group name

cd "$T" || exit 1
# --- fixture repos --------------------------------------------------------------------------------
W="$T/work"
mkrepo() { # <name>: a GitHub stand-in with main, a branch, a tag and a refs/pull ref
  local n="$1"
  git init --quiet "$W/$n" && (cd "$W/$n" && echo one > f && git add f && git commit --quiet -m one \
    && git tag v1 && git checkout --quiet -b feature && echo two >> f && git commit --quiet -am two && git checkout --quiet main)
  git clone --quiet --bare "$W/$n" "$T/github/pieteradejong/$n.git"
  git -C "$T/github/pieteradejong/$n.git" update-ref refs/pull/1/head "$(git -C "$W/$n" rev-parse feature)"
}
mkdir -p "$W"
mkrepo repo-a; mkrepo repo-b; mkrepo fork-c; mkrepo secret-d
git init --quiet --bare "$T/github/pieteradejong/empty-e.git"
cat > "$T/repos.json" <<'EOF'
[{"name":"repo-a","isFork":false,"visibility":"PRIVATE","defaultBranchRef":{"name":"main"}},
 {"name":"repo-b","isFork":false,"visibility":"PUBLIC","defaultBranchRef":{"name":"main"}},
 {"name":"fork-c","isFork":true,"visibility":"PUBLIC","defaultBranchRef":{"name":"main"}},
 {"name":"secret-d","isFork":false,"visibility":"PRIVATE","defaultBranchRef":{"name":"main"}},
 {"name":"empty-e","isFork":false,"visibility":"PRIVATE","defaultBranchRef":null}]
EOF

gl_refs() { git -C "$T/gitlab/pieteradejong-mirror/$1.git" for-each-ref --format='%(objectname) %(refname)' | sort; }
gh_refs() { git -C "$T/github/pieteradejong/$1.git" for-each-ref --format='%(objectname) %(refname)' refs/heads refs/tags | sort; }
run() { "$GM" "$@" > "$OUT" 2>&1; }

# --- tests ----------------------------------------------------------------------------------------
header "safety: refuses to run without the exclude list"
run --no-canary; rc=$?
[ "$rc" = 2 ] && grep -q 'exclude list missing' "$OUT" && pass "no exclude list → exit 2" || fail "no exclude list → exit 2 (got $rc)"
[ -z "$(ls "$T/gitlab/pieteradejong-mirror")" ] && pass "nothing created or pushed" || fail "nothing created or pushed"
grep -q 'exit=2 .*note="setup: exclude list missing' "$T/logs/runs.log" && pass "the refused run is logged in runs.log" || fail "the refused run is logged in runs.log"

printf '# fixture\nsecret-d   family content, never leaves GitHub\n' > "$GM_EXCLUDE"

header "--list names scope and exclusions, changes nothing"
run --list; rc=$?
[ "$rc" = 0 ] && pass "--list exits 0" || fail "--list exits 0 (got $rc)"
grep -q 'In scope (3)' "$OUT" && grep -q '^  repo-a$' "$OUT" && grep -q '^  empty-e$' "$OUT" && pass "in scope: repo-a, repo-b, empty-e" || fail "in scope: repo-a, repo-b, empty-e"
grep -Eq 'fork-c +fork' "$OUT" && grep -Eq 'secret-d +family content' "$OUT" && pass "fork and listed repo excluded, with reasons" || fail "fork and listed repo excluded, with reasons"
[ ! -e "$T/curl.argv" ] && [ ! -d "$T/cache" ] && pass "--list makes no API call and no cache" || fail "--list makes no API call and no cache"

header "first run: creates private projects, pushes heads and tags, verifies"
run --no-canary; rc=$?
[ "$rc" = 0 ] && pass "exit 0" || fail "exit 0 (got $rc)"
for n in repo-a repo-b; do
  [ "$(gl_refs $n)" = "$(gh_refs $n)" ] && pass "$n: GitLab refs equal GitHub heads+tags" || fail "$n: GitLab refs equal GitHub heads+tags"
done
gl_refs repo-a | grep -q 'refs/pull/' && fail "refs/pull/* not mirrored" || pass "refs/pull/* not mirrored"
gl_refs repo-a | grep -q 'refs/tags/v1' && pass "tags mirrored" || fail "tags mirrored"
[ ! -d "$T/gitlab/pieteradejong-mirror/fork-c.git" ] && [ ! -d "$T/gitlab/pieteradejong-mirror/secret-d.git" ] && pass "fork and excluded repo never created" || fail "fork and excluded repo never created"
[ ! -d "$T/gitlab/pieteradejong-mirror/empty-e.git" ] && grep -q 'empty-e.*empty' "$T/reports/"*.md && pass "empty repo skipped, reported as empty" || fail "empty repo skipped, reported as empty"
[ "$(grep -c 'visibility=private' "$T/api/posts")" = 2 ] && ! grep -q 'visibility=public' "$T/api/posts" && pass "both projects created with visibility=private (public repo-b too)" || fail "both projects created with visibility=private"
grep -q 'default_branch=main' "$T/api/puts" && pass "default branch set on the new projects" || fail "default branch set on the new projects"
grep -q 'trigger=test mode=push .*repos=3 ok=2 created=2 empty=1 failed=0 drift=0 exit=0' "$T/logs/runs.log" && pass "runs.log line: trigger, counts, exit" || fail "runs.log line: trigger, counts, exit"
rep="$(find "$T/reports" -name "*.md" | sort | tail -n 1)"
[ "$(stat -f %Lp "$rep" 2>/dev/null || stat -c %a "$rep")" = 600 ] && pass "report is mode 600" || fail "report is mode 600"
grep -q "report=$rep" "$T/logs/runs.log" && pass "runs.log points to the report" || fail "runs.log points to the report"

header "the token never leaks"
leaks=0
for f in "$T/curl.argv" "$OUT" "$T/logs/runs.log" "$T/reports/"*.md; do grep -qF "$TOKEN" "$f" && { leaks=1; echo "    token in $f"; }; done
grep -rqF "$TOKEN" "$T/cache" && { leaks=1; echo "    token in the cache"; }
[ "$leaks" = 0 ] && pass "token absent from curl argv, output, runs.log, report and cache" || fail "token absent everywhere"
[ ! -d "$T/cache/.lock" ] && pass "lock released" || fail "lock released"

header "second run: idempotent, follows deletes and new commits"
rm -rf "$T/reports/"*; sleep 1
git -C "$T/github/pieteradejong/repo-a.git" update-ref -d refs/heads/feature
(cd "$W/repo-b" && echo three >> f && git commit --quiet -am three && git push --quiet "$T/github/pieteradejong/repo-b.git" main)
run --no-canary; rc=$?
[ "$rc" = 0 ] && pass "exit 0" || fail "exit 0 (got $rc)"
grep -q 'created=0' "$T/logs/runs.log" && [ "$(tail -n 1 "$T/logs/runs.log" | grep -c 'created=0')" = 1 ] && pass "no project created twice" || fail "no project created twice"
[ -d "$T/gitlab/pieteradejong-mirror/repo-a.git" ] && ! gl_refs repo-a | grep -q refs/heads/feature && pass "deleted branch pruned on GitLab" || fail "deleted branch pruned on GitLab"
[ "$(gl_refs repo-b)" = "$(gh_refs repo-b)" ] && pass "new commit mirrored" || fail "new commit mirrored"

header "the same refs on both sides: skipped, unless --full or the last full run is too old"
rm -rf "$T/cache/repo-a.git" "$T/reports/"*; sleep 1
run --no-canary; rc=$?
[ "$rc" = 0 ] && [ "$(cat "$T/reports/"*.md | grep -c 'refs · unchanged')" = 2 ] && [ ! -d "$T/cache/repo-a.git" ] \
  && pass "both repos unchanged: nothing fetched or pushed" || fail "both repos unchanged and skipped (got $rc: $(grep -h 'repo-' "$T/reports/"*.md))"
tail -n 1 "$T/logs/runs.log" | grep -q 'ok=2 ' && pass "a skipped repo still counts as in sync" || fail "a skipped repo still counts as in sync"
printf public > "$T/api/repo-a.vis"
run --only repo-a; rc=$?
[ "$rc" = 1 ] && grep -q 'not private' "$OUT" && pass "an unchanged copy that is not private still fails" || fail "an unchanged public copy still fails (got $rc)"
printf private > "$T/api/repo-a.vis"
run --no-canary --full && [ -d "$T/cache/repo-a.git" ] && pass "--full copies and verifies every repo" || fail "--full copies and verifies every repo"
rm -rf "$T/cache/repo-a.git"; touch -t 202001010000 "$T/cache/.last-full"
run --no-canary && [ -d "$T/cache/repo-a.git" ] && [ -z "$(find "$T/cache/.last-full" -mtime +1)" ] \
  && pass "a full run over 90 days ago: this run is full, and says so for the next" || fail "an old full run makes this one full"

header "--check: reports drift, changes nothing"
run --check; rc=$?
[ "$rc" = 0 ] && pass "in sync → exit 0" || fail "in sync → exit 0 (got $rc)"
(cd "$W/repo-b" && echo four >> f && git commit --quiet -am four && git push --quiet "$T/github/pieteradejong/repo-b.git" main)
before="$(gl_refs repo-b)"
run --check; rc=$?
[ "$rc" = 1 ] && tail -n 1 "$T/logs/runs.log" | grep -q 'mode=check .*drift=1 exit=1' && pass "drift → exit 1, logged" || fail "drift → exit 1, logged (got $rc)"
[ "$(gl_refs repo-b)" = "$before" ] && pass "--check pushed nothing" || fail "--check pushed nothing"

header "a GitLab project that is not private is never pushed to"
printf public > "$T/api/repo-b.vis"
run --only repo-b; rc=$?
[ "$rc" = 1 ] && grep -q 'not private' "$OUT" && pass "public project → failed, exit 1" || fail "public project → failed, exit 1 (got $rc)"
[ "$(gl_refs repo-b)" = "$before" ] && pass "nothing pushed to it" || fail "nothing pushed to it"
printf private > "$T/api/repo-b.vis"

header "--only and --summary"
run --only repo-b --summary; rc=$?
[ "$rc" = 0 ] && grep -Eq '^OK	git-mirror: 1/1 in sync, 0 failed, 0 drift' "$OUT" && pass "--summary prints one OK line" || fail "--summary prints one OK line (got $rc)"
tail -n 1 "$T/logs/runs.log" | grep -q 'only=repo-b repos=1' && pass "--only limits the run" || fail "--only limits the run"

header "setup errors"
touch "$T/no-token"
run --no-canary; rc=$?
[ "$rc" = 2 ] && grep -q 'no GitLab token' "$OUT" && pass "no Keychain token → exit 2" || fail "no Keychain token → exit 2 (got $rc)"
tail -n 1 "$T/logs/runs.log" | grep -q 'report=- ' && pass "a run refused at setup logs report=- (no report is written)" || fail "a run refused at setup logs report=-"
rm -f "$T/no-token"
mkdir "$T/cache/.lock"
run --no-canary; rc=$?
[ "$rc" = 2 ] && grep -q 'another run is in progress' "$OUT" && pass "a held lock → exit 2" || fail "a held lock → exit 2 (got $rc)"
[ -d "$T/cache/.lock" ] && pass "someone else's lock is left alone" || fail "someone else's lock is left alone"
rmdir "$T/cache/.lock"
mkdir -p "$T/repo/.git" "$T/repo/reports"
GM_REPORT_DIR="$T/repo/reports" run; rc=$?
[ "$rc" = 3 ] && pass "report dir inside a git repo → exit 3" || fail "report dir inside a git repo → exit 3 (got $rc)"

header "canary: commit, mirror, restore from GitLab"
git init -q --bare "$T/github/pieteradejong/mirror-canary.git"
git clone -q "$T/github/pieteradejong/mirror-canary.git" "$T/canary-clone" 2>/dev/null
(cd "$T/canary-clone" && git checkout -q -B main && echo start > canary.txt && git add canary.txt \
  && git commit -qm start && git push -q origin main)
jq '. + [{"name":"mirror-canary","isFork":false,"visibility":"PRIVATE","defaultBranchRef":{"name":"main"}}]' \
  "$T/repos.json" > "$T/repos.new" && mv "$T/repos.new" "$T/repos.json"
export GM_CANARY_DIR="$T/canary-clone"
canary_line() { tail -n 1 "$T/logs/runs.log"; }
run; rc=$?
[ "$rc" = 0 ] && canary_line | grep -q 'canary=ok' && pass "full run: canary committed, mirrored and restored (canary=ok)" || fail "full run: canary=ok (got $rc: $(canary_line | grep -o 'canary=[a-z]*'))"
stamp="$(git -C "$T/github/pieteradejong/mirror-canary.git" show main:canary.txt)"
[ "$(git -C "$T/gitlab/pieteradejong-mirror/mirror-canary.git" show main:canary.txt 2>/dev/null)" = "$stamp" ] && [ "$stamp" != start ] \
  && pass "GitLab holds this run's new canary timestamp" || fail "GitLab holds this run's new canary timestamp"
grep -q '^- Canary: ok (restored from GitLab' "$(find "$T/reports" -name '*.md' | sort | tail -n 1)" && pass "the report states the canary result" || fail "the report states the canary result"

printf public > "$T/api/mirror-canary.vis"
run; rc=$?
[ "$rc" = 1 ] && canary_line | grep -q 'canary=fail' && pass "a GitLab copy that was not updated fails the canary, exit 1" || fail "stale GitLab copy → canary=fail, exit 1 (got $rc)"
printf private > "$T/api/mirror-canary.vis"

run --only repo-a; canary_line | grep -q 'canary=skipped' && pass "--only skips the canary" || fail "--only skips the canary"
run --check; canary_line | grep -q 'canary=skipped' && pass "--check skips the canary" || fail "--check skips the canary"
before="$(git -C "$T/github/pieteradejong/mirror-canary.git" rev-parse main)"
run --no-canary; canary_line | grep -q 'canary=skipped' && [ "$(git -C "$T/github/pieteradejong/mirror-canary.git" rev-parse main)" = "$before" ] \
  && pass "--no-canary skips it and commits nothing" || fail "--no-canary skips it and commits nothing"

jq 'map(if .name == "mirror-canary" then .visibility = "PUBLIC" else . end)' "$T/repos.json" > "$T/repos.new" && mv "$T/repos.new" "$T/repos.json"
run; rc=$?
[ "$rc" = 1 ] && grep -q 'not PRIVATE on GitHub' "$OUT" && [ "$(git -C "$T/github/pieteradejong/mirror-canary.git" rev-parse main)" = "$before" ] \
  && pass "a public canary repo is refused and nothing is pushed to it" || fail "a public canary repo is refused (got $rc)"
jq 'map(if .name == "mirror-canary" then .visibility = "PRIVATE" else . end)' "$T/repos.json" > "$T/repos.new" && mv "$T/repos.new" "$T/repos.json"

GM_CANARY_DIR="$W/repo-a" run; rc=$?
[ "$rc" = 1 ] && grep -q "origin is not pieteradejong/mirror-canary" "$OUT" && pass "a clone whose origin is another repo is refused" || fail "wrong-origin clone is refused (got $rc)"

echo ""
echo -e "${BOLD}git-mirror: $PASS_COUNT passed, $FAIL_COUNT failed${NC}"
[ "$FAIL_COUNT" = 0 ]
