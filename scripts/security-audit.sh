#!/bin/bash
#
# security-audit.sh — the weekly full security & privacy audit.
#
# Runs every Sunday 10:00 from launchd (macos/com.pieterdejong.securityaudit.plist),
# or by hand. One report per run, counts in a macOS notification, exit 1 on any
# FAIL. The report opens with what changed since the previous full report in
# the same directory (new / resolved / unchanged findings), so a week with the
# same ten FAILs reads as "0 new", not as ten alarms. Documented in
# docs/maintenance.md; the rules it checks are in docs/policy/security-and-privacy.md.
#
#   1. gate       the commit/push gate is installed and intact (gate.sh status)
#   2. dotaudit   every local repo: secrets, personal data, policy, git hygiene
#                 (+ full history on the first run of each month)
#   3. github     every owned repo has secret scanning, push protection, alerts
#   4. uncloned   repos on GitHub with no local clone: mirrored to a local cache
#                 and scanned (gitleaks over full history + private values)
#   5. bypasses   uses of SECURITY_GATE_BYPASS in the last 7 days
#   6. loose      credential-shaped files outside any repo, or untracked and
#                 unignored inside one (one `git add -A` from publication)
#   7. account    SSH keys on the GitHub account, token scopes
#   8. templates  dependency drift in the curated templates (template-versions.py
#                 --summary; check only, never --apply)
#   9. models     newer local models on ollama.com that could replace one in the
#                 llm lineup (model-versions.py --summary; check only, never pulls),
#                 then new open-weight releases on Hugging Face from the labs in
#                 config/llm/hf-watch (hf-models.sh --summary; D90).
#                 Runs under --quick too: a page per role and per org, ~10 seconds
#  10. latest     the newest weekly latest-stable test run of the projects
#                 (latest-deps.py --summary: reads the Saturday report, runs nothing)
#  11. ci         CI status of every own repo; 12. code scanning on the public ones
#  13. dirs       look-alike directory names under ~/dev (bin/dir-dupes --summary
#                 --out audit-reports/dir-dupes; info only, it never acts).
#                 bin/maintenance shows the newest report (DUPLICATES)
#
# The GitHub sections (3, 4, 7, 11, 12) run once a calendar month, in the month's first run (D121).
# The other weeks repeat their findings from the last report, marked with the date they were
# checked, so an open finding stays listed. In section 4 a repo is scanned again only when its
# refs, the rules or gitleaks changed since a clean scan, or that scan is over 90 days old.
#
# Usage: security-audit.sh [--quick] [--github] [--templates] [--history] [--no-notify] [--out DIR]
#   --quick      skip steps 2, 4 and 8 (the slow ones)
#   --github     run the GitHub sections now, even if they ran this month
#   --templates  run step 8 even under --quick
#   --history    force dotaudit's full-history scan
#   --no-notify  no macOS notification
#
# READ-ONLY toward every repo. Writes only its reports and dashboard.html
# (~/dev/audit-reports/, never inside a git repo) and the mirror cache
# (~/.cache/security-audit/).

set -u
# Appended, not prepended: launchd already supplies a PATH (see the plist), and
# a caller's PATH — including a test's stub gh — must win.
export PATH="$PATH:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DOTFILES_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
# shellcheck source-path=SCRIPTDIR
# shellcheck source=../security/patterns.sh
. "$DOTFILES_DIR/security/patterns.sh"
# shellcheck source-path=SCRIPTDIR
# shellcheck source=../security/lib/visibility.sh
. "$DOTFILES_DIR/security/lib/visibility.sh"
# shellcheck source-path=SCRIPTDIR
# shellcheck source=../security/lib/loose-files.sh
. "$DOTFILES_DIR/security/lib/loose-files.sh"
# shellcheck source-path=SCRIPTDIR
# shellcheck source=../security/lib/gitleaks-ack.sh
. "$DOTFILES_DIR/security/lib/gitleaks-ack.sh"

DEV_ROOT="${DEV_ROOT:-$HOME/dev}"
OUT_DIR="$DEV_ROOT/audit-reports"
CACHE_DIR="${AUDIT_CACHE_DIR:-$HOME/.cache/security-audit}"
LOG_DIR="${AUDIT_LOG_DIR:-$HOME/Library/Logs/security-audit}"
OWNER=pieteradejong
MIRROR_MAX_MB=1000
SKIPLIST_FILE="${SKIPLIST_FILE:-$DOTFILES_DIR/private/audit/skiplist.conf}"
GITLEAKS_ACK_FILE="${GITLEAKS_ACK_FILE:-$DOTFILES_DIR/private/audit/gitleaks-ack.tsv}"
PERSONAL_PATTERNS_FILE="$DOTFILES_DIR/private/security/personal-patterns.conf"
BYPASS_LOG="${SECURITY_GATE_BYPASS_LOG:-$HOME/.local/state/security-gate/bypass.log}"
QUICK=0; FORCE_HISTORY=0; NOTIFY=1; TEMPLATES=0; FORCE_GITHUB=0
TEMPLATE_VERSIONS="${TEMPLATE_VERSIONS:-$SCRIPT_DIR/template-versions.py}"
MODEL_VERSIONS="${MODEL_VERSIONS:-$SCRIPT_DIR/model-versions.py}"
HF_MODELS="${HF_MODELS:-$SCRIPT_DIR/hf-models.sh}"
LATEST_DEPS="${LATEST_DEPS:-$SCRIPT_DIR/latest-deps.py}"
CI_STATUS="${CI_STATUS:-$SCRIPT_DIR/ci-status.py}"
DIR_DUPES="${DIR_DUPES:-$DOTFILES_DIR/bin/dir-dupes}"

while [ $# -gt 0 ]; do
  case "$1" in
    --quick)     QUICK=1; shift ;;
    --history)   FORCE_HISTORY=1; shift ;;
    --templates) TEMPLATES=1; shift ;;
    --github)    FORCE_GITHUB=1; shift ;;
    --no-notify) NOTIFY=0; shift ;;
    --out)       OUT_DIR="${2:-}"; shift 2 ;;
    -h|--help)   sed -n '3,/^$/p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done

STAMP="$(date +%Y-%m-%d)"
mkdir -p "$OUT_DIR" "$LOG_DIR" 2>/dev/null || { echo "cannot create $OUT_DIR" >&2; exit 2; }
if git --no-optional-locks -C "$OUT_DIR" rev-parse --git-dir >/dev/null 2>&1; then
  echo "refusing to write the report into a git repo: $OUT_DIR" >&2
  exit 3
fi
REPORT="$OUT_DIR/security-audit-$STAMP.md"
BODY="$(mktemp)"; WORK="$(mktemp -d)"
trap 'rm -rf "$BODY" "$WORK"' EXIT

N_FAIL=0; N_WARN=0; N_INFO=0
section() { printf '\n## %s\n\n' "$1" >> "$BODY"; }
fail_() { N_FAIL=$((N_FAIL + 1)); printf -- '- **FAIL** %s\n' "$*" >> "$BODY"; }
warn_() { N_WARN=$((N_WARN + 1)); printf -- '- **WARN** %s\n' "$*" >> "$BODY"; }
info_() { N_INFO=$((N_INFO + 1)); printf -- '- %s\n' "$*" >> "$BODY"; }
num() { printf '%s' "$1" | tr -dc '0-9' | head -c 12; }
skip_names() { [ -f "$SKIPLIST_FILE" ] && grep -E '^skip:' "$SKIPLIST_FILE" | cut -d: -f2; }

# The newest full report: the baseline for "Since last run", and where a GitHub section that
# already ran this month is repeated from (D121).
PREV=""
while IFS= read -r f; do
  [ "$f" = "$REPORT" ] && continue
  if ! head -5 "$f" | grep -q '(--quick)'; then PREV="$f"; break; fi
done < <(find "$OUT_DIR" -maxdepth 1 -name 'security-audit-*.md' 2>/dev/null | sort -r)
GH_DUE=1; GH_DATE=""
if [ -n "$PREV" ]; then
  GH_DATE="$(sed -n 's/^- last checked \([0-9-]*\) — GitHub sections.*/\1/p' "$PREV" | head -1)"
  [ -n "$GH_DATE" ] || GH_DATE="$(basename "$PREV" .md | sed 's/^security-audit-//')"
  [ "$FORCE_GITHUB" = 0 ] && [ "${GH_DATE%-*}" = "${STAMP%-*}" ] && grep -q '^## 3\. ' "$PREV" && grep -q '^## 12\. ' "$PREV" && GH_DUE=0
  # A check that could not run is not a check: try again now instead of repeating the failure.
  grep -qE 'settings sweep could not run|gh and gitleaks are both required|could not mirror|could not list the GitHub repos|printed nothing' "$PREV" && GH_DUE=1
fi
carry() { # <section number>: its lines from $PREV, counted again
  local l
  while IFS= read -r l; do
    case "$l" in
      "- last checked "*) ;;
      "- **FAIL** "*) fail_ "${l#"- **FAIL** "}" ;;
      "- **WARN** "*) warn_ "${l#"- **WARN** "}" ;;
      "- "*) info_ "${l#- }" ;;
      *) printf '%s\n' "$l" >> "$BODY" ;;
    esac
  done < <(awk -v n="$1." '/^## / { on = ($2 == n); next } on && NF' "$PREV")
  info_ "last checked $GH_DATE — GitHub sections run once a month; security-audit.sh --github runs them now"
}

# --- 1. gate -----------------------------------------------------------------------
section "1. Commit/push gate"
if "$DOTFILES_DIR/security/gate.sh" status > "$WORK/gate" 2>&1; then
  info_ "gate installed and intact"
else
  fail_ "gate status reports problems — every commit on this machine may be unprotected:"
  grep FAIL "$WORK/gate" | sed -E 's/\x1b\[[0-9;]*m//g; s/^[[:space:]]*/  - /' >> "$BODY"
fi

# --- 2. dotaudit ---------------------------------------------------------------------
section "2. Local repos (dotaudit)"
if [ "$QUICK" = 1 ]; then
  info_ "skipped (--quick)"
elif [ ! -f "$SKIPLIST_FILE" ]; then
  fail_ "private skip list missing ($SKIPLIST_FILE) — dotaudit refuses to run without it"
else
  hist=""
  if [ "$FORCE_HISTORY" = 1 ] || [ "$(date +%d | sed 's/^0//')" -le 7 ]; then hist="--history"; fi
  # shellcheck disable=SC2086
  GITLEAKS_TIMEOUT=600 GITLEAKS_MAX_GIT_MB=2000 \
    "$SCRIPT_DIR/dev-audit.sh" --github --quiet --out "$OUT_DIR" $hist > "$WORK/dotaudit" 2>&1
  rc=$?
  tsv="$OUT_DIR/findings-$STAMP.tsv"
  f="$(num "$(grep -c '^FAIL' "$tsv" 2>/dev/null)")"; w="$(num "$(grep -c '^WARN' "$tsv" 2>/dev/null)")"
  case "$rc" in
    0|1)
      info_ "scope: $([ -n "$hist" ] && echo 'HEAD + full history' || echo 'HEAD')"
      if [ "${f:-0}" -gt 0 ]; then fail_ "dotaudit: ${f} FAIL, ${w:-0} WARN — see $OUT_DIR/audit-$STAMP.md"
      elif [ "${w:-0}" -gt 0 ]; then warn_ "dotaudit: ${w} WARN — see $OUT_DIR/audit-$STAMP.md"
      else info_ "dotaudit: clean"; fi
      if [ "${f:-0}" -gt 0 ]; then
        cut -f4 "$tsv" | paste -d'\t' <(cut -f1 "$tsv") - | awk -F'\t' '$1 == "FAIL" { c[$2]++ } END { for (k in c) printf "  - %s x%d\n", k, c[k] }' | sort >> "$BODY"
      fi ;;
    *) fail_ "dotaudit did not complete (exit $rc): $(head -c 300 "$WORK/dotaudit" | tr '\n' ' ')" ;;
  esac
fi

# --- 3. github settings ----------------------------------------------------------------
section "3. GitHub repo settings"
if [ "$GH_DUE" = 0 ]; then carry 3; else
"$SCRIPT_DIR/github-security-sweep.sh" --check --quiet --out "$OUT_DIR" > "$WORK/sweep" 2>&1
rc=$?
sweep_tsv="$OUT_DIR/github-security-$STAMP.tsv"
case "$rc" in
  0) info_ "every owned repo has the baseline settings ($(tail -2 "$WORK/sweep" | head -1))" ;;
  1) fail_ "$(num "$(grep -c 'would change' "$sweep_tsv" 2>/dev/null)") repo(s) missing an enforced GitHub setting — run: github-security-sweep.sh --apply"
     # action and result are the sweep TSV's last two columns (D106 added columns before them).
     awk -F'\t' '$NF == "would change" { printf "  - %s (%s): %s\n", $1, $2, $(NF-1) }' "$sweep_tsv" >> "$BODY" ;;
  *) fail_ "settings sweep could not run (exit $rc): $(head -c 300 "$WORK/sweep" | tr '\n' ' ')" ;;
esac
fi

# --- 4. uncloned repos --------------------------------------------------------------------
section "4. GitHub repos with no local clone"
if [ "$QUICK" = 1 ]; then
  info_ "skipped (--quick)"
elif [ "$GH_DUE" = 0 ]; then
  carry 4
elif ! command -v gh >/dev/null 2>&1 || ! command -v gitleaks >/dev/null 2>&1; then
  fail_ "gh and gitleaks are both required for this step"
else
  find "$DEV_ROOT" -maxdepth 5 \( -name node_modules -o -name .venv -o -name venv \) -prune -o -name .git -type d -print 2>/dev/null \
    | sed 's#/\.git$##' | while IFS= read -r r; do
        git --no-optional-locks -C "$r" config --get-regexp '^remote\..*\.url$' 2>/dev/null | awk '{print $2}'
      done | while IFS= read -r u; do gh_slug_from_url "$u" && echo; done | LC_ALL=C sort -u > "$WORK/local-slugs"
  gh repo list "$OWNER" --limit 1000 --json name,nameWithOwner,visibility,isFork,diskUsage \
    --jq '.[] | select(.isFork | not) | [.name, .nameWithOwner, .visibility, .diskUsage] | @tsv' > "$WORK/remote" 2>/dev/null \
    || fail_ "could not list the GitHub repos — uncloned ones NOT scanned"
  skips=" $(skip_names | tr '\n' ' ') "
  mkdir -p "$CACHE_DIR/mirrors" && chmod 700 "$CACHE_DIR"
  [ -f "$PERSONAL_PATTERNS_FILE" ] && grep -vE '^[[:space:]]*(#|$)' "$PERSONAL_PATTERNS_FILE" > "$WORK/pp"
  scanned=0; n_uncloned=0; n_same=0; mkdir -p "$CACHE_DIR/clean"
  # Everything but the repo that decides a scan's result.
  rules="$({ gitleaks version; cat "$DOTFILES_DIR/security/gitleaks.toml" "$WORK/pp" "$SCRIPT_DIR/security-audit.sh"; } 2>/dev/null | git hash-object --stdin)"
  while IFS="$(printf '\t')" read -r name slug vis kb; do
    grep -qxF "$slug" "$WORK/local-slugs" && continue
    case "$skips" in *" $name "*) continue ;; esac
    n_uncloned=$((n_uncloned + 1))
    if [ "$(( ${kb:-0} / 1024 ))" -gt "$MIRROR_MAX_MB" ]; then
      warn_ "$slug ($vis) is $(( kb / 1024 )) MB, over the ${MIRROR_MAX_MB} MB mirror cap — NOT scanned"; continue
    fi
    m="$CACHE_DIR/mirrors/$name.git"; fresh=1; clean=1; seen="$CACHE_DIR/clean/$name"
    if [ -d "$m" ]; then
      git -C "$m" remote update --prune >/dev/null 2>&1 || { fresh=0; warn_ "$slug: mirror update failed — scanned stale copy"; }
    else
      gh repo clone "$slug" "$m" -- --mirror --quiet >/dev/null 2>&1 || { fail_ "$slug: could not mirror — NOT scanned"; continue; }
    fi
    key="$({ echo "$rules"; git -C "$m" for-each-ref --format='%(objectname) %(refname)'; } | git hash-object --stdin)"
    if [ "$fresh" = 1 ] && [ "$(cat "$seen" 2>/dev/null)" = "$key" ] && [ -z "$(find "$seen" -mtime +90 2>/dev/null)" ]; then
      n_same=$((n_same + 1)); continue
    fi
    scanned=$((scanned + 1))
    rpt="$WORK/gl.json"; : > "$rpt"
    with_timeout 600 gitleaks git --redact --no-banner --log-level error --exit-code 0 \
      -c "$DOTFILES_DIR/security/gitleaks.toml" --log-opts=--all --report-format json --report-path "$rpt" "$m" >/dev/null 2>&1 \
      || { clean=0; warn_ "$slug: gitleaks did not finish — results may be partial"; }
    # Hits triaged and recorded in the findings register are listed by fingerprint
    # in $GITLEAKS_ACK_FILE (security/lib/gitleaks-ack.sh); only the rest FAIL.
    if split="$(gitleaks_ack_split "$rpt" "$GITLEAKS_ACK_FILE" "$slug")"; then
      read -r n n_ack ack_ids <<< "$split"
    else
      n="$(num "$(grep -c '"RuleID"' "$rpt" 2>/dev/null)")"; n_ack=0; ack_ids=-
    fi
    [ "$((${n:-0} + ${n_ack:-0}))" -gt 0 ] && clean=0
    [ "${n:-0}" -gt 0 ] && fail_ "$slug ($vis): gitleaks reports ${n} secret(s) in history — rotate, then decide on the repo"
    [ "${n_ack:-0}" -gt 0 ] && info_ "$slug ($vis): ${n_ack} gitleaks history hit(s) acknowledged ($ack_ids, findings register)"
    if [ -s "$WORK/pp" ]; then
      # Content only (--format=): commit author/committer headers would match the
      # personal email on every old commit — that exposure is already known and
      # deliberately left in history (design decision D11), and counting it here
      # buries a value that was actually written into a file.
      n="$(num "$(git -C "$m" log -p --all --no-color --format= 2>/dev/null | grep -cF -f "$WORK/pp")")"
      if [ "${n:-0}" -gt 0 ]; then
        clean=0
        if [ "$vis" = PUBLIC ]; then fail_ "$slug (PUBLIC): ${n} line(s) in history contain a private personal value"
        else warn_ "$slug (PRIVATE): ${n} line(s) in history contain a private personal value"; fi
      fi
    fi
    # Only a clean scan is remembered; one with a finding is repeated until it is dealt with.
    if [ "$clean" = 1 ] && [ "$fresh" = 1 ]; then printf '%s\n' "$key" > "$seen"; else rm -f "$seen"; fi
  done < "$WORK/remote"
  info_ "$n_uncloned owned repo(s) not cloned locally; $scanned scanned, $n_same unchanged since a clean scan (cache: $CACHE_DIR/mirrors)"
fi

# --- 5. bypasses ------------------------------------------------------------------------------
section "5. Gate bypasses (last 7 days)"
if [ -f "$BYPASS_LOG" ]; then
  since="$(date -u -v-7d +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d '7 days ago' +%Y-%m-%dT%H:%M:%SZ)"
  awk -F'\t' -v s="$since" '$1 >= s' "$BYPASS_LOG" > "$WORK/bypass"
  if [ -s "$WORK/bypass" ]; then
    warn_ "$(num "$(wc -l < "$WORK/bypass")") bypass(es) — confirm each reason still holds:"
    awk -F'\t' '{ printf "  - %s %s (%s) rules: %s — \"%s\"\n", $1, $2, $3, $4, $5 }' "$WORK/bypass" >> "$BODY"
  else
    info_ "none"
  fi
else
  info_ "none (no bypass log)"
fi

# --- 6. loose credential-shaped files -------------------------------------------------------------
section "6. Credential-shaped files outside version control"
# The rules live in security/lib/loose-files.sh, shared with bin/maintenance-status (D62).
# shellcheck disable=SC2046  # skip names are single words, split on purpose
loose_scan "$DEV_ROOT" "$WORK" $(skip_names) > "$WORK/loose6"
while IFS="$(printf '\t')" read -r lvl msg; do
  case "$lvl" in FAIL) fail_ "$msg" ;; WARN) warn_ "$msg" ;; INFO) info_ "$msg" ;; esac
done < "$WORK/loose6"
[ -s "$WORK/loose6" ] || info_ "none"

# --- 7. account ---------------------------------------------------------------------------------------
section "7. GitHub account"
if [ "$GH_DUE" = 0 ]; then
  carry 7
elif command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
  keys="$(gh api user/keys --jq 'length' 2>/dev/null)"
  oldest="$(gh api user/keys --jq '[.[].created_at] | sort | first // "n/a"' 2>/dev/null)"
  info_ "SSH keys on the account: ${keys:-unknown} (oldest created ${oldest:-n/a}) — remove any you cannot place"
  scopes="$(gh auth status 2>&1 | sed -nE "s/.*Token scopes: //p" | head -1)"
  info_ "gh token scopes: ${scopes:-unknown}"
else
  fail_ "gh is not authenticated — GitHub steps could not run"
fi

# --- 8. templates --------------------------------------------------------------------
section "8. Template dependency drift"
if [ "$QUICK" = 1 ] && [ "$TEMPLATES" = 0 ]; then
  info_ "skipped (--quick)"
else
  "$TEMPLATE_VERSIONS" --summary --out "$OUT_DIR" > "$WORK/templates" 2> "$WORK/templates.err"
  trc=$?
  while IFS="$(printf '\t')" read -r level text; do
    case "$level" in
      FAIL) fail_ "$text" ;;
      WARN) warn_ "$text" ;;
      INFO) info_ "$text" ;;
    esac
  done < "$WORK/templates"
  if [ "$trc" -ge 2 ]; then
    warn_ "template-versions.py exit $trc — the check is incomplete: $(head -1 "$WORK/templates.err")"
  fi
  # shellcheck disable=SC2016 # the backticks are markdown code spans, not expansions
  info_ "full table: \`template-versions-$STAMP.md\` in this directory; bump with \`template-versions.py --apply\`"
fi

# --- 9. models -----------------------------------------------------------------------
section "9. Local model lineup"
"$MODEL_VERSIONS" --summary --out "$OUT_DIR" > "$WORK/models" 2> "$WORK/models.err"
mrc=$?
while IFS="$(printf '\t')" read -r level text; do
  case "$level" in
    FAIL) fail_ "$text" ;;
    WARN) warn_ "$text" ;;
    INFO) info_ "$text" ;;
  esac
done < "$WORK/models"
if [ "$mrc" -ge 2 ] && ! grep -q 'incomplete' "$WORK/models"; then
  warn_ "model-versions.py exit $mrc — the check is incomplete: $(head -1 "$WORK/models.err")"
fi
# shellcheck disable=SC2016 # the backticks are markdown code spans, not expansions
info_ "full table: \`model-versions-$STAMP.md\` in this directory; a candidate is a lead, not a swap (docs/maintenance.md)"
# New open-weight releases on Hugging Face, before Ollama has them (D90).
"$HF_MODELS" --summary --out "$OUT_DIR" > "$WORK/hf" 2> "$WORK/hf.err"
hrc=$?
while IFS="$(printf '\t')" read -r level text; do
  case "$level" in
    FAIL) fail_ "$text" ;;
    WARN) warn_ "$text" ;;
    INFO) info_ "$text" ;;
  esac
done < "$WORK/hf"
if [ "$hrc" -ge 2 ] && ! grep -q 'incomplete' "$WORK/hf"; then
  warn_ "hf-models.sh exit $hrc — the check is incomplete: $(head -1 "$WORK/hf.err")"
fi
# shellcheck disable=SC2016 # the backticks are markdown code spans, not expansions
info_ "full table: \`hf-models-$STAMP.md\` in this directory; a release is a lead — wait for Ollama or measure it (docs/maintenance.md)"

# --- 10. latest deps ------------------------------------------------------------------
section "10. Projects against latest stable"
"$LATEST_DEPS" --summary > "$WORK/latest" 2> "$WORK/latest.err"
while IFS="$(printf '\t')" read -r level text; do
  case "$level" in
    FAIL) fail_ "$text" ;;
    WARN) warn_ "$text" ;;
    INFO) info_ "$text" ;;
  esac
done < "$WORK/latest"
[ -s "$WORK/latest" ] || warn_ "latest-deps.py --summary printed nothing: $(head -1 "$WORK/latest.err")"
# shellcheck disable=SC2016 # the backticks are markdown code spans, not expansions
info_ "full table: \`~/dev/audit-reports/latest-deps/\`; take a passing set with \`latest-deps.py --apply NAME\`"

# --- 11. CI status ---------------------------------------------------------------------
# D79: what GitHub actually ran on each own repo's default branch. A red security workflow
# is a FAIL, any other red repo a WARN. Runs under --quick too: it only reads the API.
section "11. CI status"
if [ "$GH_DUE" = 0 ]; then carry 11; else
"$CI_STATUS" --summary --out "$OUT_DIR/ci-status" > "$WORK/ci" 2> "$WORK/ci.err"
crc=$?
while IFS="$(printf '\t')" read -r level text; do
  case "$level" in
    FAIL) fail_ "$text" ;;
    WARN) warn_ "$text" ;;
    INFO) info_ "$text" ;;
  esac
done < "$WORK/ci"
[ -s "$WORK/ci" ] || warn_ "ci-status.py --summary printed nothing (exit $crc): $(head -1 "$WORK/ci.err")"
# shellcheck disable=SC2016 # the backticks are markdown code spans, not expansions
info_ "full table: \`~/dev/audit-reports/ci-status/ci-status-$STAMP.md\`"
fi

# --- 12. code scanning and private vulnerability reports --------------------------------------------
# Read-only GETs over the public repos in section 3's sweep report, so the skip list, forks and
# archived repos are left out the same way (D106).
section "12. Code scanning and private vulnerability reports"
if [ "$GH_DUE" = 0 ]; then
  carry 12
elif [ ! -s "${sweep_tsv:-}" ]; then
  warn_ "no settings sweep report to take the repo list from — section skipped"
else
  n_pub=0; n_scanned=0; n_minor=0; r_minor=0; n_cs_err=0; n_adv_err=0
  while IFS="$(printf '\t')" read -r slug; do
    [ -n "$slug" ] || continue
    n_pub=$((n_pub + 1))
    if sev="$(gh api --paginate "repos/$slug/code-scanning/alerts?state=open&per_page=100" --jq '.[] | (.rule.security_severity_level // "none")' 2> "$WORK/cs.err")"; then
      n_scanned=$((n_scanned + 1))
      ch="$(printf '%s\n' "$sev" | grep -cE '^(critical|high)$')"
      other="$(printf '%s\n' "$sev" | grep -cvE '^(critical|high)?$')"
      [ "$ch" -gt 0 ] && fail_ "$slug: $ch open critical/high code-scanning alert(s) — https://github.com/$slug/security/code-scanning"
      [ "$other" -gt 0 ] && { n_minor=$((n_minor + other)); r_minor=$((r_minor + 1)); }
    elif ! grep -qiE 'no analysis found|not enabled|HTTP 404' "$WORK/cs.err"; then
      n_cs_err=$((n_cs_err + 1))
    fi
    if adv="$(gh api "repos/$slug/security-advisories?state=triage" --jq 'length' 2>/dev/null)"; then
      case "$adv" in ''|0) ;; *) fail_ "$slug: $adv private vulnerability report(s) waiting for triage — https://github.com/$slug/security/advisories" ;; esac
    else
      n_adv_err=$((n_adv_err + 1))
    fi
  done < <(awk -F'\t' 'NR > 1 && $2 == "PUBLIC" && $(NF-1) != "skipped" { print $1 }' "$sweep_tsv")
  info_ "code scanning results on $n_scanned of $n_pub public repo(s); the rest have no CodeQL analysis yet (github-security-sweep.sh --only codeql)"
  [ "$n_minor" -gt 0 ] && warn_ "$n_minor open medium/low/non-security code-scanning alert(s) across $r_minor repo(s) — triage per supply-chain.md"
  [ "$n_cs_err" -gt 0 ] && warn_ "code-scanning alerts could not be read for $n_cs_err repo(s)"
  [ "$n_adv_err" -gt 0 ] && warn_ "private vulnerability reports could not be read for $n_adv_err repo(s)"
fi

# --- 13. look-alike directories ---------------------------------------------------------------------
# Housekeeping, not security: possible duplicate folders under ~/dev, reported as info so they never
# change the audit's FAIL/WARN counts. The full report is what `maintenance` shows (DUPLICATES).
section "13. Look-alike directories"
DEV_ROOT="$DEV_ROOT" SKIPLIST_FILE="$SKIPLIST_FILE" "$DIR_DUPES" --summary --out "$OUT_DIR/dir-dupes" > "$WORK/dirs" 2> "$WORK/dirs.err"
drc=$?
while IFS="$(printf '\t')" read -r level text; do
  [ "$level" = INFO ] && info_ "$text"
done < "$WORK/dirs"
[ -s "$WORK/dirs" ] || warn_ "dir-dupes --summary printed nothing (exit $drc): $(head -1 "$WORK/dirs.err")"

# --- since last run ---------------------------------------------------------------------------------
# FAIL/WARN lines of this run against the newest *full* report in OUT_DIR (a
# --quick report skips sections 2 and 4, so it is never the baseline; a --quick
# run compares only the sections it ran). Lines are compared with the
# date-stamped report paths and the dotaudit totals masked, so the same finding
# on a new day is "unchanged". Only bullets under a numbered section count, so
# a report's own "Since last run" list is never compared.
norm_findings() { # <file> <section numbers to skip, e.g. "2 4">
  awk -v skip=" $2 " '
    /^## [0-9]+\./ { n = $2; sub(/\./, "", n); on = (index(skip, " " n " ") == 0) }
    on && /^- \*\*(FAIL|WARN)\*\* / { print }' "$1" \
    | sed -E -e 's#(audit|findings|github-security)-[0-9]{4}-[0-9]{2}-[0-9]{2}\.(md|tsv)#\1-DATE.\2#g' \
             -e 's#dotaudit: [0-9]+ FAIL, [0-9]+ WARN#dotaudit: N FAIL, N WARN#' \
    | sort -u
}
DELTA="$WORK/delta"; N_NEW=0; N_RESOLVED=0; N_SAME=0
SKIP_SECTIONS=""; [ "$QUICK" = 1 ] && SKIP_SECTIONS="2 4"
[ "$QUICK" = 1 ] && [ "$TEMPLATES" = 0 ] && SKIP_SECTIONS="2 4 8"
# shellcheck disable=SC2016 # the backticks are markdown code spans, not expansions
if [ -z "$PREV" ]; then
  printf '## Since last run\n\n- first full report in `%s` — nothing to compare against\n' "$OUT_DIR" > "$DELTA"
else
  norm_findings "$BODY" "$SKIP_SECTIONS" > "$WORK/now"; norm_findings "$PREV" "$SKIP_SECTIONS" > "$WORK/prev"
  comm -23 "$WORK/now" "$WORK/prev" > "$WORK/new"
  comm -13 "$WORK/now" "$WORK/prev" > "$WORK/resolved"
  N_NEW="$(num "$(wc -l < "$WORK/new")")"; N_RESOLVED="$(num "$(wc -l < "$WORK/resolved")")"
  N_SAME="$(num "$(comm -12 "$WORK/now" "$WORK/prev" | wc -l)")"
  {
    printf '## Since last run (%s)\n\n' "$(basename "$PREV" .md | sed 's/^security-audit-//')"
    printf -- '- **%d new** · %d resolved · %d unchanged%s\n' "$N_NEW" "$N_RESOLVED" "$N_SAME" \
      "$([ "$QUICK" = 1 ] && echo " (sections $(echo "$SKIP_SECTIONS" | sed 's/ 8$/ and 8/; s/^2 4$/2 and 4/; s/^2 4 /2, 4 /') not compared: --quick)")"
    # Listed without the **FAIL** marker so the dashboard does not count them twice.
    if [ -s "$WORK/new" ]; then printf '\nNew:\n\n'; sed -E 's/^- \*\*(FAIL|WARN)\*\* /- \1: /' "$WORK/new"; fi
    if [ -s "$WORK/resolved" ]; then printf '\nResolved:\n\n'; sed -E 's/^- \*\*(FAIL|WARN)\*\* /- \1: /' "$WORK/resolved"; fi
  } > "$DELTA"
fi

# --- report -----------------------------------------------------------------------------------------
# shellcheck disable=SC2016 # the backticks are markdown code spans, not expansions
{
  printf '# Weekly security & privacy audit — %s\n\n' "$STAMP"
  printf '**%d FAIL · %d WARN · %d info** · generated %s by `dotfiles/scripts/security-audit.sh`%s\n\n' \
    "$N_FAIL" "$N_WARN" "$N_INFO" "$(date '+%Y-%m-%d %H:%M')" "$([ "$QUICK" = 1 ] && echo ' (--quick)')"
  printf 'What each section checks and what to do about a finding: `dotfiles/docs/maintenance.md`.\n\n'
  cat "$DELTA"
  cat "$BODY"
} > "$REPORT"
chmod 600 "$REPORT" 2>/dev/null
printf '%s\t%d FAIL\t%d WARN\t%d new\t%d resolved\t%s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$N_FAIL" "$N_WARN" "$N_NEW" "$N_RESOLVED" "$REPORT" >> "$LOG_DIR/security-audit.log"
printf 'security audit: %d FAIL (%d new, %d resolved), %d WARN\nReport: %s\n' "$N_FAIL" "$N_NEW" "$N_RESOLVED" "$N_WARN" "$REPORT"
# The dashboard is a view over the reports: a failure to draw it never changes the audit's verdict.
python3 "$SCRIPT_DIR/audit-dashboard.py" --reports "$OUT_DIR" 2>&1 || echo "WARN: dashboard not regenerated"

if [ "$NOTIFY" = 1 ] && command -v osascript >/dev/null 2>&1; then
  osascript -e "display notification \"$N_FAIL FAIL ($N_NEW new, $N_RESOLVED resolved), $N_WARN WARN — report in ~/dev/audit-reports\" with title \"Weekly security audit\"" >/dev/null 2>&1
fi

[ "$N_FAIL" -eq 0 ]
