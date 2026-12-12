#!/usr/bin/env bash
#
# visibility.sh — is this push going somewhere public?
#
# Sourced by security/gate.sh. Answers PUBLIC, PRIVATE or UNKNOWN for a remote
# URL. The gate treats UNKNOWN exactly like PUBLIC: when we cannot tell, we
# assume the whole world can read it.
#
# Cached per repo so a push costs one `gh` call a day at most:
#   PUBLIC  answers are kept 24h
#   PRIVATE answers are kept  1h, so a repo flipped to public is noticed quickly
#
# bash 3.2 compatible.

SECURITY_GATE_CACHE_DIR="${SECURITY_GATE_CACHE_DIR:-$HOME/.cache/security-gate}"

# gh_slug_from_url <url> — prints owner/repo for a GitHub remote, fails otherwise.
#
# Also accepts a local path containing /github.com/<owner>/<repo>(.git). That is
# how the gate's test suite simulates GitHub remotes with bare repos on disk. The
# visibility still comes from asking `gh`, so this cannot make a real remote look
# private; at worst a push to a local directory is judged by the GitHub repo of
# the same name, and a push to local disk publishes nothing.
gh_slug_from_url() {
  local u="$1" s
  case "$u" in
    git@github.com:*)          s="${u#git@github.com:}" ;;
    ssh://git@github.com/*)    s="${u#ssh://git@github.com/}" ;;
    https://github.com/*)      s="${u#https://github.com/}" ;;
    https://*@github.com/*)    s="${u#*@github.com/}" ;;
    */github.com/*/*)          s="${u##*/github.com/}" ;;
    *) return 1 ;;
  esac
  s="${s%/}"; s="${s%.git}"
  case "$s" in
    */*/*|/*|*/) return 1 ;;
    */*) printf '%s' "$s" ;;
    *) return 1 ;;
  esac
}

# gl_path_from_url <url> — prints group/.../project for a gitlab.com remote, fails otherwise.
#
# gitlab.com ONLY: the visibility lookup sends the GitLab token, so any other host
# (a self-hosted GitLab, a look-alike domain) gets no answer and stays UNKNOWN.
# Like gh_slug_from_url it accepts a local path containing /gitlab.com/<group>/<project>
# for the test suite; the answer still comes from the gitlab.com API.
gl_path_from_url() {
  local u="$1" s
  case "$u" in
    git@gitlab.com:*)          s="${u#git@gitlab.com:}" ;;
    ssh://git@gitlab.com/*)    s="${u#ssh://git@gitlab.com/}" ;;
    https://gitlab.com/*)      s="${u#https://gitlab.com/}" ;;
    https://*@gitlab.com/*)    s="${u#https://*@gitlab.com/}" ;;
    /*/gitlab.com/*/*)         s="${u##*/gitlab.com/}" ;;
    *) return 1 ;;
  esac
  s="${s%/}"; s="${s%.git}"
  case "$s" in
    /*|*/|*//*|*[!A-Za-z0-9._/-]*) return 1 ;;
    */*) printf '%s' "$s" ;;
    *) return 1 ;;
  esac
}

# The Keychain item bin/git-mirror uses (D112). A constant, not an environment setting.
GITLAB_KEYCHAIN_SERVICE="git-mirror-gitlab"

# gitlab_visibility <group/.../project> — PRIVATE, PUBLIC or UNKNOWN from the gitlab.com API.
#
# The token comes from the login Keychain and reaches curl on stdin, never argv. Only
# "private" is PRIVATE; "internal" (every GitLab user can read it) counts as PUBLIC; no
# token, an error, a timeout or a missing project is UNKNOWN, which the push treats as public.
gitlab_visibility() {
  local path="$1" tok enc v
  if ! { command -v security && command -v curl && command -v jq; } >/dev/null 2>&1; then
    printf 'UNKNOWN'; return 0
  fi
  tok="$(with_timeout 10 security find-generic-password -s "$GITLAB_KEYCHAIN_SERVICE" -w 2>/dev/null)" \
    || { printf 'UNKNOWN'; return 0; }
  [ -n "$tok" ] || { printf 'UNKNOWN'; return 0; }
  enc="$(jq -rn --arg s "$path" '$s | @uri')"
  v="$(printf 'header = "PRIVATE-TOKEN: %s"\n' "$tok" \
        | with_timeout 15 curl -sf --config - "https://gitlab.com/api/v4/projects/$enc" 2>/dev/null \
        | jq -r '.visibility // empty' 2>/dev/null)" || v=""
  tok=""
  case "$v" in
    private)         printf 'PRIVATE' ;;
    public|internal) printf 'PUBLIC' ;;
    *)               printf 'UNKNOWN' ;;
  esac
}

# with_timeout <seconds> <cmd...> — macOS has no `timeout`; perl is always there.
with_timeout() {
  local secs="$1"; shift
  perl -e 'alarm shift; exec @ARGV' "$secs" "$@"
}

# remote_visibility <url> — prints PUBLIC, PRIVATE or UNKNOWN.
remote_visibility() {
  local url="$1" slug cache now line vis ts ttl tmp
  local glpath=""
  if ! slug="$(gh_slug_from_url "$url")"; then
    glpath="$(gl_path_from_url "$url")" || { printf 'UNKNOWN'; return 0; }
    slug="gitlab.com/$glpath"
  fi
  cache="$SECURITY_GATE_CACHE_DIR/visibility.tsv"
  now="$(date +%s)"

  if [ -f "$cache" ]; then
    line="$(LC_ALL=C grep -m1 "^${slug}	" "$cache" 2>/dev/null)" || line=""
    if [ -n "$line" ]; then
      vis="$(printf '%s' "$line" | cut -f2)"
      ts="$(printf '%s' "$line" | cut -f3)"
      case "$vis" in PUBLIC) ttl=86400 ;; PRIVATE) ttl=3600 ;; *) ttl=0 ;; esac
      case "$ts" in ''|*[!0-9]*) ts=0 ;; esac
      if [ $((now - ts)) -lt "$ttl" ]; then
        printf '%s' "$vis"; return 0
      fi
    fi
  fi

  if [ -n "$glpath" ]; then
    vis="$(gitlab_visibility "$glpath")"
  else
    command -v gh >/dev/null 2>&1 || { printf 'UNKNOWN'; return 0; }
    vis="$(with_timeout 10 gh repo view "$slug" --json visibility --jq .visibility 2>/dev/null)" || vis=""
  fi
  case "$vis" in
    PUBLIC|PRIVATE) ;;
    *) printf 'UNKNOWN'; return 0 ;;   # INTERNAL, offline, no auth, no access
  esac

  mkdir -p "$SECURITY_GATE_CACHE_DIR" 2>/dev/null
  tmp="$cache.$$"
  { [ -f "$cache" ] && LC_ALL=C grep -v "^${slug}	" "$cache"; printf '%s\t%s\t%s\n' "$slug" "$vis" "$now"; } > "$tmp" 2>/dev/null \
    && mv -f "$tmp" "$cache" 2>/dev/null
  rm -f "$tmp" 2>/dev/null
  printf '%s' "$vis"
}
