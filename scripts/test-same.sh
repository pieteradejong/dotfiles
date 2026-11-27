#!/usr/bin/env bash
#
# test-same.sh — byte identity (D97): lib/same.sh and bin/same.
#
# Identical only when the bytes are: every near miss (CRLF, BOM, final newline,
# whitespace, one byte, NFC vs NFD names) is different, with the right reason; links
# are compared under lstat and never followed; FIFOs, missing files and directories
# without -r exit 2; -r reports only-in-A, only-in-B and differs, skips .git; and every
# fixture is byte-identical (and mtime-identical) after all of it.
#
# Usage: bash scripts/test-same.sh [--verbose]
# Hermetic: a temp dir only. bash 3.2 compatible.

set -u
cd "$(dirname "$0")/.." || exit 1
REPO="$(pwd)"
VERBOSE=0; [ "${1:-}" = "--verbose" ] && VERBOSE=1
SAME="$REPO/bin/same"
# shellcheck source=lib/same.sh
. "$REPO/lib/same.sh"

PASS=0; FAIL=0
pass() { printf '  \033[32m✓ PASS\033[0m: %s\n' "$1"; PASS=$((PASS + 1)); }
fail() { printf '  \033[31m✗ FAIL\033[0m: %s\n' "$1"; FAIL=$((FAIL + 1)); }
header() { printf '\n\033[1m\033[36m── %s ──\033[0m\n' "$1"; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
F="$T/f"; OUT="$T/out"; mkdir -p "$F"
export NO_COLOR=1

# ── fixtures ──
printf 'hello\nworld\n'   > "$F/a"
printf 'hello\nworld\n'   > "$F/a-copy"
printf 'hello\nworle\n'   > "$F/one-byte"
printf 'hello\nworld\n!'  > "$F/longer"
printf 'hello\r\nworld\r\n' > "$F/crlf"
printf '\357\273\277hello\nworld\n' > "$F/bom"
printf 'hello\nworld'     > "$F/no-final"
printf 'hello \nworld\t\n' > "$F/spaces"
: > "$F/empty1"; : > "$F/empty2"
ln "$F/a" "$F/a-hard"
ln -s a "$F/link-a"; ln -s a "$F/link-a2"; ln -s a-copy "$F/link-other"
ln -s $'a\n' "$F/link-nl"
mkfifo "$F/fifo"
mkdir "$F/dir"
printf 'x' > "$F/with space"; printf 'x' > "$F/with space 2"
snapshot() { (cd "$F" && find . -print0 | LC_ALL=C sort -z | while IFS= read -r -d '' p; do
  if [ -L "$p" ]; then printf '%s L %s\n' "$p" "$(readlink "$p")"
  elif [ -f "$p" ]; then printf '%s F %s %s\n' "$p" "$(shasum -a 256 < "$p" | cut -c1-64)" "$(stat -f '%m %p' "$p")"
  else printf '%s %s\n' "$p" "$(stat -f '%HT %m' "$p")"; fi; done); }
BEFORE="$(snapshot)"

# expect <exit> <grep-pattern-or-empty> <description> -- same args…
expect() {
  local want="$1" pat="$2" what="$3"; shift 4
  "$SAME" "$@" > "$OUT" 2>&1; local rc=$?
  if [ "$rc" = "$want" ] && { [ -z "$pat" ] || grep -q -- "$pat" "$OUT"; }; then pass "$what"
  else fail "$what (rc=$rc, want $want): $(head -3 "$OUT")"; fi
  [ "$VERBOSE" = 1 ] && sed 's/^/      /' "$OUT"
  return 0
}

header "identical"
expect 0 '^✓ identical$'               "two copies with the same bytes"                      -- "$F/a" "$F/a-copy"
expect 0 'same inode'                  "a hardlink is identical, marked same inode"          -- "$F/a" "$F/a-hard"
expect 0 '^✓ identical'                "two empty files"                                     -- "$F/empty1" "$F/empty2"
expect 0 '^✓ identical'                "a file and itself"                                   -- "$F/a" "$F/a"
expect 0 '^✓ identical'                "two symlinks with the same target string"            -- "$F/link-a" "$F/link-a2"
expect 0 '^✓ identical'                "names with spaces"                                   -- "$F/with space" "$F/with space 2"

header "different, with the reason"
expect 1 'first difference at byte 11' "one byte differs: says where"                       -- "$F/a" "$F/one-byte"
expect 1 'size 12 vs 13 bytes; the first is a prefix of the second' "a longer file: sizes and prefix" -- "$F/a" "$F/longer"
expect 1 'only CRLF line endings differ'  "CRLF vs LF is different, with the hint"           -- "$F/a" "$F/crlf"
expect 1 'only a UTF-8 BOM differs'    "a BOM is different, with the hint"                   -- "$F/a" "$F/bom"
expect 1 'only the final newline differs' "a missing final newline is different, with the hint" -- "$F/a" "$F/no-final"
expect 1 'only whitespace differs'     "trailing spaces and tabs are different, with the hint" -- "$F/a" "$F/spaces"
expect 1 'type differs (link vs file)' "a symlink is never followed: link vs its own target" -- "$F/link-a" "$F/a"
expect 1 'symlink targets differ (a vs a-copy)' "symlinks to identical files with different targets" -- "$F/link-a" "$F/link-other"
expect 1 'symlink targets differ'      "a target with a trailing newline is a different target" -- "$F/link-a" "$F/link-nl"
expect 1 'type differs (file vs link)' "a file vs a link, the other way round"               -- "$F/a-copy" "$F/link-other"

header "cannot compare: exit 2"
expect 2 'does not exist'              "a missing file"                                      -- "$F/a" "$F/nope"
expect 2 'not a regular file'          "a FIFO is refused, never read"                       -- "$F/a" "$F/fifo"
expect 2 'use -r'                      "two directories without -r"                          -- "$F/dir" "$F/dir"
expect 2 'needs two paths'             "one argument is a usage error"                       -- "$F/a"
expect 2 'unknown option'              "an unknown option is a usage error"                  -- -x "$F/a" "$F/a"
expect 0 '^same — '                    "-h prints the header"                                -- -h
if [ "$(id -u)" != 0 ]; then
  printf 'secret' > "$T/unreadable"; chmod 000 "$T/unreadable"
  expect 2 'not readable'              "an unreadable file"                                  -- "$F/a" "$T/unreadable"
  chmod 600 "$T/unreadable"
fi

header "-q and the library"
"$SAME" -q "$F/a" "$F/crlf" > "$OUT" 2>&1; rc=$?
[ "$rc" = 1 ] && [ ! -s "$OUT" ] && pass "-q prints nothing and keeps the exit code" || fail "-q rc=$rc: $(cat "$OUT")"
"$SAME" -q "$F/a" "$F/nope" > "$OUT" 2>&1; rc=$?
[ "$rc" = 2 ] && [ ! -s "$OUT" ] && pass "-q is silent on errors too" || fail "-q error rc=$rc: $(cat "$OUT")"
same_bytes "$F/a" "$F/a-copy" && pass "same_bytes returns 0 for identical files" || fail "same_bytes identical"
same_bytes "$F/a" "$F/crlf"; rc=$?
[ "$rc" = 1 ] && pass "same_bytes returns 1 for CRLF vs LF" || fail "same_bytes crlf rc=$rc"
same_bytes "$F/a" "$F/fifo"; rc=$?
[ "$rc" = 2 ] && pass "same_bytes returns 2 for a FIFO" || fail "same_bytes fifo rc=$rc"
[ "$(same_type "$F/link-a")" = link ] && [ "$(same_type "$F/dir")" = dir ] && [ "$(same_type "$F/fifo")" = other ] \
  && pass "same_type reports link, dir and other under lstat" || fail "same_type"
python3 -c 'import subprocess,sys; sys.exit(subprocess.run([sys.argv[1],"-q",sys.argv[2],sys.argv[3]]).returncode)' \
  "$SAME" "$F/a" "$F/a-copy" && pass "Python can call same -q (exit 0)" || fail "Python subprocess call"

header "-r trees"
R="$T/r"; mkdir -p "$R/A/sub" "$R/B/sub" "$R/A/.git" "$R/B/.git"
printf 'one'  > "$R/A/sub/same";  printf 'one'  > "$R/B/sub/same"
printf 'two'  > "$R/A/sub/diff";  printf 'twO'  > "$R/B/sub/diff"
printf 'a'    > "$R/A/only-a";    printf 'b'    > "$R/B/only-b"
printf 'gitA' > "$R/A/.git/HEAD"; printf 'gitB' > "$R/B/.git/HEAD"
printf 'x' > "$R/A/caf$(printf '\303\251')"       # NFC é
printf 'x' > "$R/B/caf$(printf 'e\314\201')"      # NFD é: the same name on APFS, other bytes
ln -s sub "$R/A/ln"; ln -s sub "$R/B/ln"
expect 1 'differs *sub/diff: first difference at byte 3' "-r: a differing file, with the reason" -- -r "$R/A" "$R/B"
grep -q 'only in A *only-a' "$OUT" && grep -q 'only in B *only-b' "$OUT" \
  && pass "-r: only in A and only in B" || fail "-r only-in: $(cat "$OUT")"
[ "$(grep -c 'caf' "$OUT")" = 2 ] && grep -q 'only in A *caf' "$OUT" && grep -q 'only in B *caf' "$OUT" \
  && pass "-r: an NFC and an NFD name are two different paths" || fail "-r NFC/NFD: $(grep caf "$OUT")"
! grep -q 'HEAD' "$OUT" && grep -q '(.git skipped)' "$OUT" \
  && pass "-r: .git is skipped, and the summary says so" || fail "-r .git: $(grep -i 'git\|HEAD' "$OUT")"
! grep -q ' ln' "$OUT" && ! grep -q 'sub/same' "$OUT" \
  && pass "-r: identical files and links are not listed" || fail "-r listed an identical path"
grep -q '✓ identical  3' "$OUT" && grep -q '✗ differs    1' "$OUT" && grep -q '⚠ only in A  2' "$OUT" \
  && pass "-r: the summary counts (sub, sub/same and ln identical; 1 differs; 2 only in A)" || fail "-r summary: $(tail -6 "$OUT")"
mkdir -p "$R/C"; cp -R "$R/A/." "$R/C/"; rm -rf "$R/C/.git"
expect 0 '✗ differs    0'              "-r: a copy without .git is identical"                -- -r "$R/A" "$R/C"
expect 2 'not a directory'             "-r on a file is a usage error"                       -- -r "$F/a" "$R/A"
ln -s "$R/A" "$T/link-to-A"
expect 2 'symlink to one is not followed' "-r does not follow a symlink to a directory"     -- -r "$T/link-to-A" "$R/A"

header "read-only"
[ "$(snapshot)" = "$BEFORE" ] && pass "every fixture is byte- and mtime-identical afterwards" || fail "fixtures changed"
[ -z "$(find "${TMPDIR:-/tmp}" -maxdepth 1 -name 'same.*' -newer "$F/a" 2>/dev/null)" ] \
  && pass "-r leaves no temp dir behind" || fail "temp dir left in ${TMPDIR:-/tmp}"

printf '\n%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]
