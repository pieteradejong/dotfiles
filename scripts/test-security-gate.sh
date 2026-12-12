#!/usr/bin/env bash
#
# test-security-gate.sh — test suite for security/gate.sh.
#
# Every case builds throwaway repos under a temp dir, with a fixture global git
# config that registers the gate exactly as ~/.gitconfig does, bare repos as
# remotes, and a stub `gh` that answers PUBLIC / PRIVATE / fails. Nothing here
# touches a real repo, the real ~/.gitconfig, or the network.
#
# Fixture secrets are generated at runtime from /dev/urandom, so this file
# contains no secret-shaped string for gitleaks (or the gate itself) to find.
#
# Run: ./scripts/test-security-gate.sh [--verbose]      Exit: 0 all passed, 1 otherwise.
#
# shellcheck disable=SC2015 # `cond && pass || fail` is safe here: pass/fail always return 0

set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DOTFILES_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
GATE="$DOTFILES_DIR/security/gate.sh"
VERBOSE=false
[ "${1:-}" = "--verbose" ] && VERBOSE=true

RED="\033[31m"; GREEN="\033[32m"; YELLOW="\033[33m"; CYAN="\033[36m"; BOLD="\033[1m"; NC="\033[0m"
PASS_COUNT=0; FAIL_COUNT=0; SKIP_COUNT=0
pass() { PASS_COUNT=$((PASS_COUNT + 1)); echo -e "  ${GREEN}✓ PASS${NC}: $1"; }
fail() { FAIL_COUNT=$((FAIL_COUNT + 1)); echo -e "  ${RED}✗ FAIL${NC}: $1"; $VERBOSE || [ ! -s "$OUT" ] || sed 's/^/      | /' "$OUT"; }
skip() { SKIP_COUNT=$((SKIP_COUNT + 1)); echo -e "  ${YELLOW}- SKIP${NC}: $1"; }
header() { echo ""; echo -e "${BOLD}${CYAN}── $1 ──${NC}"; }

# --- sandbox --------------------------------------------------------------------
T="$(mktemp -d "${TMPDIR:-/tmp}/gate-test.XXXXXX")"
trap 'rm -rf "$T"' EXIT
OUT="$T/out"; : > "$OUT"
SECRETS="$T/generated-secrets"; : > "$SECRETS"

export HOME="$T/home"
export GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL="$HOME/.gitconfig"
export SECURITY_GATE_CACHE_DIR="$T/cache"
export SECURITY_GATE_BYPASS_LOG="$T/state/bypass.log"
export NO_COLOR=1
unset SECURITY_GATE_BYPASS GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
mkdir -p "$HOME" "$T/bin" "$T/remotes/github.com/test"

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

# Stub gh: answer from $T/gh-answer (PUBLIC | PRIVATE | fail), log every call.
cat > "$T/bin/gh" <<EOF
#!/bin/sh
echo "\$*" >> "$T/gh-calls"
case "\$*" in
  "auth status"*) exit 0 ;;
esac
a="\$(cat "$T/gh-answer" 2>/dev/null)"
[ "\$a" = fail ] && exit 1
echo "\$a"
EOF
chmod +x "$T/bin/gh"
export PATH="$T/bin:$PATH"
answer() { echo "$1" > "$T/gh-answer"; rm -rf "$SECURITY_GATE_CACHE_DIR"; }
answer PRIVATE

# Bounded input on purpose: `tr < /dev/urandom | head` relies on SIGPIPE to stop
# tr, and CI runners that ignore SIGPIPE leave it spinning forever (it hung the
# first CI run for 20 minutes). 8 KB of random bytes yields ~1.9 KB of [A-Za-z0-9].
rnd() { head -c 8192 /dev/urandom | LC_ALL=C tr -dc "$1" | head -c "$2"; }
gen_pat() { local s; s="ghp_$(rnd 'A-Za-z0-9' 36)"; echo "$s" >> "$SECRETS"; printf '%s' "$s"; }
gen_aws() { local s; s="AKIA$(rnd 'A-Z2-7' 16)"; echo "$s" >> "$SECRETS"; printf '%s' "$s"; }
gen_key() { printf -- '-----BEGIN OPENSSH PRIVATE KEY-----\n%s\n%s\n%s\n-----END OPENSSH PRIVATE KEY-----\n' "$(rnd 'A-Za-z0-9+/' 70)" "$(rnd 'A-Za-z0-9+/' 70)" "$(rnd 'A-Za-z0-9+/' 70)"; }
bigfile() { if command -v mkfile >/dev/null 2>&1; then mkfile -n "${2}m" "$1"; else dd if=/dev/zero of="$1" bs=1048576 count="$2" 2>/dev/null; fi; }

# newrepo <name> — a repo with one clean commit, cwd set to it.
newrepo() {
  cd "$T" || exit 1
  rm -rf "${T:?}/${1:?}"; git init -q "$T/$1"; cd "$T/$1" || exit 1
  echo base > README.md; git add README.md; git commit -qm base >/dev/null 2>&1
}
# bare <path under remotes/> — create a bare remote, print its path.
bare() { git init -q --bare "$T/remotes/$1"; printf '%s' "$T/remotes/$1"; }

# expect <rc> <description> <command...> — run, capture output, assert exit code.
expect() {
  local want="$1" desc="$2" rc; shift 2
  "$@" > "$OUT" 2>&1; rc=$?
  if [ "$rc" = "$want" ]; then pass "$desc"; else fail "$desc (exit $rc, wanted $want)"; fi
  $VERBOSE && sed 's/^/      | /' "$OUT"
  return 0
}
out_has()     { if grep -qE -- "$1" "$OUT"; then pass "$2"; else fail "$2 (output lacks /$1/)"; fi; }
out_lacks()   { if grep -qE -- "$1" "$OUT"; then fail "$2 (output has /$1/)"; else pass "$2"; fi; }
unstage_all() { git reset -q >/dev/null 2>&1; git clean -qfdx >/dev/null 2>&1; }

# ================================================================================
header "Preconditions"
if ! command -v gitleaks >/dev/null 2>&1; then echo "gitleaks is required for this suite"; exit 1; fi
v="$(git version | awk '{print $3}')"
case "$v" in 2.5[4-9]*|2.[6-9][0-9]*|[3-9].*) pass "git $v supports config-based hooks" ;;
  *) echo "git $v is too old for config-based hooks (need 2.54+)"; exit 1 ;; esac
newrepo pre
if git hook list pre-commit 2>/dev/null | grep -q security-gate-commit; then pass "fixture config registers the gate"; else fail "fixture config does not register the gate"; fi

# ================================================================================
header "pre-commit: secrets (gitleaks)"
newrepo secrets
printf 'token = "%s"\n' "$(gen_pat)" > config.py; git add config.py
expect 1 "GitHub token in staged file is blocked" git commit -qm pat
out_has 'BLOCK gitleaks: 1 secret' "finding names the rule count"
out_has 'github-pat' "finding names the gitleaks rule"
out_has 'config\.py' "finding names the file"
unstage_all

printf 'aws_access_key_id = %s\n' "$(gen_aws)" > aws.ini; git add aws.ini
expect 1 "AWS access key id is blocked" git commit -qm aws
unstage_all

gen_key > deploy_key.txt; git add deploy_key.txt
expect 1 "private key block in an innocuous filename is blocked" git commit -qm key
unstage_all

# A repo-level .gitleaks.toml that disables everything must not help: the gate passes -c explicitly.
printf '[allowlist]\npaths = [".*"]\n' > .gitleaks.toml; git add .gitleaks.toml; git commit -qm "allow all" >/dev/null 2>&1
printf 'k = "%s"\n' "$(gen_pat)" > sneaky.py; git add sneaky.py
expect 1 "repo .gitleaks.toml allowlist cannot switch off the gate" git commit -qm sneaky
unstage_all

# ================================================================================
header "pre-commit: forbidden files"
newrepo files
# .env.test, tests/… and fixture/… paths: a path containing "test" must not exempt a real
# key or env file from the file-name rules (a blind spot until 2026-09-14).
for f in .env config/.env.production id_rsa certs/server.pem keys/app.key .deploy-env .netrc home/.pypirc \
         .env.test tests/fixtures/id_rsa config/test/.env spec/keys/deploy.key \
         .git-credentials home/.git-credentials infra/prod.tfstate infra/prod.tfstate.backup \
         vault.kdbx login.keychain-db .docker/config.json home/.docker/config.json office.ovpn \
         originals_read_only/a.txt x/originals_read_only/objects/ab/cd NoteStore.sqlite x/NoteStore.sqlite-wal \
         chat.db y/Messages/chat.db-shm; do
  mkdir -p "$(dirname "$f")"; echo x > "$f"; git add -f "$f"
  expect 1 "$f is blocked" git commit -qm "add $f"
  unstage_all
done
for f in .env.example config/.env.template id_rsa.pub docs/originals.md originals_read_only.md notes/chat.dbx.md; do
  mkdir -p "$(dirname "$f")"; echo 'KEY=' > "$f"; git add -f "$f"
  expect 0 "$f is allowed" git commit -qm "add $f"
done

echo x > .env; git add -f .env; SECURITY_GATE_BYPASS="fixture: tracking .env to test untracking" git commit -qm "track .env" >/dev/null 2>&1
git rm -q --cached .env
expect 0 "untracking a committed .env (deletion) is allowed" git commit -qm "untrack .env"
rm -f .env

bigfile big.bin 51; git add big.bin
expect 1 "51 MB file is blocked" git commit -qm big
out_has 'large-file.*big\.bin \(51 MB\)' "large-file finding names file and size"
unstage_all

# ================================================================================
header "pre-commit: personal data (warn, never block)"
newrepo personal
printf 'path = "/Users/somebody/projects/x"\n' > paths.py; git add paths.py
expect 0 "home path: commit proceeds" git commit -qm home
out_has 'WARN +home-path: .*paths\.py' "home path is warned with the file name"
out_lacks 'somebody' "warning does not echo the matched value"

printf 'contact: real.person@company.io\n' > contact.md; git add contact.md
expect 0 "real email: commit proceeds" git commit -qm email
out_has 'WARN +email: .*contact\.md' "real email is warned"
out_lacks 'real\.person' "warning does not echo the address"

printf 'maintainer: user@example.com, git@github.com:org/repo.git, 1856262+x@users.noreply.github.com\n' > ok.md; git add ok.md
expect 0 "placeholder emails commit" git commit -qm placeholders
out_lacks 'email' "placeholder, clone-URL and noreply addresses are not flagged"

# The placeholder prefix rule covers the bare local part only: "name@" is a
# convention, "name.surname@" is a person.
printf 'reach me at name.surname@company.io\n' > named.md; git add named.md
expect 0 "name.surname@ address: commit proceeds" git commit -qm named
out_has 'WARN +email: .*named\.md' "name.surname@<real domain> is not a placeholder"
printf 'mail name@company.io or your.name@company.io\n' > bare.md; git add bare.md
expect 0 "bare placeholder local parts commit" git commit -qm bare
out_lacks 'email' "name@ and your.name@ stay placeholders"

printf 'call +31612345678 or (415) 555-2671\n' > phone.txt; git add phone.txt
expect 0 "phone number: commit proceeds" git commit -qm phone
out_has 'WARN +phone-number: .*phone\.txt' "phone number is warned"

printf 'version 1.2.3, released 2026-09-14, id 20260914123456, port 8080\n' > notphone.txt; git add notphone.txt
expect 0 "versions/dates/ids commit" git commit -qm notphone
out_lacks 'phone-number' "versions, dates and long ids are not phone numbers"

printf 'fixture = "/Users/somebody/x"  # security-gate:allow\n' > allowed.py; git add allowed.py
expect 0 "allow-marked line commits" git commit -qm allowed
out_lacks 'home-path' "security-gate:allow silences personal-data rules on that line"

mkdir -p tests; printf 'email = "someone@company.io"\n' > tests/fixture_users.py; git add tests
expect 0 "test fixture with personal data commits" git commit -qm fixture
out_lacks 'WARN' "test/fixture paths are exempt from personal-data rules"

printf '{"deprecated": "unsupported, contact real.maintainer@npmjs-mail.io"}\n' > package-lock.json; git add package-lock.json
expect 0 "lockfile with a third-party maintainer email commits" git commit -qm lock
out_lacks 'email' "dependency lockfiles are exempt from personal-data rules"
printf '{"resolved": "https://registry.example", "token": "%s"}\n' "$(gen_pat)" > yarn.lock; git add yarn.lock
expect 1 "a secret inside a lockfile is still blocked" git commit -qm locksecret
out_has 'BLOCK gitleaks' "gitleaks still scans lockfiles"
unstage_all

printf 'x\n' > note.txt; git add note.txt
expect 0 "non-noreply author: commit proceeds" git -c user.email=someone@company.io commit -qm author
out_has 'WARN +author-email' "non-noreply author address is warned at commit time"

# ================================================================================
header "pre-commit: dotfiles private/ companion repo"
newrepo dotfiles
git remote add origin "$T/remotes/github.com/pieteradejong/dotfiles.git"
mkdir -p private/registers; echo "register" > private/registers/x.md; git add -f private
expect 1 "private/ staged in the dotfiles repo is blocked" git commit -qm private
out_has 'private-companion-repo' "finding names the rule"
unstage_all
newrepo other
mkdir -p private; echo "fine" > private/readme.md; git add private
expect 0 "a private/ directory in any other repo is allowed" git commit -qm private

# ================================================================================
header "pre-commit: fail closed"
newrepo closed
NOLEAKS="$T/path-without-gitleaks"; mkdir -p "$NOLEAKS"
old_ifs="$IFS"; IFS=:
for d in $PATH; do
  [ -d "$d" ] || continue
  for f in "$d"/*; do
    b="$(basename "$f")"; [ "$b" = gitleaks ] && continue
    [ -e "$NOLEAKS/$b" ] || ln -s "$f" "$NOLEAKS/$b" 2>/dev/null
  done
done
IFS="$old_ifs"
echo x > x.txt; git add x.txt
expect 1 "gitleaks missing blocks every commit" env PATH="$NOLEAKS" git commit -qm x
out_has 'gitleaks-missing' "finding explains gitleaks is missing"
unstage_all

# ================================================================================
header "bypass"
newrepo bypass
echo x > .env; git add -f .env
expect 1 "SECURITY_GATE_BYPASS with a short reason is rejected" env SECURITY_GATE_BYPASS=short git commit -qm env
out_has 'under 10 characters' "explains why the reason was rejected"
expect 0 "SECURITY_GATE_BYPASS with a real reason lets the commit through" env SECURITY_GATE_BYPASS="fixture env file for test" git commit -qm env
out_has 'BYPASSED' "bypass is announced"
if [ -f "$SECURITY_GATE_BYPASS_LOG" ] && grep -q 'fixture env file for test' "$SECURITY_GATE_BYPASS_LOG" && grep -q 'env-file' "$SECURITY_GATE_BYPASS_LOG"; then
  pass "bypass log records reason and rule"
else
  fail "bypass log missing reason or rule"
fi
perm="$(stat -f %Lp "$SECURITY_GATE_BYPASS_LOG" 2>/dev/null || stat -c %a "$SECURITY_GATE_BYPASS_LOG" 2>/dev/null)"
[ "$perm" = 600 ] && pass "bypass log is mode 600" || fail "bypass log mode is $perm"

# ================================================================================
header "coexistence with each repo's own hooks"
newrepo hookdir
cat > .git/hooks/pre-commit <<'EOF'
#!/bin/sh
touch .git/local-hook-ran
EOF
chmod +x .git/hooks/pre-commit
echo x > x.txt; git add x.txt
expect 0 ".git/hooks repo: clean commit passes" git commit -qm x
[ -f .git/local-hook-ran ] && pass ".git/hooks/pre-commit still runs after the gate" || fail ".git/hooks/pre-commit did not run"

newrepo hookspath
mkdir -p .githooks; printf '#!/bin/sh\necho "LOCAL HOOK REJECTS" >&2\nexit 1\n' > .githooks/pre-commit; chmod +x .githooks/pre-commit
git config core.hooksPath .githooks
echo x > x.txt; git add x.txt
expect 1 "repo with local core.hooksPath: its own rejecting hook still blocks" git commit -qm x
out_has 'LOCAL HOOK REJECTS' "local hook output is shown"
printf 'k = "%s"\n' "$(gen_pat)" > s.py; git add s.py
git config core.hooksPath .githooks-none
expect 1 "repo with local core.hooksPath: gate still blocks a secret" git commit -qm s
out_has 'BLOCK gitleaks' "gate ran in the core.hooksPath repo"
unstage_all

if command -v pre-commit >/dev/null 2>&1; then
  newrepo precommit
  cat > .pre-commit-config.yaml <<'EOF'
repos:
  - repo: local
    hooks:
      - id: always-fail
        name: always-fail-marker
        entry: "false"
        language: system
        pass_filenames: false
EOF
  git add .pre-commit-config.yaml
  expect 0 "pre-commit install still works (no global core.hooksPath)" pre-commit install
  expect 1 "pre-commit framework hook runs after the gate" git commit -qm x
  out_has 'always-fail-marker' "pre-commit framework output is shown"
else
  skip "pre-commit not installed — framework coexistence not tested"
fi

# ================================================================================
# pre-commit escalates personal data to a BLOCK when `origin` is already public,
# so it never enters history — a WARN here plus a BLOCK at push means the fix
# needs history surgery. UNKNOWN deliberately stays lenient; see origin_is_public
# in security/gate.sh for why that inverts the file's fail-closed rule.
header "pre-commit: personal data vs origin visibility"

newrepo commitvis
git remote add origin "$(bare github.com/test/commitvis.git)"

answer PUBLIC
printf 'path = /Users/alice/project\n' > cfg.txt; git add cfg.txt
expect 1 "home path committed to a PUBLIC origin: blocked" git commit -qm homepath
out_has 'BLOCK home-path' "home path is a blocking finding when origin is public"
out_has 'origin is PUBLIC' "the escalation is announced, not silent"
# Rule 1 of gate.sh: name the rule and the file, never print the matched value.
out_lacks '/Users/alice' "the matched value is not printed"

answer PRIVATE
expect 0 "same commit to a PRIVATE origin: allowed with a warning" git commit -qm homepath
out_has 'WARN +home-path' "home path only warns when origin is private"

# UNKNOWN must NOT block a commit: it is the normal answer offline, and blocking
# every offline commit is worse than catching this one case at push time. If this
# test is ever "fixed" to expect 1, read origin_is_public first.
newrepo commitvis_unk
git remote add origin "$(bare github.com/test/commitvis-unk.git)"
answer fail
printf 'path = /Users/alice/project\n' > cfg.txt; git add cfg.txt
expect 0 "UNKNOWN visibility does not block a commit (offline must still work)" git commit -qm homepath
out_has 'WARN +home-path' "UNKNOWN visibility warns rather than blocks"

# A repo with no origin at all is the pre-first-push case: nothing is published
# yet, so warn. scan-tree is the strict check to run before that first commit.
newrepo commitvis_noorigin
answer PUBLIC
printf 'path = /Users/alice/project\n' > cfg.txt; git add cfg.txt
expect 0 "no origin: commit allowed with a warning" git commit -qm homepath
out_has 'WARN +home-path' "no origin warns rather than blocks"

# scan-tree keeps its own strictness regardless of origin — it is the explicit
# "is this tree publishable" check, and the right one to run before a first
# commit. It diffs against HEAD, so it needs an UNcommitted file to see.
printf 'log = /Users/alice/out.log\n' > uncommitted.txt
expect 1 "scan-tree stays strict about personal data even with no origin" "$GATE" scan-tree
out_has 'BLOCK home-path' "scan-tree blocks on a home path"
rm -f uncommitted.txt

# The visibility answer must come from the cache on a second commit, not a new
# gh call: pre-commit now does a lookup, and one per commit would be a tax.
newrepo commitvis_cache
git remote add origin "$(bare github.com/test/commitvis-cache.git)"
answer PUBLIC; : > "$T/gh-calls"
echo one > a.txt; git add a.txt; git commit -qm one >/dev/null 2>&1
echo two > b.txt; git add b.txt; git commit -qm two >/dev/null 2>&1
n="$(grep -c 'repo view' "$T/gh-calls" 2>/dev/null || echo 0)"
[ "$n" = 1 ] && pass "second commit in the same repo uses the cached visibility" \
             || fail "gh repo view called $n times across two commits, expected 1"

# ================================================================================
header "pre-push: visibility decides personal data"
newrepo push
printf 'contact real.person@company.io\n' > contact.md; git add contact.md; git commit -qm contact >/dev/null 2>&1

answer PRIVATE
git remote add priv "$(bare github.com/test/priv.git)"
expect 1 "personal data pushed to a PRIVATE remote: blocked (private GitHub is still GitHub)" git push -q priv main
out_has 'visibility: PRIVATE' "push announces remote visibility"
out_has 'BLOCK email' "personal data is a blocking finding on a private push"

printf '# repos that hold personal data\ntest/pdata\n' > "$T/personal-data-repos.conf"
export SECURITY_GATE_PERSONAL_DATA_REPOS="$T/personal-data-repos.conf"
git remote add pdata "$(bare github.com/test/pdata.git)"
expect 0 "personal data pushed to a listed PRIVATE personal-data repo: allowed" git push -q pdata main
out_has 'personal-data repo' "the personal-data exemption is announced"
out_has 'WARN +email' "personal data is warned, not blocked, on a listed personal-data repo"
answer PUBLIC
git remote add pdata-pub "$(bare github.com/test/pdata.git)"
rm -rf "$SECURITY_GATE_CACHE_DIR"
printf 'second real.person@company.io\n' >> contact.md; git add contact.md; git commit -n -qm contact2 >/dev/null 2>&1
expect 1 "a listed personal-data repo that turns PUBLIC blocks again" git push -q pdata-pub main
answer PRIVATE

answer PUBLIC
git remote add pub "$(bare github.com/test/pub.git)"
expect 1 "personal data pushed to a PUBLIC remote: blocked" git push -q pub main
out_has 'BLOCK email' "email is a blocking finding on a public push"

answer fail
git remote add unk "$(bare github.com/test/unknown.git)"
expect 1 "visibility lookup fails: treated as public, blocked" git push -q unk main
out_has 'UNKNOWN \(treated as public\)' "unknown visibility is stated"

git remote add local "$(bare notgithub/local.git)"
expect 1 "non-GitHub remote: treated as public, blocked" git push -q local main

# --- gitlab.com backup mirror (D112): visibility from the GitLab API, fail-closed ----------------
GL_TOKEN="fixture-gl-token-0000"
cat > "$T/bin/security" <<EOF
#!/bin/sh
[ -e "$T/no-gl-token" ] && exit 44
[ "\$1" = find-generic-password ] && { printf '%s\n' "$GL_TOKEN"; exit 0; }
exit 1
EOF
REAL_CURL="$(command -v curl)"
cat > "$T/bin/curl" <<EOF
#!/bin/sh
case "\$*" in *gitlab.com/api/v4/*) ;; *) exec "$REAL_CURL" "\$@" ;; esac
echo "\$*" >> "$T/curl-calls"
cat >> "$T/curl-stdin"
a="\$(cat "$T/gl-answer" 2>/dev/null)"
[ "\$a" = fail ] && exit 22
printf '{"id":1,"visibility":"%s"}\n' "\$a"
EOF
chmod +x "$T/bin/security" "$T/bin/curl"
gl_answer() { echo "$1" > "$T/gl-answer"; rm -rf "$SECURITY_GATE_CACHE_DIR"; : > "$T/curl-calls"; }
printf 'gitlab.com/mirror-test/*\n' >> "$T/personal-data-repos.conf"

gl_answer private
git remote add glpriv "$(bare gitlab.com/mirror-test/proj.git)"
expect 0 "GitLab mirror group, GitLab says private, group listed: personal data warns" git push -q glpriv main
out_has 'visibility: PRIVATE' "the GitLab answer is announced"
out_has 'WARN +email' "personal data warns on the listed private mirror group"
grep -qF "$GL_TOKEN" "$T/curl-calls" && fail "the GitLab token is in curl's argv" || pass "the GitLab token never reaches curl's argv"
grep -qF "PRIVATE-TOKEN: $GL_TOKEN" "$T/curl-stdin" && pass "the token reaches curl on stdin" || fail "the token reaches curl on stdin"
grep -qF "$GL_TOKEN" "$OUT" && fail "the GitLab token is in the gate's output" || pass "the GitLab token is not in the gate's output"
git remote add glpriv2 "$(bare gitlab.com/mirror-test/proj.git)"
printf 'third real.person@company.io\n' >> contact.md; git add contact.md; git commit -n -qm contact3 >/dev/null 2>&1
expect 0 "a second push to the same GitLab project" git push -q glpriv2 main
n="$(grep -c . "$T/curl-calls")"
[ "$n" = 1 ] && pass "the GitLab answer is cached like GitHub's" || fail "GitLab API called $n times, expected 1"

gl_answer private
git remote add glother "$(bare gitlab.com/other-group/proj.git)"
expect 1 "GitLab says private but the group is not listed: personal data blocks" git push -q glother main
out_has 'BLOCK email' "unlisted private GitLab project: email blocks"

gl_answer public
git remote add glpub "$(bare gitlab.com/mirror-test/pub.git)"
expect 1 "listed group but GitLab says public: blocked" git push -q glpub main
out_has 'visibility: PUBLIC' "a public GitLab project is announced as PUBLIC"

gl_answer internal
git remote add glint "$(bare gitlab.com/mirror-test/int.git)"
expect 1 "GitLab internal (every GitLab user can read it) counts as public: blocked" git push -q glint main
out_has 'visibility: PUBLIC' "internal is treated as PUBLIC"

gl_answer fail
git remote add glfail "$(bare gitlab.com/mirror-test/fail.git)"
expect 1 "GitLab API error: UNKNOWN, blocked" git push -q glfail main
out_has 'UNKNOWN \(treated as public\)' "a failed GitLab lookup is UNKNOWN"

gl_answer private; touch "$T/no-gl-token"
git remote add glnotok "$(bare gitlab.com/mirror-test/notok.git)"
expect 1 "no GitLab token in the Keychain: UNKNOWN, blocked" git push -q glnotok main
[ -s "$T/curl-calls" ] && fail "the GitLab API was called without a token" || pass "no token: the GitLab API is not called"
rm -f "$T/no-gl-token"

gl_answer private
git remote add gllook "$(bare gitlab.example.com/mirror-test/proj.git)"
expect 1 "a host other than gitlab.com: UNKNOWN, blocked" git push -q gllook main
[ -s "$T/curl-calls" ] && fail "the token was sent for a host other than gitlab.com" || pass "no API call (and no token) for a host other than gitlab.com"

gl_answer private
printf 'token = "%s"\n' "$(gen_pat)" > leaked.txt; git add leaked.txt; git commit -n -qm leak >/dev/null 2>&1
git remote add glsecret "$(bare gitlab.com/mirror-test/secret.git)"
expect 1 "a secret still blocks on the listed private mirror group" git push -q glsecret main
out_has 'BLOCK gitleaks' "gitleaks still blocks on a mirror push"
git reset -q --hard HEAD~1

answer PUBLIC
expect 0 "bypass with reason on a public push" env SECURITY_GATE_BYPASS="fixture contact is a public address" git push -q pub main

# ================================================================================
header "pre-push: what is scanned"
newrepo scope
answer PRIVATE
git remote add origin "$(bare github.com/test/scope.git)"
expect 0 "first push of a clean repo" git push -q origin main
printf 'k = "%s"\n' "$(gen_pat)" > leak.py; git add leak.py; git commit -n -qm "no-verify commit" >/dev/null 2>&1
expect 1 "secret committed with -n is caught at push, even to a PRIVATE remote" git push -q origin main
out_has 'BLOCK gitleaks: 1 secret\(s\) in 1 pushed commit' "push scans only the new commit"
git reset -q --hard HEAD~1

git checkout -q -b feature; echo f > f.txt; git add f.txt; git commit -qm f >/dev/null 2>&1
expect 0 "new branch push" git push -q origin feature
out_has 'scanning 1 commit\(s\)' "new branch: only commits not on the remote are scanned"
expect 0 "branch deletion push is allowed" git push -q origin :feature

git checkout -q main
bigfile big.bin 51; git add big.bin; git commit -n -qm big >/dev/null 2>&1
expect 1 "51 MB file committed with -n is caught at push" git push -q origin main
out_has 'large-file' "large-file finding on push"
git reset -q --hard HEAD~1

echo y > y.txt; git add y.txt; git -c user.email=someone@company.io commit -qm author >/dev/null 2>&1
answer PUBLIC
git remote add pub "$(bare github.com/test/scope-pub.git)"
expect 1 "non-noreply author pushed to PUBLIC is blocked" git push -q pub main
out_has 'BLOCK author-email' "author-email finding on public push"
answer PRIVATE
expect 1 "non-noreply author pushed to PRIVATE is blocked" git push -q origin main
out_has 'BLOCK author-email' "author-email is a blocking finding on a private push"
git reset -q --hard HEAD~1

echo z > z.txt; git add z.txt; git commit -qm z >/dev/null 2>&1
expect 0 "push by URL instead of remote name" git push -q "$T/remotes/github.com/test/scope.git" main

# A merge commit's own content (a conflict resolution, an "evil merge") is in no
# parent commit, so only a remerge diff of the merge itself shows it.
git checkout -q -b side; echo s > s.txt; git add s.txt; git commit -qm s >/dev/null 2>&1
git checkout -q main; echo m > m.txt; git add m.txt; git commit -qm m >/dev/null 2>&1
git merge -q --no-ff --no-commit side >/dev/null 2>&1
printf 'path = "/Users/somebody/x"\n' > merged.py; git add merged.py; git commit -n -qm "merge side" >/dev/null 2>&1
answer PUBLIC
git remote add pub2 "$(bare github.com/test/scope-pub2.git)"
expect 1 "content added by a merge commit itself is scanned" git push -q pub2 main
out_has 'BLOCK home-path: .*merged\.py' "home path from the merge commit is named"
answer PRIVATE
git reset -q --hard HEAD~1

newrepo dotfiles-push
answer PUBLIC
git remote add origin "$(bare github.com/pieteradejong/dotfiles.git)"
mkdir -p private; echo r > private/r.md; git add -f private; git commit -n -qm private >/dev/null 2>&1
expect 1 "private/ committed with -n into dotfiles is caught at push" git push -q origin main
out_has 'private-companion-repo' "private-companion-repo finding on push"

# ================================================================================
header "standards at commit: only what the commit introduces, only in own repos"
SHA40="$(printf 'a%.0s' $(seq 1 40))"
own() { git remote add origin "$(bare "github.com/pieteradejong/$1.git")"; }
newrepo std; own std
printf '{ "dependencies": { "left-pad": "^1.3.0" } }\n' > package.json; git add package.json
expect 1 "caret dependency in package.json is blocked" git commit -qm dep
out_has 'BLOCK unpinned-dependency' "unpinned-dependency finding"
out_has 'left-pad' "the dependency name is reported so it can be fixed"
printf '{ "dependencies": { "left-pad": "1.3.0", "x": "workspace:*", "y": "npm:z@2.0.0" } }\n' > package.json; git add package.json
expect 0 "exact, workspace: and aliased-exact dependencies pass" git commit -qm dep
printf '{ "devDependencies": { "old": "~2.0.0" }, "dependencies": { "left-pad": "1.3.0" } }\n' > package.json
git add package.json; git commit -n -qm legacy >/dev/null 2>&1
printf '{ "devDependencies": { "old": "~2.0.0" }, "dependencies": { "left-pad": "1.3.0", "new": "4.0.0" } }\n' > package.json; git add package.json
expect 0 "an existing unpinned dependency does not block an unrelated change" git commit -qm dep2

printf 'requests>=2.0\nflask==3.0.0\n-r base.txt\n# comment\n' > requirements.txt; git add requirements.txt
expect 1 "requirements.txt range is blocked" git commit -qm req
out_has 'requests' "the unpinned requirement is named"
printf 'requests==2.32.0\nflask==3.0.0\n' > requirements.txt; git add requirements.txt
expect 0 "pinned requirements.txt passes" git commit -qm req

if python3 -c 'import tomllib' >/dev/null 2>&1; then
  printf '[project]\nname = "p"\ndependencies = ["httpx>=0.27", "rich==13.7.1"]\n[tool.poetry.dependencies]\npython = "^3.12"\npendulum = "^3.0"\n' > pyproject.toml; git add pyproject.toml
  expect 1 "pyproject ranges (PEP 621 and poetry) are blocked" git commit -qm py
  out_has 'httpx' "PEP 621 range named"
  out_has 'pendulum' "poetry caret named"
  out_lacks 'python[,)]|: python$' "poetry's python constraint is exempt"
  printf '[project]\nname = "p"\ndependencies = ["httpx==0.27.0"]\n[tool.poetry.dependencies]\npython = "^3.12"\npendulum = "3.0.0"\n' > pyproject.toml; git add pyproject.toml
  expect 0 "pinned pyproject passes" git commit -qm py
else
  skip "python3 without tomllib: pyproject checks"
fi

mkdir -p .github/workflows
printf 'on: push\njobs:\n  a:\n    runs-on: ubuntu-latest\n    steps:\n      - uses: actions/checkout@v4\n      - uses: ./local-action\n' > .github/workflows/ci.yml; git add .github
expect 1 "tag-pinned action is blocked" git commit -qm wf
out_has 'BLOCK unpinned-action.*actions/checkout' "unpinned-action names the action"
printf 'on: push\njobs:\n  a:\n    runs-on: ubuntu-latest\n    steps:\n      - uses: actions/checkout@%s # v4.2.0\n      - uses: ./local-action\n' "$SHA40" > .github/workflows/ci.yml; git add .github
expect 0 "SHA-pinned and local actions pass" git commit -qm wf

# actionlint (D79): new errors in a changed workflow block; errors already there do not.
if command -v actionlint >/dev/null 2>&1; then
  printf 'on: push\njobs:\n  a:\n    steps:\n      - run: echo hi\n' > .github/workflows/lint.yml; git add .github
  expect 1 "a workflow job without runs-on is blocked" git commit -qm lint
  out_has 'BLOCK workflow-lint.*lint.yml.*runs-on' "workflow-lint names the file and the error"
  git commit -n -qm legacy-lint >/dev/null 2>&1
  printf 'on: push\njobs:\n  a:\n    steps:\n      - run: echo hello\n' > .github/workflows/lint.yml; git add .github
  expect 0 "an existing actionlint error does not block an unrelated edit" git commit -qm lint2
  # shellcheck disable=SC2016 # a literal GitHub expression, not a shell one
  printf 'on: push\njobs:\n  a:\n    runs-on: ubuntu-latest\n    steps:\n      - run: echo ${{ github.nope }}\n' > .github/workflows/lint.yml; git add .github
  expect 1 "an undefined expression property is blocked" git commit -qm lint3
  out_has 'BLOCK workflow-lint.*nope' "the bad property is named"
  printf 'on: push\njobs:\n  a:\n    runs-on: ubuntu-latest\n    steps:\n      - run: echo ok\n' > .github/workflows/lint.yml; git add .github
  expect 0 "a valid workflow passes" git commit -qm lint4
  PATH="$(printf '%s' "$PATH" | tr ':' '\n' | grep -v '^/opt/homebrew/bin$' | paste -sd: -)" \
    sh -c 'printf "on: push\n" > .github/workflows/lint.yml; git add .github; command -v actionlint >/dev/null && exit 9; git commit -qm lint5' > "$OUT" 2>&1
  rc=$?
  if [ "$rc" = 9 ]; then skip "actionlint is not only in /opt/homebrew/bin: missing-actionlint case"
  else out_has 'WARN *actionlint-missing' "no actionlint: a warning, not a block"; fi
  git checkout -q HEAD -- .github   # back to the valid lint.yml, nothing staged
else
  skip "actionlint not installed: workflow-lint checks"
fi

printf '{}\n' > package-lock.json; git add package-lock.json; git commit -qm lock >/dev/null 2>&1
printf '# yarn\n' > yarn.lock; git add yarn.lock
expect 1 "a second JS lockfile next to package-lock.json is blocked" git commit -qm yarn
out_has 'BLOCK multiple-lockfiles' "multiple-lockfiles finding"
unstage_all

printf 'x' > clip.MP4; git add clip.MP4
expect 1 "a video file is blocked at any size (case-insensitive)" git commit -qm video
out_has 'BLOCK media-file' "media-file finding"
unstage_all
printf 'x' > model.safetensors; git add model.safetensors
expect 1 "model weights are blocked" git commit -qm weights
unstage_all
printf 'x' > icon.png; git add icon.png
expect 0 "a small image passes" git commit -qm icon
bigfile photo.jpg 6; git add photo.jpg
expect 1 "an image over 5 MB is blocked" git commit -qm photo
unstage_all

newrepo fork-std
git remote add origin "$(bare github.com/someone-else/fork-std.git)"
printf '{ "dependencies": { "left-pad": "^1.3.0" } }\n' > package.json; git add package.json
expect 0 "standards do not apply to someone else's repo" git commit -qm dep
printf 'x' > clip.mp4; git add clip.mp4
expect 0 "media rule does not apply to someone else's repo either" git commit -qm video

# ================================================================================
header "standards at push: LICENSE and security CI"
security_ci() {
  mkdir -p .github/workflows
  printf 'on: push\njobs:\n  security:\n    uses: pieteradejong/dotfiles/.github/workflows/security-reusable.yml@%s\n' "$SHA40" > .github/workflows/security.yml
  git add .github; git commit -qm ci >/dev/null 2>&1
}
newrepo std-push
answer PUBLIC
own std-push
expect 1 "own repo without security CI or LICENSE: push to PUBLIC blocked" git push -q origin main
out_has 'BLOCK no-security-ci' "no-security-ci finding"
out_has 'BLOCK no-license' "no-license finding on a public push"
security_ci
printf 'MIT License\n\nCopyright (c) 2026 Somebody Else\n' > LICENSE; git add LICENSE; git commit -qm license >/dev/null 2>&1
expect 1 "LICENSE without the canonical holder is blocked" git push -q origin main
out_has 'BLOCK license-holder' "license-holder finding"
printf 'MIT License\n\nCopyright (c) 2026 Somebody Else\n' > LICENSE
printf 'Copyright (C) 2026 Pieter de Jong\n' > NOTICE; git add LICENSE NOTICE; git commit -qm notice >/dev/null 2>&1
expect 1 "MIT LICENSE must name the holder itself; a NOTICE does not stand in" git push -q origin main
out_has 'BLOCK license-holder' "license-holder finding for MIT with NOTICE"
printf '                    GNU GENERAL PUBLIC LICENSE\n                       Version 3, 29 June 2007\n' > LICENSE
printf 'Copyright (C) 2026 Somebody Else\n' > NOTICE; git add LICENSE NOTICE; git commit -qm gpl >/dev/null 2>&1
expect 1 "verbatim GPL text with a NOTICE naming someone else: blocked" git push -q origin main
printf 'cnc-web\nCopyright (C) 2026 Pieter de Jong\n' > NOTICE; git add NOTICE; git commit -qm gpl-notice >/dev/null 2>&1
expect 0 "verbatim GPL text with the holder in NOTICE: allowed" git push -q origin main
out_lacks 'BLOCK' "no blocking findings for GPL + NOTICE"
git rm -q NOTICE
printf 'MIT License\n\nCopyright (c) 2026 Pieter de Jong\n' > LICENSE; git add LICENSE; git commit -qm license >/dev/null 2>&1
expect 0 "own public repo with LICENSE and security CI: allowed" git push -q origin main
out_lacks 'BLOCK' "no blocking findings"

newrepo std-priv
answer PRIVATE
own std-priv
expect 1 "own PRIVATE repo still needs security CI" git push -q origin main
out_lacks 'no-license' "LICENSE is not required on a PRIVATE push"
security_ci
expect 0 "own PRIVATE repo with security CI, no LICENSE: allowed" git push -q origin main

# A listed personal-data repo can't use the CI workflow (CI can't read the
# private list and would fail on its data), so it is exempt from no-security-ci.
newrepo pdata-own
answer PRIVATE
own pdata-own
printf 'pieteradejong/pdata-own\n' >> "$T/personal-data-repos.conf"
expect 0 "listed PRIVATE personal-data repo without security CI: allowed" git push -q origin main
out_lacks 'no-security-ci' "no-security-ci is not raised for a listed personal-data repo"
answer PUBLIC
echo more >> README.md; git add README.md; git commit -qm more >/dev/null 2>&1
expect 1 "the same repo turned PUBLIC needs security CI again" git push -q origin main
out_has 'BLOCK no-security-ci' "no-security-ci is back once the repo is public"
answer PRIVATE
cd "$T/std-priv" || exit 1

printf '{ "dependencies": { "a": "^1.0.0" } }\n' > package.json; git add package.json; git commit -n -qm dep >/dev/null 2>&1
expect 1 "an unpinned dependency committed with -n is caught at push" git push -q origin main
out_has 'BLOCK unpinned-dependency' "unpinned-dependency finding on push"
git reset -q --hard HEAD~1

git remote add backup "$(bare notgithub/std-priv.git)"
answer fail
expect 0 "a local non-GitHub backup remote is held to secrets and privacy only" git push -q backup main
answer PRIVATE

# ================================================================================
header "standards at push: tests wired into CI (D108)"
tests_ci() {
  mkdir -p .github/workflows
  printf 'on: push\njobs:\n  tests:\n    runs-on: ubuntu-latest\n    steps:\n      - run: ./test.sh --ci\n' > .github/workflows/ci.yml
  git add .github; git commit -qm tests-ci >/dev/null 2>&1
}
newrepo tests-push
answer PRIVATE
own tests-push
security_ci
expect 0 "docs-only repo (no code manifest) owes no test.sh or tests CI" git push -q origin main
out_lacks 'no-test-sh' "no no-test-sh for a docs-only repo"
out_lacks 'no-tests-ci' "no no-tests-ci for a docs-only repo"
printf 'requests==2.32.3\n' > requirements.txt; git add requirements.txt; git commit -qm code >/dev/null 2>&1
expect 1 "a repo with code, no test.sh and no tests CI: push blocked" git push -q origin main
out_has 'BLOCK no-test-sh' "no-test-sh finding"
out_has 'BLOCK no-tests-ci' "no-tests-ci finding"
printf '#!/usr/bin/env bash\n# pytest would go here\necho ok\n' > test.sh; git add test.sh; git commit -qm shallow >/dev/null 2>&1
tests_ci
expect 1 "a test.sh that runs no test command is blocked (a runner named only in a comment does not count)" git push -q origin main
out_has 'BLOCK test-sh-shallow' "test-sh-shallow finding"
out_lacks 'no-tests-ci' "the workflow running ./test.sh satisfies no-tests-ci"
printf '#!/usr/bin/env bash\nset -euo pipefail\npython3 -m pytest -q\n' > test.sh; git add test.sh; git commit -qm real >/dev/null 2>&1
printf 'on: push\njobs:\n  tests:\n    runs-on: ubuntu-latest\n    steps:\n      - run: echo ok  # ./test.sh later\n' > .github/workflows/ci.yml
git add .github; git commit -qm commented >/dev/null 2>&1
expect 1 "a workflow that names ./test.sh only in a comment does not count" git push -q origin main
out_has 'BLOCK no-tests-ci' "no-tests-ci for a commented-out test.sh"
tests_ci
expect 0 "a repo with code, a real test.sh and a workflow running it: allowed" git push -q origin main
out_lacks 'BLOCK' "no blocking findings once tests are wired into CI"

newrepo tests-pdata
answer PRIVATE
own tests-pdata
printf 'pieteradejong/tests-pdata\n' >> "$T/personal-data-repos.conf"
printf 'requests==2.32.3\n' > requirements.txt; git add requirements.txt; git commit -qm code >/dev/null 2>&1
expect 0 "listed PRIVATE personal-data repo is exempt from the tests rule too" git push -q origin main
out_lacks 'no-test-sh' "no no-test-sh for a listed personal-data repo"

newrepo tests-fork
git remote add origin "$(bare github.com/someone-else/tests-fork.git)"
printf 'requests==2.32.3\n' > requirements.txt; git add requirements.txt; git commit -qm code >/dev/null 2>&1
expect 0 "the tests rule does not apply to someone else's repo" git push -q origin main
out_lacks 'no-test-sh' "no no-test-sh for a fork"
answer PRIVATE

# ================================================================================
header "ci mode (security-reusable.yml)"
newrepo ci-mode
own ci-mode
security_ci
printf 'MIT License\n\nCopyright (c) 2026 Pieter de Jong\n' > LICENSE; git add LICENSE; git commit -qm license >/dev/null 2>&1
BASE="$(git rev-parse HEAD)"
printf 'contact real.person@company.io\n' > contact.md; git add contact.md; git commit -n -qm contact >/dev/null 2>&1
expect 1 "ci: personal data blocks even on a PRIVATE repo" env SECURITY_GATE_VISIBILITY=PRIVATE "$GATE" ci "$BASE"
out_has 'BLOCK email' "ci reports the email finding"
expect 1 "ci ignores the bypass variable" env SECURITY_GATE_VISIBILITY=PRIVATE SECURITY_GATE_BYPASS="trying to bypass in ci" "$GATE" ci "$BASE"
git reset -q --hard HEAD~1
echo ok > ok.txt; git add ok.txt; git commit -qm ok >/dev/null 2>&1
expect 0 "ci: a clean range passes" env SECURITY_GATE_VISIBILITY=PUBLIC "$GATE" ci "$BASE"
out_has 'scanning 1 commit' "ci scans only base..HEAD"
expect 0 "ci: an all-zero base (new branch) scans all of HEAD" env SECURITY_GATE_VISIBILITY=PUBLIC "$GATE" ci 0000000000000000000000000000000000000000

# ================================================================================
header "private personal-values list (fixture copy of security/)"
# The gate finds the list at <its own dir>/../private/security/, with no env
# override (one would let anyone point it at /dev/null). So the test runs a copy
# of security/ next to its own fixture private/ list.
DF="$T/df"; mkdir -p "$DF/private/security"; cp -R "$DOTFILES_DIR/security" "$DF/security"
printf '# fixture\nzq-fixture-value-7731\n' > "$DF/private/security/personal-patterns.conf"
newrepo pvalues
BASE="$(git rev-parse HEAD)"
printf 'note: zq-fixture-value-7731\n' > notes.md; git add notes.md; git commit -n -qm value >/dev/null 2>&1
expect 1 "a listed personal value blocks in ci" env SECURITY_GATE_VISIBILITY=PUBLIC "$DF/security/gate.sh" ci "$BASE"
out_has 'BLOCK personal-value: 1 line' "personal-value finding names the line count"
out_lacks 'zq-fixture' "the listed value is never echoed"
git reset -q --hard HEAD~1
printf 'note: nothing listed here\n' > notes.md; git add notes.md; git commit -n -qm clean >/dev/null 2>&1
expect 0 "a line without a listed value passes" env SECURITY_GATE_VISIBILITY=PUBLIC "$DF/security/gate.sh" ci "$BASE"
rm "$DF/private/security/personal-patterns.conf"
"$DF/security/gate.sh" status > "$OUT" 2>&1
out_has 'FAIL +private personal-patterns list missing' "status reports a missing list"

# ================================================================================
header "pre-push: visibility cache"
newrepo viscache   # not "cache": that is $SECURITY_GATE_CACHE_DIR, which answer() deletes
answer PUBLIC; : > "$T/gh-calls"
git remote add origin "$(bare github.com/test/viscache.git)"
git push -q origin main >/dev/null 2>&1
echo z > z.txt; git add z.txt; git commit -qm z >/dev/null 2>&1
git push -q origin main >/dev/null 2>&1
n="$(grep -c 'repo view' "$T/gh-calls")"
[ "$n" = 1 ] && pass "second push to the same repo uses the cached visibility" || fail "gh repo view called $n times, expected 1"

# ================================================================================
header "scan-tree"
newrepo tree
printf 'k = "%s"\n' "$(gen_pat)" > untracked.py
echo x > .env
expect 1 "scan-tree finds problems in untracked files" "$GATE" scan-tree
out_has 'gitleaks' "scan-tree runs gitleaks on untracked content"
out_has 'env-file' "scan-tree applies file-name rules to untracked files"
if [ -z "$(git diff --cached --name-only)" ]; then pass "scan-tree leaves the real index untouched"; else fail "scan-tree modified the real index"; fi
rm -f untracked.py .env
expect 0 "scan-tree on a clean tree passes" "$GATE" scan-tree

# ================================================================================
header "status"
newrepo status
"$GATE" status > "$OUT" 2>&1
out_has 'ok +hook\.security-gate-commit registered for pre-commit' "status sees the commit hook"
out_has 'ok +hook\.security-gate-push registered for pre-push' "status sees the push hook"
git config hook.security-gate-commit.enabled false
"$GATE" status > "$OUT" 2>&1; rc=$?
[ "$rc" != 0 ] && pass "status fails when a repo disables the gate" || fail "status passed with the gate disabled"
out_has 'disabled \(enabled=false\)' "status names the disabled hook"

# ================================================================================
header "performance"
newrepo perf
for i in $(seq 1 200); do printf 'line %s\nvalue = %s\n' "$i" "$i" > "file$i.txt"; done
git add .
start="$(perl -MTime::HiRes=time -e 'printf "%.3f", time')"
git commit -qm many >/dev/null 2>&1; rc=$?
end="$(perl -MTime::HiRes=time -e 'printf "%.3f", time')"
secs="$(awk -v a="$start" -v b="$end" 'BEGIN { printf "%.2f", b - a }')"
[ "$rc" = 0 ] && pass "200-file commit passes" || fail "200-file commit failed"
awk -v s="$secs" 'BEGIN { exit !(s < 5) }' && pass "200-file commit gated in ${secs}s (< 5s)" || fail "200-file commit took ${secs}s"

# ================================================================================
header "no secret value ever printed"
leaked=0
for f in "$T"/out "$SECURITY_GATE_BYPASS_LOG"; do
  [ -f "$f" ] || continue
  grep -qF -f "$SECRETS" "$f" && leaked=1
done
[ "$leaked" = 0 ] && pass "no generated secret appears in gate output or the bypass log" || fail "a generated secret was printed"

# ================================================================================
header "Summary"
echo -e "  ${GREEN}Passed${NC}: $PASS_COUNT"
echo -e "  ${RED}Failed${NC}: $FAIL_COUNT"
[ "$SKIP_COUNT" -gt 0 ] && echo -e "  ${YELLOW}Skipped${NC}: $SKIP_COUNT"
[ "$FAIL_COUNT" -eq 0 ]
