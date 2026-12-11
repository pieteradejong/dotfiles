#!/bin/bash
#
# stop-git-check.sh — Claude Code Stop hook: is this session's work committed and pushed?
#
# Runs every time the assistant is about to finish a turn. The rule it backs is
# ~/.claude/CLAUDE.md § Commit and push (D107, D110): every task ends with the
# work committed and pushed, or with the reason it is not. The rule alone was
# advice; this makes a forgotten push visible before the turn ends.
#
# Which repos: the one the session runs in, plus every repo holding a file the
# transcript shows an Edit/Write call on. Skipped: no origin remote (nothing to
# push to), and every repo security/lib/logs.sh calls exempt — remote owner not
# ours (forks, upstream clones, client repos), scratch, _to_delete, and the
# skip-list's skip/fork rows (do-not-touch repos).
#
# What blocks, per repo:
#   - uncommitted changes: `git status --porcelain` is not empty
#   - unpushed commits: HEAD is ahead of its upstream
#   - no upstream: the branch was never pushed (`git push -u origin <branch>`)
#
# Contract (Claude Code hooks): the event arrives as JSON on stdin
# (session_id, cwd, transcript_path, stop_hook_active). Printing
# {"decision":"block","reason":…} on stdout with exit 0 keeps the turn open and
# shows the reason to the assistant. Exit 0 with no output lets it end.
#
# Never loops: stop_hook_active true → exit 0. Never nags: it asks once per
# session per state (the list of findings), remembered in
# <state>/<session_id>.git.ack, so work that is left dirty on purpose (someone
# else's files, a red gate the reply explains) is asked about once, not every
# turn. Never wedges: any failure (no jq, no git, malformed input) exits 0.
# Read-only: every git call takes --no-optional-locks; nothing is fetched.
#
# Env:  CLAUDE_GIT_STATE_DIR   (default ~/.local/state/claude-git)
#
# Registered in claude/settings.json under "Stop". Tested by scripts/test-logs.sh § 8d.

set -u

STATE_DIR="${CLAUDE_GIT_STATE_DIR:-$HOME/.local/state/claude-git}"
HOOK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

input="$(cat)"
command -v jq >/dev/null 2>&1 || exit 0
command -v git >/dev/null 2>&1 || exit 0
field() { printf '%s' "$input" | jq -r "$1 // empty" 2>/dev/null; }

[ "$(field .stop_hook_active)" = true ] && exit 0
sid="$(field .session_id)"
cwd="$(field .cwd)"
transcript="$(field .transcript_path)"
case "$sid" in ''|*[!A-Za-z0-9_.-]*) sid="" ;; esac

# shellcheck source=security/lib/logs.sh
. "$HOOK_DIR/../../security/lib/logs.sh" 2>/dev/null || exit 0

g() { git --no-optional-locks "$@" 2>/dev/null; }
toplevel() { g -C "$1" rev-parse --show-toplevel; }

# Candidate directories: cwd, and the directory of every file the session wrote.
cands="$cwd"
if [ -n "$transcript" ] && [ -f "$transcript" ]; then
  paths="$(LC_ALL=C grep -oE '"file_path": ?"[^"]+"' "$transcript" 2>/dev/null \
    | LC_ALL=C sed -E 's/^"file_path": ?"//; s/"$//' | LC_ALL=C sort -u)"
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    d="$(dirname "$p")"
    while [ ! -d "$d" ] && [ "$d" != / ]; do d="$(dirname "$d")"; done
    cands="$cands"$'\n'"$d"
  done <<EOF
$paths
EOF
fi

tops="$(printf '%s\n' "$cands" | while IFS= read -r d; do
  [ -n "$d" ] && [ -d "$d" ] && toplevel "$d"
done | awk 'NF' | LC_ALL=C sort -u)"
[ -n "$tops" ] || exit 0

findings=""
while IFS= read -r top; do
  [ -n "$top" ] || continue
  g -C "$top" config --get remote.origin.url >/dev/null || continue
  logs_exempt "$top" >/dev/null && continue
  name="${top##*/}"
  n_dirty="$(g -C "$top" status --porcelain | awk 'NF' | wc -l | tr -d ' ')"
  [ "${n_dirty:-0}" -gt 0 ] && findings="${findings}- $name: $n_dirty uncommitted path(s) ($top)"$'\n'
  branch="$(g -C "$top" symbolic-ref --short -q HEAD)"
  [ -n "$branch" ] || continue   # detached HEAD: nothing to push by name
  if g -C "$top" rev-parse --abbrev-ref '@{u}' >/dev/null; then
    ahead="$(g -C "$top" rev-list --count '@{u}..HEAD')"
    [ "${ahead:-0}" -gt 0 ] && findings="${findings}- $name: $ahead unpushed commit(s) on $branch"$'\n'
  elif g -C "$top" rev-parse -q --verify HEAD >/dev/null; then
    findings="${findings}- $name: branch $branch has no upstream (git push -u origin $branch)"$'\n'
  fi
done <<EOF
$tops
EOF

[ -n "$findings" ] || exit 0

# Ask once per state.
if [ -n "$sid" ]; then
  ack="$STATE_DIR/$sid.git.ack"
  key="$(printf '%s' "$findings" | cksum | cut -d' ' -f1)"
  [ "$(cat "$ack" 2>/dev/null)" = "$key" ] && exit 0
  mkdir -p "$STATE_DIR" 2>/dev/null && printf '%s\n' "$key" > "$ack" 2>/dev/null && chmod 600 "$ack" 2>/dev/null
fi

reason="Work is not committed and pushed (~/.claude/CLAUDE.md § Commit and push):
${findings}Commit and push your own changes (gate and ./test.sh green), then check CI. If something stays unpushed on purpose — someone else's files, a gate block, red tests — say so in the final message and add a dated TODO.md line."
jq -n --arg r "$reason" '{decision: "block", reason: $r}'
exit 0
