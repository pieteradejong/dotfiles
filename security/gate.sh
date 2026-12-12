#!/bin/bash
#
# gate.sh — the security gate every commit and push on this machine passes.
#
#   gate.sh pre-commit                       staged changes
#   gate.sh pre-push <remote> <url>          commits being pushed (ref lines on stdin)
#   gate.sh scan-tree                        everything a `git add -A` would commit now
#   gate.sh ci [<base-sha>]                  base..HEAD (or all of HEAD), strict, no bypass —
#                                            what .github/workflows/security-reusable.yml runs
#   gate.sh status                           is the gate installed and intact?
#
# INSTALLATION is two config-based hooks in ~/.gitconfig (git >= 2.54), not
# core.hooksPath — so every repo's own hooks keep running after this one, and
# nothing is ever written into a repo:
#
#   [hook "security-gate-commit"]
#       event = pre-commit
#       command = ~/dev/dotfiles/security/gate.sh pre-commit
#   [hook "security-gate-push"]
#       event = pre-push
#       command = ~/dev/dotfiles/security/gate.sh pre-push
#
# git appends the hook's own arguments, so pre-push arrives here as
# `gate.sh pre-push <remote> <url>`.
#
# What is blocked vs warned, and why: docs/policy/security-and-privacy.md.
#
# RULES THIS FILE OBEYS:
#   1. Never print a matched value. Name the rule and the file, stop there.
#   2. Fail closed. No gitleaks, no answer about visibility, an error from a
#      scanner — each is treated as the unsafe case.
#   3. bash 3.2 compatible, shellcheck-clean.
#
# BYPASS: SECURITY_GATE_BYPASS="<reason, 10+ chars>" turns blocks into warnings
# for that one command and appends the reason (never the values) to
# ~/.local/state/security-gate/bypass.log, which the weekly audit reads.
# `--no-verify` also skips this hook, silently; GitHub push protection, CI and
# the weekly audit are the backstop for that.

set -u

GATE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DOTFILES_DIR="$(cd "$GATE_DIR/.." && pwd)"
# shellcheck source=security/patterns.sh
. "$GATE_DIR/patterns.sh"
# shellcheck source=security/lib/visibility.sh
. "$GATE_DIR/lib/visibility.sh"
# shellcheck source=security/lib/logs.sh
. "$GATE_DIR/lib/logs.sh"

PERSONAL_PATTERNS_FILE="$DOTFILES_DIR/private/security/personal-patterns.conf"
# owner/repo slugs, one per line, of PRIVATE GitHub repos that exist to hold
# personal data (the private companion repo). Only there does personal data
# warn instead of block on push. Central and private, so a repo cannot exempt
# itself.
PERSONAL_DATA_REPOS_FILE="${SECURITY_GATE_PERSONAL_DATA_REPOS:-$DOTFILES_DIR/private/security/personal-data-repos.conf}"
BYPASS_LOG="${SECURITY_GATE_BYPASS_LOG:-$HOME/.local/state/security-gate/bypass.log}"
GITLEAKS_CONFIG="$GATE_DIR/gitleaks.toml"
MAX_FILE_BYTES=$((50 * 1024 * 1024))
DOTFILES_SLUG="pieteradejong/dotfiles"

if [ -t 2 ] && [ -z "${NO_COLOR:-}" ]; then
  C_RED=$'\033[31m'; C_YEL=$'\033[33m'; C_DIM=$'\033[2m'; C_BOLD=$'\033[1m'; C_RST=$'\033[0m'
else
  C_RED=""; C_YEL=""; C_DIM=""; C_BOLD=""; C_RST=""
fi

N_BLOCK=0
N_WARN=0
RULES_HIT=""
STRICT_PERSONAL=0     # 1 when the content is headed somewhere public
TMPD=""

# shellcheck disable=SC2329 # invoked by the trap
cleanup() { [ -n "$TMPD" ] && rm -rf "$TMPD"; }
trap cleanup EXIT

say()   { printf '%s\n' "$*" >&2; }
block() { N_BLOCK=$((N_BLOCK + 1)); RULES_HIT="$RULES_HIT $1"; say "${C_RED}BLOCK${C_RST} $1: $2"; }
warn()  { N_WARN=$((N_WARN + 1));   say "${C_YEL}WARN ${C_RST} $1: $2"; }
# Personal data: a warning, unless the content is headed somewhere public.
personal() { if [ "$STRICT_PERSONAL" = 1 ]; then block "$@"; else warn "$@"; fi; }

# origin_is_public — true only on a DEFINITE PUBLIC answer for `origin`.
#
# Used by pre-commit to fail early on personal data in a repo that is already
# public, rather than letting it into history and blocking the push afterwards —
# by which point the fix needs history surgery.
#
# UNKNOWN deliberately does NOT count as public here, which inverts this file's
# fail-closed rule. That inversion is intentional and scoped to `git commit`:
# UNKNOWN is the normal answer when offline, unauthenticated, or on a non-GitHub
# remote, and treating it as public would block every commit made on a plane.
# The push is the real boundary and keeps failing closed (cmd_pre_push), as does
# scan-tree. Commit-time strictness is an early warning, not the enforcement.
origin_is_public() {
  local url
  url="$(git config --get remote.origin.url 2>/dev/null)" || return 1
  [ -n "$url" ] || return 1
  [ "$(remote_visibility "$url")" = PUBLIC ]
}

num() { printf '%s' "$1" | tr -dc '0-9' | head -c 12; }

is_zero_sha() { case "$1" in *[!0]*) return 1 ;; esac; return 0; }

# join_lines <file> [max] — "a, b, c (+N more)" for a list of paths.
join_lines() {
  awk -v max="${2:-5}" 'NF { n++; if (n <= max) s = s (n > 1 ? ", " : "") $0 }
    END { if (n > max) s = s " (+" (n - max) " more)"; printf "%s", s }' "$1"
}

is_dotfiles_repo() {
  local top url
  top="$(cd "$(git rev-parse --show-toplevel 2>/dev/null)" 2>/dev/null && pwd -P)" || return 1
  [ "$top" = "$(cd "$DOTFILES_DIR" && pwd -P)" ] && return 0
  for url in $(git config --get-regexp '^remote\..*\.url$' 2>/dev/null | awk '{print $2}'); do
    case "$(gh_slug_from_url "$url" 2>/dev/null)" in "$DOTFILES_SLUG") return 0 ;; esac
  done
  return 1
}

require_gitleaks() {
  command -v gitleaks >/dev/null 2>&1 && return 0
  block gitleaks-missing "gitleaks is not installed, so nothing can be scanned for secrets (brew install gitleaks)"
  return 1
}

# --- checks shared by commit and push -----------------------------------------

# check_names <file of paths, one per line>
check_names() {
  local list="$1" hits="$TMPD/name-hits" f line rule glob
  : > "$hits"
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    is_template_path "$f" && continue   # suffix only: .env.test is NOT exempt
    while IFS= read -r line; do
      [ -n "$line" ] || continue
      rule="${line%%|*}"; glob="${line#*|}"
      # shellcheck disable=SC2254 # $glob is deliberately a pattern
      case "$f" in $glob) printf '%s\t%s\n' "$rule" "$f" >> "$hits"; break ;; esac
    done <<EOF
$TRACKED_FILE_RULES
$GATE_FILE_RULES
EOF
  done < "$list"
  [ -s "$hits" ] || return 0
  cut -f1 "$hits" | sort -u | while IFS= read -r rule; do
    awk -F'\t' -v r="$rule" '$1 == r { print $2 }' "$hits" > "$TMPD/rule-files"
    printf '%s\t%s\n' "$rule" "$(join_lines "$TMPD/rule-files")"
  done > "$TMPD/name-summary"
  while IFS="$(printf '\t')" read -r rule files; do
    block "$rule" "must never be committed: $files"
  done < "$TMPD/name-summary"
}

# check_private_dir <file of paths> — only in the public dotfiles repo.
check_private_dir() {
  is_dotfiles_repo || return 0
  grep -E '^private(/|$)' "$1" > "$TMPD/private-hits" 2>/dev/null || true
  [ -s "$TMPD/private-hits" ] && block private-companion-repo \
    "dotfiles/private/ is a separate private repo and must never enter public dotfiles: $(join_lines "$TMPD/private-hits")"
  return 0
}

# lines_to_files <path<TAB>line file> <line-numbers file> — the paths those lines came from.
lines_to_files() {
  awk -F'\t' 'NR == FNR { want[$1] = 1; next } (FNR in want) { print $1 }' "$2" "$1" | LC_ALL=C sort -u
}

# scan_added <file of "path<TAB>added line"> — personal data in new content.
#
# Content is matched with grep -E, never awk: macOS awk strips backslash escapes
# from -v values and rejects {n,m} intervals, which silently broke every rule
# with either. Paths are filtered with awk reading the regex from ENVIRON, which
# does no escape processing. Matching works on line NUMBERS so the matched text
# itself is never carried anywhere.
scan_added() {
  local added="$1" f="$TMPD/added-filtered" c="$TMPD/added-content" ln="$TMPD/hit-lines" l no line n
  [ -s "$added" ] || return 0
  EXAMPLE_RE="$EXAMPLE_PATH_ERE" LOCK_RE="$LOCKFILE_ERE" awk -F'\t' \
    'BEGIN { re = ENVIRON["EXAMPLE_RE"]; lre = ENVIRON["LOCK_RE"] }
    $1 !~ re && $1 !~ lre && $0 !~ /security-gate:allow/' "$added" > "$f"
  [ -s "$f" ] || return 0
  cut -f2- "$f" > "$c"

  grep -nE -- "$HOMEPATH_RE" "$c" 2>/dev/null | cut -d: -f1 > "$ln"
  if [ -s "$ln" ]; then
    lines_to_files "$f" "$ln" > "$TMPD/files"
    personal home-path "absolute /Users/<name>/ path added in: $(join_lines "$TMPD/files")"
  fi

  # Emails: candidate lines first (capped, so a pasted CSV cannot stall a
  # commit), then discard lines whose only addresses are placeholders.
  : > "$ln"
  grep -nE -- "$EMAIL_RE" "$c" 2>/dev/null | head -n 500 > "$TMPD/em-cand"
  while IFS= read -r l; do
    no="${l%%:*}"; line="${l#*:}"
    if printf '%s\n' "$line" | grep -oE -- "$EMAIL_RE" | grep -qvE -- "$EMAIL_PLACEHOLDER_RE"; then
      printf '%s\n' "$no" >> "$ln"
    fi
  done < "$TMPD/em-cand"
  if [ -s "$ln" ]; then
    lines_to_files "$f" "$ln" > "$TMPD/files"
    personal email "real email address added in: $(join_lines "$TMPD/files")"
  fi

  grep -nE -- "$PHONE_RE" "$c" 2>/dev/null | cut -d: -f1 > "$ln"
  if [ -s "$ln" ]; then
    lines_to_files "$f" "$ln" > "$TMPD/files"
    personal phone-number "phone-number-shaped value added in: $(join_lines "$TMPD/files")"
  fi

  if [ -f "$PERSONAL_PATTERNS_FILE" ]; then
    grep -vE '^[[:space:]]*(#|$)' "$PERSONAL_PATTERNS_FILE" > "$TMPD/pp" 2>/dev/null
    if [ -s "$TMPD/pp" ]; then
      grep -nF -f "$TMPD/pp" "$c" 2>/dev/null | cut -d: -f1 > "$ln"
      if [ -s "$ln" ]; then
        lines_to_files "$f" "$ln" > "$TMPD/files"
        n="$(num "$(wc -l < "$ln")")"
        personal personal-value "$n line(s) contain a value from the private personal-patterns list, in: $(join_lines "$TMPD/files")"
      fi
    fi
  fi
  return 0
}

# scan_lockfile_secrets <file of "path<TAB>added line">
#
# gitleaks' default config allowlists dependency lockfiles BY PATH, so `gitleaks
# git` never looks inside package-lock.json, yarn.lock and friends — yet an auth
# token embedded in a private-registry URL is a classic lockfile leak. Their added
# lines go through `gitleaks stdin`, which has no path for the allowlist to match.
scan_lockfile_secrets() {
  local added="$1" rpt="$TMPD/gitleaks-lock.json" n
  [ -s "$added" ] || return 0
  LOCK_RE="$LOCKFILE_ERE" awk -F'\t' 'BEGIN { lre = ENVIRON["LOCK_RE"] } $1 ~ lre' "$added" > "$TMPD/lock-added"
  [ -s "$TMPD/lock-added" ] || return 0
  cut -f1 "$TMPD/lock-added" | LC_ALL=C sort -u > "$TMPD/lock-files"
  : > "$rpt"
  cut -f2- "$TMPD/lock-added" | gitleaks stdin --redact --no-banner --log-level error --exit-code 0 \
    -c "$GITLEAKS_CONFIG" --report-format json --report-path "$rpt" >/dev/null 2>&1
  n="$(grep -c '"RuleID"' "$rpt" 2>/dev/null)" || true
  n="$(num "${n:-0}")"
  if [ "${n:-0}" -gt 0 ]; then
    grep -o '"RuleID": *"[^"]*"' "$rpt" | sed 's/.*: *"//; s/"$//' | sort | uniq -c \
      | awk '{ printf "%s%s x%s", (NR > 1 ? ", " : ""), $2, $1 }' > "$TMPD/gl-lock-rules"
    block gitleaks "$n secret(s) in added lockfile lines [$(cat "$TMPD/gl-lock-rules")] in: $(join_lines "$TMPD/lock-files") — rotate anything real"
  fi
  return 0
}

# diff_to_added — stdin: a unified diff; stdout: "path<TAB>added line".
diff_to_added() {
  awk '
    /^\+\+\+ / { f = $0; sub(/^\+\+\+ ("?b\/)?/, "", f); sub(/"$/, "", f); next }
    /^\+/      { print f "\t" substr($0, 2) }
  '
}

# run_gitleaks <label> <gitleaks args...>
run_gitleaks() {
  local label="$1" rpt="$TMPD/gitleaks.json" rc n
  shift
  : > "$rpt"
  gitleaks git "$@" --redact --no-banner --log-level error --exit-code 1 \
    -c "$GITLEAKS_CONFIG" --report-format json --report-path "$rpt" . >/dev/null 2>"$TMPD/gitleaks.err"
  rc=$?
  n="$(grep -c '"RuleID"' "$rpt" 2>/dev/null)" || true
  n="$(num "${n:-0}")"
  if [ "${n:-0}" -gt 0 ]; then
    grep -o '"RuleID": *"[^"]*"' "$rpt" | sed 's/.*: *"//; s/"$//' | sort | uniq -c \
      | awk '{ printf "%s%s x%s", (NR > 1 ? ", " : ""), $2, $1 }' > "$TMPD/gl-rules"
    grep -o '"File": *"[^"]*"' "$rpt" | sed 's/.*: *"//; s/"$//' | sort -u > "$TMPD/gl-files"
    block gitleaks "$n secret(s) in $label [$(cat "$TMPD/gl-rules")] in: $(join_lines "$TMPD/gl-files") — rotate anything real; deleting it later does not unpublish it"
  elif [ "$rc" -ne 0 ]; then
    block gitleaks-error "gitleaks failed (exit $rc) so $label was NOT scanned: $(head -c 300 "$TMPD/gitleaks.err" | tr '\n' ' ')"
  fi
  [ -f .gitleaksignore ] && warn gitleaksignore ".gitleaksignore present — findings it lists are not reported by gitleaks"
  return 0
}

# --- repo standards (docs/policy/repo-standards.md § Enforcement) ------------------
#
# Secrets and personal data are checked in every repo. These standards bind only
# repos owned by $OWN_GITHUB_OWNER (or with no GitHub remote yet): a fork or a
# clone of someone else's code follows its upstream's rules, not these.
#
# Each check blocks what a change INTRODUCES — offenders in the new tree that
# were not in the old one — so an old repo's existing debt never blocks an
# unrelated commit. dotaudit FAILs the debt that is already there.
#
# Dependency and action names are printed: they are what needs fixing, and are
# neither secrets nor personal data. Rule 1 above still holds for everything else.

# is_own_url <url> — standards apply. No URL, or a non-GitHub one, counts as own.
is_own_url() {
  local slug
  [ -n "${1:-}" ] || return 0
  slug="$(gh_slug_from_url "$1" 2>/dev/null)" || return 0
  [ "${slug%%/*}" = "$OWN_GITHUB_OWNER" ]
}

# is_personal_data_repo <url> — listed in the private personal-data-repos file.
is_personal_data_repo() {
  local slug glpath line
  [ -f "$PERSONAL_DATA_REPOS_FILE" ] || return 1
  if slug="$(gh_slug_from_url "$1" 2>/dev/null)"; then
    grep -vE '^[[:space:]]*(#|$)' "$PERSONAL_DATA_REPOS_FILE" 2>/dev/null | tr -d ' \t\r' | grep -qxF -- "$slug"
    return
  fi
  # A gitlab.com backup mirror (D112): `gitlab.com/<group>/*` lists a whole mirror group,
  # `gitlab.com/<group>/<project>` one project. Callers only ask after GitLab confirmed PRIVATE.
  glpath="$(gl_path_from_url "$1" 2>/dev/null)" || return 1
  while IFS= read -r line; do
    line="$(printf '%s' "$line" | tr -d ' \t\r')"
    case "$line" in
      ''|'#'*) continue ;;
      gitlab.com/?*/\*) [ "gitlab.com/${glpath%/*}/*" = "$line" ] && return 0 ;;
      gitlab.com/?*/?*) [ "gitlab.com/$glpath" = "$line" ] && return 0 ;;
    esac
  done < "$PERSONAL_DATA_REPOS_FILE"
  return 1
}

# show_at <tree-ish|INDEX|EMPTY> <path> — file content, empty when absent.
show_at() {
  case "$1" in
    EMPTY) return 0 ;;
    INDEX) git show ":$2" 2>/dev/null ;;
    *)     git show "$1:$2" 2>/dev/null ;;
  esac
  return 0
}

# offenders <kind> — stdin: file content; stdout: sorted offending names.
offenders() {
  case "$1" in
    npm)
      jq -r --arg re "$NPM_RANGE_ERE" '
        [.dependencies, .devDependencies, .optionalDependencies]
        | map(select(type == "object")) | add // {} | to_entries[]
        | select((.value | type) == "string")
        | select(.value | sub("^npm:[^@]+@"; "") | test($re)) | .key' 2>/dev/null ;;
    pip)
      sed -E 's/[[:space:]]+#.*$//; s/^[[:space:]]+//' \
        | grep -vE '^(#|$|-)' | grep -v '==' \
        | sed -E 's/[[:space:]]*[;@<>=!~\[].*$//' ;;
    pyproject)
      python3 -c '
import sys
import tomllib
try:
    d = tomllib.loads(sys.stdin.read())
except Exception:
    sys.exit(0)
def name(s):
    import re
    return re.split(r"[\s;@<>=!~\[]", s.strip(), maxsplit=1)[0]
p = d.get("project", {})
specs = list(p.get("dependencies", []))
for v in p.get("optional-dependencies", {}).values():
    specs += v
for v in d.get("dependency-groups", {}).values():
    specs += [s for s in v if isinstance(s, str)]
for s in specs:
    if "==" not in s:
        print(name(s))
poetry = d.get("tool", {}).get("poetry", {})
tables = [poetry.get("dependencies", {}), poetry.get("dev-dependencies", {})]
tables += [g.get("dependencies", {}) for g in poetry.get("group", {}).values()]
for t in tables:
    for k, v in t.items():
        if k == "python":
            continue
        ver = v.get("version") if isinstance(v, dict) else v
        if ver is None:
            continue
        ver = str(ver).strip()
        if not (ver.startswith("==") or ver[:1].isdigit()) or any(c in ver for c in "^~*<>,|"):
            print(k)
' ;;
    action)
      grep -E '^[[:space:]]*-?[[:space:]]*uses:' \
        | sed -E 's/^[^u]*uses:[[:space:]]*//; s/[[:space:]]+#.*$//; s/["'"'"']//g; s/[[:space:]]+$//' \
        | grep -vE -- "$ACTION_PINNED_ERE" | grep -vE "^${OWN_GITHUB_OWNER}/" | sed -E 's/@.*$//' ;;
  esac | LC_ALL=C sort -u
}

# kind_of <path> — which offender check a file gets, if any.
kind_of() {
  case "$1" in
    package.json|*/package.json) case "$1" in *node_modules/*) return 1 ;; esac; echo npm ;;
    requirements*.txt|*/requirements*.txt) echo pip ;;
    pyproject.toml|*/pyproject.toml) echo pyproject ;;
    .github/workflows/*.yml|.github/workflows/*.yaml|*/.github/workflows/*.yml|*/.github/workflows/*.yaml) echo action ;;
    action.yml|action.yaml|*/action.yml|*/action.yaml) echo action ;;
    *) return 1 ;;
  esac
}

# check_standards <old: tree-ish|EMPTY> <new: tree-ish|INDEX> <file of changed paths>
check_standards() {
  local old="$1" new="$2" list="$3" f kind added pins="" acts="" locks="" lf dir other grp
  : > "$TMPD/std-pins"; : > "$TMPD/std-acts"
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    kind="$(kind_of "$f")" || continue
    if [ "$kind" = npm ] && ! command -v jq >/dev/null 2>&1; then
      block jq-missing "jq is not installed, so $f cannot be checked for unpinned dependencies (brew install jq)"; continue
    fi
    if [ "$kind" = pyproject ] && ! python3 -c 'import tomllib' >/dev/null 2>&1; then
      warn pyproject-unchecked "python3 has no tomllib (need 3.11+), so $f was not checked for unpinned dependencies"; continue
    fi
    show_at "$new" "$f" | offenders "$kind" > "$TMPD/std-new"
    show_at "$old" "$f" | offenders "$kind" > "$TMPD/std-old"
    added="$(LC_ALL=C comm -23 "$TMPD/std-new" "$TMPD/std-old" | awk 'NF' | head -n 20 | paste -sd, - | sed 's/,/, /g')"
    [ -n "$added" ] || continue
    if [ "$kind" = action ]; then printf '%s: %s\n' "$f" "$added" >> "$TMPD/std-acts"
    else printf '%s: %s\n' "$f" "$added" >> "$TMPD/std-pins"; fi
  done < "$list"
  [ -s "$TMPD/std-pins" ] && pins="$(join_lines "$TMPD/std-pins" 3)" && \
    block unpinned-dependency "exact versions only (no ^ ~ >= * latest) — $pins"
  [ -s "$TMPD/std-acts" ] && acts="$(join_lines "$TMPD/std-acts" 3)" && \
    block unpinned-action "pin every action to a full 40-hex commit SHA (# vX.Y.Z comment) — $acts"

  # A lockfile added next to a same-ecosystem lockfile of another manager.
  : > "$TMPD/std-locks"
  while IFS= read -r f; do
    lf="${f##*/}"
    case " $JS_LOCKFILES " in *" $lf "*) grp="$JS_LOCKFILES" ;; *)
      case " $PY_LOCKFILES " in *" $lf "*) grp="$PY_LOCKFILES" ;; *) continue ;; esac ;; esac
    case "$f" in */*) dir="${f%/*}/" ;; *) dir="" ;; esac
    for other in $grp; do
      [ "$other" = "$lf" ] && continue
      if [ "$new" = INDEX ]; then
        git ls-files --error-unmatch -- "$dir$other" >/dev/null 2>&1 || continue
      else
        git cat-file -e "$new:$dir$other" 2>/dev/null || continue
      fi
      printf '%s%s + %s\n' "$dir" "$lf" "$other" >> "$TMPD/std-locks"
    done
  done < "$list"
  [ -s "$TMPD/std-locks" ] && locks="$(LC_ALL=C sort -u "$TMPD/std-locks" > "$TMPD/std-locks2"; join_lines "$TMPD/std-locks2")" && \
    block multiple-lockfiles "one package manager per project — $locks"
  check_workflows "$old" "$new" "$list"
  return 0
}

# check_workflows <old> <new> <file of changed paths> — actionlint over changed
# GitHub workflow files (docs/design-decisions.md D79). Only errors the change
# ADDS block, compared without line:col, so an edit to a workflow that was
# already broken is not held hostage to the old breakage. No actionlint (CI
# runners, other machines): one warning, never a block.
check_workflows() {
  local old="$1" new="$2" list="$3" f wfs="" added
  : > "$TMPD/wf-hits"
  wfs="$(grep -E "$WORKFLOW_FILE_ERE" "$list" 2>/dev/null)" || return 0
  if ! command -v actionlint >/dev/null 2>&1; then
    warn actionlint-missing "actionlint is not installed, so changed workflows were not linted (brew install actionlint)"
    return 0
  fi
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    show_at "$new" "$f" | lint_workflow "$f" > "$TMPD/wf-new"
    [ -s "$TMPD/wf-new" ] || continue
    if [ "$old" = EMPTY ] || ! show_at "$old" "$f" | grep -q .; then : > "$TMPD/wf-old"
    else show_at "$old" "$f" | lint_workflow "$f" > "$TMPD/wf-old"; fi
    added="$(LC_ALL=C comm -23 "$TMPD/wf-new" "$TMPD/wf-old")"
    [ -n "$added" ] && printf '%s\n' "$added" >> "$TMPD/wf-hits"
  done <<EOF
$wfs
EOF
  [ -s "$TMPD/wf-hits" ] && block workflow-lint \
    "actionlint finds $(wc -l < "$TMPD/wf-hits" | tr -d ' ') new error(s) — run 'actionlint <file>' for line numbers: $(join_lines "$TMPD/wf-hits" 3)"
  return 0
}

# lint_workflow <path> — stdin: workflow text; stdout: sorted "path: message [kind]".
lint_workflow() {
  # shellcheck disable=SC2086 # ACTIONLINT_ARGS is a list of flags
  actionlint $ACTIONLINT_ARGS -stdin-filename "$1" - 2>/dev/null \
    | sed -E 's/^([^:]+):[0-9]+:[0-9]+: /\1: /' | cut -c1-240 | LC_ALL=C sort -u
  return 0
}

# check_media <file of "size<TAB>path"> — video/audio/weights at any size, big images.
check_media() {
  MEDIA_RE="$MEDIA_EXT_ERE" IMG_RE="$IMAGE_EXT_ERE" awk -F'\t' -v imax="$IMAGE_MAX_BYTES" '
    BEGIN { m = ENVIRON["MEDIA_RE"]; i = ENVIRON["IMG_RE"] }
    { p = tolower($2) }
    p ~ m { print $2; next }
    p ~ i && $1 + 0 > imax { print $2 " (" int($1 / 1048576) " MB image)" }' "$1" > "$TMPD/media"
  [ -s "$TMPD/media" ] && block media-file \
    "no video, audio or model weights in git, and no image over $((IMAGE_MAX_BYTES / 1048576)) MB — keep them in storage outside the repo: $(join_lines "$TMPD/media")"
  return 0
}

# check_logs <file of staged paths> — decision log and changelog, commit time.
#
# repo-standards.md § Changelog: a behaviour-relevant change gets a line under
# [Unreleased] in the same session. ai-instructions.md § Decisions: every entry
# carries a Verified: line (NOT YET is an open item; absence is not allowed).
# Which paths are "doc-only", which file is the decision log, and which repos
# are exempt all come from lib/logs.sh, shared with the Stop hook, whatsup and
# dotaudit. Own repos only (the caller checks), never the first commit, and
# never CI: a squash or a web edit arrives there without its session, so the
# local gate plus the Stop hook are the enforcement.
check_logs() {
  local list="$1" top dec f n added="" status num title
  top="$(pwd)"
  logs_exempt "$top" >/dev/null && return 0
  # A repo with no CHANGELOG.md at all is existing debt — dotaudit reports it
  # (no-changelog) and the Stop hook asks for the file — not something this
  # commit introduces, so it is not blocked here. Once the file exists, every
  # behaviour-relevant commit must touch it.
  logs_nondoc "$list" > "$TMPD/logs-nondoc"
  if [ -s "$TMPD/logs-nondoc" ] && ! grep -qx 'CHANGELOG.md' "$list" && git cat-file -e HEAD:CHANGELOG.md 2>/dev/null; then
    n="$(grep -c '' "$TMPD/logs-nondoc" | tr -d ' ')"
    block no-changelog-entry "$n behaviour-relevant file(s) staged without a CHANGELOG.md change — add a line under [Unreleased] (docs/policy/repo-standards.md § Changelog): $(join_lines "$TMPD/logs-nondoc" 3)"
  fi
  if grep -qx 'CHANGELOG.md' "$list"; then
    show_at INDEX CHANGELOG.md > "$TMPD/logs-cl"
    grep -qE '^## \[Unreleased\]' "$TMPD/logs-cl" || \
      block changelog-no-unreleased "CHANGELOG.md has no '## [Unreleased]' heading (Keep a Changelog shape)"
  fi
  # Decision entries this commit adds must carry a Verified line; the
  # changelog's references to decisions must resolve.
  for f in docs/DECISIONS.md DECISIONS.md docs/design-decisions.md; do
    grep -qx -- "$f" "$list" || continue
    show_at INDEX "$f" > "$TMPD/logs-dec-new"
    show_at HEAD "$f" | LC_ALL=C sed -nE 's/^## +(ADR-)?D?0*([0-9]+)([.:]|[[:space:]]|$).*/\2/p' | LC_ALL=C sort -u > "$TMPD/logs-dec-old"
    logs_decisions "$TMPD/logs-dec-new" > "$TMPD/logs-dec-rows"
    while IFS=$'\t' read -r num status _ title; do
      [ -n "$num" ] || continue
      grep -qx -- "$num" "$TMPD/logs-dec-old" && continue
      [ "$status" = none ] && added="${added}${added:+, }$num (\"$title\")"
    done < "$TMPD/logs-dec-rows"
    [ -n "$added" ] && block decision-unverified "$f: entry $added has no Verified: line — add the command run and its output, or 'Verified: NOT YET' (docs/policy/ai-instructions.md § Decisions need verification)"
    break
  done
  if grep -qx 'CHANGELOG.md' "$list" && dec="$(logs_decisions_file "$top")"; then
    show_at INDEX "$dec" > "$TMPD/logs-dec-cur"
    n="$(git diff --cached -U0 --no-color -- CHANGELOG.md 2>/dev/null | grep '^+' | logs_refs_missing "$TMPD/logs-dec-cur" | tr '\n' ' ')"
    [ -n "${n// /}" ] && warn decision-ref-missing "CHANGELOG.md cites decision(s) ${n}with no entry in $dec"
  fi
  return 0
}

# check_repo_at <tip> <visibility> <url> — whole-repo rules a push must satisfy.
check_repo_at() {
  local tip="$1" vis="$2" url="${3:-}" wf lic found=""
  git ls-tree -r --name-only "$tip" -- .github/workflows 2>/dev/null | grep -E '\.ya?ml$' > "$TMPD/wfs"
  while IFS= read -r wf; do
    git show "$tip:$wf" 2>/dev/null | grep -qE -- "$SECURITY_CI_ERE" && { found=1; break; }
  done < "$TMPD/wfs"
  # A private personal-data repo (personal-data-repos.conf) is exempt: CI can't
  # read that private list, so the workflow would judge it strictly and fail on
  # the data the repo exists to hold. The local gate covers it instead.
  [ -z "$found" ] && [ "$vis" = PRIVATE ] && is_personal_data_repo "$url" && found=exempt
  [ -n "$found" ] || block no-security-ci \
    "no workflow calls pieteradejong/dotfiles/.github/workflows/security-reusable.yml — add .github/workflows/security.yml (docs/policy/security-and-privacy.md §9)"

  # The same exemption holds for tests: a personal-data repo is not a code repo.
  [ "$found" = exempt ] || check_tests_at "$tip"

  [ "$vis" = PRIVATE ] && return 0
  for lic in LICENSE LICENSE.md LICENSE.txt COPYING; do
    git cat-file -e "$tip:$lic" 2>/dev/null && break
    lic=""
  done
  if [ -z "$lic" ]; then
    block no-license "pushing to a public (or unknown-visibility) repo without a LICENSE file (docs/policy/repo-standards.md § Licensing)"
  elif ! git show "$tip:$lic" 2>/dev/null | grep -qF -- "$CANONICAL_HOLDER" && ! holder_in_notice "$tip" "$lic"; then
    block license-holder "$lic does not name the canonical holder \"$CANONICAL_HOLDER\" (a non-MIT license whose text must stay verbatim may name it in NOTICE or COPYRIGHT instead)"
  fi
  return 0
}

# check_tests_at <tip> — every pushed repo with code is tested in CI (D108;
# repo-standards.md § Scripts). A repo with no code manifest is docs-only and
# owes nothing. The gate checks the wiring, fast; CI runs the tests themselves.
check_tests_at() {
  local tip="$1" wf found=""
  git ls-tree -r --name-only "$tip" 2>/dev/null \
    | LC_ALL=C grep -vE '(^|/)(node_modules|vendor)/' \
    | LC_ALL=C grep -qE -- "$PROJECT_MANIFEST_ERE" || return 0

  if ! git cat-file -e "$tip:test.sh" 2>/dev/null; then
    block no-test-sh "a repo with code has no ./test.sh — add one that runs every check (docs/policy/repo-standards.md § Scripts; copy templates/vercel-stack/test.sh)"
  elif ! git show "$tip:test.sh" 2>/dev/null | sed 's/#.*//' | LC_ALL=C grep -qE -- "$QUALITY_RUNNER_ERE"; then
    block test-sh-shallow "test.sh runs no test command (pytest, npm test, go test, shellcheck, ...): it passes without testing anything (docs/policy/repo-standards.md § Scripts)"
  fi

  git ls-tree -r --name-only "$tip" -- .github/workflows 2>/dev/null | grep -E '\.ya?ml$' > "$TMPD/wfs-tests"
  while IFS= read -r wf; do
    git show "$tip:$wf" 2>/dev/null | sed 's/#.*//' | LC_ALL=C grep -qE -- "$TESTS_CI_ERE" && { found=1; break; }
  done < "$TMPD/wfs-tests"
  [ -n "$found" ] || block no-tests-ci \
    "no workflow runs ./test.sh — add a tests job to .github/workflows/ci.yml that runs it on every push (D108; copy templates/vercel-stack/.github/workflows/ci.yml)"
  return 0
}

# GPL, Apache and CC license texts may not be edited, so their copyright line lives in a
# separate NOTICE or COPYRIGHT file (repo-standards.md § Licensing). MIT carries its own
# copyright line, so for MIT the LICENSE itself must name the holder.
holder_in_notice() {
  local tip="$1" lic="$2" f
  git show "$tip:$lic" 2>/dev/null | grep -qE '^[[:space:]]*MIT License|Permission is hereby granted, free of charge' && return 1
  for f in NOTICE NOTICE.md NOTICE.txt COPYRIGHT COPYRIGHT.md COPYRIGHT.txt; do
    git show "$tip:$f" 2>/dev/null | grep -qE "Copyright (\\(c\\)|\\(C\\)|©) [0-9]{4}(-[0-9]{4})? $CANONICAL_HOLDER" && return 0
  done
  return 1
}

# --- pre-commit -----------------------------------------------------------------
cmd_pre_commit() {
  local names="$TMPD/staged-names" raw="$TMPD/staged-raw" author old
  git diff --cached --name-only --no-renames --diff-filter=ACMR > "$names" 2>/dev/null
  git diff --cached --raw --no-abbrev --no-renames --diff-filter=ACMR > "$raw" 2>/dev/null
  [ -s "$names" ] || return 0

  # Already public? Then personal data is a BLOCK now rather than a WARN now and
  # a blocked push later. See origin_is_public for why UNKNOWN stays lenient.
  # scan-tree sets this itself and must keep its own value.
  if [ "$STRICT_PERSONAL" != 1 ] && origin_is_public; then
    STRICT_PERSONAL=1
    say "${C_DIM}security-gate: origin is PUBLIC — personal data blocks this commit${C_RST}"
  fi

  check_names "$names"
  check_private_dir "$names"

  # Sizes of the STAGED blobs, one cat-file process for all of them.
  awk -F'\t' '{ split($1, m, " "); print m[4] "\t" $2 }' "$raw" > "$TMPD/shas"
  cut -f1 "$TMPD/shas" | git cat-file --batch-check='%(objectsize)' 2>/dev/null > "$TMPD/sizes"
  paste "$TMPD/sizes" "$TMPD/shas" | awk -F'\t' -v max="$MAX_FILE_BYTES" '$1+0 > max { print $3 " (" int($1/1048576) " MB)" }' > "$TMPD/big"
  [ -s "$TMPD/big" ] && block large-file "over 50 MB — keep media and datasets outside git: $(join_lines "$TMPD/big")"

  if require_gitleaks; then
    run_gitleaks "staged changes" --staged
  fi

  git diff --cached -U0 --no-color --no-ext-diff --no-renames --diff-filter=ACMR 2>/dev/null | diff_to_added > "$TMPD/added"
  command -v gitleaks >/dev/null 2>&1 && scan_lockfile_secrets "$TMPD/added"
  scan_added "$TMPD/added"

  author="$(git var GIT_AUTHOR_IDENT 2>/dev/null | sed -E 's/.*<([^>]*)>.*/\1/')"
  if [ -n "$author" ] && ! printf '%s\n' "$author" | grep -qE "$NOREPLY_RE"; then
    warn author-email "this commit's author address is not a GitHub noreply address; pushing it to GitHub will be blocked"
  fi

  if is_own_url "$(git config --get remote.origin.url 2>/dev/null)"; then
    paste "$TMPD/sizes" "$TMPD/shas" | awk -F'\t' '{ print $1 "\t" $3 }' > "$TMPD/size-path"
    check_media "$TMPD/size-path"
    old=EMPTY; git rev-parse -q --verify 'HEAD^{commit}' >/dev/null 2>&1 && old=HEAD
    check_standards "$old" INDEX "$names"
    [ "$old" = EMPTY ] || check_logs "$names"
  fi
  return 0
}

# scan_range <label> <base|EMPTY> <tip> <url> <visibility> <rev-list args...>
#
# Everything one pushed ref (or one CI run) brings: secrets, forbidden files,
# sizes, personal data, identities and, in own repos on GitHub, the standards.
scan_range() {
  local label="$1" base="$2" tip="$3" url="$4" vis="$5" names="$TMPD/push-names"
  shift 5
  # Fail closed: a git without remerge diffs (< 2.36) would error below, into
  # 2>/dev/null, and every content scan would silently see nothing.
  if ! git log -1 --format= --diff-merges=remerge "$@" >/dev/null 2>&1; then
    block git-too-old "git $(git version 2>/dev/null | awk '{print $3}') cannot produce remerge diffs (need 2.36+); $label was not scanned"
    return 0
  fi
  # --diff-merges=remerge: a merge contributes only what it adds beyond the
  # automatic merge (conflict resolutions, evil merges); its parents' commits are
  # in the range and scanned on their own.
  git log --format= --name-only --diff-merges=remerge --no-renames --diff-filter=ACMR "$@" 2>/dev/null | LC_ALL=C sort -u | grep -v '^$' > "$names"
  check_names "$names"
  check_private_dir "$names"

  git rev-list --objects "$@" 2>/dev/null \
    | git cat-file --batch-check='%(objecttype)	%(objectsize)	%(rest)' 2>/dev/null \
    | awk -F'\t' '$1 == "blob" && $3 != "" { print $2 "\t" $3 }' | LC_ALL=C sort -u > "$TMPD/size-path"
  awk -F'\t' -v max="$MAX_FILE_BYTES" '$1+0 > max { print $2 " (" int($1/1048576) " MB)" }' "$TMPD/size-path" > "$TMPD/big"
  [ -s "$TMPD/big" ] && block large-file "over 50 MB in $label — keep media and datasets outside git: $(join_lines "$TMPD/big")"

  if require_gitleaks; then
    run_gitleaks "$label" --log-opts="$*"
  fi

  git log -p -U0 --no-color --no-ext-diff --diff-merges=remerge --no-renames --diff-filter=ACMR --format= "$@" 2>/dev/null \
    | diff_to_added > "$TMPD/added"
  command -v gitleaks >/dev/null 2>&1 && scan_lockfile_secrets "$TMPD/added"
  scan_added "$TMPD/added"

  git log --format='%ae%n%ce' "$@" 2>/dev/null | LC_ALL=C sort -u | grep -vE "$NOREPLY_RE" | grep -v '^$' > "$TMPD/ids" || true
  if [ -s "$TMPD/ids" ]; then
    personal author-email "$(num "$(wc -l < "$TMPD/ids")") non-noreply author/committer address(es) on $label — GitHub shows them to everyone who can read the repo"
  fi

  # Standards: own repos on GitHub only. A push to a local backup remote
  # publishes nothing, so it is held to secrets and privacy alone.
  if is_own_url "$url" && gh_slug_from_url "$url" >/dev/null 2>&1; then
    check_media "$TMPD/size-path"
    if [ "$base" = EMPTY ]; then
      git ls-tree -r --name-only "$tip" > "$TMPD/std-names" 2>/dev/null
    else
      git diff --name-only --no-renames --diff-filter=ACMR "$base" "$tip" > "$TMPD/std-names" 2>/dev/null
    fi
    check_standards "$base" "$tip" "$TMPD/std-names"
    check_repo_at "$tip" "$vis" "$url"
  fi
  return 0
}

# --- pre-push -------------------------------------------------------------------
cmd_pre_push() {
  local remote="${1:-}" url="${2:-}" vis lref lsha rref rsha n any=0 name base tips
  vis="$(remote_visibility "$url")"
  # Personal data blocks on every push, private GitHub repos included: private
  # GitHub is still a third party, and one setting away from public. The one
  # exception is a private repo that exists to hold personal data.
  case "$vis" in
    PRIVATE) if is_personal_data_repo "$url"; then STRICT_PERSONAL=0; else STRICT_PERSONAL=1; fi ;;
    *) STRICT_PERSONAL=1 ;;
  esac
  say "${C_DIM}security-gate: push to ${remote:-?} — remote visibility: $vis$( [ "$vis" = UNKNOWN ] && printf ' (treated as public)')$( [ "$STRICT_PERSONAL" = 0 ] && printf ' — listed personal-data repo, personal data warns')${C_RST}"

  # A push by URL rather than remote name: find the name, so already-pushed
  # commits can be excluded. Failing that, the whole branch is scanned.
  if ! git config --get "remote.$remote.url" >/dev/null 2>&1; then
    for name in $(git remote 2>/dev/null); do
      [ "$(git config --get "remote.$name.url")" = "$url" ] && { remote="$name"; break; }
    done
  fi

  # shellcheck disable=SC2034 # lref documents git's stdin format
  while read -r lref lsha rref rsha; do
    [ -n "${lsha:-}" ] || continue
    is_zero_sha "$lsha" && continue                        # branch deletion
    if ! is_zero_sha "$rsha" && git cat-file -e "$rsha^{commit}" 2>/dev/null; then
      set -- "$rsha..$lsha"; base="$rsha"
    else
      set -- "$lsha" --not --remotes="$remote"             # new branch, or remote tip unknown here
      tips="$(git for-each-ref --format='%(objectname)' "refs/remotes/$remote" 2>/dev/null)"
      base=""
      # shellcheck disable=SC2086 # one argument per remote-tracking tip
      [ -n "$tips" ] && base="$(git merge-base "$lsha" $tips 2>/dev/null | head -n 1)"
      [ -n "$base" ] || base=EMPTY
    fi
    n="$(num "$(git rev-list "$@" 2>/dev/null | wc -l)")"
    [ "${n:-0}" -gt 0 ] || continue
    any=1
    say "${C_DIM}  scanning $n commit(s) for $rref${C_RST}"
    scan_range "$n pushed commit(s)" "$base" "$lsha" "$url" "$vis" "$@"
  done
  [ "$any" = 1 ] || say "${C_DIM}  nothing new to scan${C_RST}"
  return 0
}

# --- ci ---------------------------------------------------------------------------
# The server-side copy of pre-push, run by security-reusable.yml on every push
# and pull request, so commits that never passed this machine's hooks (another
# machine, --no-verify, the web editor, a bot) get the same scan. Always strict,
# the bypass variable is ignored. Visibility comes from the workflow, which reads
# it from the event payload into SECURITY_GATE_VISIBILITY (PUBLIC or PRIVATE).
cmd_ci() {
  local base="${1:-}" url vis n
  url="$(git config --get remote.origin.url 2>/dev/null)"
  case "${SECURITY_GATE_VISIBILITY:-}" in PUBLIC|PRIVATE) vis="$SECURITY_GATE_VISIBILITY" ;; *) vis=UNKNOWN ;; esac
  STRICT_PERSONAL=1
  [ "$vis" = PRIVATE ] && is_personal_data_repo "$url" && STRICT_PERSONAL=0
  unset SECURITY_GATE_BYPASS
  if [ -n "$base" ] && ! is_zero_sha "$base" && git cat-file -e "$base^{commit}" 2>/dev/null; then
    set -- "$base..HEAD"
  else
    base=EMPTY; set -- HEAD
  fi
  n="$(num "$(git rev-list "$@" 2>/dev/null | wc -l)")"
  say "${C_DIM}security-gate: ci — visibility $vis — scanning ${n:-0} commit(s)${C_RST}"
  [ "${n:-0}" -gt 0 ] || return 0
  scan_range "${n:-0} commit(s)" "$base" "$(git rev-parse HEAD)" "$url" "$vis" "$@"
}

# --- scan-tree --------------------------------------------------------------------
# Everything `git add -A` would commit right now, staged into a throwaway index
# so the real index is untouched. The check to run before a repo's first commit.
cmd_scan_tree() {
  local idx="$TMPD/index"
  [ -f "$(git rev-parse --git-path index)" ] && cp "$(git rev-parse --git-path index)" "$idx"
  GIT_INDEX_FILE="$idx"; export GIT_INDEX_FILE
  git add -A >/dev/null 2>&1 || { say "scan-tree: git add -A failed in a temporary index"; exit 2; }
  STRICT_PERSONAL=1
  cmd_pre_commit
  unset SECURITY_GATE_BYPASS
}

# --- status ---------------------------------------------------------------------
cmd_status() {
  local bad=0 v cmd gitpath
  ok()  { printf '  %sok%s    %s\n' "$C_BOLD" "$C_RST" "$1"; }
  nok() { printf '  %sFAIL%s  %s\n' "$C_RED" "$C_RST" "$1"; bad=1; }
  printf 'security gate status\n'

  gitpath="$(command -v git)"
  v="$(git version 2>/dev/null | awk '{print $3}')"
  case "$v" in
    2.5[4-9]*|2.[6-9][0-9]*|[3-9].*) ok "git $v at $gitpath supports config-based hooks" ;;
    *) nok "git $v at $gitpath is too old for config-based hooks (need 2.54+); the gate does not run" ;;
  esac
  [ "$gitpath" = "/usr/bin/git" ] && nok "/usr/bin/git (Apple) is first on PATH — it ignores the gate; put /opt/homebrew/bin first"

  for h in commit:pre-commit push:pre-push; do
    cmd="$(git config --global --get "hook.security-gate-${h%%:*}.command" 2>/dev/null)"
    if [ -n "$cmd" ] && [ "$(git config --global --get "hook.security-gate-${h%%:*}.event")" = "${h#*:}" ]; then
      ok "hook.security-gate-${h%%:*} registered for ${h#*:}"
    else
      nok "hook.security-gate-${h%%:*} is not registered in ~/.gitconfig for ${h#*:}"
    fi
    [ "$(git config --get "hook.security-gate-${h%%:*}.enabled" 2>/dev/null)" = "false" ] \
      && nok "hook.security-gate-${h%%:*} is disabled (enabled=false) in this repo's config"
  done

  if command -v gitleaks >/dev/null 2>&1; then ok "gitleaks $(gitleaks version 2>/dev/null)"; else nok "gitleaks not installed"; fi
  if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
    ok "gh authenticated (remote visibility lookups work)"
  else
    nok "gh missing or not authenticated — every push is treated as public"
  fi
  if [ -f "$PERSONAL_PATTERNS_FILE" ]; then ok "private personal-patterns list present"
  else nok "private personal-patterns list missing ($PERSONAL_PATTERNS_FILE)"; fi
  if git -C "$DOTFILES_DIR" check-ignore -q private/x 2>/dev/null; then ok "dotfiles/private/ is gitignored"
  else nok "dotfiles/private/ is NOT gitignored"; fi
  [ -f "$BYPASS_LOG" ] && printf '  %sinfo%s  %s bypass(es) logged in %s\n' "$C_DIM" "$C_RST" "$(num "$(wc -l < "$BYPASS_LOG")")" "$BYPASS_LOG"
  return "$bad"
}

# --- verdict ----------------------------------------------------------------------
finish() {
  local event="$1" reason="${SECURITY_GATE_BYPASS:-}" top
  if [ "$N_BLOCK" -gt 0 ]; then
    if [ "$event" != scan-tree ] && [ "$event" != ci ] && [ "${#reason}" -ge 10 ]; then
      top="$(git rev-parse --show-toplevel 2>/dev/null)"
      mkdir -p "$(dirname "$BYPASS_LOG")" 2>/dev/null
      printf '%s\t%s\t%s\t%s\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$top" "$event" "${RULES_HIT# }" \
        "$(printf '%s' "$reason" | tr '\t\n' '  ')" >> "$BYPASS_LOG"
      chmod 600 "$BYPASS_LOG" 2>/dev/null
      say "${C_YEL}${C_BOLD}security-gate: BYPASSED${C_RST} $N_BLOCK blocking finding(s) — reason logged to $BYPASS_LOG"
      exit 0
    fi
    [ -n "$reason" ] && [ "$event" != scan-tree ] && say "SECURITY_GATE_BYPASS was set but the reason is under 10 characters — not accepted."
    say ""
    say "${C_RED}${C_BOLD}security-gate: $event BLOCKED${C_RST} — $N_BLOCK blocking, $N_WARN warning(s)."
    if [ "$event" != scan-tree ] && [ "$event" != ci ]; then
      say "  Fix the findings above (git restore --staged <file>; move values to env vars)."
      say "  Genuine false positive in personal data: add 'security-gate:allow' to that line."
      say "  Deliberate override, logged:  SECURITY_GATE_BYPASS=\"<why>\" git ${event#pre-} ..."
      say "  Policy: $DOTFILES_DIR/docs/policy/security-and-privacy.md"
    fi
    exit 1
  fi
  [ "$N_WARN" -gt 0 ] && say "${C_DIM}security-gate: $event passed with $N_WARN warning(s)${C_RST}"
  exit 0
}

main() {
  local event="${1:-}"
  [ $# -gt 0 ] && shift
  case "$event" in
    status) cmd_status; exit $? ;;
    pre-commit|pre-push|scan-tree|ci) ;;
    *) say "usage: gate.sh pre-commit | pre-push <remote> <url> | scan-tree | ci [<base-sha>] | status"; exit 2 ;;
  esac
  TMPD="$(mktemp -d "${TMPDIR:-/tmp}/security-gate.XXXXXX")" || { say "security-gate: cannot create temp dir"; exit 1; }
  cd "$(git rev-parse --show-toplevel 2>/dev/null || pwd)" || exit 1
  case "$event" in
    pre-commit) cmd_pre_commit ;;
    pre-push)   cmd_pre_push "$@" ;;
    scan-tree)  cmd_scan_tree ;;
    ci)         cmd_ci "$@" ;;
  esac
  finish "$event"
}

main "$@"
