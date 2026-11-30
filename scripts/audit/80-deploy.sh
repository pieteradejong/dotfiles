#!/usr/bin/env bash
#
# 80-deploy.sh — could this repo be rebuilt and deployed from a fresh clone? (D87)
#
# Static checks only: what a fresh clone on another machine (or Vercel, or CI)
# would be missing. Whether init.sh and test.sh actually work from a clone is
# the next tier (a sandboxed run, ~/dev/TODO.md), and whether production serves
# HEAD is the live check (deploy-pipeline.md §3).
#
# Scope: our own repos (vet_exempt) whose register Shape or Deploy cell says they
# ship somewhere (is_deployable). The Shape comes from the private repo
# inventory, private/registers/repos.md; without it nothing here is measured,
# and the report says so once rather than flagging 40 exercises for having no
# deploy pipeline.
#
# READ-ONLY, AND .env* FILES: the only env file this module opens is a TRACKED
# .env.example or .env.sample, and from it only the names left of `=` are kept
# (sed prints the name and drops the rest of the line). A real .env, .env.local
# or any other .env* file is never opened. Findings list variable names, never
# values.

# shellcheck source-path=SCRIPTDIR/../../security
# shellcheck source=patterns.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/security/patterns.sh"
# shellcheck source=lib/logs.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/security/lib/logs.sh"

# _list (the "a, b, c (+N more)" formatter) comes from 20-policy.sh; every
# module is sourced before any runs, so it is defined even under --only deploy.

# Source files whose env reads count. Tests, builds and vendored code do not.
DEPLOY_CODE_ERE='\.(js|jsx|ts|tsx|mjs|cjs|py|svelte|astro|vue)$'
DEPLOY_CODE_SKIP_ERE='(^|/)(node_modules|vendor|dist|build|out|\.next|tests?|__tests__|spec|fixtures|scripts/test[^/]*)/|\.(test|spec)\.[a-z]+$|(^|/)test_[^/]*\.py$|_test\.py$|\.d\.ts$|\.min\.js$'

# Env reads in code, uppercase names only.
DEPLOY_ENV_READ_ERE="process\\.env\\.[A-Z_][A-Z0-9_]*|process\\.env\\[['\"][A-Z_][A-Z0-9_]*|import\\.meta\\.env\\.[A-Z_][A-Z0-9_]*|os\\.environ\\[['\"][A-Z_][A-Z0-9_]*|os\\.environ\\.get\\(['\"][A-Z_][A-Z0-9_]*|os\\.getenv\\(['\"][A-Z_][A-Z0-9_]*|Deno\\.env\\.get\\(['\"][A-Z_][A-Z0-9_]*"

# Names the platform, the framework or the shell provides: not the project's to
# document. VERCEL_*, GITHUB_*, RUNNER_* are matched as prefixes below.
DEPLOY_ENV_BUILTIN=" NODE_ENV CI PORT HOST HOSTNAME HOME PATH PWD USER TZ LANG SHELL TERM TMPDIR DEV PROD MODE SSR BASE_URL NEXT_RUNTIME NEXT_PHASE DEBUG VITEST JEST_WORKER_ID PYTEST_CURRENT_TEST NO_COLOR FORCE_COLOR SOURCE_DATE_EPOCH VERCEL "

audit_deploy() {
  local CAT=deploy
  hdr "Deployability (static: what a fresh clone would miss)"
  local repo name tracked row rc shape deploy docker

  if [ ! -f "$REPOS_REGISTER" ]; then
    finding WARN "$CAT" - deploy-not-measured "repo register not found ($REPOS_REGISTER): which repos deploy is unknown, so no deploy check ran"
    return 0
  fi

  while IFS= read -r repo; do
    name="$(repo_name "$repo")"
    is_skipped "$name" >/dev/null && continue
    vet_exempt "$repo" "$name" >/dev/null && continue

    tracked="$(git_ro "$repo" -c core.quotepath=off ls-files | LC_ALL=C grep -vE '(^|/)(node_modules|vendor)/')" || true
    # A repo with no code manifest has nothing to build.
    printf '%s\n' "$tracked" | LC_ALL=C grep -qE '(^|/)(package\.json|pyproject\.toml|requirements[^/]*\.txt)$' || continue

    row="$(register_row "$name")"; rc=$?
    if [ "$rc" != 0 ]; then
      finding INFO "$CAT" "$name" shape-unknown "no row in repos.md, so deploy checks were skipped (add the repo to the register)"
      continue
    fi
    shape="$(printf '%s' "$row" | cut -f1)"
    deploy="$(printf '%s' "$row" | cut -f2)"
    docker="$(printf '%s' "$row" | cut -f3)"
    is_deployable "$shape" "$deploy" || continue

    check_deploy_lockfiles "$name" "$tracked"
    check_deploy_runtime   "$repo" "$name" "$tracked"
    check_deploy_env       "$repo" "$name" "$tracked"
    check_deploy_docker    "$name" "$tracked" "$docker"
    check_deploy_vercel    "$repo" "$name" "$tracked" "$deploy"
  done < <(list_repos)
  return 0
}

# _has_upwards <tracked> <dir> <names> — true if any of <names> is tracked in
# <dir> or one of its ancestors (a workspace lockfile at the root covers every
# package below it).
_has_upwards() {
  local tracked="$1" dir="$2" names="$3" lf p
  while :; do
    for lf in $names; do
      if [ "$dir" = "." ]; then p="$lf"; else p="$dir/$lf"; fi
      printf '%s\n' "$tracked" | LC_ALL=C grep -qxF -- "$p" && return 0
    done
    [ "$dir" = "." ] && return 1
    case "$dir" in */*) dir="${dir%/*}" ;; *) dir="." ;; esac
  done
}

# --- lockfile per manifest ------------------------------------------------------
# A manifest without a lockfile resolves differently on every install, so the
# deployed build is not the tested one (supply-chain.md, repo-standards.md
# § Dependencies).
check_deploy_lockfiles() {
  local name="$1" tracked="$2" m dir missing=""
  while IFS= read -r m; do
    [ -n "$m" ] || continue
    case "$m" in */*) dir="${m%/*}" ;; *) dir="." ;; esac
    case "$m" in
      *package.json)
        _has_upwards "$tracked" "$dir" "$JS_LOCKFILES" || missing="$missing$m"$'\n' ;;
      *pyproject.toml)
        _has_upwards "$tracked" "$dir" "$PY_LOCKFILES requirements.txt" || missing="$missing$m"$'\n' ;;
    esac
  done <<EOF
$(printf '%s\n' "$tracked" | LC_ALL=C grep -E '(^|/)(package\.json|pyproject\.toml)$')
EOF
  [ -n "$missing" ] && \
    finding WARN "$CAT" "$name" lockfile-missing "manifest with no lockfile here or above: $(_list "$missing")"
  return 0
}

# --- runtime version declared ------------------------------------------------------
# Vercel, CI and a new machine pick a Node or Python version from the repo; with
# none declared they pick their own default, which moves.
check_deploy_runtime() {
  local repo="$1" name="$2" tracked="$3" missing="" f
  if printf '%s\n' "$tracked" | LC_ALL=C grep -qE '(^|/)package\.json$'; then
    if ! printf '%s\n' "$tracked" | LC_ALL=C grep -qE '(^|/)(\.nvmrc|\.node-version|\.tool-versions)$'; then
      local found=0
      while IFS= read -r f; do
        [ -n "$f" ] || continue
        LC_ALL=C grep -qE '"engines"[[:space:]]*:[[:space:]]*\{[^}]*"node"' "$repo/$f" 2>/dev/null && { found=1; break; }
        # engines may span lines; jq when it is there.
        if command -v jq >/dev/null 2>&1 && jq -e '.engines.node // empty' "$repo/$f" >/dev/null 2>&1; then found=1; break; fi
      done <<EOF
$(printf '%s\n' "$tracked" | LC_ALL=C grep -E '(^|/)package\.json$')
EOF
      [ "$found" = 1 ] || missing="$missing Node (.nvmrc or engines.node)"
    fi
  fi
  if printf '%s\n' "$tracked" | LC_ALL=C grep -qE '(^|/)(pyproject\.toml|requirements[^/]*\.txt)$'; then
    if ! printf '%s\n' "$tracked" | LC_ALL=C grep -qE '(^|/)(\.python-version|runtime\.txt|\.tool-versions)$'; then
      local pyok=0
      while IFS= read -r f; do
        [ -n "$f" ] || continue
        LC_ALL=C grep -qE '^[[:space:]]*requires-python[[:space:]]*=' "$repo/$f" 2>/dev/null && { pyok=1; break; }
        LC_ALL=C grep -qE '^[[:space:]]*python[[:space:]]*=' "$repo/$f" 2>/dev/null && { pyok=1; break; }
      done <<EOF
$(printf '%s\n' "$tracked" | LC_ALL=C grep -E '(^|/)pyproject\.toml$')
EOF
      [ "$pyok" = 1 ] || missing="$missing Python (requires-python or .python-version)"
    fi
  fi
  [ -n "$missing" ] && \
    finding WARN "$CAT" "$name" runtime-unpinned "no runtime version declared for:$missing"
  return 0
}

# --- .env.example documents what the code reads ---------------------------------------
check_deploy_env() {
  local repo="$1" name="$2" tracked="$3" code examples used documented missing n f
  code="$(printf '%s\n' "$tracked" | LC_ALL=C grep -E -- "$DEPLOY_CODE_ERE" | LC_ALL=C grep -vE -- "$DEPLOY_CODE_SKIP_ERE")" || true
  [ -n "$code" ] || return 0

  used="$(cd "$repo" 2>/dev/null && printf '%s\n' "$code" | tr '\n' '\0' \
           | xargs -0 grep -ohE -- "$DEPLOY_ENV_READ_ERE" 2>/dev/null \
           | sed -E "s/^(process\\.env\\.|process\\.env\\[.|import\\.meta\\.env\\.|os\\.environ\\[.|os\\.environ\\.get\\(.|os\\.getenv\\(.|Deno\\.env\\.get\\(.)//" \
           | LC_ALL=C sort -u)" || true
  # Drop platform and framework names.
  used="$(printf '%s\n' "$used" | awk -v b="$DEPLOY_ENV_BUILTIN" 'NF && index(b, " " $0 " ") == 0 && $0 !~ /^(VERCEL_|GITHUB_|RUNNER_|npm_)/')"
  [ -n "$used" ] || return 0
  n="$(printf '%s\n' "$used" | awk 'NF' | wc -l | tr -d ' ')"

  examples="$(printf '%s\n' "$tracked" | LC_ALL=C grep -E '(^|/)\.env\.(example|sample)$')" || true
  if [ -z "$examples" ]; then
    finding WARN "$CAT" "$name" env-example-missing "code reads $n env var(s) and no tracked .env.example documents them"
    return 0
  fi

  # Names only: sed prints the name and drops everything from `=` on.
  documented="$(while IFS= read -r f; do
      [ -n "$f" ] && sed -nE 's/^[[:space:]]*(export[[:space:]]+)?([A-Za-z_][A-Za-z0-9_]*)[[:space:]]*=.*/\2/p' "$repo/$f" 2>/dev/null
    done <<EOF
$examples
EOF
  )"
  # Temp files, not <(...): a process substitution per repo leaks children
  # across a 130-repo run (repo-standards.md appendix, the Bus error).
  local tu td
  tu="$(mktemp)"; td="$(mktemp)"
  printf '%s\n' "$used" | awk 'NF' | LC_ALL=C sort -u > "$tu"
  printf '%s\n' "$documented" | awk 'NF' | LC_ALL=C sort -u > "$td"
  missing="$(LC_ALL=C comm -23 "$tu" "$td")"
  rm -f "$tu" "$td"
  [ -n "$missing" ] && \
    finding WARN "$CAT" "$name" env-example-drift "read in code, not in .env.example: $(_list "$missing")"
  return 0
}

# --- Docker where the register says it fits ------------------------------------------
# The register's Docker cell starting "keep" or "yes" says the repo has (or
# should have) a Dockerfile; "stale" says one exists but lags. A missing file
# is drift between the register and the repo.
check_deploy_docker() {
  local name="$1" tracked="$2" docker="$3"
  case "$docker" in keep*|yes*|stale*) ;; *) return 0 ;; esac
  printf '%s\n' "$tracked" | LC_ALL=C grep -qE '(^|/)(Dockerfile[^/]*|(docker-)?compose[^/]*\.ya?ml)$' && return 0
  finding WARN "$CAT" "$name" docker-expected "repos.md says Docker '${docker%% *}', but no Dockerfile or compose file is tracked"
}

# --- Vercel deploys are gated on a tests check -----------------------------------------
# deploy-pipeline.md §2: production gets the alias only after the GitHub checks
# named in Deployment Checks pass, and the default list starts with "tests". A
# Vercel repo with no workflow job named tests has nothing to gate on. The live
# project settings are compared by `vercel-project check`, which talks to
# Vercel and so stays out of this offline audit.
check_deploy_vercel() {
  local repo="$1" name="$2" tracked="$3" deploy="$4" wf f
  case "$deploy" in *Vercel*|*vercel*) ;; *) return 0 ;; esac
  wf="$(printf '%s\n' "$tracked" | LC_ALL=C grep -E '^\.github/workflows/[^/]+\.ya?ml$')" || true
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    LC_ALL=C grep -qE '^[[:space:]]{2}tests:[[:space:]]*$' "$repo/$f" 2>/dev/null && return 0
  done <<EOF
$wf
EOF
  finding WARN "$CAT" "$name" vercel-no-tests-job "deploys to Vercel, but no workflow has a 'tests' job for Deployment Checks to wait on (deploy-pipeline.md §2; then run vercel-project check)"
}
