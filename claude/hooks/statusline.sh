#!/usr/bin/env bash
#
# statusline.sh — Claude Code statusLine: model · repo · branch, with state in colour (D93).
#
#   Opus 5.5 · dotfiles · daily-report ✓            clean and pushed        (green)
#   Opus 5.5 · dotfiles · daily-report ● 29          29 changed files        (yellow)
#   Opus 5.5 · dotfiles · daily-report ↑2            2 commits not pushed    (red)
#   … · ctx 72%                                      context used: yellow from 60 %, red from 85 %
#
# Every state has a symbol as well as a colour, so it reads the same with NO_COLOR set.
# Outside a git repo, only model and directory are shown. Reads only: git runs with
# --no-optional-locks, so it never takes the index lock from a git command running at the same time.
#
# Contract (Claude Code statusLine): the session JSON arrives on stdin (model.display_name,
# workspace.current_dir, context_window.used_percentage when the version sends it). The first line
# of stdout is the status line. Always exits 0.
#
# Env:  NO_COLOR  plain text (https://no-color.org)
#
# Registered as "statusLine" in claude/settings.json. Tested by scripts/test-logs.sh.

set -u

input="$(cat 2>/dev/null || true)"
model="" dir="" ctx=""
if command -v jq >/dev/null 2>&1; then
    # Unit separator, not a tab: tab is IFS whitespace, so read would merge empty fields.
    IFS=$'\037' read -r model dir ctx <<EOF
$(printf '%s' "$input" | jq -r '[(.model.display_name // ""), (.workspace.current_dir // .cwd // ""),
    ((.context_window.used_percentage // "") | tostring)] | join("\u001f")' 2>/dev/null)
EOF
fi
[ -n "$dir" ] || dir="$PWD"

if [ -n "${NO_COLOR:-}" ]; then
    DIM=''; RED=''; GREEN=''; YELLOW=''; RESET=''
else
    DIM=$'\033[2m'; RED=$'\033[31m'; GREEN=$'\033[32m'; YELLOW=$'\033[33m'; RESET=$'\033[0m'
fi

line="${model:-Claude}${DIM} · ${RESET}${dir##*/}"

if git -C "$dir" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    g() { git --no-optional-locks -C "$dir" "$@" 2>/dev/null; }
    branch="$(g symbolic-ref --short -q HEAD || g rev-parse --short HEAD)"
    changed="$(g status --porcelain | wc -l | tr -d ' ')"
    ahead="$(g rev-list --count '@{upstream}..HEAD' || echo 0)"
    state=""
    [ "${ahead:-0}" -gt 0 ] && state="${RED}↑${ahead}${RESET}"
    [ "${changed:-0}" -gt 0 ] && state="${state:+$state }${YELLOW}● ${changed}${RESET}"
    [ -n "$state" ] || state="${GREEN}✓${RESET}"
    line="${line}${DIM} · ${RESET}${branch} ${state}"
fi

# Context used, a whole number. Hidden below 60 %, where it needs no attention.
pct="${ctx%%.*}"
case "$pct" in ''|*[!0-9]*) pct="" ;; esac
if [ -n "$pct" ] && [ "$pct" -ge 60 ]; then
    colour="$YELLOW"; [ "$pct" -ge 85 ] && colour="$RED"
    line="${line}${DIM} · ${RESET}${colour}ctx ${pct}%${RESET}"
fi

printf '%s\n' "$line"
exit 0
