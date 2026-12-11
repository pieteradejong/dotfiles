#!/usr/bin/env bash
#
# 20-policy.sh — does each repo follow the repo standards?
#
# Nothing here is a new standard. Every check id is a row in
# docs/policy/repo-standards.md § Enforcement, which names the rule it enforces
# and whether the commit/push gate also blocks it. The gate blocks what a commit
# or push INTRODUCES; this module FAILs what is already there, so existing debt
# stays visible until the repo is next touched and fixed. The check table is in
# dotfiles/docs/dev-audit.md.
#
# Forks are skipped: repo-standards.md § Licensing says never relicense or
# reshape someone else's repo, so reporting "peppol-commons has no MIT LICENSE"
# is noise, not signal.

# CANONICAL_HOLDER ("Peter" and "Pieter Arthur" both exist in the tree and are
# drift, not intent), MEDIA_EXT_ERE, IMAGE_EXT_ERE, IMAGE_MAX_BYTES, DATA_*_ERE,
# JS_LOCKFILES, PY_LOCKFILES, NPM_RANGE_ERE, ACTION_PINNED_ERE, SECURITY_CI_ERE
# and OWN_GITHUB_OWNER live in security/patterns.sh, shared with the gate so the
# two can never disagree about what the standard is.
# shellcheck source-path=SCRIPTDIR/../../security
# shellcheck source=patterns.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/security/patterns.sh"
# shellcheck source=lib/logs.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/security/lib/logs.sh"

# Paths every repo's .gitignore should cover, from repo-standards.md
# § .gitignore baseline. Tested with `git check-ignore` - what git actually
# does - rather than by grepping the .gitignore text, which misses negations and
# directory scoping. .env.example is deliberately absent: it is meant to be
# committed.
GITIGNORE_BASELINE=".env sub/.env .env.local sub/.env.local .DS_Store __pycache__/x.pyc .venv/x venv/x node_modules/x sub/node_modules/x .mypy_cache/x .ruff_cache/x .pytest_cache/x .vscode/x .idea/x debug.log"

audit_policy() {
  # Category for every finding below. Declared here, not at file scope:
  # dev-audit.sh sources all modules before running any, so a global would
  # be overwritten by whichever module was sourced last. `local` is
  # dynamically scoped in bash, so the check_* helpers still see it.
  local CAT=policy
  hdr "Policy compliance (repo-standards.md)"
  local repo name reason tracked url slug

  while IFS= read -r repo; do
    name="$(repo_name "$repo")"
    is_skipped "$name" >/dev/null && continue
    if reason="$(is_fork "$name")"; then
      note "SKIP $name (policy checks: $reason)"
      continue
    fi
    # A clone of someone else's GitHub repo is a fork or upstream clone even
    # when the skip list forgot it (three were missing on 2026-10-20): never
    # reshape it. Same owner test as the gate's is_own_url; an `own:` row in
    # the skip list keeps a repo of ours that lives under an org (D44).
    url="$(git_ro "$repo" config --get remote.origin.url)"
    if [ -n "$url" ] && slug="$(gh_slug_from_url "$url")" \
       && [ "${slug%%/*}" != "$OWN_GITHUB_OWNER" ] \
       && ! is_own_override "$name" >/dev/null; then
      note "SKIP $name (policy checks: remote owner is ${slug%%/*})"
      continue
    fi

    # One ls-files per repo, shared by the checks below. Paths unquoted
    # (core.quotepath=off) so a non-ASCII filename still matches its rule.
    tracked="$(git_ro "$repo" -c core.quotepath=off ls-files)"

    check_license     "$repo" "$name"
    check_gitignore   "$repo" "$name"
    check_security_ci "$repo" "$name" "$tracked"
    check_pins        "$repo" "$name" "$tracked"
    check_lockfiles   "$repo" "$name" "$tracked"
    check_media       "$repo" "$name" "$tracked"
    check_data        "$repo" "$name" "$tracked"
    check_actions     "$repo" "$name" "$tracked"
    check_workflow_lint "$repo" "$name" "$tracked"
    check_logs_audit  "$repo" "$name" "$tracked"
    check_docs_dupes  "$repo" "$name"
    check_scripts     "$repo" "$name" "$tracked"
  done < <(list_repos)
}

# --- decision log and changelog -----------------------------------------------
# repo-standards.md § Changelog and ai-instructions.md § Decisions need
# verification. The gate blocks what a commit introduces (no-changelog-entry,
# decision-unverified); this reports the debt already there. Which file counts,
# which paths are doc-only and which repos are exempt come from
# security/lib/logs.sh, shared with the gate, the Stop hook and whatsup.
check_logs_audit() {
  local repo="$1" name="$2" tracked="$3" dec rows n_none n_open
  logs_exempt "$repo" >/dev/null && return 0
  if [ ! -f "$repo/CHANGELOG.md" ] && printf '%s\n' "$tracked" | LC_ALL=C grep -qvE -- "$CHANGELOG_EXEMPT_ERE"; then
    finding WARN "$CAT" "$name" no-changelog "no CHANGELOG.md, and behaviour-relevant files are tracked (repo-standards.md § Changelog)"
  fi
  if dec="$(logs_decisions_file "$repo")"; then
    rows="$(logs_decisions "$repo/$dec")"
    n_none="$(printf '%s\n' "$rows" | awk -F'\t' '$2 == "none"' | awk 'NF' | wc -l | tr -d ' ')"
    n_open="$(printf '%s\n' "$rows" | awk -F'\t' '$2 == "NOT YET" || $2 == "PARTIAL"' | awk 'NF' | wc -l | tr -d ' ')"
    if [ "$n_none" -gt 0 ] || [ "$n_open" -gt 0 ]; then
      finding WARN "$CAT" "$name" decisions-unverified "$dec: $n_none without a Verified line, $n_open open (NOT YET / PARTIAL)"
    fi
  fi
  return 0
}

# --- duplicate log entries ------------------------------------------------------
# ai-instructions.md § Logs are checked for redundancy. The Stop hook runs
# bin/doc-dupes on the logs a session touched; this reports what is already
# there, across every repo, so a duplicate TODO item or decision title that
# slipped past a session stays visible. INFO: nothing leaks, the list is the
# to-do. Which repos are exempt and which file is the decision log come from
# security/lib/logs.sh via doc-dupes itself.
DOC_DUPES="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/bin/doc-dupes"
check_docs_dupes() {
  local repo="$1" name="$2" out n first
  logs_exempt "$repo" >/dev/null && return 0
  [ -x "$DOC_DUPES" ] || return 0
  out="$(cd "$repo" 2>/dev/null && DEV_ROOT="$DEV_ROOT" "$DOC_DUPES" --quiet --workspace 2>/dev/null | awk 'NF')"
  [ -n "$out" ] || return 0
  n="$(printf '%s\n' "$out" | wc -l | tr -d ' ')"
  first="$(printf '%s\n' "$out" | head -n 3 | awk -F'\t' '{ s = s (s == "" ? "" : "; ") $1 " " $2 } END { printf "%s", s }')"
  finding INFO "$CAT" "$name" docs-redundant "$n duplicate or near-duplicate log entries: $first$([ "$n" -gt 3 ] && printf ' (+%s more)' $((n - 3))) (ai-instructions.md § Logs are checked for redundancy)"
  return 0
}

# --- init.sh / test.sh / tests in CI --------------------------------------------
# repo-standards.md § Scripts: every repo with code exposes init.sh and test.sh;
# run.sh only where there is a default action, so it is not checked. A repo with
# no code manifest is docs-only and owes nothing. A missing init.sh is INFO; a
# missing test.sh is WARN, because the gate blocks the repo's next push on it
# (no-test-sh, D108). no-tests-ci mirrors the gate's block of the same name, so a
# repo that has not been pushed since D108 still shows up here.
# PROJECT_MANIFEST_ERE and TESTS_CI_ERE live in security/patterns.sh, shared with
# the gate. Nested manifests (web/package.json) count: the root scripts must
# step into them.
check_scripts() {
  local repo="$1" name="$2" tracked="$3" missing="" sev=INFO wf found=""
  logs_exempt "$repo" >/dev/null && return 0
  printf '%s\n' "$tracked" | LC_ALL=C grep -vE '(^|/)(node_modules|vendor)/' \
    | LC_ALL=C grep -qE -- "$PROJECT_MANIFEST_ERE" || return 0
  [ -f "$repo/init.sh" ] || missing="$missing init.sh"
  [ -f "$repo/test.sh" ] || { missing="$missing test.sh"; sev=WARN; }
  [ -n "$missing" ] && \
    finding "$sev" "$CAT" "$name" no-project-scripts "missing:$missing (repo-standards.md § Scripts)"

  for wf in "$repo"/.github/workflows/*.yml "$repo"/.github/workflows/*.yaml; do
    [ -f "$wf" ] || continue
    sed 's/#.*//' "$wf" 2>/dev/null | LC_ALL=C grep -qE -- "$TESTS_CI_ERE" && { found=1; break; }
  done
  [ -n "$found" ] || \
    finding WARN "$CAT" "$name" no-tests-ci "no workflow runs ./test.sh — the gate blocks the next push (D108; repo-standards.md § Scripts)"
  return 0
}

# --- LICENSE ----------------------------------------------------------------
# repo-standards.md § Licensing: "Public repo => LICENSE in the first commit." A public repo
# with no LICENSE is all-rights-reserved by default, which is the opposite of
# what a personal repo on GitHub is for.
check_license() {
  local repo="$1" name="$2" lic vis holder declared f
  lic=""
  for f in "$repo"/LICENSE*; do [ -e "$f" ] && { lic="$f"; break; }; done
  vis="$(repo_visibility "$name")"

  if [ -z "$lic" ]; then
    case "$vis" in
      PUBLIC)  finding FAIL "$CAT" "$name" no-license "public repo with no LICENSE = all rights reserved" ;;
      PRIVATE) finding INFO "$CAT" "$name" no-license "private repo, no LICENSE (harmless)" ;;
      *)       finding WARN "$CAT" "$name" no-license "no LICENSE file (visibility unknown; try --github)" ;;
    esac
    return 0
  fi

  # A LICENSE file that is not a license. templates/node-express/base-api's
  # LICENSE is 251 bytes of captured terminal output from an interrupted CLI
  # prompt ("Looks like there's already a license file for this project.",
  # ANSI escapes, "Exiting..."), and the repo is public. Every other check here
  # treats the file's existence as satisfying the rule, so this passed silently.
  # Test: a real license names a license or asserts rights, in more than a line.
  if ! LC_ALL=C grep -qiE 'licen[sc]e|copyright|all rights reserved|permission is hereby|CC0|public domain' "$lic" 2>/dev/null \
     || [ "$(LC_ALL=C tr -cd '\033' < "$lic" 2>/dev/null | wc -c | tr -d ' ')" -gt 0 ]; then
    finding FAIL "$CAT" "$name" license-malformed \
      "$(basename "$lic") does not parse as a license (no license text, or contains terminal escapes)"
  fi

  # Copyright holder spelling.
  holder="$(LC_ALL=C grep -m1 -oE 'Copyright \(c\) [0-9]{4} .*' "$lic" 2>/dev/null | sed 's/^Copyright (c) [0-9]\{4\} //')"
  if [ -n "$holder" ] && [ "$holder" != "$CANONICAL_HOLDER" ]; then
    finding WARN "$CAT" "$name" copyright-drift "LICENSE says '$holder', canonical is '$CANONICAL_HOLDER'"
  fi

  # Manifest must agree with the LICENSE file. `npm init -y` writes "ISC";
  # a repo claiming two licenses is worse than one claiming none.
  declared=""
  if [ -f "$repo/package.json" ]; then
    declared="$(LC_ALL=C sed -n 's/.*"license"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$repo/package.json" | head -1)"
  fi
  if [ -z "$declared" ] && [ -f "$repo/pyproject.toml" ]; then
    declared="$(LC_ALL=C sed -n 's/^[[:space:]]*license[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' "$repo/pyproject.toml" | head -1)"
  fi
  if [ -n "$declared" ]; then
    if LC_ALL=C grep -qi 'MIT License' "$lic" 2>/dev/null && [ "$declared" != "MIT" ]; then
      finding WARN "$CAT" "$name" license-mismatch "LICENSE is MIT but manifest says '$declared'"
    fi
  fi
}

# --- .gitignore -------------------------------------------------------------
check_gitignore() {
  local repo="$1" name="$2" p missing="" uncommitted=""
  if [ ! -f "$repo/.gitignore" ]; then
    finding FAIL "$CAT" "$name" no-gitignore "no .gitignore at all"
    return 0
  fi
  # core.excludesFile=/dev/null: the global ignore file covers .env on this
  # machine only. A clone anywhere else, or CI, gets the repo's own rules, and
  # counting the global file as coverage is what hid go-service (2026-10-20).
  for p in $GITIGNORE_BASELINE; do
    git_ro "$repo" -c core.excludesFile=/dev/null check-ignore -q "$p" || missing="$missing $p"
  done
  uncommitted="$(_env_covered_only_uncommitted "$repo")"
  [ -n "$uncommitted" ] && \
    finding WARN "$CAT" "$name" gitignore-env-uncommitted \
      "ignored only by an uncommitted .gitignore:$uncommitted - commit .gitignore so a fresh clone has it"

  # .env is separated out of the general gaps list and raised to FAIL. The rest
  # of the baseline is hygiene - an unignored __pycache__ costs disk. An
  # unignored .env is the single most common way a credential reaches a remote,
  # and the baseline names it first. Reporting it at the same WARN level as
  # node_modules is what let seven repos sit in that state, one of which does
  # track a live .env. .env.local is the same file under the name most
  # frameworks load it by, so it is raised with it.
  local envs="" rest=""
  for p in $missing; do
    case "$p" in
      .env|.env.local) envs="$envs $p" ;;
      *) rest="$rest $p" ;;
    esac
  done
  [ -n "$envs" ] && \
    finding FAIL "$CAT" "$name" gitignore-env "not ignored:$envs - a stray commit publishes it"
  missing="$rest"

  [ -n "${missing// /}" ] && \
    finding WARN "$CAT" "$name" gitignore-gaps "not ignored:$missing"
  return 0
}

# _env_covered_only_uncommitted <repo> — the .env paths the working-tree
# .gitignore ignores but the committed one (HEAD) does not, space-separated.
# check-ignore reads the working tree, uncommitted edits included, so 24 repos
# looked covered on 2026-10-20 while what they pushed was not. HEAD's file is
# tested in a scratch repo; nothing is written to the audited repo.
_env_covered_only_uncommitted() {
  local repo="$1" st tmp p out=""
  st="$(git_ro "$repo" status --porcelain -- .gitignore)"
  [ -z "$st" ] && return 0
  tmp="$(mktemp -d)"
  git init -q "$tmp" 2>/dev/null || { rm -rf "$tmp"; return 0; }
  git_ro "$repo" show HEAD:.gitignore > "$tmp/.gitignore" || : > "$tmp/.gitignore"
  for p in .env .env.local; do
    git_ro "$repo" -c core.excludesFile=/dev/null check-ignore -q "$p" || continue
    git -C "$tmp" -c core.excludesFile=/dev/null check-ignore -q --no-index "$p" 2>/dev/null \
      || out="$out $p"
  done
  rm -rf "$tmp"
  printf '%s' "$out"
}

# _files <tracked> <ERE> — the tracked paths matching ERE, one per line.
_files() { printf '%s\n' "$1" | LC_ALL=C grep -E -- "$2"; }

# _list <newline-separated paths> — "a, b, c (+N more)" for a finding message.
_list() {
  printf '%s\n' "$1" | awk 'NF { n++; if (n <= 5) s = s (n > 1 ? ", " : "") $0 }
    END { if (n > 5) s = s " (+" (n - 5) " more)"; printf "%s", s }'
}

# --- security CI ------------------------------------------------------------
# CLAUDE.md hard rule: "Every repo's CI includes gitleaks via the reusable
# workflow." The reusable workflow is now security-reusable.yml: gitleaks over
# full history plus the gate itself over what was pushed, the backstop for
# commits that never passed through this machine's gate (web edits, --no-verify,
# another machine). A workflow that calls only gitleaks-reusable.yml is
# secrets-only and does not satisfy it.
check_security_ci() {
  local repo="$1" name="$2" tracked="$3" wf f found=""
  wf="$(_files "$tracked" '^\.github/workflows/[^/]+\.ya?ml$')"
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    LC_ALL=C grep -qE -- "$SECURITY_CI_ERE" "$repo/$f" 2>/dev/null && { found="$f"; break; }
  done <<EOF
$wf
EOF
  [ -n "$found" ] && return 0
  if [ -z "$wf" ]; then
    finding FAIL "$CAT" "$name" no-security-ci "no .github/workflows - add a job calling security-reusable.yml"
  else
    finding FAIL "$CAT" "$name" no-security-ci "no workflow calls security-reusable.yml (gitleaks + gate)"
  fi
}

# --- exact version pins -----------------------------------------------------
# CLAUDE.md hard rule: "Exact version pins — no ^ or ~." A range means the next
# `npm install` on another machine can pull code nobody reviewed. Counts and
# file names only; the specs themselves are not secret but the report stays
# short.
#
# peerDependencies are NOT checked: a peer spec declares which host versions a
# package is compatible with - it installs nothing - and an exact peer pin
# breaks every consumer on the next patch release.
check_pins() {
  local repo="$1" name="$2" tracked="$3" f n total=0 files="" out
  # package.json. Without jq nothing can be parsed, and a silent pass would
  # look exactly like a clean repo.
  if ! command -v jq >/dev/null 2>&1 && _files "$tracked" '(^|/)package\.json$' >/dev/null; then
    finding WARN "$CAT" "$name" unpinned-deps-skipped "jq not installed; package.json pins not checked"
  fi
  while IFS= read -r f; do
    [ -n "$f" ] && [ -f "$repo/$f" ] || continue
    # Matched inside jq, as the gate does, so both read package.json the same way.
    n="$(jq -r --arg re "$NPM_RANGE_ERE" '[(.dependencies, .devDependencies, .optionalDependencies) // {} | to_entries[] | .value
           | select(type == "string")
           | select(test("^(workspace:|file:|link:|git\\+|git:|github:|https?:)") | not)
           | sub("^npm:(@[^/]+/)?[^@]+@"; "")
           | select(test($re))] | length' "$repo/$f" 2>/dev/null)" || true
    n="${n:-0}"
    [ "$n" -gt 0 ] 2>/dev/null && { total=$((total + n)); files="$files$f"$'\n'; }
  done <<EOF
$(_files "$tracked" '(^|/)package\.json$' | LC_ALL=C grep -vE '(^|/)node_modules/')
EOF
  # requirements*.txt, and requirements/*.txt. Options (-r, -e, -c, --hash...)
  # and direct references (name @ url) are not version specs.
  while IFS= read -r f; do
    [ -n "$f" ] && [ -f "$repo/$f" ] || continue
    n="$(sed -e 's/#.*//' -e 's/[[:space:]]*$//' "$repo/$f" \
         | LC_ALL=C grep -vE '^[[:space:]]*($|-)|[[:space:]]@[[:space:]]|://' \
         | LC_ALL=C grep -cvE '==')" || true
    n="${n:-0}"
    [ "$n" -gt 0 ] 2>/dev/null && { total=$((total + n)); files="$files$f"$'\n'; }
  done <<EOF
$(_files "$tracked" '(^|/)requirements[^/]*\.txt$|(^|/)requirements/[^/]+\.txt$')
EOF
  # pyproject.toml, via tomllib: a TOML parser, because the same dependency can
  # be spelled five ways and a regex over the text gets at least one wrong.
  local py
  py="$(_files "$tracked" '(^|/)pyproject\.toml$')"
  if [ -n "$py" ]; then
    if ! python3 -c 'import tomllib' 2>/dev/null; then
      finding WARN "$CAT" "$name" unpinned-deps-skipped "python3 has no tomllib (needs 3.11+); pyproject.toml pins not checked"
    else
      out="$(cd "$repo" && printf '%s\n' "$py" | python3 -c '
import re, sys, tomllib
EXACT = re.compile(r"^(==)?\s*[0-9][0-9A-Za-z.+!-]*$")
def pep508_ok(s):
    return "==" in s or " @ " in s
def poetry_ok(v):
    if isinstance(v, str):
        return bool(EXACT.match(v.strip()))
    if isinstance(v, dict):
        if any(k in v for k in ("path", "git", "url")):
            return True
        return poetry_ok(v.get("version", ""))
    if isinstance(v, list):
        return all(poetry_ok(x) for x in v)
    return False
for path in sys.stdin.read().split():
    try:
        with open(path, "rb") as fh:
            d = tomllib.load(fh)
    except Exception:
        continue
    bad = 0
    proj = d.get("project", {})
    specs = list(proj.get("dependencies", []))
    for group in proj.get("optional-dependencies", {}).values():
        specs += group
    for group in d.get("dependency-groups", {}).values():
        specs += [s for s in group if isinstance(s, str)]
    bad += sum(1 for s in specs if isinstance(s, str) and not pep508_ok(s))
    poetry = d.get("tool", {}).get("poetry", {})
    tables = [poetry.get("dependencies", {}), poetry.get("dev-dependencies", {})]
    tables += [g.get("dependencies", {}) for g in poetry.get("group", {}).values()]
    for t in tables:
        bad += sum(1 for k, v in t.items() if k != "python" and not poetry_ok(v))
    if bad:
        print(f"{bad}\t{path}")
' 2>/dev/null)"
      while IFS="$(printf '\t')" read -r n f; do
        [ -n "$f" ] || continue
        total=$((total + n)); files="$files$f"$'\n'
      done <<EOF
$out
EOF
    fi
  fi
  [ "$total" -gt 0 ] && \
    finding FAIL "$CAT" "$name" unpinned-deps "$total dependency spec(s) not pinned to an exact version in: $(_list "$files")"
  return 0
}

# --- one package manager per project ----------------------------------------
# repo-standards.md § Dependencies: one package manager per project. Two
# lockfiles from the same ecosystem in one directory means two managers resolve
# the same manifest differently, and CI installs whichever it finds first.
check_lockfiles() {
  local repo="$1" name="$2" tracked="$3" group lf dirs=""
  for group in "$JS_LOCKFILES" "$PY_LOCKFILES"; do
    dirs="$dirs$(
      for lf in $group; do
        _files "$tracked" "(^|/)${lf//./\\.}\$" | sed -E 's#(^|/)[^/]+$##; s#^$#.#'
      done | LC_ALL=C sort | uniq -d
    )"$'\n'
  done
  dirs="$(printf '%s' "$dirs" | LC_ALL=C grep -v '^$')" || true
  [ -n "$dirs" ] && \
    finding FAIL "$CAT" "$name" multiple-lockfiles "lockfiles from two package managers in: $(_list "$dirs")"
  return 0
}

# --- media and weights --------------------------------------------------------
# CLAUDE.md hard rule: "No media or large binaries in git (video, audio,
# weights, big datasets) — not even private." Video, audio and model weights
# FAIL at any size; images only above IMAGE_MAX_BYTES, because icons and
# screenshots belong in a repo.
check_media() {
  local repo="$1" name="$2" tracked="$3" hits f sz big=""
  hits="$(printf '%s\n' "$tracked" | LC_ALL=C grep -iE -- "$MEDIA_EXT_ERE")" || true
  while IFS= read -r f; do
    [ -n "$f" ] && [ -f "$repo/$f" ] || continue
    sz="$(wc -c < "$repo/$f" 2>/dev/null | tr -d ' ')"
    [ "${sz:-0}" -gt "$IMAGE_MAX_BYTES" ] && big="$big$f"$'\n'
  done <<EOF
$(printf '%s\n' "$tracked" | LC_ALL=C grep -iE -- "$IMAGE_EXT_ERE")
EOF
  hits="$(printf '%s\n%s' "$hits" "$big" | LC_ALL=C grep -v '^$')" || true
  [ -n "$hits" ] && \
    finding FAIL "$CAT" "$name" tracked-media "media, weights or images over $((IMAGE_MAX_BYTES / 1048576)) MB tracked: $(_list "$hits")"
  return 0
}

# --- personal data -------------------------------------------------------------
# CLAUDE.md hard rule: "Personal data never goes into git, not even a private
# repo" (D74). FAIL for locked originals and the Notes / Messages stores; WARN
# for databases and exports outside test fixtures, which are often personal but
# can be legitimate (an app's schema DB, public statistics). One finding per repo.
check_data() {
  local repo="$1" name="$2" tracked="$3" strong weak
  strong="$(printf '%s\n' "$tracked" | LC_ALL=C grep -E -- "$DATA_ORIGINALS_ERE")" || true
  weak="$(printf '%s\n' "$tracked" | LC_ALL=C grep -iE -- "$DATA_EXT_ERE" \
          | LC_ALL=C grep -vE -- "$DATA_EXEMPT_ERE" | LC_ALL=C grep -vE -- "$DATA_ORIGINALS_ERE")" || true
  if [ -n "$strong" ]; then
    finding FAIL "$CAT" "$name" tracked-data "personal data tracked (originals or a Notes/Messages store): $(_list "$strong")${weak:+; also databases or exports: $(_list "$weak")}"
  elif [ -n "$weak" ]; then
    finding WARN "$CAT" "$name" tracked-data "databases or exports tracked; personal data belongs outside git (D74): $(_list "$weak")"
  fi
  return 0
}

# --- Actions pinned by SHA ----------------------------------------------------
# supply-chain.md: a tag is a mutable pointer; whoever controls the action's repo
# can move it to new code that then runs with this repo's token. Own reusable
# workflows (OWN_GITHUB_OWNER/...) are exempt: they are this policy's own code,
# and security-reusable.yml is called @main on purpose so a rule change reaches
# every repo at once.
check_actions() {
  local repo="$1" name="$2" tracked="$3" f n total=0 files=""
  while IFS= read -r f; do
    [ -n "$f" ] && [ -f "$repo/$f" ] || continue
    n="$(LC_ALL=C grep -E '^[[:space:]-]*uses:' "$repo/$f" \
         | sed -E 's/^[[:space:]-]*uses:[[:space:]]*//; s/[[:space:]]+#.*$//; s/^["'"'"']//; s/["'"'"'][[:space:]]*$//; s/[[:space:]]*$//' \
         | LC_ALL=C grep -vE -- "$ACTION_PINNED_ERE" \
         | LC_ALL=C grep -cvE "^${OWN_GITHUB_OWNER}/")" || true
    n="${n:-0}"
    [ "$n" -gt 0 ] 2>/dev/null && { total=$((total + n)); files="$files$f"$'\n'; }
  done <<EOF
$(_files "$tracked" '^\.github/workflows/[^/]+\.ya?ml$|(^|/)action\.ya?ml$')
EOF
  [ "$total" -gt 0 ] && \
    finding FAIL "$CAT" "$name" unpinned-action "$total action reference(s) not pinned to a commit SHA in: $(_list "$files")"
  return 0
}

# --- workflows that actionlint rejects ------------------------------------------
# D79: a workflow can exist (no-security-ci passes) and still never run green — a
# job without runs-on, an undefined expression, an action whose runtime GitHub
# has retired. WARN, not FAIL: the gate already blocks new errors; this is the
# debt. Reads the tracked file as committed (git show HEAD:), not the work tree.
check_workflow_lint() {
  local repo="$1" name="$2" tracked="$3" f n total=0 files=""
  command -v actionlint >/dev/null 2>&1 || return 0
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    # shellcheck disable=SC2086 # ACTIONLINT_ARGS is a list of flags
    n="$(git_ro "$repo" show "HEAD:$f" 2>/dev/null \
         | (cd "$repo" && actionlint $ACTIONLINT_ARGS -stdin-filename "$f" - 2>/dev/null) \
         | LC_ALL=C grep -c ':[0-9]*:[0-9]*: ')" || true
    n="${n:-0}"
    [ "$n" -gt 0 ] 2>/dev/null && { total=$((total + n)); files="$files$f"$'\n'; }
  done <<EOF
$(_files "$tracked" "$WORKFLOW_FILE_ERE")
EOF
  [ "$total" -gt 0 ] && \
    finding WARN "$CAT" "$name" workflow-lint "$total actionlint error(s) in: $(_list "$files") — run actionlint in the repo for details"
  return 0
}
