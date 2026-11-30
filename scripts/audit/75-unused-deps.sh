#!/usr/bin/env bash
#
# 75-unused-deps.sh — do our repos declare dependencies they don't need? (D94)
#
# Runs the deps-vet skill's helper (~/dev/skills/deps-vet/scripts/deps-vet.sh)
# with --counts on every own repo whose root holds a TRACKED package.json,
# pyproject.toml or requirements*.txt. The helper runs knip and deptry at exact
# pins through npx/uvx. It sends nothing about the repo anywhere; the first run
# downloads the two tools themselves.
#
# Same rule as 70-deps: findings carry counts, never package names. The names
# are one command away: deps-vet.sh <repo>.
#
# knip loads a repo's own config files (vite.config.ts, next.config.js) to find
# plugin dependencies, so this runs code from the repo. That is why it is limited
# to our own repos (vet_exempt) and never runs in forks or skip-listed repos.
#
# Severity: WARN for unused or misplaced packages; MISSING (imported, not
# declared) is INFO here, since the repo's build already depends on it working.
# Runs under `--only deps`. DEV_AUDIT_NO_UNUSED=1 turns it off.

# shellcheck source-path=SCRIPTDIR/../../security
# shellcheck source=lib/logs.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/security/lib/logs.sh"

DEPS_VET="${DEPS_VET:-$HOME/dev/skills/deps-vet/scripts/deps-vet.sh}"
UNUSED_TIMEOUT="${UNUSED_TIMEOUT:-180}"
UNUSED_MANIFEST_ERE='^(package\.json|pyproject\.toml|requirements[^/]*\.txt)$'

audit_unused_deps() {
  local CAT=deps
  hdr "Unneeded dependencies (knip / deptry, pinned)"
  local repo name line rc unused misplaced missing checked n=0 total i=0

  if [ "${DEV_AUDIT_NO_UNUSED:-0}" = "1" ]; then
    note "unused-dependency pass disabled (DEV_AUDIT_NO_UNUSED=1)"
    return 0
  fi
  if [ ! -x "$DEPS_VET" ]; then
    finding WARN "$CAT" - unused-deps-skipped "deps-vet helper not found at $DEPS_VET: unneeded dependencies were NOT checked (~/dev/skills/init.sh)"
    return 0
  fi

  local plan; plan="$(mktemp)"
  while IFS= read -r repo; do
    name="$(repo_name "$repo")"
    is_skipped "$name" >/dev/null && continue
    vet_exempt "$repo" "$name" >/dev/null && continue
    git_ro "$repo" -c core.quotepath=off ls-files \
      | LC_ALL=C grep -E -- "$UNUSED_MANIFEST_ERE" >/dev/null && printf '%s\n' "$repo" >> "$plan"
  done < <(list_repos)
  total="$(awk 'END { print NR }' "$plan")"

  while IFS= read -r repo; do
    [ -n "$repo" ] || continue
    i=$((i + 1)); name="$(repo_name "$repo")"
    note "  [$i/$total] $name"
    line="$(DEPS_VET_SKIPLIST_FILE="$SKIPLIST_FILE" NO_COLOR=1 \
            with_timeout "$UNUSED_TIMEOUT" "$DEPS_VET" --counts "$repo" 2>/dev/null)"
    rc=$?
    case "$rc" in
      0|1|3) ;;
      4) continue ;;
      142) finding WARN "$CAT" "$name" unused-deps-skipped "deps-vet exceeded ${UNUSED_TIMEOUT}s - unneeded dependencies were NOT checked"; continue ;;
      *) finding WARN "$CAT" "$name" unused-deps-skipped "deps-vet exit $rc - unneeded dependencies were NOT checked"; continue ;;
    esac
    unused="$(printf '%s' "$line" | sed -n 's/.* unused=\([0-9]*\).*/\1/p')"
    misplaced="$(printf '%s' "$line" | sed -n 's/.* misplaced=\([0-9]*\).*/\1/p')"
    missing="$(printf '%s' "$line" | sed -n 's/.* missing=\([0-9]*\).*/\1/p')"
    checked="$(printf '%s' "$line" | sed -n 's/.* checked=\([a-z]*\).*/\1/p')"
    if [ -z "$unused" ] && [ "$rc" != 0 ]; then
      finding WARN "$CAT" "$name" unused-deps-skipped "deps-vet gave no counts (exit $rc) - unneeded dependencies were NOT checked"
      continue
    fi
    unused="${unused:-0}"; misplaced="${misplaced:-0}"; missing="${missing:-0}"
    if [ "$checked" = partial ]; then
      finding WARN "$CAT" "$name" unused-deps-skipped "a tool could not run, so part of the repo was NOT checked (deps-vet.sh <repo> shows which)"
    fi
    if [ $((unused + misplaced)) -gt 0 ]; then
      n=$((n + 1))
      finding WARN "$CAT" "$name" unused-deps \
        "$unused unused, $misplaced misplaced, $missing undeclared (names, locally: deps-vet.sh <repo>; then the deps-vet skill)"
    elif [ "$missing" -gt 0 ]; then
      finding INFO "$CAT" "$name" unused-deps "$missing imported but undeclared (deps-vet.sh <repo>)"
    fi
  done < "$plan"
  rm -f "$plan"
  note "  $total repo(s) with a manifest vetted, $n with unneeded dependencies"
  return 0
}
