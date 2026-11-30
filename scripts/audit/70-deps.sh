#!/usr/bin/env bash
#
# 70-deps.sh — do our repos ship dependencies with known vulnerabilities? (D87)
#
# Runs osv-scanner on every TRACKED lockfile of our own repos, against the
# offline vulnerability database, and reports counts by severity. Dependabot
# covers the same ground on GitHub (secure-development.md §7), but only for
# pushed repos with alerts switched on; this covers every clone on disk, on the
# day the audit runs, without asking GitHub.
#
# PRIVACY, AND WHY --offline IS NOT OPTIONAL:
# Without it osv-scanner sends every package name and version to osv.dev, which
# for a private repo is a description of unpublished code sent to an outside
# service (ai-and-external-services.md, ~/CLAUDE.md § Security). --offline
# matches against a local copy of the database instead. The copy is fetched
# with `dev-audit.sh --only deps --osv-download`, which downloads one zip per
# ecosystem and sends nothing about the repos. Without the copy, a repo is
# reported `deps-skipped`, never as clean.
#
# Findings carry counts and the number of lockfiles, never package names: the
# report stays short and the same rule as every other module holds (nothing
# from inside a repo is quoted).
#
# Severity: critical/high FAIL on a public repo (published, and probably
# deployed), WARN otherwise; medium and below are INFO.

# shellcheck source-path=SCRIPTDIR/../../security
# shellcheck source=lib/logs.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/security/lib/logs.sh"

# Lockfiles and pinned manifests osv-scanner reads by name. requirements*.txt
# counts: with exact pins (a hard rule) it is the Python lockfile for most repos.
DEPS_LOCKFILE_ERE='(^|/)(package-lock\.json|npm-shrinkwrap\.json|yarn\.lock|pnpm-lock\.yaml|bun\.lock|poetry\.lock|uv\.lock|Pipfile\.lock|pdm\.lock|requirements[^/]*\.txt|go\.mod|Cargo\.lock|Gemfile\.lock|composer\.lock|pubspec\.lock|mix\.lock)$'

# Per-repo bound. osv-scanner against a local DB takes a second or two; a hang
# is reported as deps-timeout rather than waited out.
DEPS_TIMEOUT="${DEPS_TIMEOUT:-120}"

audit_deps() {
  # Category for every finding below. Declared here, not at file scope:
  # dev-audit.sh sources all modules before running any (see 40-disk.sh).
  local CAT=deps
  hdr "Dependency vulnerabilities (osv-scanner, offline)"
  local repo name lfs lf r out rc counts crit high med low n_lf vis sev mode

  if [ "${DEV_AUDIT_NO_OSV:-0}" = "1" ]; then
    note "osv-scanner pass disabled (DEV_AUDIT_NO_OSV=1)"
    return 0
  fi
  if ! command -v osv-scanner >/dev/null 2>&1; then
    finding WARN "$CAT" - deps-skipped "osv-scanner not installed: dependency vulnerabilities were NOT checked (brew install osv-scanner)"
    return 0
  fi
  if ! command -v jq >/dev/null 2>&1; then
    finding WARN "$CAT" - deps-skipped "jq not installed: osv-scanner output could not be read, so nothing was checked"
    return 0
  fi

  # Pass 1: every in-scope repo's tracked lockfiles, as "repo<TAB>abs path".
  local plan; plan="$(mktemp)"; out="$(mktemp)"
  while IFS= read -r repo; do
    name="$(repo_name "$repo")"
    is_skipped "$name" >/dev/null && continue
    vet_exempt "$repo" "$name" >/dev/null && continue
    lfs="$(git_ro "$repo" -c core.quotepath=off ls-files \
            | LC_ALL=C grep -E -- "$DEPS_LOCKFILE_ERE" \
            | LC_ALL=C grep -vE '(^|/)(node_modules|vendor|tests?/fixtures)/')" || true
    while IFS= read -r lf; do
      [ -n "$lf" ] && [ -f "$repo/$lf" ] && printf '%s\t%s\n' "$repo" "$repo/$lf" >> "$plan"
    done <<EOF
$lfs
EOF
  done < <(list_repos)

  # --osv-download (DEV_AUDIT_OSV_DOWNLOAD=1): ONE call over every lockfile
  # fetches the per-ecosystem databases. It downloads one zip per ecosystem and
  # sends nothing about the repos. Every per-repo scan below is --offline.
  if [ "${DEV_AUDIT_OSV_DOWNLOAD:-0}" = "1" ] && [ -s "$plan" ]; then
    set --
    while IFS="$(printf '\t')" read -r repo lf; do set -- "$@" -L "$lf"; done < "$plan"
    note "downloading osv-scanner offline databases for $(( $# / 2 )) lockfile(s)"
    with_timeout "${DEPS_DOWNLOAD_TIMEOUT:-1800}" osv-scanner scan source \
      --offline-vulnerabilities --download-offline-databases --format json "$@" >/dev/null 2>&1
    rc=$?
    case "$rc" in 0|1|128) ;; *) finding WARN "$CAT" - deps-download-failed "osv-scanner database download exited $rc; scans below use whatever is cached" ;; esac
  fi
  mode="--offline"

  # Pass 2: ONE offline scan over every lockfile. Loading the local database
  # costs seconds per call, so per-repo calls took ~7 minutes on 130 repos; one
  # call takes seconds. Results map back to repos by lockfile path
  # (.results[].source.path). If the batch fails (one ecosystem's database
  # missing) or any path does not map back, fall back to one call per repo, so
  # a mapping slip can never turn into "no vulnerabilities".
  local batch batch_ok=0
  batch="$(mktemp)"
  set --
  while IFS="$(printf '\t')" read -r r lf; do set -- "$@" -L "$lf"; done < "$plan"
  if [ $# -gt 0 ]; then
    # shellcheck disable=SC2086
    with_timeout "${DEPS_BATCH_TIMEOUT:-900}" osv-scanner scan source $mode --format json "$@" > "$out" 2>/dev/null
    rc=$?
    if { [ "$rc" = 0 ] || [ "$rc" = 1 ]; } \
       && jq -r '.results[]? | .source.path as $p | .packages[]?.groups[]?
                 | [$p, ((.max_severity // "") | tonumber? // -1)] | @tsv' "$out" > "$batch" 2>/dev/null; then
      # Every reported path must be one we passed in.
      if LC_ALL=C awk -F'\t' 'NR == FNR { known[$2] = 1; next } !($1 in known) { bad = 1 } END { exit bad }' "$plan" "$batch" \
         && { [ "$rc" = 0 ] || [ -s "$batch" ]; }; then
        batch_ok=1
      fi
    fi
  fi

  # Pass 3: findings per repo, from the batch or from a per-repo scan.
  while IFS= read -r repo; do
    [ -n "$repo" ] || continue
    name="$(repo_name "$repo")"
    n_lf="$(LC_ALL=C awk -F'\t' -v r="$repo" '$1 == r { n++ } END { print n + 0 }' "$plan")"
    [ "$n_lf" -gt 0 ] || continue

    if [ "$batch_ok" = 1 ]; then
      counts="$(LC_ALL=C awk -F'\t' -v r="$repo" '
        NR == FNR { if ($1 == r) mine[$2] = 1; next }
        ($1 in mine) { s = $2 + 0
          if (s >= 9) c++; else if (s >= 7) h++; else if (s >= 4) m++; else l++ }
        END { printf "%d\t%d\t%d\t%d", c, h, m, l }' "$plan" "$batch")"
    else
      set --
      while IFS="$(printf '\t')" read -r r lf; do
        [ "$r" = "$repo" ] && set -- "$@" -L "$lf"
      done < "$plan"

      # $mode is --offline, one fixed flag, deliberately unquoted.
      # shellcheck disable=SC2086
      with_timeout "$DEPS_TIMEOUT" osv-scanner scan source $mode --format json "$@" > "$out" 2>/dev/null
      rc=$?
      case "$rc" in
        0|1) ;;                     # 0 clean, 1 vulnerabilities found
        128) continue ;;            # no package in any lockfile
        142) finding WARN "$CAT" "$name" deps-timeout "osv-scanner exceeded ${DEPS_TIMEOUT}s - dependencies were NOT checked"; continue ;;
        *)   finding WARN "$CAT" "$name" deps-skipped "osv-scanner exit $rc (offline DB missing? run: dev-audit.sh --only deps --osv-download) - dependencies were NOT checked"; continue ;;
      esac
      [ "$rc" = 0 ] && continue

      # One row per vulnerability group (aliases merged); max_severity is a CVSS
      # score as a string, empty when unscored.
      counts="$(jq -r '[.results[]?.packages[]?.groups[]? | ((.max_severity // "") | tonumber? // -1)]
        | [ (map(select(. >= 9)) | length),
            (map(select(. >= 7 and . < 9)) | length),
            (map(select(. >= 4 and . < 7)) | length),
            (map(select(. < 4)) | length) ] | @tsv' "$out" 2>/dev/null)" || counts=""
      if [ -z "$counts" ]; then
        finding WARN "$CAT" "$name" deps-skipped "osv-scanner output did not parse - dependencies were NOT checked"
        continue
      fi
    fi
    crit="$(printf '%s' "$counts" | cut -f1)"; high="$(printf '%s' "$counts" | cut -f2)"
    med="$(printf '%s' "$counts" | cut -f3)";  low="$(printf '%s' "$counts" | cut -f4)"

    if [ $((crit + high)) -gt 0 ]; then
      vis="$(repo_visibility "$name")"
      if [ "$vis" = PUBLIC ]; then sev=FAIL; else sev=WARN; fi
    elif [ $((med + low)) -gt 0 ]; then
      sev=INFO
    else
      continue
    fi
    finding "$sev" "$CAT" "$name" vulnerable-deps \
      "$crit critical, $high high, $med medium, $low low/unscored across $n_lf lockfile(s) (details, still offline: osv-scanner scan source --offline -L <lockfile>)"
  done <<EOF
$(cut -f1 "$plan" | uniq)
EOF
  rm -f "$out" "$plan" "$batch"
  set --
  return 0
}
