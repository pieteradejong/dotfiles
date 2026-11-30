#!/usr/bin/env bash
#
# gitleaks-ack.sh — split a gitleaks report into acknowledged and new hits.
#
# Sourced by scripts/security-audit.sh (step 4). A history hit that has been
# triaged, its key rotated or shown dead, and recorded in the private findings
# register is listed once in an acknowledgement file; the weekly audit then
# reports it as info instead of a FAIL every week. Anything not listed still
# FAILs. History is never rewritten (design decision D11), so without this the
# same verified-dead hits re-alarm forever.
#
# Acknowledgement file (tab-separated, # comments and blank lines ignored):
#   <owner/repo> <gitleaks Fingerprint> <finding ID> <verified YYYY-MM-DD>
# A Fingerprint is commit:file:rule:line — it names where a hit is, never the
# value, so the file holds no secret. It is still private: it maps repos to
# their leak locations.
#
# bash 3.2 compatible. Needs jq.

# gitleaks_ack_split <report.json> <ack.tsv> <owner/repo>
# Prints "<new> <acknowledged> <IDs>" — IDs comma-joined and sorted, "-" if none.
# A missing or empty ack file acknowledges nothing. Returns 1 if the report
# cannot be read as JSON (the caller should then treat every hit as new).
gitleaks_ack_split() {
  local rpt="$1" ack="$2" slug="$3" fps acked total
  [ -s "$rpt" ] || { printf '0 0 -'; return 0; }
  fps="$(jq -r '.[].Fingerprint' "$rpt" 2>/dev/null)" || return 1
  total="$(printf '%s\n' "$fps" | grep -c .)"
  if [ ! -s "$ack" ]; then printf '%s 0 -' "$total"; return 0; fi
  # Rows for this repo only: a fingerprint acknowledged for one repo never
  # silences the same path in another.
  acked="$(awk -F'\t' -v s="$slug" '!/^[[:space:]]*(#|$)/ && $1 == s { print $2 "\t" $3 }' "$ack")"
  if [ -z "$acked" ]; then printf '%s 0 -' "$total"; return 0; fi
  printf '%s\n' "$fps" | awk -F'\t' -v total="$total" '
    NR == FNR { id[$1] = $2; next }
    $0 == "" { next }
    ($0 in id) { n++; seen[id[$0]] = 1 }
    END {
      out = ""; k = 0
      for (i in seen) ids[++k] = i
      for (a = 1; a <= k; a++) for (b = a + 1; b <= k; b++) if (ids[b] < ids[a]) { t = ids[a]; ids[a] = ids[b]; ids[b] = t }
      for (a = 1; a <= k; a++) out = out (a > 1 ? "," : "") ids[a]
      printf "%d %d %s", total - n, n + 0, (k ? out : "-")
    }' <(printf '%s\n' "$acked") -
}
