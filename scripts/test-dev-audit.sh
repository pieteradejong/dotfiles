#!/usr/bin/env bash
#
# test-dev-audit.sh — test suite for dev-audit.sh.
#
# dev-audit.sh walks ~91 real git repos, so its safety properties cannot be
# tested by running it against the real workspace and hoping. This suite builds
# a throwaway DEV_ROOT of fixture repos with known defects, runs the audit
# against that, and asserts on what it finds and - more importantly - on what
# it did not touch.
#
# Run: ./scripts/test-dev-audit.sh [--verbose]
# Exit: 0 all passed, 1 otherwise.

set -u

# Fixture repos deliberately commit secrets and .env files. This machine's global
# git config registers the commit/push security gate, which (correctly) refuses
# them — so the whole suite runs under an isolated, gate-free git config.
GIT_TEST_HOME="$(mktemp -d)"
export GIT_CONFIG_GLOBAL="$GIT_TEST_HOME/gitconfig" GIT_CONFIG_NOSYSTEM=1
printf '[user]\n\tname = Test\n\temail = test@example.com\n[init]\n\tdefaultBranch = main\n' > "$GIT_CONFIG_GLOBAL"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
AUDIT="$SCRIPT_DIR/dev-audit.sh"
VERBOSE=false
[ "${1:-}" = "--verbose" ] && VERBOSE=true

RED="\033[31m"; GREEN="\033[32m"; YELLOW="\033[33m"; CYAN="\033[36m"; BOLD="\033[1m"; NC="\033[0m"
PASS_COUNT=0; FAIL_COUNT=0

pass() { PASS_COUNT=$((PASS_COUNT+1)); echo -e "  ${GREEN}✓ PASS${NC}: $1"; }
fail() { FAIL_COUNT=$((FAIL_COUNT+1)); echo -e "  ${RED}✗ FAIL${NC}: $1"; }
info() { $VERBOSE && echo -e "  ${YELLOW}→${NC} $1"; return 0; }
header() { echo ""; echo -e "${BOLD}${CYAN}── $1 ──${NC}"; }

# assert_finding <tsv> <severity> <repo> <check>
assert_finding() {
  local tsv="$1" sev="$2" repo="$3" check="$4"
  if LC_ALL=C grep -q "^${sev}	[a-z]*	${repo}	${check}	" "$tsv"; then
    pass "$repo -> $sev $check"
  else
    fail "$repo -> expected $sev $check, not found"
    $VERBOSE && grep "	${repo}	" "$tsv" | sed 's/^/      /'
  fi
}

assert_no_finding() {
  local tsv="$1" repo="$2" check="$3"
  if LC_ALL=C grep -q "	${repo}	${check}	" "$tsv"; then
    fail "$repo -> should NOT report $check"
  else
    pass "$repo -> correctly silent on $check"
  fi
}

# ---------------------------------------------------------------------------
# Fixtures: a throwaway workspace of repos with known, deliberate defects.
# ---------------------------------------------------------------------------
FIXTURE_ROOT=""
OUT_DIR=""

mkrepo() {
  local d="$FIXTURE_ROOT/projects/$1"; shift
  mkdir -p "$d"
  git -c init.defaultBranch=main init -q "$d"
  git -C "$d" config user.email "test@example.com"
  git -C "$d" config user.name "Test"
  printf '%s\n' "$@" > /dev/null
  echo "$d"
}

commit_all() {
  local d="$1" msg="${2:-init}"
  git -C "$d" add -A >/dev/null 2>&1
  git -C "$d" -c commit.gpgsign=false commit -qm "$msg" >/dev/null 2>&1
}

build_fixtures() {
  FIXTURE_ROOT="$(mktemp -d)"
  OUT_DIR="$(mktemp -d)"
  mkdir -p "$FIXTURE_ROOT/projects"

  # clean-repo: everything correct. Must produce no FAILs.
  local d; d="$(mkrepo clean-repo)"
  printf 'MIT License\n\nCopyright (c) 2026 Pieter de Jong\n' > "$d/LICENSE"
  printf '.env\n.env.*\n!.env.example\n.DS_Store\n__pycache__/\n.venv/\nvenv/\nnode_modules/\n**/node_modules/\n**/.env\n.mypy_cache/\n.ruff_cache/\n.pytest_cache/\n.vscode/\n.idea/\n*.log\n' > "$d/.gitignore"
  mkdir -p "$d/.github/workflows"
  # Every standard met, including the edge cases each check must NOT flag: an
  # own reusable workflow called @main, a SHA-pinned third-party action, local
  # and workspace references, requirement options, one lockfile, a small image.
  cat > "$d/.github/workflows/ci.yml" <<'YML'
name: ci
on: [push]
jobs:
  security:
    uses: pieteradejong/dotfiles/.github/workflows/security-reusable.yml@main
  test:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
      - uses: ./.github/actions/local
      - run: ./test.sh --ci
YML
  printf '{"name":"x","license":"MIT","dependencies":{"a":"1.2.3","b":"workspace:*","c":"npm:d@4.5.6"},"devDependencies":{"e":"0.0.1-beta.2"},"peerDependencies":{"react":"^19.0.0"}}\n' > "$d/package.json"
  printf '{}\n' > "$d/package-lock.json"
  printf '# pinned\n-r base.txt\nflask==3.0.0  # web\nrequests[socks]==2.32.3\n\n' > "$d/requirements.txt"
  printf '[project]\nname = "x"\ndependencies = ["httpx==0.27.0"]\n[tool.poetry.dependencies]\npython = "^3.12"\nrich = "13.7.1"\n' > "$d/pyproject.toml"
  printf 'PNG' > "$d/icon.png"
  printf '# clean\n' > "$d/README.md"
  printf '#!/usr/bin/env bash\nset -euo pipefail\n' > "$d/init.sh"
  printf '#!/usr/bin/env bash\nset -euo pipefail\n' > "$d/test.sh"
  commit_all "$d"
  # A genuinely clean repo has an off-machine copy. Without a remote it would
  # (correctly) FAIL no-remote and no-offmachine-copy, so give it a bare
  # upstream and push, otherwise this fixture cannot test "no false positives".
  git -c init.defaultBranch=main init -q --bare "$FIXTURE_ROOT/upstream-clean.git"
  git -C "$d" remote add origin "$FIXTURE_ROOT/upstream-clean.git"
  git -C "$d" push -q -u origin main >/dev/null 2>&1

  # tracked-env: a committed .env. The classic incident.
  d="$(mkrepo tracked-env)"
  printf 'SECRET_VALUE=hunter2_do_not_leak\n' > "$d/.env"
  printf '# x\n' > "$d/README.md"
  commit_all "$d"

  # leaky-content: secret-shaped content in a tracked file.
  d="$(mkrepo leaky-content)"
  printf 'aws_key = "AKIAIOSFODNN7EXAMPLE"\n' > "$d/config.py"
  commit_all "$d"

  # fixture-noise: the SAME shapes, but in a test file. Must NOT be reported.
  d="$(mkrepo fixture-noise)"
  mkdir -p "$d/tests"
  printf 'EMAIL = "john.doe@example.com"\nKEY = "AKIAIOSFODNN7EXAMPLE"\n' > "$d/tests/test_fixtures.py"
  commit_all "$d"

  # no-license-repo: no LICENSE, no .gitignore, no CI.
  d="$(mkrepo no-license-repo)"
  printf '# x\n' > "$d/README.md"
  commit_all "$d"

  # bad-copyright: wrong holder spelling + manifest disagreeing with LICENSE.
  d="$(mkrepo bad-copyright)"
  printf 'MIT License\n\nCopyright (c) 2026 Peter de Jong\n' > "$d/LICENSE"
  printf '{"name":"x","license":"ISC"}\n' > "$d/package.json"
  printf '.env\n.DS_Store\n__pycache__/\n.venv/\nvenv/\nnode_modules/\n**/node_modules/\n**/.env\n' > "$d/.gitignore"
  commit_all "$d"

  # published-ssh: a tracked ssh config with a real-looking host and account.
  d="$(mkrepo published-ssh)"
  mkdir -p "$d/ssh"
  # Every value here must be synthetic: this file is tracked in a public repo.
  printf 'Host prod\n  HostName ssh.realhost.example-not.net\n  User acct-abc123\n  Port 12345\n' > "$d/ssh/config"
  commit_all "$d"

  # do-not-touch: must be skipped entirely, with no git command run in it.
  d="$(mkrepo do-not-touch)"
  printf 'SECRET_VALUE=must_never_be_scanned\n' > "$d/.env"
  commit_all "$d"

  # not-a-repo: a plain directory under projects/.
  mkdir -p "$FIXTURE_ROOT/projects/not-a-repo"
  printf 'x\n' > "$FIXTURE_ROOT/projects/not-a-repo/file.txt"

  # --- fixtures added 2026-09-07 with the new checks -------------------------

  # grouped/deep-repo: a repo one level deeper than projects/<repo>. Before the
  # maxdepth fix this was invisible AND its parent was reported `not-a-repo`.
  mkdir -p "$FIXTURE_ROOT/projects/grouped"
  d="$FIXTURE_ROOT/projects/grouped/deep-repo"
  mkdir -p "$d"
  git -c init.defaultBranch=main init -q "$d"
  git -C "$d" config user.email "test@example.com"
  git -C "$d" config user.name "Test"
  printf 'SECRET_VALUE=deep_and_unseen\n' > "$d/.env"
  commit_all "$d"

  # malformed-license: a LICENSE that is captured terminal output, not a license.
  d="$(mkrepo malformed-license)"
  printf "Looks like there's already a license file for this project.\n\033[2KExiting...\n" > "$d/LICENSE"
  printf '.env\n.DS_Store\n__pycache__/\n.venv/\nvenv/\nnode_modules/\n**/node_modules/\n**/.env\n' > "$d/.gitignore"
  commit_all "$d"

  # unignored-env: has a .gitignore, but .env is not in it.
  d="$(mkrepo unignored-env)"
  printf '.DS_Store\n__pycache__/\n.venv/\nvenv/\nnode_modules/\n**/node_modules/\n' > "$d/.gitignore"
  printf '# x\n' > "$d/README.md"
  commit_all "$d"

  # unlisted-fork: the same gap as unignored-env, but origin is someone else's
  # GitHub repo and the skip list does not name it. Policy checks must skip it.
  d="$(mkrepo unlisted-fork)"
  printf '.DS_Store\nnode_modules/\n' > "$d/.gitignore"
  printf '# x\n' > "$d/README.md"
  commit_all "$d"
  git -C "$d" remote add origin git@github.com:someone-else/upstream.git

  # org-own: the same gap, under an org's remote, but an `own:` row says the
  # repo is ours. Policy checks must still run.
  d="$(mkrepo org-own)"
  printf '.DS_Store\nnode_modules/\n' > "$d/.gitignore"
  printf '# x\n' > "$d/README.md"
  commit_all "$d"
  git -C "$d" remote add origin git@github.com:some-org-of-ours/org-own.git

  # uncommitted-env: the committed .gitignore lacks .env; only an uncommitted
  # edit adds it. Covered on this disk, not in what a push sends.
  d="$(mkrepo uncommitted-env)"
  printf '.DS_Store\nnode_modules/\n' > "$d/.gitignore"
  printf '# x\n' > "$d/README.md"
  commit_all "$d"
  printf '.env\n.env.*\n' >> "$d/.gitignore"

  # deleted-secret: a .env committed and then removed. Invisible to ls-files,
  # fully present in history. The case --history exists for.
  d="$(mkrepo deleted-secret)"
  printf 'SECRET_VALUE=was_here_then_deleted\n' > "$d/.env"
  printf '# x\n' > "$d/README.md"
  commit_all "$d" "add env"
  rm "$d/.env"
  printf '.env\n.DS_Store\n__pycache__/\n.venv/\nvenv/\nnode_modules/\n**/node_modules/\n**/.env\n' > "$d/.gitignore"
  commit_all "$d" "remove env"

  # secret-assignment: a quoted literal assigned to a secret-shaped name.
  d="$(mkrepo secret-assignment)"
  printf 'DB_PASSWORD = "s0mething-quite-long-here"\n' > "$d/settings.py"
  commit_all "$d"

  # placeholder-assignment: the same shape, but a placeholder. Must NOT fire.
  d="$(mkrepo placeholder-assignment)"
  printf 'DB_PASSWORD = "${DB_PASSWORD}"\nAPI_KEY = "<your-key>"\n' > "$d/settings.py"
  commit_all "$d"

  # gitleaks-bait: a synthetic credential that gitleaks will actually flag.
  # NOT reusing leaky-content's AKIAIOSFODNN7EXAMPLE: that is AWS's own
  # documentation key and gitleaks allowlists it, so asserting on it silently
  # tests nothing. It still exercises our own CONTENT_RULES, which is what that
  # fixture is for. Generated at runtime: a literal token in this file would be
  # found by the very scanners this repo runs on itself (the gate, CI gitleaks).
  d="$(mkrepo gitleaks-bait)"
  # Bounded read: an unbounded `tr < /dev/urandom` never exits where SIGPIPE is ignored (CI).
  GITLEAKS_BAIT="ghp_$(head -c 8192 /dev/urandom | LC_ALL=C tr -dc 'A-Za-z0-9' | head -c 36)"
  printf 'TOKEN = "%s"\n' "$GITLEAKS_BAIT" > "$d/app.py"
  commit_all "$d"

  # --- fixtures added 2026-09-26 with the repo-standards checks ----------------

  # standards-bad: breaks every repo-standards rule once. A workflow exists but
  # calls only the secrets-only gitleaks workflow, so no-security-ci must fire.
  d="$(mkrepo standards-bad)"
  printf 'MIT License\n\nCopyright (c) 2026 Pieter de Jong\n' > "$d/LICENSE"
  printf '.env\n.DS_Store\n' > "$d/.gitignore"
  mkdir -p "$d/.github/workflows" "$d/web" "$d/media"
  cat > "$d/.github/workflows/ci.yml" <<'YML'
jobs:
  gitleaks:
    uses: pieteradejong/dotfiles/.github/workflows/gitleaks-reusable.yml@main
  test:
    steps:
      - uses: actions/checkout@v4
      - uses: "actions/setup-node@v4" # tag, not SHA
YML
  printf '{"dependencies":{"a":"^1.2.3","b":"~2.0.0","c":"latest"},"devDependencies":{"d":"1.x"}}\n' > "$d/web/package.json"
  printf '{}\n' > "$d/web/package-lock.json"
  printf '# x\n' > "$d/web/yarn.lock"
  printf 'flask>=2\nrequests\n' > "$d/requirements.txt"
  printf '[tool.poetry.dependencies]\npython = "^3.12"\nrich = "^13.0"\n' > "$d/pyproject.toml"
  printf 'x' > "$d/media/clip.MP4"
  printf 'x' > "$d/model.safetensors"
  head -c $((6 * 1024 * 1024)) /dev/zero > "$d/media/huge.png"
  # tracked-data FAIL (D74): a locked original and a Notes store. -f: the global gitignore
  # ignores both, which is the point of it; the audit must still see them once tracked.
  mkdir -p "$d/originals_read_only/objects" "$d/raw"
  printf 'x' > "$d/originals_read_only/objects/ab12"
  printf 'x' > "$d/raw/NoteStore.sqlite-wal"
  git -C "$d" add -f originals_read_only/objects/ab12 raw/NoteStore.sqlite-wal >/dev/null 2>&1
  commit_all "$d"

  # data-warn: databases and exports outside fixtures (WARN), plus exempt test data.
  d="$(mkrepo data-warn)"
  mkdir -p "$d/exports" "$d/tests/fixtures" "$d/backend/data"
  printf 'x' > "$d/exports/contacts.vcf"
  printf 'x' > "$d/app.SQLITE"
  printf 'x' > "$d/tests/fixtures/sample.db"
  printf 'x' > "$d/backend/data/test_demographics.db"
  printf '# docs about originals\n' > "$d/originals.md"
  commit_all "$d"

  # docs-only: markdown and a LICENSE, no code manifest. Owes no scripts.
  d="$(mkrepo docs-only)"
  printf 'MIT License\n\nCopyright (c) 2026 Pieter de Jong\n' > "$d/LICENSE"
  printf '# notes\n' > "$d/README.md"
  printf '# more notes\n' > "$d/notes.md"
  commit_all "$d"

  # half-scripted: a code manifest with init.sh but no test.sh.
  d="$(mkrepo half-scripted)"
  printf 'requests==2.32.3\n' > "$d/requirements.txt"
  printf '#!/usr/bin/env bash\nset -euo pipefail\n' > "$d/init.sh"
  commit_all "$d"

  # dup-logs: a TODO.md with the same item twice and a decision log with two
  # entries titled alike. Clean otherwise, so only docs-redundant may fire.
  d="$(mkrepo dup-logs)"
  printf 'MIT License\n\nCopyright (c) 2026 Pieter de Jong\n' > "$d/LICENSE"
  printf '# notes\n' > "$d/README.md"
  printf '# TODO\n\n- [ ] Wire the nightly export job into launchd\n- [ ] Review the export schema\n- [x] Wire the nightly export job into launchd\n' > "$d/TODO.md"
  mkdir -p "$d/docs"
  printf '# Decisions\n\n## 1. Exports run nightly from launchd\n**Verified:** ok\n\n## 2. Exports run nightly, from launchd\n**Verified:** ok\n' > "$d/docs/DECISIONS.md"
  commit_all "$d"

  # --- vetting fixtures (deps / deploy / quality / backup decisions, D87) ---
  # Invented content only. The register, dev-includes file and tool stubs live
  # outside projects/ so list_repos never sees them.
  VET="$FIXTURE_ROOT/vet"; mkdir -p "$VET/bin"
  cat > "$VET/repos.md" <<'REG'
| Dir | What | Shape | Git | Last | Deploy | Docker | Portfolio |
|---|---|---|---|---|---|---|---|
| `vet-deploy` | fixture | static | own | 2026-11 | Vercel | keep (compose) | — |
| `vet-ok` | fixture | static | own | 2026-11 | Vercel | no | — |
| `vet-exercise` | fixture | exercise | own | 2026-11 | — | no | — |
| `deps-vuln` | fixture | cli | own | 2026-11 | — | no | — |
| `deps-nodb` | fixture | cli | own | 2026-11 | — | no | — |
REG

  # vet-deploy: deploys (static on Vercel) and misses everything a fresh clone needs.
  d="$(mkrepo vet-deploy)"
  mkdir -p "$d/src"
  printf '{"name":"vd","scripts":{"build":"vite build"},"dependencies":{"a":"1.0.0"}}\n' > "$d/package.json"
  printf 'const u = process.env.API_URL;\nconst t = process.env.SECRET_TOKEN;\nconst m = process.env.NODE_ENV;\n' > "$d/src/app.js"
  printf 'API_URL=example_value_must_not_print\n' > "$d/.env.example"
  printf '.env\nnode_modules/\n' > "$d/.gitignore"
  printf '#!/usr/bin/env bash\necho ok\n' > "$d/test.sh"
  printf '# vd\n\nRun `./run.sh`, then `npm run dev`, or `npm run --silent build`.\n' > "$d/README.md"
  commit_all "$d"
  # An untracked real .env: deploy checks must never open it.
  printf 'API_URL=real_env_value_never_read\n' > "$d/.env"

  # vet-ok: the same shape with every deploy and quality check met.
  d="$(mkrepo vet-ok)"
  mkdir -p "$d/src" "$d/tests" "$d/.github/workflows"
  printf '{"name":"vo","engines":{"node":"26"},"scripts":{"test":"node --test","lint":"eslint ."},"dependencies":{"a":"1.0.0"}}\n' > "$d/package.json"
  printf '{"lockfileVersion":3,"packages":{}}\n' > "$d/package-lock.json"
  printf 'const u = process.env.API_URL;\nconst v = process.env.VERCEL_ENV;\n' > "$d/src/app.js"
  printf 'test("x", () => {});\n' > "$d/tests/app.test.js"
  printf 'export API_URL=\n' > "$d/.env.example"
  printf 'jobs:\n  tests:\n    runs-on: ubuntu-latest\n' > "$d/.github/workflows/ci.yml"
  printf '#!/usr/bin/env bash\nset -euo pipefail\ncase "${1:-}" in --list) exit 0 ;; esac\nnpm test\n' > "$d/test.sh"
  printf '# vo\n\nRun `./test.sh` or `npm run test`.\n' > "$d/README.md"
  commit_all "$d"

  # vet-exercise: code, no tests, but an exercise: INFO only, no deploy checks.
  d="$(mkrepo vet-exercise)"
  printf '{"name":"ve","dependencies":{"a":"1.0.0"}}\n' > "$d/package.json"
  printf 'console.log(process.env.FOO);\n' > "$d/index.js"
  commit_all "$d"

  # vet-unlisted: code, but no row in the register.
  d="$(mkrepo vet-unlisted)"
  printf 'requests==2.32.3\n' > "$d/requirements.txt"
  commit_all "$d"

  # deps-vuln / deps-nodb: lockfiles whose marker tells the osv-scanner stub
  # what to answer. Package names in them must never reach the findings.
  d="$(mkrepo deps-vuln)"
  printf '{"lockfileVersion":3,"packages":{"node_modules/leftpad-fixture-pkg":{"version":"0.0.1"}},"marker":"VULN"}\n' > "$d/package-lock.json"
  commit_all "$d"
  d="$(mkrepo deps-nodb)"
  printf 'flask==3.0.0 # NODB\n' > "$d/requirements.txt"
  commit_all "$d"

  # osv-scanner stub: answers per lockfile by marker, with .source.path as the
  # real tool reports it, and records its arguments so the tests can prove
  # every scan ran --offline and count batch vs per-repo calls. A NODB marker
  # fails the whole call (exit 127), as a missing ecosystem database does,
  # unless OSV_STUB_NODB_OK=1.
  cat > "$VET/bin/osv-scanner" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${OSV_STUB_LOG:-/dev/null}"
case "$*" in *--download-offline-databases*) exit 0 ;; esac
files=""; next=0
for a in "$@"; do
  if [ "$next" = 1 ]; then files="$files $a"; next=0; fi
  [ "$a" = "-L" ] && next=1
done
res=""; rc=0
for f in $files; do
  if grep -q NODB "$f" 2>/dev/null && [ "${OSV_STUB_NODB_OK:-0}" != 1 ]; then exit 127; fi
  if grep -q VULN "$f" 2>/dev/null; then
    res="$res${res:+,}{\"source\":{\"path\":\"$f\",\"type\":\"lockfile\"},\"packages\":[{\"groups\":[{\"max_severity\":\"9.8\"},{\"max_severity\":\"5.0\"},{\"max_severity\":\"\"}]}]}"
    rc=1
  fi
done
printf '{"results":[%s]}\n' "$res"; exit "$rc"
STUB
  # gh stub for --github: deps-vuln is public.
  printf '#!/usr/bin/env bash\nprintf "deps-vuln\\tPUBLIC\\n"\n' > "$VET/bin/gh"
  # test-sh linter stub: FAIL list unless test.sh handles --list.
  cat > "$VET/testsh-lint.sh" <<'STUB'
#!/usr/bin/env bash
if grep -q -- '--list' "$1/test.sh"; then echo "ok    list"; exit 0; fi
echo "FAIL  list             no --list"; exit 1
STUB
  # deps-vet stub (D94): --counts line by repo name, and a log of every repo it
  # was asked about, so exempt repos can be proven untouched.
  cat > "$VET/deps-vet.sh" <<'STUB'
#!/usr/bin/env bash
repo="${*: -1}"; printf '%s\n' "$(basename "$repo")" >> "${DEPSVET_STUB_LOG:-/dev/null}"
case "$(basename "$repo")" in
  vet-deploy) echo "deps-vet: ecos=js unused=2 misplaced=1 missing=0 checked=yes"; exit 1 ;;
  vet-exercise) echo "deps-vet: ecos=js unused=0 misplaced=0 missing=0 checked=partial"; exit 3 ;;
  vet-unlisted) echo "deps-vet: ecos=py unused=0 misplaced=0 missing=1 checked=yes"; exit 1 ;;
  *) echo "deps-vet: ecos=js unused=0 misplaced=0 missing=0 checked=yes"; exit 0 ;;
esac
STUB
  chmod +x "$VET/bin/osv-scanner" "$VET/bin/gh" "$VET/testsh-lint.sh" "$VET/deps-vet.sh"

  # Backup decisions: ignored data that is undecided, listed, marked
  # rebuildable, rebuildable by name, and an originals folder.
  mkbig() { mkdir -p "$(dirname "$1")"; dd if=/dev/zero of="$1" bs=1024 count=2048 2>/dev/null; }
  d="$(mkrepo data-undecided)"
  printf 'data/\nnode_modules/\noriginals_read_only/\n' > "$d/.gitignore"; printf '# x\n' > "$d/README.md"
  commit_all "$d"
  mkbig "$d/data/raw/export.bin"; mkbig "$d/node_modules/pkg/blob.bin"
  mkbig "$d/originals_read_only/scan-0001.bin"
  d="$(mkrepo data-listed)"
  printf 'data/\n' > "$d/.gitignore"; printf '# x\n' > "$d/README.md"; commit_all "$d"
  mkbig "$d/data/keep.bin"
  d="$(mkrepo data-rebuildable)"
  printf 'cache-data/\n' > "$d/.gitignore"; printf '# x\n' > "$d/README.md"; commit_all "$d"
  mkbig "$d/cache-data/x.bin"
  printf '# fixture includes\nprojects/data-listed/data/\n# rebuildable: projects/data-rebuildable/cache-data\n' > "$VET/dev-includes.txt"
  # The file is read-only, as real originals are; the folder stays writable so cleanup can remove the fixture.
  chmod a-w "$FIXTURE_ROOT/projects/data-undecided/originals_read_only/scan-0001.bin"

  # A skiplist scoped to the fixtures.
  SKIPLIST_FIXTURE="$FIXTURE_ROOT/skiplist.conf"
  printf 'skip:do-not-touch:test fixture, must never be scanned\nfork:fixture-noise:test fixture fork\nown:org-own:test fixture, our repo under an org\n' \
    > "$SKIPLIST_FIXTURE"
}

cleanup() { [ -n "$FIXTURE_ROOT" ] && rm -rf "$FIXTURE_ROOT"; [ -n "$OUT_DIR" ] && rm -rf "$OUT_DIR"; rm -rf "$GIT_TEST_HOME"; }
trap cleanup EXIT

run_audit() {
  DEV_ROOT="$FIXTURE_ROOT" SKIPLIST_FILE="$SKIPLIST_FIXTURE" \
    "$AUDIT" --out "$OUT_DIR" --quiet "$@" >/dev/null 2>&1
  echo "$(findings_path "$@")"
}

# The TSV a run writes: a partial run (--only C) gets its own name (D98).
findings_path() {
  local suffix=""
  while [ $# -gt 0 ]; do
    [ "$1" = --only ] && { suffix="-${2:-}"; break; }
    shift
  done
  echo "$OUT_DIR/findings-$(date +%Y-%m-%d)$suffix.tsv"
}

# ---------------------------------------------------------------------------
echo -e "${BOLD}${CYAN}dev-audit test suite${NC}"
build_fixtures
info "fixtures at $FIXTURE_ROOT"
# A global ignore file that covers .env, as ~/.gitignore_global does on the real
# machine. The audit must not count it: a clone elsewhere does not have it. Set
# after the fixtures are built, so the ones that commit a .env still can.
printf '.env\n.env.*\n' > "$GIT_TEST_HOME/gitignore_global"
printf '[core]\n\texcludesFile = %s\n' "$GIT_TEST_HOME/gitignore_global" >> "$GIT_CONFIG_GLOBAL"
# Every run reads the fixture register and includes file, never the private
# ones, and finds the tool stubs first on PATH.
export REPOS_REGISTER="$VET/repos.md" DEV_INCLUDES="$VET/dev-includes.txt" \
       TESTSH_LINT="$VET/testsh-lint.sh" DATA_MIN_MB=1 OSV_STUB_LOG="$GIT_TEST_HOME/osv.log" \
       DEPS_VET="$VET/deps-vet.sh" DEPSVET_STUB_LOG="$GIT_TEST_HOME/depsvet.log"
export PATH="$VET/bin:$PATH"
# The originals folder's contents before any audit run: checksum, mtime, mode.
# BSD stat first (macOS), GNU stat as the fallback (the Debian test container).
originals_state() {
  local f
  find "$FIXTURE_ROOT/projects/data-undecided/originals_read_only" -type f | LC_ALL=C sort | while IFS= read -r f; do
    cksum < "$f"
    stat -f '%m %Sp' "$f" 2>/dev/null || stat -c '%Y %A' "$f"
  done
}
ORIG_BEFORE="$(originals_state)"

# --- 1. read-only guarantee -------------------------------------------------
header "1. Read-only guarantee (the property that matters most)"
STAMP="$(mktemp)"; sleep 1
TSV="$(run_audit)"

# The default run scans files on disk and must say so in its id. Asserted here
# because every later run writes the same dated TSV.
if command -v gitleaks >/dev/null 2>&1; then
  assert_finding    "$TSV" FAIL gitleaks-bait gitleaks-disk
  assert_no_finding "$TSV" gitleaks-bait gitleaks-history
fi

CHANGED="$(find "$FIXTURE_ROOT" -newer "$STAMP" -not -path '*/.git/*' 2>/dev/null | grep -v "^$FIXTURE_ROOT$" || true)"
if [ -z "$CHANGED" ]; then
  pass "No file under the scanned root was created, modified or deleted"
else
  fail "Audit modified files under the scanned root:"
  echo "$CHANGED" | head -5 | sed 's/^/      /'
fi

LOCKS="$(find "$FIXTURE_ROOT" -name index.lock 2>/dev/null | wc -l | tr -d ' ')"
[ "$LOCKS" = "0" ] && pass "No .git/index.lock left behind (--no-optional-locks)" \
                   || fail "Left $LOCKS index.lock file(s) behind"

if grep -rqI 'no-optional-locks' "$SCRIPT_DIR/audit/lib.sh"; then
  pass "git_ro() uses --no-optional-locks"
else
  fail "git_ro() is missing --no-optional-locks"
fi

# Comments are stripped first, and the pattern is anchored to COMMAND
# POSITION. Both matter: these files document what they refuse to do, and one
# finding message legitimately contains the string "git gc" while running no
# such thing. Matching raw text would fail on the tool's own documentation.
code_of() { sed 's/#.*//' "$@" 2>/dev/null; }
MUTATING_RE='(^|[;&|]|\$\()[[:space:]]*git(_ro)?[[:space:]][^;&|]*[[:space:]](commit|push|gc|checkout|reset|clean|filter-branch|update-ref|stash)([[:space:]]|$)'
if code_of "$AUDIT" "$SCRIPT_DIR"/audit/*.sh | grep -qE "$MUTATING_RE"; then
  fail "A mutating git subcommand is invoked in the audit sources"
  code_of "$AUDIT" "$SCRIPT_DIR"/audit/*.sh | grep -nE "$MUTATING_RE" | head -3 | sed 's/^/      /'
else
  pass "No mutating git subcommand is invoked anywhere in the sources"
fi

# Prove the check above can actually fail, so a green result means something.
if printf '%s\n' '  git -C "$r" push origin main' | grep -qE "$MUTATING_RE"; then
  pass "  (self-check: the mutating-git detector catches a real 'git push')"
else
  fail "  (self-check: the mutating-git detector is broken - it misses 'git push')"
fi

# --- 2. findings fire correctly ---------------------------------------------
header "2. Checks fire on known-bad fixtures"
[ -s "$TSV" ] && pass "Findings file written" || fail "No findings file at $TSV"

assert_finding "$TSV" FAIL tracked-env     env-file
assert_finding "$TSV" FAIL leaky-content   aws-access-key
assert_finding "$TSV" FAIL no-license-repo no-gitignore
assert_finding "$TSV" WARN bad-copyright   copyright-drift
assert_finding "$TSV" WARN bad-copyright   license-mismatch
assert_finding "$TSV" WARN not-a-repo      not-a-repo
assert_finding "$TSV" FAIL tracked-env     no-remote

# --- 3. no false positives ---------------------------------------------------
header "3. Clean fixtures stay clean"
if LC_ALL=C grep -q '^FAIL	[a-z]*	clean-repo	' "$TSV"; then
  fail "clean-repo produced a FAIL"
  $VERBOSE && grep '	clean-repo	' "$TSV" | sed 's/^/      /'
else
  pass "clean-repo produced no FAIL"
fi
assert_no_finding "$TSV" fixture-noise aws-access-key
assert_no_finding "$TSV" fixture-noise email

# --- 4. do-not-touch is honoured ---------------------------------------------
header "4. Skip list"
assert_no_finding "$TSV" do-not-touch env-file
if LC_ALL=C grep -q '	do-not-touch	' "$TSV"; then
  fail "Skipped repo produced findings"
else
  pass "Skipped repo produced no findings at all"
fi

# --- 5. secrets never appear in output ---------------------------------------
header "5. Findings never quote the matched value"
LEAKED=0
for v in hunter2_do_not_leak AKIAIOSFODNN7EXAMPLE must_never_be_scanned "${GITLEAKS_BAIT:-unset-bait}"; do
  if LC_ALL=C grep -q "$v" "$TSV" 2>/dev/null; then fail "Secret value '$v' leaked into findings"; LEAKED=1; fi
  if [ -f "$OUT_DIR/audit-$(date +%Y-%m-%d).md" ] && LC_ALL=C grep -q "$v" "$OUT_DIR/audit-$(date +%Y-%m-%d).md"; then
    fail "Secret value '$v' leaked into the rendered report"; LEAKED=1
  fi
done
[ "$LEAKED" = 0 ] && pass "No fixture secret value appears in the findings or the report"

# --- 6. output confidentiality ------------------------------------------------
header "6. Report confidentiality"
REPORT="$OUT_DIR/audit-$(date +%Y-%m-%d).md"
[ -f "$REPORT" ] && pass "Report rendered" || fail "No report at $REPORT"
if [ -f "$REPORT" ]; then
  PERM="$(ls -l "$REPORT" | cut -c1-10)"
  [ "$PERM" = "-rw-------" ] && pass "Report is chmod 600 ($PERM)" || fail "Report perms are $PERM, expected -rw-------"
fi

# The tool must refuse to write findings inside a git repo.
GITOUT="$(mktemp -d)"; git -c init.defaultBranch=main init -q "$GITOUT"
DEV_ROOT="$FIXTURE_ROOT" SKIPLIST_FILE="$SKIPLIST_FIXTURE" "$AUDIT" --out "$GITOUT" --quiet >/dev/null 2>&1
RC=$?
[ "$RC" = "3" ] && pass "Refuses to write findings into a git repo (exit 3)" \
                || fail "Wrote into a git repo instead of refusing (exit $RC)"
rm -rf "$GITOUT"

# --- 7. exit codes ------------------------------------------------------------
header "7. Exit codes"
DEV_ROOT="$FIXTURE_ROOT" SKIPLIST_FILE="$SKIPLIST_FIXTURE" "$AUDIT" --no-report --quiet >/dev/null 2>&1
[ $? -eq 1 ] && pass "Exits 1 when a FAIL is present" || fail "Did not exit 1 despite FAIL findings"

DEV_ROOT="$FIXTURE_ROOT" SKIPLIST_FILE="$SKIPLIST_FIXTURE" "$AUDIT" --bogus-flag >/dev/null 2>&1
[ $? -eq 2 ] && pass "Exits 2 on unknown option" || fail "Wrong exit code for unknown option"

# --- 8. all categories produce output ------------------------------------------
header "8. Every category runs (regression: CAT was a global and collided)"
for c in git policy privacy disk deps deploy quality; do
  if LC_ALL=C awk -F'\t' -v c="$c" '$2==c{f=1} END{exit !f}' "$TSV"; then
    pass "Category '$c' produced findings"
  else
    fail "Category '$c' produced nothing - modules may be overwriting each other"
  fi
done

# A full run must not degrade into fork failure partway (the Bus error
# regression: process substitutions in nested loops left thousands of
# unreaped children, and later modules silently produced nothing).
header "9. Full run completes without fork exhaustion"
ERROUT="$(mktemp)"
DEV_ROOT="$HOME/dev" DEV_AUDIT_NO_GITLEAKS=1 DEV_AUDIT_NO_OSV=1 DEV_AUDIT_NO_UNUSED=1 \
  "$AUDIT" --no-report --quiet >/dev/null 2>"$ERROUT"
if grep -qiE 'bus error|cannot fork|resource temporarily unavailable' "$ERROUT"; then
  fail "Full run against ~/dev hit a fork/resource error"
  head -3 "$ERROUT" | sed 's/^/      /'
else
  pass "Full run against the real ~/dev completed with no fork errors"
fi
rm -f "$ERROUT"

# --- 10. portability -----------------------------------------------------------
header "10. Portability (macOS bash 3.2 + BSD userland)"
for f in "$AUDIT" "$SCRIPT_DIR"/audit/*.sh; do
  [ -f "$f" ] || continue
  bash -n "$f" 2>/dev/null || fail "Syntax error: $(basename "$f")"
done
pass "All sources parse"

if code_of "$AUDIT" "$SCRIPT_DIR"/audit/*.sh \
     | grep -qE '\b(mapfile|readarray)\b|declare -A|\$\{[a-zA-Z_]+,,\}|\$\{[a-zA-Z_]+\^\^\}'; then
  fail "Uses a bash 4+ feature; macOS ships bash 3.2"
else
  pass "No bash 4+ features (no mapfile/readarray, no declare -A, no case expansion)"
fi

if code_of "$AUDIT" "$SCRIPT_DIR"/audit/*.sh \
     | grep -qE "xargs +-[a-z]*d |xargs +-[a-z]*r |grep +-P|sed +-r|find .* -printf"; then
  fail "Uses a GNU-only flag; BSD userland on macOS will not accept it"
else
  pass "No GNU-only flags (xargs -d/-r, grep -P, sed -r, find -printf)"
fi

# --- 11. the .gitignore naming trap ---------------------------------------------
header "11. dotfiles/.gitignore naming trap"
DF="$(cd "$SCRIPT_DIR/.." && pwd)"
IGNORED=0
for f in "$AUDIT" "$SCRIPT_DIR"/audit/*; do
  [ -e "$f" ] || continue
  git -C "$DF" check-ignore -q "$f" 2>/dev/null && { fail "IGNORED by .gitignore: $(basename "$f")"; IGNORED=1; }
done
[ "$IGNORED" = 0 ] && pass "No audit source is caught by .gitignore"

for f in reports/x.md audit-reports/findings-2026-01-01.tsv audit-2026-01-01.md audit-2026-01-01-launchd.md findings-2026-01-01-launchd.tsv; do
  git -C "$DF" check-ignore -q "$f" 2>/dev/null && pass "Output ignored: $f" \
    || fail "Output NOT ignored, could be published: $f"
done

# --- 12. checks added 2026-09-07 -----------------------------------------------
header "12. Discovery depth, license sanity, .env, history, committer email"

TSV12="$(run_audit --history)"

# Discovery: the deep repo is seen at all, and its parent is not mislabeled.
assert_finding    "$TSV12" FAIL deep-repo env-file
assert_no_finding "$TSV12" grouped not-a-repo

# A LICENSE that is not a license.
assert_finding "$TSV12" FAIL malformed-license license-malformed
assert_no_finding "$TSV12" clean-repo license-malformed

# .env missing from .gitignore is its own FAIL, not buried in gitignore-gaps.
# The fixture global ignore file covers .env; unignored-env must still FAIL.
assert_finding "$TSV12" FAIL unignored-env gitignore-env
assert_no_finding "$TSV12" clean-repo gitignore-env
# A clone of someone else's repo is skipped even when the skip list misses it.
assert_no_finding "$TSV12" unlisted-fork gitignore-env
assert_no_finding "$TSV12" unlisted-fork no-license
assert_finding    "$TSV12" FAIL org-own gitignore-env
# Coverage that exists only in an uncommitted .gitignore is a WARN of its own.
assert_finding    "$TSV12" WARN uncommitted-env gitignore-env-uncommitted
assert_no_finding "$TSV12" uncommitted-env gitignore-env
assert_no_finding "$TSV12" clean-repo gitignore-env-uncommitted

# History: a secret deleted from HEAD is still reported.
assert_finding "$TSV12" FAIL deleted-secret history-env-file
# ...and not double-reported as a currently-tracked file.
assert_no_finding "$TSV12" deleted-secret env-file

# Generic secret-shaped assignment, with placeholders suppressed.
assert_finding    "$TSV12" WARN secret-assignment secret-assignment
assert_no_finding "$TSV12" placeholder-assignment secret-assignment

# Committer identity is reported (fixtures commit as test@example.com).
assert_finding "$TSV12" INFO clean-repo committer-email

# The do-not-touch repo stays untouched even with history scanning on.
assert_no_finding "$TSV12" do-not-touch history-env-file
assert_no_finding "$TSV12" do-not-touch committer-email

# The audit must not emit shell errors. This is not pedantry: a
# "integer expression expected" from a bad numeric comparison silently
# discarded EVERY gitleaks finding in the 2026-09-07 run, and the run still
# exited 0. A tool that reports nothing because it errored is worse than one
# that crashes.
STDERR12="$(mktemp)"
DEV_ROOT="$FIXTURE_ROOT" SKIPLIST_FILE="$SKIPLIST_FIXTURE" \
  "$AUDIT" --out "$OUT_DIR" --quiet --history >/dev/null 2>"$STDERR12"
if [ -s "$STDERR12" ]; then
  fail "audit wrote to stderr: $(head -2 "$STDERR12" | tr '\n' ' ')"
else
  pass "Audit run produces no shell errors on stderr"
fi
rm -f "$STDERR12"

# gitleaks, when installed, must actually report the fixture secret.
if command -v gitleaks >/dev/null 2>&1; then
  # Each scan mode has its own id; the default run's is asserted in section 1.
  assert_finding    "$TSV12" FAIL gitleaks-bait gitleaks-history
  assert_no_finding "$TSV12" gitleaks-bait gitleaks-disk
  # ...and the value itself must not reach the report, even via the scanner.
  if LC_ALL=C grep -q 'aB3dE5fG7hI9jK1lM3nO5pQ7rS9tU1vW3xY5' "$TSV12" 2>/dev/null; then
    fail "gitleaks finding leaked the credential value into the report"
  else
    pass "gitleaks findings are redacted in the report"
  fi
else
  info "gitleaks not installed; skipping its assertion"
fi

# Still no secret values anywhere in the history-scanning output.
if LC_ALL=C grep -qE 'hunter2_do_not_leak|deep_and_unseen|was_here_then_deleted|s0mething-quite-long-here' \
     "$TSV12" "${TSV12%.tsv}.md" 2>/dev/null; then
  fail "history/gitleaks output leaked a secret value"
else
  pass "No secret value appears in output, including history findings"
fi

# --- 13. repo-standards checks added 2026-09-26 ---------------------------------
header "13. Repo standards: security CI, pins, lockfiles, media, action SHAs"

# Each check fires on the fixture that breaks it...
assert_finding "$TSV12" FAIL standards-bad   no-security-ci
assert_finding "$TSV12" FAIL no-license-repo no-security-ci
assert_finding "$TSV12" FAIL standards-bad   unpinned-deps
assert_finding "$TSV12" FAIL standards-bad   multiple-lockfiles
assert_finding "$TSV12" FAIL standards-bad   tracked-media
assert_finding "$TSV12" FAIL standards-bad   tracked-data
assert_finding "$TSV12" WARN data-warn       tracked-data
assert_finding "$TSV12" FAIL standards-bad   unpinned-action
# workflow-lint (D79): the fixture's ci.yml has no `on:` and a job without runs-on.
if command -v actionlint >/dev/null 2>&1; then
  assert_finding "$TSV12" WARN standards-bad workflow-lint
  assert_no_finding "$TSV12" clean-repo workflow-lint
else
  echo "  - SKIP: actionlint not installed: workflow-lint"
fi
assert_finding "$TSV12" FAIL standards-bad   gitignore-env
assert_finding "$TSV12" WARN standards-bad   gitignore-gaps
# no-project-scripts: a nested web/package.json counts as a code manifest; a
# docs-only repo owes nothing; one missing script is still a finding and the
# message names exactly which.
# A missing test.sh is WARN (the gate blocks the next push on it, D108).
assert_finding    "$TSV12" WARN standards-bad   no-project-scripts
assert_no_finding "$TSV12" docs-only            no-project-scripts
assert_no_finding "$TSV12" clean-repo           no-project-scripts
assert_finding    "$TSV12" WARN half-scripted   no-project-scripts
# no-tests-ci (D108): a repo with code and no workflow running ./test.sh; the
# clean repo's ci.yml runs it; a docs-only repo owes nothing.
assert_finding    "$TSV12" WARN standards-bad   no-tests-ci
assert_finding    "$TSV12" WARN half-scripted   no-tests-ci
assert_no_finding "$TSV12" clean-repo           no-tests-ci
assert_no_finding "$TSV12" docs-only            no-tests-ci
if LC_ALL=C grep -q '	half-scripted	no-project-scripts	missing: test.sh (' "$TSV12"; then
  pass "no-project-scripts names only the missing script"
else
  fail "no-project-scripts message wrong: $(LC_ALL=C grep '	half-scripted	no-project-scripts	' "$TSV12" | cut -f5)"
fi
if LC_ALL=C grep -q '	standards-bad	no-project-scripts	missing: init.sh test.sh (' "$TSV12"; then
  pass "no-project-scripts names both missing scripts"
else
  fail "no-project-scripts message wrong: $(LC_ALL=C grep '	standards-bad	no-project-scripts	' "$TSV12" | cut -f5)"
fi

# docs-redundant: a duplicated TODO item and two alike decision titles are one
# INFO finding that counts them; a clean repo and a docs-only repo get none.
assert_finding    "$TSV12" INFO dup-logs   docs-redundant
assert_no_finding "$TSV12" clean-repo      docs-redundant
assert_no_finding "$TSV12" docs-only       docs-redundant
if LC_ALL=C grep -q '	dup-logs	docs-redundant	2 duplicate or near-duplicate log entries: TODO.md:5 todo-dup; docs/DECISIONS.md:6 decision-dup-title (' "$TSV12"; then
  pass "docs-redundant counts both kinds and names file:line kind"
else
  fail "docs-redundant message wrong: $(LC_ALL=C grep '	dup-logs	docs-redundant	' "$TSV12" | cut -f5)"
fi

# ...and stays silent on the clean repo's edge cases.
for c in no-security-ci unpinned-deps unpinned-deps-skipped multiple-lockfiles tracked-media tracked-data unpinned-action gitignore-gaps; do
  assert_no_finding "$TSV12" clean-repo "$c"
done
# The retired INFO check is gone, not duplicated.
assert_no_finding "$TSV12" no-license-repo no-ci

# Counts are exact, so a check that over- or under-matches is caught. 4 npm
# ranges + 2 requirements + 1 poetry; 2 tag-pinned actions.
if LC_ALL=C grep -q '	standards-bad	unpinned-deps	7 dependency spec' "$TSV12"; then
  pass "unpinned-deps counts 7 specs (npm 4, requirements 2, poetry 1; python exempt)"
else
  fail "unpinned-deps count wrong: $(LC_ALL=C grep '	standards-bad	unpinned-deps	' "$TSV12" | cut -f5)"
fi
if LC_ALL=C grep -q '	standards-bad	unpinned-action	2 action' "$TSV12"; then
  pass "unpinned-action counts 2 tag-pinned uses (own reusable workflow exempt)"
else
  fail "unpinned-action count wrong: $(LC_ALL=C grep '	standards-bad	unpinned-action	' "$TSV12" | cut -f5)"
fi
MEDIA_MSG="$(LC_ALL=C grep '	standards-bad	tracked-media	' "$TSV12" | cut -f5)"
case "$MEDIA_MSG" in
  *clip.MP4*model.safetensors*huge.png*|*clip.MP4*huge.png*model.safetensors*) pass "tracked-media names video (any case), weights and the oversized image" ;;
  *) fail "tracked-media message incomplete: $MEDIA_MSG" ;;
esac
case "$(LC_ALL=C grep '	standards-bad	tracked-data	' "$TSV12" | cut -f5)" in
  *originals_read_only/objects/ab12*raw/NoteStore.sqlite-wal*) pass "tracked-data FAIL names the original and the Notes store" ;;
  *) fail "tracked-data FAIL message wrong: $(LC_ALL=C grep '	standards-bad	tracked-data	' "$TSV12" | cut -f5)" ;;
esac
DATA_MSG="$(LC_ALL=C grep '	data-warn	tracked-data	' "$TSV12" | cut -f5)"
case "$DATA_MSG" in
  *sample.db*|*test_demographics*|*originals.md*) fail "tracked-data flags exempt test data or a doc: $DATA_MSG" ;;
  *app.SQLITE*exports/contacts.vcf*|*exports/contacts.vcf*app.SQLITE*) pass "tracked-data WARN names the DB (any case) and the export, not test fixtures" ;;
  *) fail "tracked-data WARN message incomplete: $DATA_MSG" ;;
esac
case "$(LC_ALL=C grep '	standards-bad	multiple-lockfiles	' "$TSV12" | cut -f5)" in
  *web*) pass "multiple-lockfiles names the directory holding both" ;;
  *) fail "multiple-lockfiles does not name web/" ;;
esac

# ---------------------------------------------------------------------------
header "launchd register (60-launchd.sh, D69)"
LD="$(mktemp -d)"; mkdir -p "$LD/agents" "$LD/src"
printf '<plist>a</plist>\n' > "$LD/agents/com.test.listed.plist"
printf '<plist>a</plist>\n' > "$LD/src/com.test.listed.plist"
printf '<plist>new</plist>\n' > "$LD/agents/com.test.drifted.plist"
printf '<plist>old</plist>\n' > "$LD/src/com.test.drifted.plist"
printf '<plist>@HOME@</plist>\n' > "$LD/src/com.test.template.plist"
printf '<plist>/Users/x</plist>\n' > "$LD/agents/com.test.template.plist"
printf '<plist>x</plist>\n' > "$LD/agents/com.test.unlisted.plist"
printf '<plist>x</plist>\n' > "$LD/agents/com.test.unwanted.plist"
cat > "$LD/launchd.md" <<REG
| Label | Installed | Trigger | Runs | Source | Last change | Decision |
|---|---|---|---|---|---|---|
| \`com.test.listed\` | yes | daily | x | \`$LD/src/com.test.listed.plist\` | - | - |
| \`com.test.drifted\` | yes | daily | x | \`$LD/src/com.test.drifted.plist\` | - | - |
| \`com.test.template\` | yes | daily | x | \`$LD/src/com.test.template.plist\` | - | - |
| \`com.test.unwanted\` | no | daily | x | \`app\` | - | - |
| \`com.test.missing\` | yes | daily | x | \`app\` | - | - |
REG
LDOUT="$(mktemp -d)"
DEV_ROOT="$FIXTURE_ROOT" SKIPLIST_FILE="$SKIPLIST_FIXTURE" LAUNCHD_REGISTER="$LD/launchd.md" LAUNCH_AGENTS_DIR="$LD/agents" \
  "$AUDIT" --only launchd --out "$LDOUT" --quiet >/dev/null 2>&1
TSVLD="$(ls "$LDOUT"/findings-*.tsv)"
assert_finding    "$TSVLD" WARN com.test.unlisted  launchd-unregistered
assert_finding    "$TSVLD" WARN com.test.unwanted  launchd-installed-not-wanted
assert_finding    "$TSVLD" WARN com.test.missing   launchd-not-installed
assert_finding    "$TSVLD" INFO com.test.drifted   launchd-source-drift
assert_no_finding "$TSVLD" com.test.listed   launchd-source-drift
assert_no_finding "$TSVLD" com.test.template launchd-source-drift
assert_no_finding "$TSVLD" com.test.listed   launchd-unregistered
DEV_ROOT="$FIXTURE_ROOT" SKIPLIST_FILE="$SKIPLIST_FIXTURE" LAUNCHD_REGISTER="$LD/none.md" LAUNCH_AGENTS_DIR="$LD/agents" \
  "$AUDIT" --only launchd --out "$LDOUT" --quiet >/dev/null 2>&1
assert_finding    "$TSVLD" WARN - launchd-no-register
rm -rf "$LD" "$LDOUT"

# ---------------------------------------------------------------------------
header "Claude Code config guardrails (50-gate.sh -> claude-config-check.py, D88)"
CC="$(mktemp -d)"
CCOUT="$(mktemp -d)"
# A stub check: one PASS line and one FAIL line, run with python3 like the real one.
printf 'print("  - PASS: deny: fine")\nprint("  - FAIL: hooks: unlisted http http://127.0.0.1:9/hook on 1 events: Stop")\nraise SystemExit(1)\n' > "$CC/stub.py"
DEV_ROOT="$FIXTURE_ROOT" SKIPLIST_FILE="$SKIPLIST_FIXTURE" CLAUDE_CONFIG_CHECK="$CC/stub.py" \
  "$AUDIT" --only gate --out "$CCOUT" --quiet >/dev/null 2>&1
TSVCC="$(ls "$CCOUT"/findings-*.tsv)"
assert_finding "$TSVCC" FAIL - claude-config
if [ "$(LC_ALL=C grep -c '	claude-config	' "$TSVCC")" = 1 ]; then
  pass "one FAIL line -> one claude-config finding; PASS lines are not findings"
else
  fail "claude-config finding count is not 1"
fi
DEV_ROOT="$FIXTURE_ROOT" SKIPLIST_FILE="$SKIPLIST_FIXTURE" CLAUDE_CONFIG_CHECK="$CC/absent.py" \
  "$AUDIT" --only gate --out "$CCOUT" --quiet >/dev/null 2>&1
assert_finding "$TSVCC" WARN - claude-config
rm -rf "$CC" "$CCOUT"

# ---------------------------------------------------------------------------
header "14. Vetting: deps, deploy, quality, backup decisions (D87)"
TSVV="$(run_audit)"
cp "$TSVV" "$VET/full.tsv"; TSVV="$VET/full.tsv"
# deploy: the deployable fixture misses everything, the good one nothing.
assert_finding    "$TSVV" WARN vet-deploy lockfile-missing
assert_finding    "$TSVV" WARN vet-deploy runtime-unpinned
assert_finding    "$TSVV" WARN vet-deploy env-example-drift
assert_finding    "$TSVV" WARN vet-deploy docker-expected
assert_finding    "$TSVV" WARN vet-deploy vercel-no-tests-job
for c in lockfile-missing runtime-unpinned env-example-drift env-example-missing docker-expected vercel-no-tests-job; do
  assert_no_finding "$TSVV" vet-ok "$c"
  assert_no_finding "$TSVV" vet-exercise "$c"
done
assert_finding    "$TSVV" INFO vet-unlisted shape-unknown
if LC_ALL=C grep "	vet-deploy	env-example-drift	" "$TSVV" | grep -q 'SECRET_TOKEN' \
   && ! LC_ALL=C grep "	vet-deploy	env-example-drift	" "$TSVV" | grep -qE 'NODE_ENV|API_URL'; then
  pass "env-example-drift names the undocumented variable only (not NODE_ENV, not the documented API_URL)"
else
  fail "env-example-drift named the wrong variables"
fi
LEAK=0
for v in example_value_must_not_print real_env_value_never_read leftpad-fixture-pkg; do
  LC_ALL=C grep -q "$v" "$TSVV" && { fail "value or package name '$v' leaked into findings"; LEAK=1; }
done
[ "$LEAK" = 0 ] && pass "No .env value, .env.example value or package name appears in the findings"

# quality: severity follows the register shape.
assert_finding    "$TSVV" WARN vet-deploy   no-tests
assert_finding    "$TSVV" WARN vet-deploy   test-sh-shallow
assert_finding    "$TSVV" WARN vet-deploy   test-sh-shape
assert_finding    "$TSVV" WARN vet-deploy   readme-commands
assert_finding    "$TSVV" INFO vet-exercise no-tests
for c in no-tests test-sh-shallow test-sh-shape readme-commands no-lint-config; do
  assert_no_finding "$TSVV" vet-ok "$c"
done
if LC_ALL=C grep "	vet-deploy	readme-commands	" "$TSVV" | grep -q './run.sh' \
   && LC_ALL=C grep "	vet-deploy	readme-commands	" "$TSVV" | grep -q 'npm run dev' \
   && ! LC_ALL=C grep "	vet-deploy	readme-commands	" "$TSVV" | grep -qE 'silent|build'; then
  pass "readme-commands lists ./run.sh and npm run dev, not the existing build or a flag"
else
  fail "readme-commands listed the wrong commands"
fi

# deps: counts by severity, never names; offline on every per-repo scan.
assert_finding    "$TSVV" WARN deps-vuln vulnerable-deps
assert_finding    "$TSVV" WARN deps-nodb deps-skipped
assert_no_finding "$TSVV" vet-ok vulnerable-deps
if LC_ALL=C grep "	deps-vuln	vulnerable-deps	" "$TSVV" | grep -q '1 critical, 0 high, 1 medium, 1 low/unscored'; then
  pass "vulnerable-deps counts by CVSS band (unscored counted, not dropped)"
else
  fail "vulnerable-deps counts are wrong"
fi
if [ -s "$GIT_TEST_HOME/osv.log" ] && ! LC_ALL=C grep -v -- '--offline' "$GIT_TEST_HOME/osv.log" | grep -q .; then
  pass "Every osv-scanner call ran --offline (no package list sent to osv.dev)"
else
  fail "An osv-scanner call ran without --offline"
fi
# The run above had a NODB lockfile, so the batch call failed and every repo
# was scanned on its own (the fallback). With all databases present, ONE batch
# call must give the same counts.
if [ "$(LC_ALL=C grep -c -- '-L' "$GIT_TEST_HOME/osv.log")" -ge 2 ]; then
  pass "A failed batch falls back to one scan per repo"
else
  fail "A failed batch did not fall back to per-repo scans"
fi
: > "$GIT_TEST_HOME/osv.log"
TSVBATCH="$(OSV_STUB_NODB_OK=1 run_audit --only deps)"
if [ "$(awk 'END { print NR }' "$GIT_TEST_HOME/osv.log")" = 1 ] \
   && LC_ALL=C grep "	deps-vuln	vulnerable-deps	" "$TSVBATCH" | grep -q '1 critical, 0 high, 1 medium, 1 low/unscored'; then
  pass "With every database present, one batch call maps results back to the right repo"
else
  fail "Batch scan: expected one osv-scanner call and the same counts for deps-vuln"
fi
assert_no_finding "$TSVBATCH" vet-ok vulnerable-deps
: > "$GIT_TEST_HOME/osv.log"
TSVG="$(run_audit --github --only deps)"
assert_finding "$TSVG" FAIL deps-vuln vulnerable-deps
: > "$GIT_TEST_HOME/osv.log"
run_audit --only deps --osv-download >/dev/null
if [ "$(LC_ALL=C grep -c -- '--download-offline-databases' "$GIT_TEST_HOME/osv.log")" = 1 ] \
   && [ "$(LC_ALL=C grep -cE -- '(^| )--offline( |$)' "$GIT_TEST_HOME/osv.log")" -ge 2 ]; then
  pass "--osv-download fetches once, then scans each repo --offline"
else
  fail "--osv-download did not download exactly once before offline scans"
fi
DEV_ROOT="$FIXTURE_ROOT" SKIPLIST_FILE="$SKIPLIST_FIXTURE" PATH="/usr/bin:/bin" \
  /bin/bash "$AUDIT" --only deps --out "$OUT_DIR" --quiet >/dev/null 2>&1
assert_finding "$(findings_path --only deps)" WARN - deps-skipped

# unused-deps (D94): counts only, never names; a crashed tool is "not checked".
assert_finding    "$TSVV" WARN vet-deploy   unused-deps
assert_finding    "$TSVV" WARN vet-exercise unused-deps-skipped
assert_finding    "$TSVV" INFO vet-unlisted unused-deps
assert_no_finding "$TSVV" vet-ok unused-deps
if LC_ALL=C grep "	vet-deploy	unused-deps	" "$TSVV" | grep -q '2 unused, 1 misplaced, 0 undeclared'; then
  pass "unused-deps carries the helper's counts"
else
  fail "unused-deps counts are wrong"
fi
if [ -s "$GIT_TEST_HOME/depsvet.log" ] \
   && ! LC_ALL=C grep -qxE 'fixture-noise|do-not-touch' "$GIT_TEST_HOME/depsvet.log"; then
  pass "deps-vet never ran in a fork or a skip-listed repo"
else
  fail "deps-vet ran in an exempt repo (or never ran)"
fi
DEPS_VET="$VET/nope.sh" DEV_ROOT="$FIXTURE_ROOT" SKIPLIST_FILE="$SKIPLIST_FIXTURE" \
  "$AUDIT" --only deps --out "$OUT_DIR" --quiet >/dev/null 2>&1
assert_finding "$(findings_path --only deps)" WARN - unused-deps-skipped
TSVU="$(DEV_AUDIT_NO_UNUSED=1 run_audit --only deps)"
assert_no_finding "$TSVU" vet-deploy unused-deps

# backup decisions.
TSVB="$(run_audit --only disk)"
assert_finding    "$TSVB" WARN data-undecided data-no-backup-decision
assert_no_finding "$TSVB" data-listed      data-no-backup-decision
assert_no_finding "$TSVB" data-rebuildable data-no-backup-decision
if LC_ALL=C grep "	data-undecided	data-no-backup-decision	" "$TSVB" | grep -q 'node_modules'; then
  fail "data-no-backup-decision counted node_modules (rebuildable by name)"
else
  pass "data-no-backup-decision ignores rebuildable dirs by name"
fi
DEV_INCLUDES="$VET/none.txt" DEV_ROOT="$FIXTURE_ROOT" SKIPLIST_FILE="$SKIPLIST_FIXTURE" \
  "$AUDIT" --only disk --out "$OUT_DIR" --quiet >/dev/null 2>&1
assert_finding "$(findings_path --only disk)" WARN - backup-includes-missing

# Without the register, deploy reports "not measured" once instead of guessing.
REPOS_REGISTER="$VET/none.md" DEV_ROOT="$FIXTURE_ROOT" SKIPLIST_FILE="$SKIPLIST_FIXTURE" \
  "$AUDIT" --only deploy --out "$OUT_DIR" --quiet >/dev/null 2>&1
TSVN="$(findings_path --only deploy)"
assert_finding    "$TSVN" WARN - deploy-not-measured
assert_no_finding "$TSVN" vet-deploy lockfile-missing

# Exempt repos: the fork and the skipped repo get no vetting findings.
for c in vulnerable-deps unused-deps no-tests lockfile-missing shape-unknown; do
  assert_no_finding "$TSVV" fixture-noise "$c"
  assert_no_finding "$TSVV" do-not-touch "$c"
done

header "15. --only validation and the rendered report"
DEV_ROOT="$FIXTURE_ROOT" SKIPLIST_FILE="$SKIPLIST_FIXTURE" "$AUDIT" --only nonsense --no-report >/dev/null 2>&1
[ $? -eq 2 ] && pass "Unknown --only category exits 2 (does not run nothing and look clean)" \
             || fail "Unknown --only category did not exit 2"
run_audit >/dev/null
REPORT="$OUT_DIR/audit-$(date +%Y-%m-%d).md"
if LC_ALL=C grep -qE '^Findings: \*\*[0-9]+ FAIL\*\*, [0-9]+ WARN, [0-9]+ INFO\.$' "$REPORT"; then
  pass "Report summary line is one line of plain counts (the '0\\n0' bug)"
else
  fail "Report summary line is malformed"
fi
for t in "Dependency vulnerabilities" "Deployability" "Production quality"; do
  LC_ALL=C grep -q "^## $t" "$REPORT" && pass "Report has a '$t' section" || fail "Report lacks a '$t' section"
done
for c in deps deploy quality; do
  DEV_ROOT="$FIXTURE_ROOT" SKIPLIST_FILE="$SKIPLIST_FIXTURE" "$AUDIT" --only "$c" --no-report >/dev/null 2>&1
  [ $? -le 1 ] && pass "--only $c runs" || fail "--only $c failed to run"
done

# D98: a same-day partial run neither overwrites the full run's files nor reads as a full audit.
# (2026-11-26: `--only launchd` replaced the day's report and TSV, which showed 0 FAIL.)
header "16. A partial run keeps its own names and says it is partial"
PFULL="$(run_audit)"
PFULL_SUM="$(shasum "$PFULL" "$OUT_DIR/audit-$(date +%Y-%m-%d).md" 2>/dev/null)"
PPART="$(run_audit --only launchd)"
PREPORT="$OUT_DIR/audit-$(date +%Y-%m-%d)-launchd.md"
if [ -n "$PFULL_SUM" ] && [ "$(shasum "$PFULL" "$OUT_DIR/audit-$(date +%Y-%m-%d).md" 2>/dev/null)" = "$PFULL_SUM" ]; then
  pass "--only launchd left the full run's report and TSV byte-identical"
else
  fail "--only launchd changed the full run's report or TSV"
fi
if [ "$PPART" = "$OUT_DIR/findings-$(date +%Y-%m-%d)-launchd.tsv" ] && [ -f "$PPART" ]; then
  pass "--only launchd wrote findings-<date>-launchd.tsv"
else
  fail "no findings-<date>-launchd.tsv"
fi
if [ -f "$PREPORT" ] && LC_ALL=C grep -q '^# Workspace audit — .* (partial: --only launchd)$' "$PREPORT" \
   && LC_ALL=C grep -q '^Scope: \*\*partial run' "$PREPORT"; then
  pass "The partial report says partial in its title and scope line"
else
  fail "The partial report does not say it is partial"
fi
if LC_ALL=C grep -q 'partial' "$OUT_DIR/audit-$(date +%Y-%m-%d).md"; then
  fail "The full report calls itself partial"
else
  pass "The full report does not call itself partial"
fi

# Originals: byte-for-byte and mtime-for-mtime unchanged after every run above.
if [ -n "$ORIG_BEFORE" ] && [ "$(originals_state)" = "$ORIG_BEFORE" ]; then
  pass "originals_read_only/ is unchanged (checksums, mtimes, modes) after every audit run"
else
  fail "originals_read_only/ changed during the audit"
fi

# ---------------------------------------------------------------------------
echo ""
echo -e "${BOLD}${CYAN}── Summary ──${NC}"
echo -e "  ${GREEN}Passed${NC}: $PASS_COUNT"
echo -e "  ${RED}Failed${NC}: $FAIL_COUNT"
echo ""
[ "$FAIL_COUNT" -eq 0 ] && { echo -e "  ${GREEN}${BOLD}All tests passed${NC}"; exit 0; }
echo -e "  ${RED}${BOLD}$FAIL_COUNT test(s) failed${NC}"; exit 1
