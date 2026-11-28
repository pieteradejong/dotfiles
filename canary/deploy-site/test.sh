#!/usr/bin/env bash
#
# test.sh — the deploy canary's tests (dotfiles D103).
#
# canary.txt says mode=pass or mode=fail. mode=fail fails ONLY where $CI is set (GitHub
# Actions sets CI=true), so `deploy` passes its local ./test.sh and the commit is pushed,
# and then the `tests` check goes red on GitHub. That is how the canary reaches Vercel's
# Deployment Checks hold for real, without skipping or bypassing anything.
#
# Exit 0 pass · 1 fail. bash 3.2 compatible.
#
# shellcheck disable=SC2016 # the check bodies are single-quoted on purpose: check() evals them

set -u
cd "$(dirname "$0")" || exit 1
fail=0
check() { if eval "$2"; then echo "  ✓ $1"; else echo "  ✗ $1"; fail=1; fi; }

MODE="$(sed -n 's/^mode=//p' canary.txt 2>/dev/null | head -1)"
check "canary.txt names mode=pass or mode=fail" '[ "$MODE" = pass ] || [ "$MODE" = fail ]'
check "build.sh parses" 'bash -n build.sh'
check "the build writes a build-commit meta" \
  'VERCEL_GIT_COMMIT_SHA=0123456789abcdef0123456789abcdef01234567 ./build.sh >/dev/null && grep -q "name=\"build-commit\" content=\"0123456789abcdef0123456789abcdef01234567\"" dist/index.html'
if [ "$MODE" = fail ] && [ -n "${CI:-}" ]; then
  echo "  ✗ mode=fail on CI: this commit is meant to be red, so Vercel must hold it"
  fail=1
fi
exit "$fail"
