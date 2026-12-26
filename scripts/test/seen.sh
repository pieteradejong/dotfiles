# shellcheck shell=bash
#
# seen.sh — skip a test suite whose inputs are byte for byte what they were at its last pass (D121).
#
# Sourced by test.sh. The key is a hash over: the suite's command, every input file's path, content
# (git's blob hash) and executable bit, the versions of the tools the suites call, and the OS.
#   seen_inputs NAME        the paths a suite depends on; empty = never skipped
#   seen_key NAME CMD...    the key, or nothing when the suite is never skipped
#   seen_hit NAME KEY       true when NAME last passed with this KEY, under SEEN_MAX_DAYS ago;
#                           prints the date of that pass
#   seen_store NAME KEY     record a pass. Only a pass is ever recorded.
#
# A suite is listed only when it passes, with the same number of checks, in a copy of the repo that
# holds nothing but its inputs (scripts/test-seen.sh --prove). "." is the whole working tree.
# Suites that read anything outside the repo (live config, installed versions, templates) and all
# quick ones are not listed. One exception: dotaudit's section 9 runs the audit over the real ~/dev,
# to see that it does not run out of processes. That tests the audit's code, not what is in ~/dev,
# so a change there does not make the suite run again. Off in CI. bash 3.2 compatible.

SEEN_DIR="${SEEN_DIR:-$HOME/.cache/dotfiles-tests}"
SEEN_MAX_DAYS="${SEEN_MAX_DAYS:-90}"

seen_inputs() {
  case "$1" in
    dotaudit)     echo "scripts/dev-audit.sh scripts/test-dev-audit.sh scripts/audit scripts/claude-config-check.py bin claude security .gitignore" ;;
    maint)        echo "scripts/mac-maintenance.sh scripts/test-mac-maintenance.sh scripts/llm-unload-idle.sh bin" ;;
    gate)         echo "scripts/test-security-gate.sh security bin" ;;
    gitmirror)    echo "scripts/test-git-mirror.sh bin security" ;;
    deploycanary) echo "scripts/test-deploy-canary.sh scripts/deploy-canary.sh canary bin security" ;;
    bin|tools)    echo "." ;;
  esac
}

# The input files, one per line: tracked and untracked, never ignored ones. The private rules the
# gate and the audit read are ignored by this repo, so they are added by name.
seen_files() { # <path>...
  { git ls-files -co --exclude-standard -- "$@"
    [ -d private ] && find private/security private/audit -type f 2>/dev/null
  } | LC_ALL=C sort -u | while IFS= read -r f; do [ -f "$f" ] && printf '%s\n' "$f"; done
}

seen_tools() {
  local t
  uname -sr
  for t in bash git gitleaks jq python3 node shellcheck actionlint osv-scanner; do
    command -v "$t" >/dev/null 2>&1 || { echo "$t none"; continue; }
    case "$t" in gitleaks) echo "gitleaks $("$t" version 2>&1 | head -n 1)" ;; *) echo "$t $("$t" --version 2>&1 | head -n 2 | tr '\n' ' ')" ;; esac
  done
}

seen_key() { # <name> <command...>
  local name="$1" inputs files; shift
  inputs="$(seen_inputs "$name")"
  [ -n "$inputs" ] || return 0
  # shellcheck disable=SC2086 # the inputs are deliberately word-split
  files="$(seen_files $inputs)"
  [ -n "$files" ] || return 0
  [ -n "${SEEN_TOOLS:-}" ] || SEEN_TOOLS="$(seen_tools)"
  { printf '%s\n' "$*" "$SEEN_TOOLS" "$files"
    printf '%s\n' "$files" | git hash-object --no-filters --stdin-paths || echo "unreadable $$ $(date +%s)"
    printf '%s\n' "$files" | while IFS= read -r f; do [ -x "$f" ] && printf 'x %s\n' "$f"; done
  } | git hash-object --stdin
}

seen_hit() { # <name> <key>
  local f="$SEEN_DIR/$1"
  [ -n "$2" ] && [ -f "$f" ] || return 1
  [ -z "$(find "$f" -mtime +"$SEEN_MAX_DAYS" 2>/dev/null)" ] || return 1
  [ "$(sed -n 1p "$f")" = "$2" ] || return 1
  sed -n 2p "$f"
}

seen_store() { # <name> <key>
  [ -n "$2" ] || return 0
  mkdir -p "$SEEN_DIR" && printf '%s\n%s\n' "$2" "$(date +%Y-%m-%d)" > "$SEEN_DIR/$1"
}
