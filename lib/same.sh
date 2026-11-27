# shellcheck shell=bash
#
# lib/same.sh — byte identity, the one definition every script uses (D97).
#
#   . "$DOTFILES_DIR/lib/same.sh"
#   same_bytes A B      exit 0 identical, 1 different, 2 cannot compare
#   same_reason A B     one line saying why A and B differ (call after same_bytes → 1)
#   same_type P         lstat type of P: file | link | dir | other | missing
#
# Two paths are identical iff they have the same type under lstat (links are never
# followed) and the same bytes: regular files byte for byte, symlinks by their target
# string. Nothing is normalised first — not line endings, BOM, final newline,
# whitespace, encoding or Unicode form. Name, path, mtime, mode, flags and xattrs are
# not part of identity. Two names for one inode (a hardlink) are identical.
# A hash match is never proof here; cmp decides.
#
# same_reason may add a hint when the only difference is CRLF line endings, a UTF-8
# BOM, a final newline or whitespace. A hint explains a difference; it never turns
# one into a match.
#
# Read-only. bash 3.2, BSD stat (macOS). Tested by scripts/test-same.sh (./test.sh same).

same_type() {
  if [ -L "$1" ]; then echo link
  elif [ -f "$1" ]; then echo file
  elif [ -d "$1" ]; then echo dir
  elif [ -e "$1" ]; then echo other
  else echo missing
  fi
}

# The exact target bytes: -n, because plain BSD readlink prints `a` and `a<newline>`
# alike; the trailing x, because $(…) would strip a target's own trailing newlines.
_same_link() { local t; t="$(readlink -n -- "$1"; printf x)"; printf '%s' "${t%x}"; }

same_bytes() {
  local a="$1" b="$2" ta tb
  ta="$(same_type "$a")"; tb="$(same_type "$b")"
  case "$ta:$tb" in
    missing:*|*:missing|other:*|*:other|dir:*|*:dir) return 2 ;;
  esac
  [ "$ta" = "$tb" ] || return 1
  if [ "$ta" = link ]; then
    [ "$(_same_link "$a"; printf x)" = "$(_same_link "$b"; printf x)" ] && return 0 || return 1
  fi
  [ -r "$a" ] && [ -r "$b" ] || return 2
  [ "$(stat -f '%d:%i' -- "$a")" = "$(stat -f '%d:%i' -- "$b")" ] && return 0
  [ "$(stat -f '%z' -- "$a")" = "$(stat -f '%z' -- "$b")" ] || return 1
  cmp -s -- "$a" "$b"
}

# The hint for two regular files that differ, or nothing.
_same_hint() {
  local a="$1" b="$2" bom
  bom="$(printf '\357\273\277')"
  if [ "$(head -c 3 -- "$a")" = "$bom" ] || [ "$(head -c 3 -- "$b")" = "$bom" ]; then
    if cmp -s <(_same_nobom "$a") <(_same_nobom "$b"); then echo "only a UTF-8 BOM differs"; return; fi
  fi
  if cmp -s <(tr -d '\r' < "$a") <(tr -d '\r' < "$b"); then echo "only CRLF line endings differ"; return; fi
  if cmp -s <(_same_nofinal "$a") <(_same_nofinal "$b"); then echo "only the final newline differs"; return; fi
  if cmp -s <(tr -d ' \t\r\n\f\v' < "$a") <(tr -d ' \t\r\n\f\v' < "$b"); then echo "only whitespace differs"; return; fi
}
_same_nobom() {
  if [ "$(head -c 3 -- "$1")" = "$(printf '\357\273\277')" ]; then tail -c +4 -- "$1"; else cat -- "$1"; fi
}
_same_nofinal() {
  # The file without one trailing \n (if it ends in one).
  local n; n="$(stat -f '%z' -- "$1")"
  if [ "$n" -gt 0 ] && [ "$(tail -c 1 -- "$1" | od -An -tx1 | tr -d ' \n')" = 0a ]; then
    head -c $((n - 1)) -- "$1"
  else cat -- "$1"
  fi
}

same_reason() {
  local a="$1" b="$2" ta tb sa sb out first hint
  ta="$(same_type "$a")"; tb="$(same_type "$b")"
  case "$ta:$tb" in
    missing:*) echo "cannot compare: $a does not exist"; return ;;
    *:missing) echo "cannot compare: $b does not exist"; return ;;
    dir:dir)   echo "both are directories (use -r)"; return ;;
    other:*)   echo "cannot compare: $a is not a regular file, symlink or directory"; return ;;
    *:other)   echo "cannot compare: $b is not a regular file, symlink or directory"; return ;;
  esac
  if [ "$ta" != "$tb" ]; then echo "type differs ($ta vs $tb)"; return; fi
  if [ "$ta" = dir ]; then echo "both are directories (use -r)"; return; fi
  if [ "$ta" = link ]; then
    echo "symlink targets differ ($(_same_link "$a") vs $(_same_link "$b"))"; return
  fi
  if ! [ -r "$a" ]; then echo "cannot compare: $a is not readable"; return; fi
  if ! [ -r "$b" ]; then echo "cannot compare: $b is not readable"; return; fi
  sa="$(stat -f '%z' -- "$a")"; sb="$(stat -f '%z' -- "$b")"
  out="$(LC_ALL=C cmp -- "$a" "$b" 2>&1)"
  case "$out" in
    *"differ: char "*) first="${out##*differ: char }"; first="first difference at byte ${first%%,*}" ;;
    *"EOF on "*)       if [ "$sa" -lt "$sb" ]; then first="the first is a prefix of the second"
                       else first="the second is a prefix of the first"; fi ;;
    "")                first="" ;;
    *)                 echo "cannot compare: $out"; return ;;
  esac
  hint="$(_same_hint "$a" "$b")"
  out=""
  [ "$sa" = "$sb" ] || out="size $sa vs $sb bytes"
  [ -n "$first" ] && out="${out:+$out; }$first"
  [ -n "$hint" ] && out="$out ($hint)"
  echo "$out"
}
