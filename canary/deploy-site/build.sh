#!/usr/bin/env bash
#
# build.sh — the deploy canary's whole build (dotfiles D103): one static page that names the
# commit it was built from, so `deploy` and the live check can prove production serves HEAD.
# Vercel runs it (vercel.json buildCommand) with VERCEL_GIT_COMMIT_SHA set. No dependencies.
# bash 3.2 compatible.

set -eu
cd "$(dirname "$0")"
SHA="${VERCEL_GIT_COMMIT_SHA:-$(git rev-parse HEAD 2>/dev/null || echo unknown)}"
case "$SHA" in *[!0-9a-f]*|"") SHA=unknown ;; esac
RUN="$(sed -n 's/^run=//p' canary.txt 2>/dev/null | head -1)"
case "$RUN" in *[!0-9A-Za-z._-]*) RUN=unknown ;; esac
mkdir -p dist
cat > dist/index.html <<HTML
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="build-commit" content="$SHA">
<meta name="robots" content="noindex">
<title>deploy canary</title>
</head>
<body>
<p>deploy canary · run ${RUN:-unknown} · ${SHA:0:12}</p>
</body>
</html>
HTML
echo "built dist/index.html for ${SHA:0:12}"
