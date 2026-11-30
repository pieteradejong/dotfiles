#!/usr/bin/env bash
#
# 90-quality.sh — does the repo hold itself to production quality? (D87)
#
# Static checks on our own repos with code: tests exist, test.sh runs them and
# has the standard shape, a linter is configured, the README's commands exist,
# and the repo is not quietly abandoned.
#
# Severity follows the register Shape (private/registers/repos.md): WARN for a
# repo that deploys (is_deployable), INFO for exercises, notes, CLIs and Mac
# apps, where a missing test suite is a to-do rather than a risk. Without the
# register every repo counts as not deployed.
#
# Read-only: test.sh is READ and linted, never run. Running it from a fresh
# clone is the next tier (~/dev/TODO.md).

# shellcheck source-path=SCRIPTDIR/../../security
# shellcheck source=lib/logs.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/security/lib/logs.sh"

# The test-sh skill's linter (static: it reads test.sh and never runs it).
TESTSH_LINT="${TESTSH_LINT:-$HOME/dev/skills/test-sh/scripts/testsh-lint.sh}"

# What counts as a test file, across the stacks in this workspace.
QUALITY_TEST_ERE='(^|/)(tests?|__tests__|spec|e2e)/|\.(test|spec)\.[a-z]+$|(^|/)test_[^/]+\.py$|_test\.(py|go)$|Tests?\.swift$|(^|/)[^/]+Tests/|\.bats$|(^|/)test-[^/]+\.(sh|py)$'

# A test.sh line that runs something that tests. Comments are stripped first.
QUALITY_RUNNER_ERE='pytest|unittest|(npm|pnpm|yarn|bun)( run)? (test|vitest|jest|e2e|check)|npx [a-z@/-]*(vitest|jest|playwright)|vitest|jest|playwright|node --test|deno test|go test|swift test|xcodebuild[^#]* test|cargo test|bats |tox|nox|make test|python3? -m|run_step|run_suite|\./scripts?/test|bash [^#]*test[^#]*\.sh|shellcheck|ruff|mypy|tsc'

# Last commit older than this is listed as possibly abandoned.
QUALITY_STALE_DAYS="${QUALITY_STALE_DAYS:-365}"

audit_quality() {
  local CAT=quality
  hdr "Production quality (static)"
  local repo name tracked row shape deploy sev now

  [ -x "$TESTSH_LINT" ] || [ -f "$TESTSH_LINT" ] || \
    finding INFO "$CAT" - test-sh-shape-skipped "test-sh linter not found ($TESTSH_LINT): test.sh shape was not checked"
  now="$(date +%s)"

  while IFS= read -r repo; do
    name="$(repo_name "$repo")"
    is_skipped "$name" >/dev/null && continue
    vet_exempt "$repo" "$name" >/dev/null && continue

    tracked="$(git_ro "$repo" -c core.quotepath=off ls-files | LC_ALL=C grep -vE '(^|/)(node_modules|vendor)/')" || true
    # PROJECT_MANIFEST_ERE (20-policy.sh): a repo without a code manifest is
    # docs-only and owes none of this.
    printf '%s\n' "$tracked" | LC_ALL=C grep -qE -- "$PROJECT_MANIFEST_ERE" || continue

    sev=INFO
    if row="$(register_row "$name")"; then
      shape="$(printf '%s' "$row" | cut -f1)"; deploy="$(printf '%s' "$row" | cut -f2)"
      is_deployable "$shape" "$deploy" && sev=WARN
    fi

    check_quality_tests  "$repo" "$name" "$tracked" "$sev"
    check_quality_lint   "$repo" "$name" "$tracked"
    check_quality_readme "$repo" "$name" "$tracked"
    check_quality_stale  "$repo" "$name" "$now"
  done < <(list_repos)
  return 0
}

# --- tests exist, and test.sh runs them -------------------------------------------
check_quality_tests() {
  local repo="$1" name="$2" tracked="$3" sev="$4" out nfail ids
  if ! printf '%s\n' "$tracked" | LC_ALL=C grep -qE -- "$QUALITY_TEST_ERE"; then
    finding "$sev" "$CAT" "$name" no-tests "no test files are tracked (tests/, *.test.*, test_*.py, *_test.go, *Tests.swift, ...)"
  fi
  # A missing test.sh is policy's no-project-scripts; nothing more to say here.
  [ -f "$repo/test.sh" ] || return 0

  if ! sed 's/#.*//' "$repo/test.sh" 2>/dev/null | LC_ALL=C grep -qE -- "$QUALITY_RUNNER_ERE"; then
    finding "$sev" "$CAT" "$name" test-sh-shallow "test.sh runs no test command (pytest, npm test, go test, ...): it passes without testing anything"
  fi

  [ -f "$TESTSH_LINT" ] || return 0
  out="$(bash "$TESTSH_LINT" "$repo" 2>/dev/null)"
  [ $? -eq 1 ] || return 0
  nfail="$(printf '%s\n' "$out" | LC_ALL=C grep -c '^FAIL' || true)"
  ids="$(printf '%s\n' "$out" | awk '/^FAIL/ { print $2 }')"
  finding "$sev" "$CAT" "$name" test-sh-shape "$nfail test-sh lint failure(s): $(_list "$ids") (run: testsh-lint.sh <repo>)"
}

# --- a linter is configured ----------------------------------------------------------
# INFO everywhere: a missing linter config is a to-do, and some repos lint in CI
# with defaults. Typechecking for TypeScript is tsconfig.json.
check_quality_lint() {
  local repo="$1" name="$2" tracked="$3" missing="" f
  if printf '%s\n' "$tracked" | LC_ALL=C grep -qE '\.(jsx?|tsx?|mjs|cjs)$'; then
    if ! printf '%s\n' "$tracked" | LC_ALL=C grep -qE '(^|/)(eslint\.config\.[a-z]+|\.eslintrc[^/]*|biome\.jsonc?|\.oxlintrc\.json)$'; then
      f="$(printf '%s\n' "$tracked" | LC_ALL=C grep -m1 -xE 'package\.json')" || true
      if [ -z "$f" ] || ! LC_ALL=C grep -qE '"lint"[[:space:]]*:' "$repo/package.json" 2>/dev/null; then
        missing="$missing JS/TS linter (eslint, biome)"
      fi
    fi
    if printf '%s\n' "$tracked" | LC_ALL=C grep -qE '\.tsx?$' \
       && ! printf '%s\n' "$tracked" | LC_ALL=C grep -qE '(^|/)tsconfig[^/]*\.json$'; then
      missing="$missing; TypeScript typecheck (tsconfig.json)"
    fi
  fi
  if printf '%s\n' "$tracked" | LC_ALL=C grep -qE '\.py$'; then
    if ! printf '%s\n' "$tracked" | LC_ALL=C grep -qE '(^|/)(\.?ruff\.toml|\.flake8|\.pylintrc|mypy\.ini|\.pre-commit-config\.yaml)$' \
       && ! LC_ALL=C grep -qsE '^\[tool\.(ruff|flake8|pylint|mypy|pyright)' "$repo/pyproject.toml" \
       && ! LC_ALL=C grep -qsE '^\[(flake8|mypy)' "$repo/setup.cfg"; then
      missing="$missing; Python linter (ruff, flake8, mypy)"
    fi
  fi
  missing="${missing#; }"; missing="${missing# }"
  [ -n "$missing" ] && finding INFO "$CAT" "$name" no-lint-config "no config for: $missing"
  return 0
}

# --- the README's commands exist ------------------------------------------------------
# A README that says `./run.sh` or `npm run dev` when neither exists is the
# first thing a new reader trips on. Root README.md only; ./x.sh paths and
# `npm run <script>` names are checked.
check_quality_readme() {
  local repo="$1" name="$2" tracked="$3" r p s missing=""
  r="$repo/README.md"
  [ -f "$r" ] || return 0
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    printf '%s\n' "$tracked" | LC_ALL=C grep -qxF -- "${p#./}" || missing="$missing$p"$'\n'
  done <<EOF
$(LC_ALL=C grep -oE '(^|[[:space:]`(])\./[A-Za-z0-9_][A-Za-z0-9_./-]*\.sh' "$r" 2>/dev/null | sed -E 's/^[[:space:]`(]//' | LC_ALL=C sort -u)
EOF
  if [ -f "$repo/package.json" ] && command -v jq >/dev/null 2>&1; then
    while IFS= read -r s; do
      [ -n "$s" ] || continue
      jq -e --arg s "$s" '.scripts[$s] // empty' "$repo/package.json" >/dev/null 2>&1 || missing="${missing}npm run $s"$'\n'
    done <<EOF
$(LC_ALL=C grep -oE 'npm run( -[-a-z]+)* [A-Za-z0-9:_][A-Za-z0-9:_-]*' "$r" 2>/dev/null | awk '{ print $NF }' | LC_ALL=C sort -u)
EOF
  fi
  [ -n "$missing" ] && \
    finding WARN "$CAT" "$name" readme-commands "README.md names commands that do not exist: $(_list "$missing")"
  return 0
}

# --- possibly abandoned ------------------------------------------------------------------
check_quality_stale() {
  local repo="$1" name="$2" now="$3" ts days
  ts="$(git_ro "$repo" log -1 --format=%ct)" || return 0
  [ -n "$ts" ] || return 0
  days=$(( (now - ts) / 86400 ))
  [ "$days" -gt "$QUALITY_STALE_DAYS" ] && \
    finding INFO "$CAT" "$name" stale-repo "last commit $days days ago: keep, archive, or move to _to_delete"
  return 0
}
