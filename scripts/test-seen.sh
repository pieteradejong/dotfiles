#!/usr/bin/env bash
#
# test-seen.sh — scripts/test/seen.sh: a suite is skipped only when nothing that decides its result
# changed since its last pass (D121). Works in a throwaway repo and never commits.
#
# Run: ./scripts/test-seen.sh [--verbose]
#      ./scripts/test-seen.sh --prove [suite...]   run each listed suite in a copy of this repo that
#        holds only its inputs. It must pass there with the same number of checks as here; do this
#        after changing seen_inputs or what such a suite reads. Slow.
# Exit: 0 all passed, 1 otherwise.

# shellcheck disable=SC2015 # pass and fail always return 0, so A && pass || fail is safe
set -u
DOTFILES_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/test/seen.sh
. "$DOTFILES_DIR/scripts/test/seen.sh"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
PASS_COUNT=0; FAIL_COUNT=0
pass() { PASS_COUNT=$((PASS_COUNT + 1)); printf '  \033[32m✓ PASS\033[0m: %s\n' "$1"; }
fail() { FAIL_COUNT=$((FAIL_COUNT + 1)); printf '  \033[31m✗ FAIL\033[0m: %s\n' "$1"; }

if [ "${1:-}" = --prove ]; then
  shift
  cd "$DOTFILES_DIR" || exit 1
  [ $# -gt 0 ] || set -- dotaudit maint gate gitmirror deploycanary bin tools
  for s in "$@"; do
    cmd="$(sed -n "s/^run_suite $s  *bash \([^ ]*\).*/\1/p" test.sh)"
    d="$T/$s"; mkdir -p "$d/repo"
    # shellcheck disable=SC2046 # the inputs are deliberately word-split
    seen_files $(seen_inputs "$s") > "$d/files"
    rsync -a --files-from="$d/files" ./ "$d/repo/"
    git init -q "$d/repo"
    (cd "$d/repo" && bash "$cmd") > "$d/out" 2>&1; rc=$?
    n="$(grep -c 'PASS' "$d/out")"
    if [ "$rc" = 0 ]; then pass "$s: $n checks pass with only its inputs"
    else fail "$s: exit $rc, $n checks pass with only its inputs"; grep -A2 '✗ FAIL' "$d/out" | head -20; fi
  done
  [ "$FAIL_COUNT" = 0 ]; exit
fi

export SEEN_DIR="$T/seen" SEEN_TOOLS="tool 1.0"
git init -q "$T/repo" && cd "$T/repo" || exit 1
mkdir -p in out
echo one > in/a; echo two > in/b; echo x > out/c; echo '*.log' > .gitignore
git add -A
seen_inputs() { case "$1" in s) echo "in" ;; esac; }
K="$(seen_key s bash run.sh)"
[ -n "$K" ] && [ "$K" = "$(seen_key s bash run.sh)" ] && pass "the same files give the same key" || fail "the key is not stable"
[ -z "$(seen_key other bash run.sh)" ] && pass "a suite with no listed inputs has no key, so it always runs" || fail "an unlisted suite got a key"

seen_hit s "$K" > /dev/null && fail "skipped before it ever passed" || pass "never passed: not skipped"
seen_store s "$K"
[ "$(seen_hit s "$K")" = "$(date +%Y-%m-%d)" ] && pass "passed with this key: skipped, with the date" || fail "a recorded pass is not found"

differs() { # <what changed>
  if [ "$(seen_key s bash run.sh)" != "$K" ]; then pass "$1: runs again"; else fail "$1: would be skipped"; fi
}
echo ONE > in/a; differs "one byte changed, uncommitted"; echo one > in/a
echo new > in/n; differs "a new untracked file"; rm in/n
rm in/b; differs "a file deleted"; echo two > in/b
mv in/b in/z; differs "a file renamed"; mv in/z in/b
chmod +x in/a; differs "a file made executable"; chmod -x in/a
[ "$(seen_key s bash run.sh --more)" != "$K" ] && pass "another command: runs again" || fail "another command would be skipped"
[ "$(SEEN_TOOLS="tool 1.1"; seen_key s bash run.sh)" != "$K" ] && pass "another tool version: runs again" || fail "another tool version would be skipped"
echo y > out/c; echo z > in/x.log
[ "$(seen_key s bash run.sh)" = "$K" ] && pass "a file that is not an input, or is ignored, changes nothing" || fail "an unrelated file changed the key"
touch in/a
[ "$(seen_key s bash run.sh)" = "$K" ] && pass "a new date on the same bytes changes nothing" || fail "a timestamp changed the key"
touch -t 202001010000 "$T/seen/s"
seen_hit s "$K" > /dev/null && fail "a pass from years ago still counts" || pass "a pass over 90 days old no longer counts"

echo ""
echo "seen: $PASS_COUNT passed, $FAIL_COUNT failed"
[ "$FAIL_COUNT" = 0 ]
