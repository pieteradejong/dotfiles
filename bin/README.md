# `bin/` — executables on `PATH`

This directory is on `PATH`, set in `shell/.zshrc`:

```zsh
export PATH="$HOME/dev/dotfiles/bin:$PATH"
```

Everything here is executable and self-contained; nothing needs `source`-ing from
a shell rc file. Files are run **in place** out of the repo — there is no second
copy in `~` to keep in sync, so an edit here takes effect immediately. That is the
opposite of most of this repo, where the live file in `~` is what the system reads
and the repo holds a copy (see [docs/system-overview.md](../docs/system-overview.md)).

| Script | What it is |
|---|---|
| [`llm`](../docs/llm.md) | Run a prompt against a local model. Never the cloud. |
| `weekly-disk-cleanup.sh` | Reclaims disk from caches that regenerate (npm and npx, pip, pip-tools, uv, Homebrew, pnpm, Xcode, Squirrel and Sparkle app-updater leftovers, headless Chrome leftover profiles, files untouched 30+ days in any `~/Library/Caches` folder no app holds open), Docker images no container uses plus build cache (starting a stopped Colima for it and stopping it after), Trash older than 7 days, and the `node_modules` of `~/dev` projects untouched for 60+ days that have a lockfile (D47). Runs weekly via launchd, which points at this path; `--dry-run` shows what it would do. Every real run ends with `weekly-cleanup-check` on its own output. It is logged to `~/.weekly-disk-cleanup.log`, saved as a markdown report with RAM before and after (`mem-report`, `write-report`, D86), and shown as a notification (`--no-notify` to skip). It exits 1 when that check finds a problem. See [docs/maintenance.md](../docs/maintenance.md). |
| `pwd-gen` | Generates strong passwords (default: 20 characters, every class present, symbols from the website-safe set `!@#$%*-_`; `--symbols SET` for any other set) and passphrases (`-w 6`: six words from the EFF large wordlist in `config/pwd-gen/wordlist.txt`; a word that contains the separator is never drawn). Prints the password on stdout and its exact entropy in bits on stderr; `--copy` sends it to the clipboard, prints nothing, and clears the clipboard after 30 s if it is unchanged (`--clear-after S`). Runs as `python3 -I`, and the wordlist is SHA-256-pinned. Flags for sites with rules: `-l`, `--no-symbols`, `--symbols SET`, `--no-ambiguous`, `-n`. Generates only — never stores one; the password manager is the store. Python, stdlib only (`secrets`). Goal and threat model: [`docs/pwd-gen.md`](../docs/pwd-gen.md). Decisions D38, D82, D83. |
| `rcdev` | Always-on Claude Code Remote Control server rooted at `~/dev`, run by launchd (`rcdev install`, `rcdev status`). See [docs/maintenance.md](../docs/maintenance.md#remote-control-server-rcdev). |
| `whatsup` | What is going on in the project you are in, on one screen: git state and last commits, the decision log's last entry and open `Verified` items, the changelog's `[Unreleased]` block, open TODO items, known-vulnerable dependencies from the newest dotaudit report (D92), and what the current Claude Code session changed without a changelog line. `--brief` is what the `SessionStart` hook prints; outside a repo it shows the workspace TODO and recently active repos (`--all` scans every repo). Read-only. Rules: `docs/policy/repo-standards.md` § Changelog. |
| `doc-dupes` | Duplicate and near-duplicate entries in the repo's `TODO.md`, decision log and `CHANGELOG.md`: the same TODO item twice (also once ticked, also shared with `~/dev/TODO.md` under `--workspace`), two decision entries with one number or alike titles, a changelog line repeated inside `[Unreleased]` or already released. One finding per line, `path:line kind text`; `--quiet` is what the Stop hook calls, `--all` what the weekly audit calls (`docs-redundant`). Read-only, always exits 0. Rules: `docs/policy/ai-instructions.md` § Logs are checked for redundancy. |
| `maintenance-app` | Opens the control room's Maintenance tab (D100; it was its own app, D71): today's Needs action, a jobs × 30 days grid, the backup targets (D72), trends, each day's report, *today so far*. A shim until 2026-12-04, then archived. [docs/maintenance.md](../docs/maintenance.md#daily-report-and-web-app). |
| `flows` | Regenerates and opens the backup and maintenance flows page (`scripts/flows-map.py`, D89). It shows a flow map, a Scripts graph and a Run history (D95), a schedule, a coverage matrix and maintenance cards, with a *Needs attention* list on top. The page is a local file in `~/dev/audit-reports/flows/`, mode 600, with no external URL. `--no-open` writes it without opening it; `--stdout`/`--json` write nothing. |
| `control-room` | One local app for agents, launchd and maintenance (`scripts/app/control-room.py`, D100). Tabs: Home (what needs you, from all three), Agents (Claude Code sessions 🟡 waiting / 🔵 busy / idle and every launch agent, refreshed every 5 s, D96), Launchd (our agents with schedule, last run and register flags; flagged plists), Models (local models in memory, Ollama's installed models against the lineup, the Hugging Face cache, D101), Maintenance, Flows. Read-only, `127.0.0.1` behind a token. Always on as launchd `com.pieterdejong.controlroom` on port 8750; open it with `open "$(control-room --port 8750 --token-file ~/.config/control-room/token --print-url)"`. `--print-url /launchd` for a tab, `--json` for the agents data. [docs/maintenance.md](../docs/maintenance.md#control-room). |
| `agents-app` | Opens the control room's Agents tab (D100; it was its own app, D96). A shim until 2026-12-04, then archived. |
| `notes-app` | Local, read-only full-text search over `~/notes` (`scripts/notes-app.py`): AND across terms, `"phrases"`, title matches first, highlighted snippets. Serves `127.0.0.1` on a free port behind a per-run token and writes nothing; `--notes DIR` for another folder. Always on: launchd `com.pieterdejong.notesapp` at `127.0.0.1:8749` with `--token-file` (D81); `--print-url` gives the bookmark. Decisions D73, D81; [docs/maintenance.md](../docs/maintenance.md#notes-search). |
| `maintenance` | How the Mac is doing right now, on one screen, in a few seconds. Read-only. It opens with **DO NOW**: up to five actions that speed the Mac up now, biggest gain first, each with a command to copy and none run. They cover an app holding ≥ 3 GB across its processes, idle Ollama models, an idle Colima, heavy swap or compression (restart after 7+ days up), a process hogging a core, low disk and heat (D105). Then the sections: uptime and load against the cores, CPU use with the five busiest processes (executable name only), memory (`mem-report`), loaded Ollama models (`llm-unload-idle.sh --dry-run`, which unloads nothing), free disk, thermal state, and the `maintenance-status` summary. Of `maintenance-status`, only a count of findings is shown, never the finding lines. Drawn by `maint-pretty` on a terminal; `--plain` or a pipe gives plain text. `--disk` adds the ten largest home folders (slow). Writes no log or file. Exit 0; 2 on bad usage. See [docs/maintenance.md](../docs/maintenance.md#quick-look-maintenance). |
| `maint-pretty` | The terminal view of `weekly-disk-cleanup.sh` and `mac-maintenance.sh` (D93). It reads their plain output on stdin and prints `▶ [n/N]` steps with category emoji, `✓`/`▷`/`✗` results with the space freed and the time, a heartbeat after 10 s of silence, bars for disk, memory and size lists, collapsed long lists, and a closing table with the counts. `--steps-from SCRIPT` numbers the steps, and `--color`/`--no-color` comes from the caller. `MAINT_PRETTY_FULL=1` collapses nothing. It never changes what the log reads, and it drains its input even when it fails. Exit 0; 2 on bad usage. See [docs/maintenance.md](../docs/maintenance.md#reading-the-output-in-a-terminal). |
| `mem-report` | Prints a read-only RAM section: pressure level, total, free + inactive, wired, compressed, swap used, and the five processes using the most memory (name only). `mem-report [LABEL]` ends in `Memory[ (LABEL)]: <level>, swap <N> MB`. Frees nothing (no `purge`, D86). A missing tool prints `skipped`. Exit 0; 2 on bad usage. |
| `write-report` | `write-report JOB TITLE RUN_FILE` saves one captured run as `~/dev/audit-reports/JOB/JOB-YYYY-MM-DD-HHMMSS.md` (`REPORT_DIR` overrides the base): a summary of its verdict lines, then the run in a fenced block. Folder mode 700, file mode 600. Prints the path. Used by `weekly-disk-cleanup.sh` and `mac-maintenance.sh` (D86). Exit 0; 1 when it cannot write; 2 on bad usage. |
| `notify-local` | Shows a macOS notification: `notify-local TITLE MESSAGE`. Both are passed to `osascript` as arguments, never as AppleScript source. The maintenance jobs call it with their one-line verdict at the end of every real run; nothing leaves the Mac. Exit 0, also when `osascript` is missing; 2 on bad usage. Decision D60. |
| `maintenance-status` | One read-only line on the scheduled jobs: the weekly cleanup's Self-check verdict, the security audit's FAIL count, and the newest daily report's to-act count (D70; `overdue` after 2 days), and any other `com.pieterdejong.*` launchd job whose last run failed. A log older than 8 days reads `overdue`. Below that line, one `✗`/`⚠` line per finding that needs action: secret files on disk from a live scan with the audit's section-6 rules (`security/lib/loose-files.sh`), and the latest audit report's FAILs. Red on a terminal (`NO_COLOR` turns it off). `--quiet` prints nothing when all is well. Printed by the SessionStart hook, by `whatsup` at the workspace root, and before the first prompt of every new terminal (`shell/.zshrc`). About 1 s. Always exits 0. Decisions D60, D62; what to do with each line: [docs/warnings-runbook.md](../docs/warnings-runbook.md). |
| `weekly-cleanup-check` | Checks a `weekly-disk-cleanup.sh` run: every step heading of the script appeared, no error lines, the summary lines are there, and a Colima the run started was stopped. With no arguments it checks the last run in `~/.weekly-disk-cleanup.log` and flags a log older than 8 days (the launchd job is not running); `--run FILE` checks one captured run. Prints `ok:`/`PROBLEM:` lines and `Self-check: OK` or `Self-check: N problem(s)`; exit 0, 1 on a problem, 2 on bad usage. The weekly script runs it at the end of every real run, and `mac-maintenance.sh` prints it. See [docs/maintenance.md](../docs/maintenance.md#weekly-disk-cleanup). |
| `media-backup` | Backs up all personal media to S3 by hand, in one command: the convo recordings, then every video and non-convo audio file. A thin wrapper over the private media repo's `backup-convos-to-s3.sh` and `backup-media-to-s3.sh`, which hold the bucket, the roots and the logic. Dry run by default; `--offline` (no AWS calls); `--execute` runs under `caffeinate -i` and logs to `~/.cache/media-video-backup/upload-<ts>.log`. Exit 1 if any step fails. Never deletes, only reads originals. `MEDIA_REPO` overrides the repo path. See [docs/maintenance.md](../docs/maintenance.md#media-backup-to-s3-manual). Decision D46. |
| `deploy` | One command from the repo you are in to GitHub, Vercel production and its portfolio page. It runs every read-only check first (branch, clean tree, skip list, owner, CI, `./test.sh`, the security sweep and audit, the ship preflight, `vercel-project check`), then, on one confirmation or `--yes`: creates a PRIVATE repo if none exists, pushes through the gate, waits until production serves the commit, and refreshes padj for a listed public repo. `--dry-run` prints the plan. See [docs/deploy-pipeline.md](../docs/deploy-pipeline.md) § 5. Decision D102. |
| `vercel-project` | Gives the repo you are in its own Vercel project, set up the one way every project deploys: Git integration, GitHub deployments on, previews protected, and production held until `tests` and `security` pass (Deployment Checks). `init` (with `--dry-run`), `check` (exit 1 on drift). It refuses repos it does not own and uses the `vercel` CLI's own login. See [docs/deploy-pipeline.md](../docs/deploy-pipeline.md). Decision D42. |

## `bin/` vs `scripts/`

`scripts/` is management tooling for this repo itself — `sync-dotfiles.sh`,
`dev-audit.sh`, the `test-*.sh` suites. It is deliberately **not** on `PATH`;
putting it there would turn every one of those into a global command.

`bin/` is the PATH directory: general-purpose commands meant to be typed.

## Testing

`zsh -n` syntax checks plus behavioral tests run from the repo root:

```zsh
./test.sh zsh-syntax
./test.sh bin
./test.sh pwdgen     # pwd-gen: contract, randomness, isolation, wordlist pin, clipboard clear; fake pbcopy/pbpaste
```

The zsh scripts are not covered by the `shellcheck` suite — shellcheck does not
parse zsh. `weekly-disk-cleanup.sh` is never executed by the tests (it deletes
things); it is asserted statically instead, plus `--dry-run` with a stub notifier.
`pwd-gen` is Python and is linted by `ruff` (`./test.sh ruff`).

## Attribution

`config/pwd-gen/wordlist.txt` is the [EFF large wordlist](https://www.eff.org/dice) by the
Electronic Frontier Foundation, licensed [CC BY 3.0](https://creativecommons.org/licenses/by/3.0/),
with the dice numbers stripped and nothing else changed.

