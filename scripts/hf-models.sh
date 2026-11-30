#!/usr/bin/env bash
# hf-models.sh — new open-weight model releases on Hugging Face, from the labs in config/llm/hf-watch.
#
# An early warning beside scripts/model-versions.py (D61). That script checks what Ollama can pull
# today; this one sees a release when the lab publishes it, often days or weeks before ollama.com
# has it. For each org in the watch file it reads one public Hugging Face API page (the org's 100
# newest repos) and reports a repo when all of these hold:
#   - created in the last HF_DAYS days (14);
#   - a text, vision-language or embedding model (pipeline tag text-generation, image-text-to-text,
#     feature-extraction or sentence-similarity);
#   - not a quantized re-package (no base_model:quantized: tag, no GGUF/AWQ/GPTQ/FP8/MLX/bnb/int4/
#     int8, FP4/NVFP4 in the name). A first-party finetune, such as an instruct model, is kept;
#   - at least HF_MIN_LIKES likes (20). New repos have few downloads, so likes are the signal;
#   - at most HF_MAX_PARAMS_B billion parameters (40, about a 24 GB Q4 download): the safetensors
#     count, else the largest size in the name ("1T-A52B" -> 1000), else kept and shown as "?".
# For each hit it also asks ollama.com whether a library page exists under a name derived from the
# repo name ("Qwen3.6-27B" -> qwen3.6). That column is a lead, not a match: the two sites name
# families differently.
#
# Check only: it never downloads a model and never edits the lineup or the watch file. Only
# huggingface.co and ollama.com are contacted, with GET requests for public pages; no model,
# prompt or local data is sent. Why: docs/design-decisions.md D90.
#
# Usage:  scripts/hf-models.sh                 markdown report on stdout
#         scripts/hf-models.sh --summary       LEVEL<TAB>text lines (security-audit.sh section 9)
#         scripts/hf-models.sh --out DIR       also write hf-models-YYYY-MM-DD.md (mode 600)
#         scripts/hf-models.sh -h | --help
# Exit:   0 nothing new · 1 at least one release · 2 bad usage, no watch file, a fetch or parse
#         failure, or an org that returned no repos (the check is incomplete)
# Env:    HF_WATCH (default: config/llm/hf-watch beside this repo's scripts/)
#         HF_API (https://huggingface.co) — a file:// base reads <base>/<org>.json instead
#         OLLAMA_WEB (https://ollama.com) — a file:// base: a name is on Ollama when the file
#           <base>/library/<name> exists
#         HF_DAYS (14) · HF_MAX_PARAMS_B (40) · HF_MIN_LIKES (20) · TODAY YYYY-MM-DD
set -u

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO="$(dirname "$SCRIPT_DIR")"
WATCH="${HF_WATCH:-$REPO/config/llm/hf-watch}"
API="${HF_API:-https://huggingface.co}"; API="${API%/}"
OWEB="${OLLAMA_WEB:-https://ollama.com}"; OWEB="${OWEB%/}"
DAYS="${HF_DAYS:-14}"
MAXB="${HF_MAX_PARAMS_B:-40}"
MINLIKES="${HF_MIN_LIKES:-20}"
TODAY="${TODAY:-$(date +%Y-%m-%d)}"
UA="hf-models (dotfiles)"
LIMIT=100
QUANT_RE='gguf|awq|gptq|fp8|fp4|mlx|-bnb-|bnb-4bit|int4|int8|-exl2'
TASKS='["text-generation","image-text-to-text","feature-extraction","sentence-similarity"]'

usage() { sed -n '2,/^set -u/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'; }

SUMMARY=0 OUT=""
while [ $# -gt 0 ]; do
  case "$1" in
    --summary) SUMMARY=1 ;;
    --out) [ $# -ge 2 ] || { echo "hf-models.sh: --out needs a directory" >&2; exit 2; }
           OUT="$2"; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "hf-models.sh: unknown argument: $1 (see --help)" >&2; exit 2 ;;
  esac
  shift
done

for pair in "HF_DAYS=$DAYS" "HF_MAX_PARAMS_B=$MAXB" "HF_MIN_LIKES=$MINLIKES"; do
  case "${pair#*=}" in
    ''|*[!0-9.]*) echo "hf-models.sh: ${pair%%=*} must be a number, got '${pair#*=}'" >&2; exit 2 ;;
  esac
done
case "$TODAY" in [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]) ;;
  *) echo "hf-models.sh: TODAY must be YYYY-MM-DD, got '$TODAY'" >&2; exit 2 ;; esac
command -v jq >/dev/null 2>&1 || { echo "hf-models.sh: jq is required (brew install jq)" >&2; exit 2; }
[ -f "$WATCH" ] || { echo "hf-models.sh: no watch file at $WATCH" >&2; exit 2; }

# The cutoff date: BSD date on macOS, GNU date elsewhere.
CUT="$(date -j -v-"${DAYS%.*}"d -f %Y-%m-%d "$TODAY" +%Y-%m-%d 2>/dev/null \
       || date -d "$TODAY - ${DAYS%.*} days" +%Y-%m-%d 2>/dev/null)" \
  || { echo "hf-models.sh: cannot compute the cutoff date from $TODAY" >&2; exit 2; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/hf-models.XXXXXX")" || exit 2
trap 'rm -rf "$WORK"' EXIT
: > "$WORK/hits" ; : > "$WORK/problems" ; : > "$WORK/quiet" ; : > "$WORK/ollama-cache"

ORGS="$(sed 's/#.*//' "$WATCH" | awk 'NF { print $1 }')"
[ -n "$ORGS" ] || { echo "hf-models.sh: $WATCH lists no orgs" >&2; exit 2; }

fetch_org() { # <org> -> JSON on stdout; nonzero and a message on stderr on failure
  case "$API" in
    file://*) cat "${API#file://}/$1.json" 2>/dev/null || { echo "no fixture $1.json" >&2; return 1; } ;;
    *) curl -sS --fail --max-time 20 -A "$UA" \
         "$API/api/models?author=$1&sort=createdAt&direction=-1&limit=$LIMIT&expand%5B%5D=createdAt&expand%5B%5D=downloads&expand%5B%5D=likes&expand%5B%5D=pipeline_tag&expand%5B%5D=safetensors&expand%5B%5D=tags" ;;
  esac
}

on_ollama() { # <name> -> exit 0 when ollama.com/library/<name> exists
  case "$OWEB" in
    file://*) [ -f "${OWEB#file://}/library/$1" ] ;;
    *) [ "$(curl -s -o /dev/null --max-time 10 -A "$UA" -w '%{http_code}' "$OWEB/library/$1")" = 200 ] ;;
  esac
}

ollama_names() { # <repo id> -> candidate Ollama library names, one per line
  local stem="" seg rest
  rest="$(printf '%s' "${1#*/}" | tr '[:upper:]' '[:lower:]')-"
  while [ -n "$rest" ]; do
    seg="${rest%%-*}"; rest="${rest#*-}"
    # stop at the first size or variant segment: 27b, a3b, e4b, 0.6b, instruct, it, base, ...
    if printf '%s' "$seg" | grep -Eq '^(e?[0-9.]+[bmk]|a[0-9.]+b|instruct|it|base|chat|thinking|reasoning|preview|hf|bf16|fp16|[0-9]{4})$'; then
      break
    fi
    stem="${stem:+$stem-}$seg"
  done
  [ -n "$stem" ] || return 0
  echo "$stem"
  case "$stem" in *-*) echo "$stem" | tr -d '-' ;; esac
  case "$stem" in *-*-*) echo "${stem%-*}" ;; esac
}

pullable() { # <repo id> -> "yes (name)" or "not yet"
  local n cached
  for n in $(ollama_names "$1"); do
    cached="$(awk -F'\t' -v n="$n" '$1 == n { print $2; exit }' "$WORK/ollama-cache")"
    if [ -z "$cached" ]; then
      if on_ollama "$n"; then cached=yes; else cached=no; fi
      printf '%s\t%s\n' "$n" "$cached" >> "$WORK/ollama-cache"
    fi
    [ "$cached" = yes ] && { echo "yes (\`$n\`)"; return; }
  done
  echo "not yet"
}

# shellcheck disable=SC2016 # $cut, $tasks, ... are jq variables, passed with --arg
FILTER='
  if type != "array" then error("not a JSON array") else . end
  | (length) as $n
  | (if $n >= $limit and (.[-1].createdAt // "")[0:10] >= $cut then "TRUNC\t\($n)" else empty end),
    (if $n == 0 then "EMPTY" else empty end),
    ( .[]
      | select((.createdAt // "")[0:10] >= $cut)
      | select(.pipeline_tag as $p | $tasks | index($p))
      | select((.id | test($quant; "i")) | not)
      | select(((.tags // []) | any(startswith("base_model:quantized:"))) | not)
      | select((.likes // 0) >= $minlikes)
      | (.safetensors.total // null) as $st
      | ([.id | scan("(?:^|[-_/])([0-9]+(?:\\.[0-9]+)?)([bBtT])(?=$|[-_])")
          | (.[0] | tonumber) * (if (.[1] | ascii_downcase) == "t" then 1000 else 1 end)] | max) as $nm
      | (if $st != null then $st / 1e9 else $nm end) as $b
      | select($b == null or $b <= $maxb)
      | ["HIT", .id, .createdAt[0:10],
         (if $st != null then (($b * 10 | round) / 10 | tostring)
          elif $nm != null then "\($nm) (name)" else "?" end),
         (.likes // 0 | tostring), (.downloads // 0 | tostring), .pipeline_tag]
      | @tsv )'

for org in $ORGS; do
  if ! fetch_org "$org" > "$WORK/page.json" 2> "$WORK/err"; then
    printf '%s\tfetch failed: %s\n' "$org" "$(head -1 "$WORK/err")" >> "$WORK/problems"
    continue
  fi
  if ! jq -r --arg cut "$CUT" --argjson tasks "$TASKS" --arg quant "$QUANT_RE" \
       --argjson minlikes "$MINLIKES" --argjson maxb "$MAXB" --argjson limit "$LIMIT" \
       "$FILTER" "$WORK/page.json" > "$WORK/rows" 2> "$WORK/err"; then
    printf '%s\tunreadable response: %s\n' "$org" "$(head -1 "$WORK/err")" >> "$WORK/problems"
    continue
  fi
  if grep -q '^EMPTY$' "$WORK/rows"; then
    printf '%s\treturned no repos — check the name in %s\n' "$org" "$(basename "$WATCH")" >> "$WORK/problems"
    continue
  fi
  grep '^TRUNC' "$WORK/rows" | while IFS="$(printf '\t')" read -r _ n; do
    printf '%s\tall %s repos fetched are inside the window; older ones in it were not seen\n' "$org" "$n" >> "$WORK/problems"
  done
  if grep -q '^HIT' "$WORK/rows"; then
    grep '^HIT' "$WORK/rows" | while IFS="$(printf '\t')" read -r _ id created params likes dls task; do
      printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$org" "$id" "$created" "$params" "$likes" "$dls" "$task" "$(pullable "$id")"
    done >> "$WORK/hits"
  else
    echo "$org" >> "$WORK/quiet"
  fi
done

norgs="$(echo "$ORGS" | wc -l | tr -d ' ')"

report() {
  echo "# New open-weight releases on Hugging Face — $TODAY"
  echo
  echo "Watch list: \`$WATCH\` ($norgs orgs). Shown: created since $CUT (${DAYS} days), a text," \
       "vision-language or embedding model, not a quantized re-package, at least $MINLIKES likes," \
       "at most ${MAXB}B parameters (\`?\` = not listed). \"On Ollama\" checks for a library page" \
       "under a name derived from the repo name, so it is a lead, not a match. Check only; nothing was downloaded."
  echo
  local org
  for org in $ORGS; do
    grep -q "^$org	" "$WORK/hits" || continue
    echo "## $org"
    echo
    echo "| Repo | Created | Params (B) | Likes | Downloads | Task | On Ollama |"
    echo "|---|---|---|---|---|---|---|"
    awk -F'\t' -v o="$org" '$1 == o { printf "| [`%s`](https://huggingface.co/%s) | %s | %s | %s | %s | %s | %s |\n", $2, $2, $3, $4, $5, $6, $7, $8 }' "$WORK/hits"
    echo
  done
  if [ -s "$WORK/quiet" ]; then
    echo "Nothing new: $(paste -sd, "$WORK/quiet" | sed 's/,/, /g')."
    echo
  fi
  if [ -s "$WORK/problems" ]; then
    echo "## Check incomplete"
    echo
    awk -F'\t' '{ printf "- %s: %s\n", $1, $2 }' "$WORK/problems"
    echo
  fi
  echo "A release here is a lead. To act on one: wait for it on ollama.com (then \`model-versions.py\`" \
       "rates it against the lineup), or read its model card and measure it here before changing" \
       "\`config/llm/lineup\` (docs/maintenance.md § Local model lineup)."
}

summary() {
  local org
  for org in $ORGS; do
    grep -q "^$org	" "$WORK/hits" || continue
    awk -F'\t' -v o="$org" '
      $1 == o { n++; if (n <= 4) s = s (s ? ", " : "") $2 " (" $4 "B, " $3 ", Ollama: " $8 ")" }
      END { printf "WARN\tHF %s: %d new release(s) in %s days: %s%s\n", o, n, d, s, (n > 4 ? " +" (n - 4) " more" : "") }
    ' d="$DAYS" "$WORK/hits" | tr -d '`'
  done
  if [ ! -s "$WORK/hits" ] && [ ! -s "$WORK/problems" ]; then
    printf 'INFO\tHF: nothing new from %s orgs in %s days that fits %sB parameters\n' "$norgs" "$DAYS" "$MAXB"
  fi
  if [ -s "$WORK/problems" ]; then
    awk -F'\t' '{ printf "WARN\tHF check incomplete: %s %s\n", $1, $2 }' "$WORK/problems"
  fi
}

if [ -n "$OUT" ]; then
  ( umask 077; mkdir -p "$OUT" && report > "$OUT/hf-models-$TODAY.md" && chmod 600 "$OUT/hf-models-$TODAY.md" ) \
    || { echo "hf-models.sh: cannot write $OUT/hf-models-$TODAY.md" >&2; exit 2; }
fi
if [ "$SUMMARY" = 1 ]; then summary; else report; fi

[ -s "$WORK/problems" ] && exit 2
[ -s "$WORK/hits" ] && exit 1
exit 0
