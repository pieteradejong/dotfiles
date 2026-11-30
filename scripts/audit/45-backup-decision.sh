#!/usr/bin/env bash
#
# 45-backup-decision.sh — does every large gitignored data folder have a backup decision? (D87)
#
# ~/dev/CLAUDE.md hard rule: "A new large data folder in a project needs an
# explicit backup decision." ~/dev reaches Drive through what .gitignore keeps,
# so a gitignored folder is NOT backed up unless ~/docs/.backup/dev-includes.txt
# lists it. A rebuildable folder needs no line; an irreplaceable one does.
#
# Reported under the `disk` category (what has no copy anywhere else), not
# `privacy`: 30-privacy.sh reads tracked files only, and this check is about the
# untracked, ignored ones by definition.
#
# A folder counts as decided when dev-includes.txt has a pattern at or below its
# path, or a comment line "# rebuildable: <path>" naming it or a parent. WARN,
# not FAIL: a cache or build output the name list below does not know is
# rebuildable, and only a person can tell the two apart.
#
# READ-ONLY: `git ls-files` and `du` only. Nothing is opened, moved or changed,
# originals folders included (~/CLAUDE.md § Original data).

DEV_INCLUDES="${DEV_INCLUDES:-$HOME/docs/.backup/dev-includes.txt}"

# Ignored folders smaller than this are not worth a decision.
DATA_MIN_MB="${DATA_MIN_MB:-50}"

# Rebuildable by name: dependency dirs, caches, build outputs, editor state.
# Any path component matching is dropped before sizing.
BACKUP_REBUILDABLE_ERE='(^|/)(node_modules|\.venv|venv|env|whisper-env|__pycache__|\.next|\.nuxt|\.svelte-kit|\.astro|\.turbo|\.parcel-cache|\.cache|dist|build|out|target|coverage|\.pytest_cache|\.mypy_cache|\.ruff_cache|\.tox|\.nox|\.vercel|\.expo|Pods|\.gradle|DerivedData|\.terraform|\.idea|\.vscode|\.DS_Store|\.ipynb_checkpoints|htmlcov|site-packages)(/|$)|\.(log|pyc)$|(^|/)\.env[^/]*$'

audit_backup_decision() {
  local CAT=disk
  hdr "Backup decisions for large gitignored data"
  local repo name rel entries sizes tmp uncovered

  if [ ! -f "$DEV_INCLUDES" ]; then
    finding WARN "$CAT" - backup-includes-missing "dev-includes.txt not found ($DEV_INCLUDES): backup decisions were NOT checked"
    return 0
  fi

  # Decided prefixes, relative to ~/dev: include patterns with their glob tail
  # cut at the first wildcard, plus "# rebuildable: <path>" comments.
  tmp="$(mktemp)"
  {
    LC_ALL=C grep -vE '^[[:space:]]*(#|$)' "$DEV_INCLUDES" | sed -E 's/[*?[].*$//; s#/+$##'
    LC_ALL=C sed -nE 's/^#[[:space:]]*rebuildable:[[:space:]]*([^[:space:]]+).*/\1/p' "$DEV_INCLUDES" | sed -E 's#/+$##'
  } | awk 'NF' > "$tmp"

  while IFS= read -r repo; do
    name="$(repo_name "$repo")"
    is_skipped "$name" >/dev/null && continue
    rel="${repo#"$DEV_ROOT"/}"

    entries="$(git_ro "$repo" -c core.quotepath=off ls-files --others --ignored --exclude-standard --directory \
                 | LC_ALL=C grep -vE -- "$BACKUP_REBUILDABLE_ERE")" || true
    [ -n "$entries" ] || continue

    # One du for all entries (batched by xargs), not one per entry.
    sizes="$(cd "$repo" 2>/dev/null && printf '%s\n' "$entries" | tr '\n' '\0' | xargs -0 du -sk 2>/dev/null)" || true
    [ -n "$sizes" ] || continue

    # Group by the first two path components, keep the groups that are not
    # covered by a decided prefix, report the ones over the threshold.
    uncovered="$(printf '%s\n' "$sizes" | LC_ALL=C awk -F'\t' -v rel="$rel" -v min="$((DATA_MIN_MB * 1024))" -v dec="$tmp" '
      BEGIN { while ((getline l < dec) > 0) d[++nd] = l }
      function covered(p,   i) {
        for (i = 1; i <= nd; i++) {
          if (index(p "/", d[i] "/") == 1) return 1    # decision at or above p
          if (index(d[i] "/", p "/") == 1) return 1    # decision inside p
        }
        return 0
      }
      { e = $2; sub(/\/+$/, "", e); n = split(e, c, "/")
        g = (n >= 2) ? c[1] "/" c[2] : c[1]
        if (!covered(rel "/" e)) kb[g] += $1 }
      END { for (g in kb) if (kb[g] >= min) printf "%d\t%s\n", kb[g], g }' | LC_ALL=C sort -rn)"
    [ -n "$uncovered" ] || continue

    local shown="" kb g
    while IFS="$(printf '\t')" read -r kb g; do
      [ -n "$g" ] && shown="$shown$g/ ($(human_kb "$kb"))"$'\n'
    done <<EOF
$uncovered
EOF
    finding WARN "$CAT" "$name" data-no-backup-decision \
      "gitignored data with no line in dev-includes.txt, so not backed up (list it there, or add '# rebuildable: <path>'): $(_list "$shown")"
  done < <(list_repos)
  rm -f "$tmp"
  return 0
}
