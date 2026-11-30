#!/bin/zsh
#
# weekly-disk-cleanup.sh — reclaim disk from caches that regenerate and Trash
# that was already discarded. Nothing it removes is needed. At worst the next
# install or build downloads it again.
#
# Usage: weekly-disk-cleanup.sh [--dry-run] [--no-notify]
#
#   (no args)   clean. Runs weekly via launchd
#               (~/Library/LaunchAgents/com.pieterdejong.weeklycleanup.plist);
#               from a terminal it also prints as it goes. The run's output is
#               appended to the log, and its one-line verdict (reclaimed MB,
#               self-check) is shown as a macOS notification (bin/notify-local).
#               The run, with a RAM section before and after (bin/mem-report,
#               report only), is also saved as a markdown report in
#               ~/dev/audit-reports/weekly-cleanup/ (bin/write-report, D86).
#               Nothing leaves the Mac.
#   --dry-run   show sizes and what each step would run; change nothing,
#               leave the log untouched, write no report, no notification.
#   --no-notify clean and log, but show no notification.
#
# Sections, each independent — one failing (e.g. Docker not running)
# does not stop the others. See docs/maintenance.md for what each step does
# and how to adjust or remove it.
#
# Repo-only, like mac-maintenance.sh: launchd runs this file in place. There is
# no second copy to keep in sync.
#
# Env:  NOTIFY_BIN       the notifier (default: notify-local next to this script)
#       WEEKLY_CHECK_BIN the self-check (default: weekly-cleanup-check next to it)
#       MEM_REPORT_BIN   the RAM section (default: mem-report next to this script)
#       WRITE_REPORT_BIN the report writer (default: write-report next to it)
#       REPORT_DIR       where write-report saves (default: ~/dev/audit-reports)
#       NM_STALE_DAYS    days a ~/dev project must be untouched before its
#                        node_modules is removed (default 60, D47)
#       MAINT_PRETTY     1 or 0: force the terminal view (bin/maint-pretty) on or
#                        off; default on when stdout is a terminal. NO_COLOR and
#                        FORCE_COLOR set its colour (D93).
#
# Exit: 0 done and self-check OK, 1 the self-check found a problem (bin/weekly-cleanup-check),
#       2 bad usage. A notification that cannot be shown never fails the run.

DRY_RUN=false
NOTIFY=true
for arg in "$@"; do
  case "$arg" in
    -n|--dry-run) DRY_RUN=true ;;
    --no-notify) NOTIFY=false ;;
    -h|--help) sed -n '2,/^$/s/^# \{0,1\}//p' "$0"; exit 0 ;;
    *) echo "usage: weekly-disk-cleanup.sh [--dry-run] [--no-notify]" >&2; exit 2 ;;
  esac
done

# launchd starts with a bare PATH, which finds Xcode's old /usr/bin/pip3 (it
# misses pip's current cache layout) and no brew or uv at all. Homebrew first.
export PATH="/opt/homebrew/bin:/opt/homebrew/sbin:$HOME/.local/bin:$PATH"

# nvm-managed npm isn't on launchd's minimal PATH, so load it explicitly
export NVM_DIR="$HOME/.nvm"
[ -s "$NVM_DIR/nvm.sh" ] && \. "$NVM_DIR/nvm.sh"

LOG_FILE="$HOME/.weekly-disk-cleanup.log"
NOTIFY_BIN="${NOTIFY_BIN:-${0:A:h}/notify-local}"
NM_ROOT="$HOME/dev"
NM_STALE_DAYS="${NM_STALE_DAYS:-60}"
# RAM section and markdown report (D86). Resolved here, at top level: inside a
# function zsh's $0 is the function name.
MEM_REPORT_BIN="${MEM_REPORT_BIN:-${0:A:h}/mem-report}"
WRITE_REPORT_BIN="${WRITE_REPORT_BIN:-${0:A:h}/write-report}"

# Terminal view (D93). The run's plain text, which the log, the report, the
# self-check and the notification read, never changes; a terminal sees it drawn
# by bin/maint-pretty (steps [n/N], colour, symbols, heartbeat, summary table).
# Decided once, here: inside the pipe below stdout is no longer the terminal.
PRETTY_BIN="${MAINT_PRETTY_BIN:-${0:A:h}/maint-pretty}"
SELF_PATH="${0:A}"   # inside pretty() $0 would be the function name
case "${MAINT_PRETTY:-}" in
  1) PRETTY=true ;; 0) PRETTY=false ;;
  *) if [ -t 1 ]; then PRETTY=true; else PRETTY=false; fi ;;
esac
[ -x "$PRETTY_BIN" ] || PRETTY=false
if [ -n "${NO_COLOR:-}" ]; then PRETTY_COLOR=--no-color
elif [ -n "${FORCE_COLOR:-}" ] || [ -n "${GITHUB_ACTIONS:-}" ] || [ -t 1 ]; then PRETTY_COLOR=--color
else PRETTY_COLOR=--no-color
fi
pretty() { "$PRETTY_BIN" --steps-from "$SELF_PATH" "$PRETTY_COLOR"; }

# act <cmd...> — every step that changes something goes through here, so
# --dry-run is one switch rather than one per section.
act() {
  if $DRY_RUN; then echo "  would run: $*"; else "$@"; fi
}

# size <path...> — total size of the given paths, "0B" when there are none.
size() {
  [ $# -eq 0 ] && { echo "0B"; return; }
  du -shc "$@" 2>/dev/null | tail -1 | cut -f1
}

has() { command -v "$1" >/dev/null 2>&1; }

# nm_project_root <dir> — the nearest ancestor of <dir> (itself included) that
# holds .git, stopping at $NM_ROOT; <dir> itself when there is none. Staleness
# is judged there, so a workspace like apps/web is active when its repo is.
nm_project_root() {
  local d="$1"
  while [ "$d" != "$NM_ROOT" ] && [ "$d" != "/" ]; do
    [ -e "$d/.git" ] && { echo "$d"; return; }
    d="${d:h}"
  done
  echo "$1"
}

# nm_has_lockfile <dir> <root> — a lockfile in <dir> or an ancestor up to
# <root>, so a reinstall (npm ci, pnpm/yarn/bun install) rebuilds exactly what
# was there.
nm_has_lockfile() {
  local d="$1" f
  while :; do
    for f in package-lock.json npm-shrinkwrap.json pnpm-lock.yaml yarn.lock bun.lock bun.lockb; do
      [ -f "$d/$f" ] && return 0
    done
    { [ "$d" = "$2" ] || [ "$d" = "$NM_ROOT" ] || [ "$d" = "/" ]; } && return 1
    d="${d:h}"
  done
}

# nm_is_stale <root> — no file under <root> (outside node_modules/ and .git/,
# .DS_Store aside) modified in NM_STALE_DAYS days, and no commit in that time.
nm_is_stale() {
  local root="$1" recent last
  recent="$(find "$root" \( -name node_modules -o -name .git \) -prune -o \
    -type f ! -name .DS_Store -mtime -"$NM_STALE_DAYS" -print -quit 2>/dev/null)"
  [ -n "$recent" ] && return 1
  if [ -e "$root/.git" ]; then
    last="$(git -C "$root" log -1 --format=%ct 2>/dev/null)"
    [ -n "$last" ] && [ $(( $(date +%s) - last )) -lt $(( NM_STALE_DAYS * 86400 )) ] && return 1
  fi
  return 0
}

# run_cleanup — the whole run, sections in order. Called once below: printed
# as is for --dry-run, otherwise captured so the same text goes to the log and
# is read back for the self-check and the notification.
run_cleanup() {

echo ""
echo "======================================================"
echo "  Weekly disk cleanup - $(date)$($DRY_RUN && echo '  [DRY RUN]')"
echo "======================================================"
echo "Free before: $(df -h "$HOME" | awk 'NR==2 {print $4}')"
free_kb_before=$(df -k "$HOME" | awk 'NR==2 {print $4}')

# --- Memory before (report only, frees nothing — D86) -----------------------
echo ""
if [ -x "$MEM_REPORT_BIN" ]; then "$MEM_REPORT_BIN" before; else echo "mem-report not found, memory skipped"; fi

# --- npm cache ------------------------------------------------------------
# Verifies integrity, then wipes ~/.npm/_cacache (every package tarball
# ever downloaded). Fully safe: npm re-downloads on the next install.
echo ""
echo "--- npm cache ---"
echo "Before: $(size "$HOME/.npm")"
if has npm; then
  act npm cache verify
  act npm cache clean --force
  $DRY_RUN || echo "After:  $(size "$HOME/.npm")"
else
  echo "npm not found on PATH, skipped"
fi

# --- npx cache ------------------------------------------------------------
# npx installs every package it runs into ~/.npm/_npx/<hash>/, and
# `npm cache clean` above does not touch that folder (1.5G on 2026-11-08).
# Entries untouched 7+ days (the m+7 glob qualifier) are removed, except one
# whose path is on a running process's command line, such as an MCP server
# started with npx. Worst case, the next `npx` run downloads the package again.
# Needs no npm on PATH, so it runs even when the npm step is skipped.
echo ""
echo "--- npx cache (untouched 7+ days, not in use) ---"
echo "Before: $(size "$HOME/.npm/_npx")"
npx_old=()
npx_procs="$(ps -axo command= 2>/dev/null)"
for d in "$HOME/.npm/_npx"/*(N/m+7); do
  if [[ "$npx_procs" == *"$d"* ]]; then echo "in use, kept: ${d:t}"; continue; fi
  npx_old+=("$d")
done
echo "Stale: ${#npx_old}"
(( ${#npx_old} )) && act rm -rf $npx_old
$DRY_RUN || echo "After:  $(size "$HOME/.npm/_npx")"

# --- pip cache --------------------------------------------------------------
# Wipes pip's downloaded wheel/sdist cache. Fully safe: pip re-downloads
# on the next install.
echo ""
echo "--- pip cache ---"
echo "Before: $(size "$HOME/Library/Caches/pip")"
if has pip3; then
  act pip3 cache purge
  $DRY_RUN || echo "After:  $(size "$HOME/Library/Caches/pip")"
else
  echo "pip3 not found on PATH, skipped"
fi

# --- pip-tools cache --------------------------------------------------------
# pip-compile's own download cache, separate from pip's and never purged by
# `pip3 cache purge`. Refilled on the next compile.
echo ""
echo "--- pip-tools cache ---"
piptools=("$HOME/Library/Caches/pip-tools"/*(N))
echo "Before: $(size $piptools)"
[ -n "$piptools" ] && act rm -rf "$HOME/Library/Caches/pip-tools"/*(N)
$DRY_RUN || echo "After:  $(size "$HOME/Library/Caches/pip-tools"/*(N))"

# --- uv cache ---------------------------------------------------------------
# `prune` (not `clean`) drops only entries no longer referenced, so
# environments uv is managing keep working offline.
echo ""
echo "--- uv cache ---"
if has uv; then
  echo "Before: $(size "$(uv cache dir 2>/dev/null)")"
  act uv cache prune
  $DRY_RUN || echo "After:  $(size "$(uv cache dir 2>/dev/null)")"
else
  echo "uv not found on PATH, skipped"
fi

# --- Homebrew ---------------------------------------------------------------
# Removes old formula versions and the download cache. Safe: brew
# re-downloads on demand. `brew autoremove` is deliberately not here — see IDEAS.
echo ""
echo "--- Homebrew cleanup ---"
if has brew; then
  echo "Before: $(size "$(brew --cache)")"
  act brew cleanup -s --prune=all
  $DRY_RUN || echo "After:  $(size "$(brew --cache)")"
else
  echo "brew not found on PATH, skipped"
fi

# --- Stale node_modules -----------------------------------------------------
# Removes a ~/dev project's node_modules once the project has been untouched
# for NM_STALE_DAYS (60) days and has a lockfile, so a reinstall rebuilds
# exactly what was there (D47, amending D27). Untouched means no file outside
# node_modules/ and .git/ modified and no commit, judged at the git root.
# Top-level folders only (-prune); find never follows a symlink. Runs before
# the pnpm prune, so the store can drop what these folders referenced.
echo ""
echo "--- Stale node_modules (~/dev projects untouched ${NM_STALE_DAYS}+ days) ---"
nm_all=(${(f)"$(find "$NM_ROOT" -name node_modules -type d -prune 2>/dev/null)"})
echo "Before: $(size $nm_all) in ${#nm_all} folders"
nm_stale=0; nm_active=0; nm_nolock=0
for nm in $nm_all; do
  nm_dir="${nm:h}"; nm_root="$(nm_project_root "$nm_dir")"
  if ! nm_has_lockfile "$nm_dir" "$nm_root"; then nm_nolock=$((nm_nolock + 1)); continue; fi
  if ! nm_is_stale "$nm_root"; then nm_active=$((nm_active + 1)); continue; fi
  echo "stale: $(size "$nm")  ${nm#$NM_ROOT/}"
  nm_stale=$((nm_stale + 1))
  # Last check before the rm: a real directory named node_modules under NM_ROOT.
  [[ "$nm" == "$NM_ROOT"/*/node_modules && ! -L "$nm" ]] && act rm -rf "$nm"
done
echo "Stale: $nm_stale · kept (active): $nm_active · kept (no lockfile): $nm_nolock"
$DRY_RUN || echo "After:  $(size ${^nm_all}(N))"

# --- pnpm store -------------------------------------------------------------
# Removes package versions no longer referenced by any known project. Its
# reference tracking can go stale if node_modules was ever deleted by hand, in
# which case it reports "0 removable" — expected, not a bug.
echo ""
echo "--- pnpm store prune ---"
if has pnpm; then
  act pnpm store prune
else
  echo "pnpm not found on PATH, skipped"
fi

# --- Xcode DerivedData ------------------------------------------------------
# Xcode's build cache; rebuilt on the next build.
echo ""
echo "--- Xcode DerivedData ---"
derived=("$HOME/Library/Developer/Xcode/DerivedData"/*(N))
echo "Before: $(size $derived)"
[ -n "$derived" ] && act rm -rf "$HOME/Library/Developer/Xcode/DerivedData"/*(N)

# --- App-updater leftovers ---------------------------------------------------
# Electron/Squirrel apps (Slack, Notion, Cursor, Claude, …) download each update
# into ~/Library/Caches/<id>.ShipIt or <name>-updater and leave it there after
# installing. Sparkle apps (Codex/ChatGPT, WhatsApp, iTerm2, …) do the same under
# ~/Library/Caches/<id>/org.sparkle-project.Sparkle/Installation/<random>/.
# Only folders untouched for 3+ days are removed (the m+3 glob qualifier), so an
# update staged for the next relaunch is left alone. Worst case, the app
# downloads the update again.
echo ""
echo "--- App-updater leftovers (untouched 3+ days) ---"
updaters=("$HOME/Library/Caches"/*.ShipIt(N/m+3) "$HOME/Library/Caches"/*-updater(N/m+3) "$HOME/Library/Caches"/*/org.sparkle-project.Sparkle/Installation/*(N/m+3))
echo "Before: $(size $updaters)"
[ -n "$updaters" ] && act rm -rf "$HOME/Library/Caches"/*.ShipIt(N/m+3) "$HOME/Library/Caches"/*-updater(N/m+3) "$HOME/Library/Caches"/*/org.sparkle-project.Sparkle/Installation/*(N/m+3)

# --- Headless Chrome leftover profiles ----------------------------------------
# Each headless Chrome run makes a throwaway profile at
# ~/Library/Caches/Google/Chrome-headless/scoped_dir<random>/ and deletes it on
# a clean exit. Killed runs leave it behind: 2372 of them (1.6G) had piled up by
# 2026-11-08. Folders untouched for 3+ days are removed. The whole step is
# skipped while any process with --headless on its command line is running, so
# a live session's profile is never removed from under it.
echo ""
echo "--- Headless Chrome leftover profiles (untouched 3+ days) ---"
hc_old=("$HOME/Library/Caches/Google/Chrome-headless"/scoped_dir*(N/m+3))
if [[ "$(ps -axo command= 2>/dev/null)" == *--headless* ]]; then
  echo "a --headless process is running — skipped"
else
  echo "Before: $(size $hc_old) in ${#hc_old} folders"
  (( ${#hc_old} )) && act rm -rf $hc_old
fi

# --- Library caches: files untouched 30+ days ---------------------------------
# Every folder in ~/Library/Caches, not only the ones named above: files not
# modified for 30+ days are deleted, nothing newer. A folder in which a process
# of this user holds a file open (lsof, so a running Spotify or browser) is
# skipped whole, since deleting under a running app can break it until it
# restarts. mac-maintenance.sh clears whole folders by hand, to Trash.
# lsof reports resolved paths (/private/var/…), hence `cd -P`.
echo ""
echo "--- Library caches: files untouched 30+ days (folders in use skipped) ---"
LSOF="${LSOF:-/usr/sbin/lsof}"
lib_caches="$HOME/Library/Caches"
echo "Before: $(size "$lib_caches")"
caches_real="$(cd -P "$lib_caches" 2>/dev/null && pwd)"
caches_busy=""
[[ -n "$caches_real" && -x "$LSOF" ]] && \
  caches_busy="$("$LSOF" -w -u "$(id -u)" -Fn 2>/dev/null | sed -n "s#^n$caches_real/\([^/]*\).*#\1#p" | sort -u)"
lc_files=0; lc_busy=0
for entry in "$lib_caches"/*(N/); do
  if print -r -- "$caches_busy" | grep -qxF -- "${entry:t}"; then
    lc_busy=$((lc_busy + 1)); echo "in use, kept: ${entry:t}"; continue
  fi
  n="$(find "$entry" -xdev -type f -mtime +30 2>/dev/null | wc -l | tr -d ' ')"
  (( n )) || continue
  lc_files=$((lc_files + n))
  act find "$entry" -xdev -type f -mtime +30 -delete 2>/dev/null
done
echo "Old files: $lc_files · folders in use: $lc_busy"
$DRY_RUN || echo "After:  $(size "$lib_caches")"

# --- Old mac-maintenance.sh logs ---------------------------------------------
# mac-maintenance.sh writes a new ~/maintenance-YYYYMMDD.log every run and
# nothing else prunes them.
echo ""
echo "--- Old maintenance-*.log files (30+ days) ---"
echo "Files:  $(find "$HOME" -maxdepth 1 -name 'maintenance-*.log' -mtime +30 2>/dev/null | wc -l | tr -d ' ')"
act find "$HOME" -maxdepth 1 -name 'maintenance-*.log' -mtime +30 -delete

# --- Docker ------------------------------------------------------------------
# Removes every image no container uses (running or stopped), all build cache
# and unused networks, then trims the Colima VM disk so macOS gets the space
# back; without the trim the disk image never shrinks. Containers and volumes
# are never pruned: a stopped container keeps its image, a volume holds data.
# Colima is started on demand, so it is usually stopped at 09:00 (13 of 15 runs
# skipped this step before 2026-11-09). If it is stopped, the step starts it,
# prunes, and stops it again. Starting it also restarts containers that have a
# restart policy (a local Supabase stack) until the stop. A Colima that was
# already running is left running.
echo ""
echo "--- Docker (unused images, build cache) ---"
colima_started=false
docker_up=false
if has docker && docker info >/dev/null 2>&1; then
  docker_up=true
elif has docker && has colima; then
  if $DRY_RUN; then
    echo "  would run: colima start"; docker_up=true; colima_started=true
  elif colima start >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
    echo "Colima was stopped: started for the prune"; docker_up=true; colima_started=true
  else
    echo "colima start failed, skipped"
  fi
fi
if $docker_up; then
  $DRY_RUN || echo "Before: $(docker system df --format '{{.Type}} {{.Size}}' 2>/dev/null | tr '\n' ' ')"
  act docker image prune -a -f
  act docker builder prune -a -f
  act docker network prune -f
  has colima && act colima ssh -- sudo fstrim -a
  $DRY_RUN || echo "After:  $(docker system df --format '{{.Type}} {{.Size}}' 2>/dev/null | tr '\n' ' ')"
  if $colima_started; then
    if $DRY_RUN; then act colima stop
    elif colima stop >/dev/null 2>&1; then echo "Colima stopped again"
    else echo "colima stop failed — Colima left running"
    fi
  fi
else
  echo "Docker daemon not running, skipped"
fi

# --- Trash ---------------------------------------------------------------
# Permanently deletes items in ~/.Trash older than 7 days. The 7-day
# buffer means anything trashed this week survives until next week's run,
# so an accidental delete still has a recovery window. Age is -ctime, not
# -mtime: moving a file to Trash keeps its mtime (an old movie trashed today
# would be purged at once) but sets its ctime, so ctime is "time in Trash".
# ~/.Trash is TCC-protected: a plain launchd agent has no Full Disk Access,
# so `ls` fails with "Operation not permitted". The step then says so and is
# skipped, instead of printing empty sizes (docs/maintenance.md).
echo ""
echo "--- Trash (items older than 7 days) ---"
if ! ls "$HOME/.Trash" >/dev/null 2>&1; then
  echo "no Full Disk Access to ~/.Trash (launchd) — skipped; run from a terminal to sweep it"
else
  echo "Before: $(size "$HOME/.Trash")"
  echo "Items:  $(find "$HOME/.Trash" -mindepth 1 -maxdepth 1 -ctime +7 2>/dev/null | wc -l | tr -d ' ')"
  act find "$HOME/.Trash" -mindepth 1 -maxdepth 1 -ctime +7 -exec rm -rf {} +
  $DRY_RUN || echo "After:  $(size "$HOME/.Trash")"
fi

# ============================================================================
# IDEAS (commented out, not yet enabled)
#
# Candidates that each carry a real cost, so none runs unattended. Uncomment a
# block to turn it on.
# ============================================================================

# --- brew autoremove ---------------------------------------------------------
# Removes formulae installed only as dependencies that nothing needs anymore.
# Not live: it also removes a dependency you started using directly without
# `brew install`-ing it yourself.
# echo "--- brew autoremove ---"
# act brew autoremove

# --- Unavailable simulators ----------------------------------------------------
# Removes simulator runtimes for OS versions no longer installed. Simulators
# reinstall via Xcode, but that is a multi-GB download.
# echo "--- Unavailable simulators ---"
# has xcrun && act xcrun simctl delete unavailable

# --- Stray .DS_Store files ----------------------------------------------------
# Purely cosmetic Finder metadata files, regenerate instantly. Scoped to
# $HOME only (not system-wide) to keep this low-risk.
# echo "--- .DS_Store cleanup ---"
# act find "$HOME" -name .DS_Store -delete

# --- Large, stale file report (non-destructive) -------------------------------
# Just logs files over 1GB untouched in 90+ days for manual review — never
# deletes anything. Meant to surface future candidates (e.g. old downloads)
# without ever touching personal content automatically.
# echo "--- Large files (>1GB, untouched 90+ days) ---"
# find "$HOME" -size +1G -mtime +90 -not -path "*/Library/*" 2>/dev/null

# --- Aggressive Docker prune (DESTRUCTIVE — more than the live prune above) --
# The live Docker section above prunes unused images and build cache but never
# containers or volumes. This is the aggressive version used for a one-off
# manual cleanup in August 2026: it also removes stopped containers, and
# --volumes removes unused volumes (which may hold database data etc). Only
# run this deliberately, not on an unattended weekly schedule.
# if has docker && docker info >/dev/null 2>&1; then
#   act docker system prune -a --volumes -f
# fi

# --- Re-downloadable but expensive -------------------------------------------
# Safe to delete, but each costs a large download or a broken run until it is
# fetched again, so they stay manual: ~/.cache/huggingface (models),
# ~/Library/Caches/ms-playwright (browsers; tests fail until
# `npx playwright install`), Claude's vm_bundles, old ~/.nvm versions, and
# .venv in projects. (Project node_modules went live behind a 60-day and
# lockfile guard: the "Stale node_modules" step above, D47.)

# --- Messaging app caches — NOT SCRIPTABLE SAFELY ----------------------------
# Messaging apps typically keep account/message state and cached media in the
# same files inside one Group Container, so there is no safe blanket filesystem
# delete — removing the cache means removing history. Clear these from inside
# the app's own storage settings instead, never from a script.

# --- Cloud-drive local mirrors — NOT SCRIPTABLE, GUI SETTING -----------------
# A sync client set to mirror rather than stream keeps a full local copy of
# content that is already in the cloud, which can dominate disk usage. The fix
# is the client's own preference (mirror → stream), not a command: deleting the
# mirrored files directly would propagate the deletion upstream.

# --- Memory after --------------------------------------------------------------
echo ""
if [ -x "$MEM_REPORT_BIN" ]; then "$MEM_REPORT_BIN" after; else echo "mem-report not found, memory skipped"; fi

echo ""
echo "Free after: $(df -h "$HOME" | awk 'NR==2 {print $4}')"
if ! $DRY_RUN; then
  free_kb_after=$(df -k "$HOME" | awk 'NR==2 {print $4}')
  # One line a human can grep for; the dashboard sums the per-section sizes.
  echo "Reclaimed: $(( (free_kb_after - free_kb_before) / 1024 )) MB"
fi
echo "Done: $(date)"

}  # end run_cleanup

# --- Output --------------------------------------------------------------------
# --dry-run prints only. A real run is captured into one per-run file first —
# a tee into the log is asynchronous, so the run could not be read back
# reliably — then self-checked, appended to the log (trimmed to 1000 lines
# before, not after, so the trim never races this run's lines), and summed up
# in a notification. A terminal run also prints as it goes.
if $DRY_RUN; then
  if $PRETTY; then run_cleanup 2>&1 | pretty; else run_cleanup; fi
  exit 0
fi

[ -f "$LOG_FILE" ] && tail -n 1000 "$LOG_FILE" > "$LOG_FILE.tmp" && mv "$LOG_FILE.tmp" "$LOG_FILE"
RUN_OUT="$(mktemp "${TMPDIR:-/tmp}/weekly-disk-cleanup.XXXXXX")"
trap 'rm -f "$RUN_OUT"' EXIT
if $PRETTY; then
  # One maint-pretty for the run, the self-check and the report line, so its
  # summary table comes last and counts the self-check. It reads a FIFO on
  # fd 3; the shell waits for it before the notification.
  PRETTY_FIFO="$(mktemp -u "${TMPDIR:-/tmp}/weekly-disk-cleanup-view.XXXXXX")"
  mkfifo "$PRETTY_FIFO"
  pretty < "$PRETTY_FIFO" & pretty_pid=$!
  exec 3> "$PRETTY_FIFO"
  rm -f "$PRETTY_FIFO"
  run_cleanup 2>&1 | tee "$RUN_OUT" >&3
elif [ -t 1 ]; then
  run_cleanup 2>&1 | tee "$RUN_OUT"
else
  run_cleanup > "$RUN_OUT" 2>&1
fi
# Self-check (bin/weekly-cleanup-check): every step ran, no error lines, the
# summary lines are there, a Colima this run started was stopped. Its verdict
# goes into the log, the notification and the exit code, so `launchctl print`
# shows a bad run too.
CHECK_BIN="${WEEKLY_CHECK_BIN:-${0:A:h}/weekly-cleanup-check}"
CHECK_OUT="$(mktemp "${TMPDIR:-/tmp}/weekly-disk-cleanup-check.XXXXXX")"
trap 'rm -f "$RUN_OUT" "$CHECK_OUT"' EXIT
if [ -x "$CHECK_BIN" ]; then
  "$CHECK_BIN" --run "$RUN_OUT" > "$CHECK_OUT" 2>&1; check_rc=$?
else
  printf '%s\n' "--- Self-check ---" "PROBLEM: $CHECK_BIN not found" "Self-check: 1 problem(s)" > "$CHECK_OUT"; check_rc=1
fi
{ echo ""; cat "$CHECK_OUT"; } >> "$RUN_OUT"
if $PRETTY; then { echo ""; cat "$CHECK_OUT"; } >&3
elif [ -t 1 ]; then echo ""; cat "$CHECK_OUT"
fi
cat "$RUN_OUT" >> "$LOG_FILE"

# The same run as a dated markdown report beside the other reports
# (~/dev/audit-reports/weekly-cleanup/, mode 600; bin/write-report, D86). The
# log stays: weekly-cleanup-check, maintenance-status and the daily report read it.
REPORT_PATH=""
if [ -x "$WRITE_REPORT_BIN" ]; then
  REPORT_PATH="$("$WRITE_REPORT_BIN" weekly-cleanup "Weekly disk cleanup" "$RUN_OUT")" || REPORT_PATH=""
fi
if $PRETTY; then
  [ -n "$REPORT_PATH" ] && echo "Report: $REPORT_PATH" >&3
  exec 3>&-
  wait "$pretty_pid" 2>/dev/null
elif [ -t 1 ] && [ -n "$REPORT_PATH" ]; then
  echo "Report: $REPORT_PATH"
fi

if $NOTIFY; then
  "$NOTIFY_BIN" "Weekly disk cleanup" \
    "$(grep -m1 '^Reclaimed: ' "$RUN_OUT" || echo finished) · $(grep -m1 '^Memory (after): ' "$RUN_OUT" | sed 's/^Memory (after): /RAM /' || true) · $(grep -m1 '^Self-check: ' "$CHECK_OUT") — ${REPORT_PATH:-~/.weekly-disk-cleanup.log}" || true
fi
exit "$check_rc"
