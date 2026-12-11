#!/usr/bin/env bash
#
# patterns.sh — the one list of what must never be published.
#
# Sourced, never executed, by:
#   security/gate.sh              the commit/push gate, over staged or pushed changes
#   scripts/audit/30-privacy.sh   dotaudit, over tracked files across ~/dev
#
# Change a rule here and both enforce it. This file is PUBLIC: it holds shapes,
# never real values. Exact personal values (the real email, real hostnames) live
# in private/security/personal-patterns.conf, which only the gate loads.
#
# Everything is bash 3.2 compatible (macOS /bin/bash).
#
# shellcheck disable=SC2034 # every variable here is used by the files that source it
#
# NOTE ON FILENAMES: dotfiles/.gitignore ignores *secret*, *token*, *password*,
# *credential*, *api_key*, *.local and *.log. A new file here with one of those
# in its name is silently untracked. See docs/dev-audit.md § Gotchas.

# Filenames that should never be committed, as shell glob patterns matched
# against each path. "<rule-name>|<glob>".
TRACKED_FILE_RULES='
env-file|.env
env-file|*/.env
env-file|.env.*
env-file|*/.env.*
private-key|*.key
private-key|*.p12
private-key|*.pfx
ssh-key|*id_rsa
ssh-key|*id_ed25519
ssh-key|*id_ecdsa
shell-history|*.zsh_history
shell-history|*.bash_history
aws-credentials|*.aws/credentials
'

# Gate-only additions. Kept apart from TRACKED_FILE_RULES so dotaudit's
# established baseline does not shift under it; the gate only ever sees new
# changes, so it can be stricter from day one. Promote a rule into
# TRACKED_FILE_RULES once the workspace is clean of it.
# personal-originals / personal-data-store (D74): locked originals of personal data and the
# Apple Notes / Messages stores never go into git, private repos included (~/dev/CLAUDE.md).
GATE_FILE_RULES='
private-key|*.pem
private-key|*.ppk
ssh-key|*id_dsa
deploy-env|.deploy-env
deploy-env|*/.deploy-env
package-auth|.npmrc.local
package-auth|.pypirc
package-auth|*/.pypirc
netrc|.netrc
netrc|*/.netrc
git-credentials|.git-credentials
git-credentials|*/.git-credentials
terraform-state|*.tfstate
terraform-state|*.tfstate.*
password-db|*.kdbx
keychain|*.keychain-db
docker-auth|.docker/config.json
docker-auth|*/.docker/config.json
vpn-config|*.ovpn
personal-originals|originals_read_only/*
personal-originals|*/originals_read_only/*
personal-data-store|NoteStore.sqlite
personal-data-store|NoteStore.sqlite-*
personal-data-store|*/NoteStore.sqlite
personal-data-store|*/NoteStore.sqlite-*
personal-data-store|chat.db
personal-data-store|chat.db-*
personal-data-store|*/chat.db
personal-data-store|*/chat.db-*
'

# Secret-shaped content. Matched with grep -l (filenames only), never -o.
# "<rule-name>|<ERE>". gitleaks' default ruleset is the primary scanner; these
# are dotaudit's fallback when gitleaks is absent.
CONTENT_RULES='
service-account-json|"type"[[:space:]]*:[[:space:]]*"service_account"
private-key-block|-----BEGIN [A-Z ]*PRIVATE KEY-----
github-token|gh[pousr]_[A-Za-z0-9]{36}
aws-access-key|AKIA[0-9A-Z]{16}
openai-key|sk-[A-Za-z0-9]{32}
slack-token|xox[abprs]-[A-Za-z0-9-]{10}
google-api-key|AIza[0-9A-Za-z_-]{35}
'

# The bare "grep for api[_-]?key|secret|token|password" is unusable as a check —
# `password` appears in ordinary code in most repos. So it is narrowed to the
# shape that actually indicates a committed value: the keyword, an assignment
# operator, then a quoted literal of at least 8 characters. Placeholders
# (${VAR}, <fill-me>, "", "changeme") do not match. A heuristic: WARN, not FAIL.
SECRETISH_RE='(api[_-]?key|secret|token|password|passwd|pwd)[[:space:]]*[:=][[:space:]]*["'"'"'][^"'"'"'$<{ ]{8,}'

EMAIL_RE='[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}'
HOMEPATH_RE='/Users/[a-z][a-z0-9._-]*/'

# Phone numbers: E.164 (+ then 10-15 digits) or a separated 3-3-4 North American
# number. Requires the separators or the plus, so version strings, dates and
# long IDs do not match.
PHONE_RE='(\+[1-9][0-9]{9,14}([^0-9]|$))|((^|[^0-9])\(?[2-9][0-9]{2}\)?[-. ][2-9][0-9]{2}[-. ][0-9]{4}([^0-9]|$))'

# Addresses that are safe to publish on a commit: GitHub's noreply forms.
NOREPLY_RE='users\.noreply\.github\.com$|^noreply@github\.com$'

# Addresses that are conventions, not contacts: the noreply form, clone URLs,
# and the fake domains fixtures use. Matched against ONE extracted address.
EMAIL_PLACEHOLDER_RE='users\.noreply\.github\.com|^git@(github|gitlab|bitbucket)\.|(example|acme|domain|other|different|personal|invalid|test)\.(com|org|net)|^(user|username|email|name|you|your)@|@(localhost|host|hostname|server|remote-server|work-server|domain)|@[xy]\.com|your[-_.]'

# Files that legitimately contain these shapes: templates, examples, fixtures.
# A test file is *supposed* to contain john.doe@example.com.
# Two spellings of the same rule — a case pattern for shell loops and an ERE for
# awk pipelines. Change both together.
is_example_path() {
  case "$1" in
    *.example|*.example.*|*.template|*.template.*|*.sample|*.sample.*) return 0 ;;
    *test*|*fixture*|*mock*|*spec*) return 0 ;;
  esac
  return 1
}
EXAMPLE_PATH_ERE='\.(example|template|sample)($|\.)|test|fixture|mock|spec'

# Template files by SUFFIX only — the exemption the gate's file-name rules use.
# Unlike is_example_path, a path that merely contains "test" does not qualify:
# `.env.test` and `tests/keys/id_rsa` are real files. (The broad match let
# `.env.test` through the gate until 2026-09-14.)
is_template_path() {
  case "$1" in
    *.example|*.example.*|*.template|*.template.*|*.sample|*.sample.*) return 0 ;;
  esac
  return 1
}

# --- repo standards (repo-standards.md § Enforcement) ---------------------------
# Shared by the gate (blocks what a commit or push introduces) and dotaudit's
# policy module (FAILs what is already there). Lowercase extensions, matched
# case-insensitively against the path.

# Never in git at any size: video, audio, model weights. Not `.ts` — TypeScript.
MEDIA_EXT_ERE='\.(mp4|mov|m4v|avi|mkv|webm|wmv|flv|mpg|mpeg|mp3|wav|flac|aac|ogg|oga|m4a|aif|aiff|opus|safetensors|gguf|ggml|ckpt|pth|pt|onnx|h5|tflite|mlmodel)$'
# Images are fine in git until they are this big.
IMAGE_EXT_ERE='\.(png|jpe?g|gif|webp|tiff?|heic|bmp|psd)$'
IMAGE_MAX_BYTES=$((5 * 1024 * 1024))
# Personal data in git (D74), for dotaudit `tracked-data`. FAIL: locked originals and the
# Apple Notes / Messages stores (the gate also blocks these by name). WARN: databases and
# exports that are often personal, except test fixtures.
DATA_ORIGINALS_ERE='(^|/)(originals_read_only|originals)/|(^|/)(NoteStore\.sqlite|chat\.db)(-[a-z]+)?$'
DATA_EXT_ERE='\.(sqlite|sqlite3|db|jsonl|mbox|vcf|ics)$'
DATA_EXEMPT_ERE='(^|/)(tests?|fixtures?|testdata|__fixtures__)/|(^|/)test_[^/]*$'

# Lockfiles, grouped by ecosystem: two from one group in one directory means two
# package managers for one project.
JS_LOCKFILES='package-lock.json npm-shrinkwrap.json yarn.lock pnpm-lock.yaml bun.lock bun.lockb'
PY_LOCKFILES='poetry.lock uv.lock Pipfile.lock pdm.lock'

# A package.json dependency spec that is not an exact version. Exact versions,
# workspace:/file:/link: references and npm: aliases to exact versions pass.
# peerDependencies are never checked: a peer spec is a compatibility range.
NPM_RANGE_ERE='^(\^|~|>|<|\*|=)|^(latest|next|x)?$|(^|\.)[xX*](\.|$)|\|\|| - '

# A GitHub Actions `uses:` target that is pinned: local, a docker digest, or a
# full 40-hex commit SHA. Callers also exempt $OWN_GITHUB_OWNER/...: the policy's
# own reusable workflows are called @main on purpose, so a rule change reaches
# every repo at once.
ACTION_PINNED_ERE='^(\./|docker://.*@sha256:[0-9a-f]{64}$)|@[0-9a-f]{40}$'

# The reusable CI workflow every own repo must call: gitleaks over full history
# plus the gate itself (`gate.sh ci`) over what was pushed. gitleaks-reusable.yml
# alone is secrets-only and no longer satisfies the rule.
SECURITY_CI_ERE='security-reusable\.yml'

# Every pushed repo with code is tested in CI (docs/design-decisions.md D108).
# PROJECT_MANIFEST_ERE: a tracked path that makes a repo "a repo with code"; a
# repo with none is docs-only and owes no test.sh. Nested manifests count.
# Paths under node_modules/ or vendor/ are filtered out before matching.
PROJECT_MANIFEST_ERE='(^|/)(package\.json|pyproject\.toml|requirements[^/]*\.txt|Makefile|go\.mod|Cargo\.toml|[^/]+\.xcodeproj/[^/]+|[^/]+\.tf)$'
# QUALITY_RUNNER_ERE: a test.sh line (comments stripped) that runs something
# that tests. A test.sh matching none of it passes without testing anything.
QUALITY_RUNNER_ERE='pytest|unittest|(npm|pnpm|yarn|bun)( run)? (test|vitest|jest|e2e|check)|npx [a-z@/-]*(vitest|jest|playwright)|vitest|jest|playwright|node --test|deno test|go test|swift test|xcodebuild[^#]* test|cargo test|bats |tox|nox|make test|python3? -m|run_step|run_suite|\./scripts?/test|bash [^#]*test[^#]*\.sh|shellcheck|ruff|mypy|tsc'
# TESTS_CI_ERE: a workflow line that runs the repo's test.sh (directly, through
# run.sh, or through a working-directory step that calls test.sh).
TESTS_CI_ERE='(^|[^[:alnum:]_.-])(\./|bash +|sh +)?(test\.sh|run\.sh +test)([^[:alnum:]_.-]|$)'

# GitHub workflow files that actionlint checks: the gate blocks new errors in
# them, dotaudit warns on any (docs/design-decisions.md D79). Shellcheck and
# pyflakes on `run:` blocks are off: style nits there are not broken CI.
WORKFLOW_FILE_ERE='^\.github/workflows/[^/]+\.ya?ml$'
ACTIONLINT_ARGS='-oneline -no-color -shellcheck= -pyflakes='

# The GitHub owner whose repos these standards bind. Everything else is a fork or
# a clone of someone else's code: secrets and privacy still apply, standards not.
OWN_GITHUB_OWNER='pieteradejong'
CANONICAL_HOLDER='Pieter de Jong'

# Dependency lockfiles embed third-party maintainers' addresses (npm deprecation
# notices, author fields) that no one here can change. Exempt from the gate's
# personal-data rules only — secrets in them are still scanned and blocked.
LOCKFILE_ERE='(^|/)(package-lock\.json|npm-shrinkwrap\.json|yarn\.lock|pnpm-lock\.yaml|bun\.lockb?|poetry\.lock|Pipfile\.lock|uv\.lock|Cargo\.lock|Gemfile\.lock|composer\.lock|go\.sum|mix\.lock|pubspec\.lock|Podfile\.lock)$'

# Paths that never owe a CHANGELOG entry (repo-standards.md § Changelog):
# prose, licenses, git metadata, and tests. Everything else — code, config,
# workflows, hooks, scripts, schedules — is behaviour someone can notice.
# Shared by the gate (no-changelog-entry), the Stop hook, whatsup and dotaudit
# (security/lib/logs.sh), so the four agree on what "doc-only" means.
CHANGELOG_EXEMPT_ERE='(^|/)([^/]*\.(md|markdown|txt|rst)|LICENSE[^/]*|COPYING|NOTICE|\.gitignore|\.gitattributes|\.editorconfig)$|^docs/|(^|/)(test|tests|__tests__|spec|fixtures|testdata)/|(^|/)[^/]*(_test|\.test|\.spec)\.[^/]+$|(^|/)test_[^/]+$|^scripts/test-[^/]+$'
