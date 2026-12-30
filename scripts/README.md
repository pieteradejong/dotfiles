# `scripts/` — small tools that compose

Management and maintenance tooling for this Mac, `~/dev` and this repo. Not on `PATH` — see
[`bin/README.md`](../bin/README.md) for why, and for the commands that are.

## The objective

`scripts/` holds scripts **in whatever language suits the job**, each with **one specific
purpose**, built to be **combined** rather than grown. A new need is met by a new small script,
or by a composer that calls existing ones — not by another subcommand on a big one.

Every script, whatever it is written in, keeps the same contract:

| # | Rule | Why |
|---|---|---|
| 1 | **One purpose**, stated in one line at the top of the file | if the line needs "and", it is two scripts |
| 2 | **Header comment is the documentation**: purpose, usage lines, flags, exit codes, env overrides | `--help` prints it; nothing else has to be kept in sync |
| 3 | **`-h`/`--help`** prints the header and exits 0 | discoverable without reading source |
| 4 | **Exit codes**: `0` ok · `1` findings / failure · `2` bad usage | a composer branches on the code, not on parsing text |
| 5 | **Data on stdout, diagnostics on stderr**; `--quiet` for problems only | pipes carry results, not noise |
| 6 | **Machine-readable output is a file or stream the caller names** (`--out`, TSV/JSON) — and the script prints the path it wrote | callers never reconstruct another script's filenames |
| 7 | **Read-only by default.** Anything that changes state needs an explicit flag (`--apply`, `--execute`) and supports a dry run | safe to run, safe to compose, safe to schedule |
| 8 | **Locations resolve relative to the script** (`$SCRIPT_DIR`), and every external location is an env-var override | runs from anywhere; tests point it at a sandbox |
| 9 | **No personal values.** This repo is public: no emails, hosts, real paths. Private values come from `private/` or the environment | see [policy](../docs/policy/security-and-privacy.md) |
| 10 | **Each script has a test** (`test-<name>.*`) wired into [`../test.sh`](../test.sh), and a linter for its language | CI runs exactly `./test.sh`, monthly (D121) |

### Languages

Pick the language that fits the job, not the one the directory already uses:

| Language | Use for | Shebang | Lint in `test.sh` |
|---|---|---|---|
| bash (3.2-compatible) | gluing CLI tools, git, launchd jobs | `#!/usr/bin/env bash` | `shellcheck` |
| zsh | only when zsh-specific; prefer bash here | `#!/usr/bin/env zsh` | `zsh -n` |
| Python 3 (stdlib only) | parsing, JSON/TSV transforms, anything with data structures | `#!/usr/bin/env python3` | `ruff` (`PYTHON_FILES` in `test.sh`) |
| others (Swift, Go…) | only with a clear reason, e.g. a macOS API | — | add to `test.sh` in the same commit |

No script may require an install step beyond what [`tools/Brewfile`](../tools/Brewfile) provides.
A Python script uses the standard library only, so it needs no venv.

### Layout

```
scripts/
  <name>.<ext>          one executable per purpose
  <name>/               modules and helpers that belong to exactly one script
  lib/                  helpers shared by several scripts   (not yet needed)
  test-<name>.<ext>     the test for <name>
  test/                 integration tests that are not tied to one script
  app/                  the control room (D100): its one command, control-room.py, and the modules it
                        imports by name (underscore names, D125), with its test beside it
```

## What is here

### Tools

| Script | Lang | Purpose | Mode | Test |
|---|---|---|---|---|
| [`dev-audit.sh`](dev-audit.sh) (`dotaudit`) | bash | audit every git repo under `~/dev`: git hygiene, policy, privacy, disk, gate, launchd, and (D87) deps, deploy, quality | read-only | `test-dev-audit.sh` |
| [`audit/`](audit/) | bash | `dev-audit.sh`'s modules (`10-`…`90-*.sh`), shared `lib.sh`, and `render-report.sh` (TSV → markdown) | sourced / read-only | via `test-dev-audit.sh` |
| [`github-security-sweep.sh`](github-security-sweep.sh) | bash | GitHub-side protection on every owned repo: secret scanning, Dependabot alerts, CodeQL default setup, private vulnerability reporting, token default, `baseline-main` ruleset (D106) | dry run · `--check` · `--apply` · `--only` · `--pushed-since` | `test-security-tools.sh` |
| [`containers-doctor.sh`](containers-doctor.sh) | bash | check that containers run the way [`docs/containers.md`](../docs/containers.md) says | read-only | `test-containers-doctor.sh` |
| [`security-audit.sh`](security-audit.sh) | bash | **composer**: the weekly audit — calls the gate, `dev-audit.sh`, `github-security-sweep.sh`, `template-versions.py --summary`, `model-versions.py --summary`, `hf-models.sh --summary`, `latest-deps.py --summary`, `ci-status.py --summary`, then adds its own checks | read-only | `test-security-tools.sh` |
| [`app/control-room.py`](app/control-room.py) (`control-room`) | python | the one visual surface (D100, D125): Home, Agents, Launchd, Models (D101), Maintenance, Audit and Flows tabs on `127.0.0.1:8750`, every page drawn on request, read-only, behind a token; always on as launchd `com.pieterdejong.controlroom` | read-only; writes no file | `app/test-control-room.py`, `test-maintenance-app.py` |
| [`app/`](app/) modules | python modules | what the control room imports by name, one way only (D125): `kit.py` (page shell, nav, server guards, token) ← `status.py` (the one rule for a job's state, D123; also a command) ← `dashboard.py` (Audit tab, the SVG charts) ← `daily.py` (the daily report's code) ← `flows.py` + `flows_views.py` + `flows_dags.py` (Flows tab: map, Scripts graph, Run history, DAGs; D89, D95, D114) ← `agents.py` (D96) · `models.py` (D101) · `memwatch.py` + `memory_page.py` (D120) ← `web.py` (the routes of every page drawn from files) | read-only; `flows.py` and `dashboard.py` take `--stdout` to print a page | `test-flows-map.py`, `test-flows-views.py`, `test-flows-dags.py`, `test-memwatch.py`, `test-security-tools.sh` |
| [`daily-report.py`](daily-report.py) | python | the command launchd runs at 07:00: one markdown and one JSON report a day of what the jobs did and what work was done (D70); the code is `app/daily.py` | writes its two report files and its state · `--stdout` · `--json` | `test-daily-report.py` |
| [`notes-app.py`](notes-app.py) (`notes-app`) | python | local full-text search over plain-text notes and note exports on `127.0.0.1:8749` (D73, D81); its own app on the control room's handler (`app/kit.py`) | read-only | `test-notes-app.py` |
| [`app/simulate.py`](app/simulate.py) | python script | the public version of the control room (D134): builds an invented machine, runs the real app over it for eight days of a made-up week, and saves every tab as static pages with a "Simulated data" banner, a footer and `noindex`. `--out DIR [--holder NAME] [--seconds N] [--days N] [--keep-work DIR]`. Exits 1 and keeps nothing if a real name or path is in a page. The pages are published from the `control-room-demo` repo (`./build.sh` there calls this) |
| [`app/templates.py`](app/templates.py) | python module | the control room's Templates tab (D130): per curated template its last change (last commit, else newest file date) and its pins as current, patch, minor, major or held, read from the newest `template-versions-DATE.tsv` that `template-versions.py` wrote; checks and bumps nothing; tested in `app/test-control-room.py` |
| [`app/timeline.py`](app/timeline.py) | python module | the Launchd tab's timeline (D126): per agent the last 7 days from the daily reports, the runs due in the next 24 hours from its plist (`plutil` normalises a file Python's parser refuses), the failing streak and the next run in words; read-only; tested in `app/test-control-room.py`; also reads where a job writes its log and when it last did, for the "last ran" notes (D131) |
| [`app/usage.py`](app/usage.py) | python module | the Agents tab's Claude Code token counts (D127): the last 7 days per day, project and model and a total per live session, read from the session transcripts as counts only (never the text), a request counted once; cached in memory; read-only; tested in `app/test-control-room.py` |
| [`app/models.py`](app/models.py) | python module | the control room's Models tab (D101): Ollama's loaded and installed models (GET `/api/version`, `/api/tags`, `/api/ps` on loopback only) against `config/llm/lineup`, the Hugging Face cache by `lstat` (no file read), free disk; never loads, unloads or downloads |
| [`app/agents.py`](app/agents.py) | python module | the control room's Agents tab (D96): live Claude Code sessions (busy, waiting for you, idle; by pid and start time), our and third-party launch agents with their purpose; never opens `.key` files, sockets or transcripts |
| [`sync-dotfiles.sh`](sync-dotfiles.sh) (`dotfiles`) | bash | copy configs between `~` and this repo (`backup`, `restore`, `status`, `extensions`, `push`) | mutating, `--dry-run` | partly, `test-security-tools.sh` (sanitizers) |
| [`llm-unload-idle.sh`](llm-unload-idle.sh) | bash | unload every Ollama model held in memory unless a client is connected to the Ollama port; then a request may be in flight and all stay loaded (D91); `mac-maintenance.sh` runs it | mutating, `--dry-run`, `--force` | `test-llm-unload-idle.sh` |
| [`mac-maintenance.sh`](mac-maintenance.sh) | bash | idle Ollama models unloaded (`llm-unload-idle.sh`), then uptime, memory (`bin/mem-report`), disk with the largest home folders, and last-weekly-cleanup report; moves each `~/Library/Caches/*` entry no app holds open (except pip, pip-tools, Homebrew) into one dated Trash folder; logs the run, saves it as a markdown report in `~/dev/audit-reports/mac-maintenance/` (`bin/write-report`, D86) and shows a notification (`bin/notify-local`) | mutating, `--dry-run`, `--no-notify` | `test-mac-maintenance.sh` |
| [`app/memwatch.py`](app/memwatch.py) (`memwatch`) | python | memory per app with compressed memory included, a sample every 10 minutes, the alert rule and `--trend` (D120); `app/memory_page.py` draws the control room's `/memory` page from the samples | appends to its own log only | `test-memwatch.py` |
| [`dothelp.sh`](dothelp.sh) (`dothelp`) | bash | print a hand-written cheat sheet of the `dot*` commands | read-only | none |
| [`template-versions.py`](template-versions.py) | python | every pin in the ten curated templates against the latest stable release, with holds (`templates/VERSION_HOLDS.tsv`); `security-audit.sh` runs it check-only, and the daily job `com.pieterdejong.templateversions` runs it with `--if-older 20`, which does nothing when a report under 20 hours old exists (D131); `--apply` bumps, runs the template's `init.sh` + `test.sh --ci`, restores on failure | read-only · `--summary` · `--out` · `--apply [--dry-run]` | `test-template-versions.py` |
| [`latest-deps.py`](latest-deps.py) | python | every own project's `./test.sh` as pinned and on latest stable, in a throwaway clone (D76); then the Expo phase: every Expo app on latest Expo, tested in a clone and written into a clean checkout, uncommitted, when it passes there too (D78); weekly launch agent; counts each clone's known vulnerabilities offline, as pinned and bumped (D92); `security-audit.sh` section 10 and the daily report read its newest reports | read-only toward the projects except the Expo apply step · `--dry-run` · `--summary` · `--apply NAME` · `--no-expo` · `--expo-only` | `test-latest-deps.py` |
| [`ci-status.py`](ci-status.py) | python | what GitHub ran: the newest default-branch run of every active workflow in every own, non-fork, non-archived repo → `red` / `stale` / `none` / `green` / `error`, naming failed jobs and steps (D79); `security-audit.sh` section 11 and the daily report read it | read-only always (`gh api` GETs) · `--summary` · `--out DIR` · `--only NAME` | `test-ci-status.py` |
| [`model-versions.py`](model-versions.py) | python | newer models on ollama.com that could replace one in `config/llm/lineup`, per role, within the role's size range (D61); `security-audit.sh` section 9 | read-only, never pulls · `--summary` · `--out DIR` | `test-model-versions.py` |
| [`hf-models.sh`](hf-models.sh) | bash | new open-weight releases on Hugging Face from the labs in `config/llm/hf-watch`: text, vision or embedding, not a quantized re-package, enough likes, small enough for this Mac, and whether ollama.com has it yet (D90); `security-audit.sh` section 9 | read-only, never downloads · `--summary` · `--out DIR` | `test-hf-models.sh` |
| [`template-canary.sh`](template-canary.sh) | bash | the 7 non-repo curated templates' own workflows on GitHub's runners: each copied as a new project, committed through the gate as an orphan `canary/<stack>-<variant>` branch, pushed to the private `template-ci-canary` repo, runs waited for (D79) | pushes `canary/*` only · `--dry-run` · `--list` · `--only T` · `--summary` | `test-template-canary.sh` |
| [`deploy-canary.sh`](deploy-canary.sh) | bash | `bin/deploy` for real, monthly, on the private `deploy-canary` repo: a good commit goes live, a commit red in CI is held by the Deployment Checks, a fix goes live again; `blocked` vs `red` (D103) | pushes only through `deploy`, to that repo only · `--dry-run` · `--summary` | `test-deploy-canary.sh` |
| [`cloud-canary.sh`](cloud-canary.sh) | bash | every cloud backup, weekly: upload a tiny probe, download it, compare the bytes, through `bin/cloud-check`; rate limits and network errors are retried (D118) | overwrites one probe file per remote, never deletes · `--dry-run` · `--only LABEL` · `--no-notify` | `test-cloud-canary.sh` |
| [`claude-config-check.py`](claude-config-check.py) | python | check the Claude Code guardrails: the security floor in `claude/CLAUDE.md`, no personal identifiers in the public `claude/*.md`, the credential deny list in the repo and live `settings.json`, no unlisted hook command or http hook, no unsafe live auto-allow (D88) | read-only · `--only` · `--quiet` · `--list` | `test-claude-config-check.py` |
| [`claude-md-check.py`](claude-md-check.py) | python | check that the versions, dated claims and size of `claude/CLAUDE.md` and `claude/dev-CLAUDE.md` are still true of this Mac; `--apply` rewrites drifted versions at the stated precision | read-only · `--list` · `--apply [--dry-run]` | `test-claude-md-check.py` |

Scheduling and output locations: [`docs/maintenance.md`](../docs/maintenance.md).

### Tests

| Script | Covers | In `test.sh` |
|---|---|---|
| `test-dev-audit.sh` | `dev-audit.sh` + `audit/` against fixture repos | yes (`dotaudit`) |
| `test-security-gate.sh` | [`security/gate.sh`](../security/gate.sh) | yes (`gate`) |
| `test-security-tools.sh` | sweep, weekly audit, the Audit tab (`app/dashboard.py`), gate module, Claude guard hook, sync sanitizers | yes (`tools`) |
| `test-containers-doctor.sh` | `containers-doctor.sh` in a stubbed sandbox | yes (`containers`) |
| `test-bin.sh` | [`bin/`](../bin/) | yes (`bin`) |
| `test-logs.sh` | decision log + changelog coverage end to end: `security/lib/logs.sh`, [`bin/whatsup`](../bin/whatsup), the `SessionStart` and `Stop` hooks, the gate's log rules (through real commits in a sandbox), the two dotaudit ids, registration and docs | yes (`logs`) |
| `test-pwd-gen.py` | [`bin/pwd-gen`](../bin/pwd-gen): lengths, character classes, counts, the exact entropy line, wordlist resolution and exit codes; `--copy` against a fake `pbcopy` | yes (`pwdgen`) |
| `test-claude-config-check.py` | `claude-config-check.py` over a fixture HOME and invented fixtures (floor, public-safe, deny, hooks, allowlist); a smoke run over the real repo sources | yes (`claudecfg`) |
| `test-claude-md-check.py` | `claude-md-check.py` against fixture files and stub tool banners; never probes this Mac; a `--list` smoke run over the real sources | yes (`claudemd`) |
| `test-template-versions.py` | `template-versions.py` against fixture templates and file:// registry answers (offline); `--apply` with stub `init.sh` / `test.sh` / `npm` | yes (`templates`) |
| `test-latest-deps.py` | `latest-deps.py` over fixture git repos, a file:// PyPI and npm, and a stub `npm` (offline): scope and skips, every verdict, the real checkout untouched, `--summary`, `--apply`, the Expo phase (applied, reverted, broken, dirty, holds, range pins, owners and args registers), clone-delete retries and crash isolation (including a real left-over writer), and offline vulnerability counts against a stub osv-scanner | yes (`latestdeps`) |
| `test-ci-status.py` | `ci-status.py` against a stub `gh` and fixture JSON (offline): every status, newest-run-per-workflow, cancelled/in-progress/disabled/dynamic workflows, forks, archived and skip-list repos left out, API errors, `--summary` levels and date-free lines, `--out` mode 600 and refusal, read-only calls | yes (`cistatus`) |
| `app/test-control-room.py` | `control-room.py` and `agents.py` over an invented sessions folder (a FIFO `.key` file that would hang any read), stub `ps` and `launchctl`, a fake register and catalog, and the real server on a loopback port: live vs ended vs recycled pids, UTC and local start times, statuses and sort, purposes, App/Apple split, token file, Host, CSP, escaping, wrapping, inputs unchanged, and the real `ps` format; plus Home's tiles against `/api/summary`, the Launchd tab's flags, and every tab behind the token with the nav (D100); the Models tab against a stub Ollama that records every request: GET only, loopback only, lineup flags both ways, HF sizes kept inside the cache (D101) |
| `test-flows-views.py` | `app/flows_views.py` through `app/flows.py` over a fake repo and HOME, plus unit cases (offline): code-only edge detection and each false-positive guard, wrapper and one-word rules, BFS columns with a cycle, suites and D-numbers, runs from logs, outputs and daily reports, missed slots, `since`, UTC stamps, no file names or log lines on the page, every input byte-identical afterwards, and pinned edges in this repo's own scripts |
| `test-flows-map.py` | `app/flows.py` over a fake HOME with an invented catalog, a stub `launchctl` and `tmutil` (offline): every status, coverage verdicts, no external URL, the control room's shell, escaping, log lines never shown, nothing written | yes (`flows`) |
| `test-template-canary.sh` | `template-canary.sh` through the **real** gate to a local stand-in remote with a stub `gh` (offline): what is copied and excluded, the trigger rewrite and its failures, gate blocks, orphan commits, only `canary/*` pushed, waiting, timeouts, PUBLIC or unreachable repo refused | yes (`canary`) |
| `test-deploy-canary.sh` | `deploy-canary.sh` through the **real** gate to a local stand-in remote, with the real site source and stub `deploy`, `gh` and `curl` (offline): good/held/fix, every red and blocked path, dry run, PUBLIC or foreign clone refused, the lock | yes (`deploycanary`) |
| `test-cloud-canary.sh` | `cloud-canary.sh` over the real `cloud-check` and a stub `rclone` whose cloud is a temp folder (offline): pass, each kind of failure, retries, blocked vs failed, dry run, report, a checker that says nothing | yes (`cloudcanary`) |
| `test-memwatch.py` | `memwatch` over stub `top`, `ps`, `sysctl` and notifier (offline): parsing, per-app totals, the log, the alert rule, `--trend`, the Memory page, the plist | yes (`memwatch`) |
| `test-docs.py` | policy doc links and anchors, index coverage, workspace `CLAUDE.md` sync | yes (`docs`) |
| `test-dotfiles-setup.sh` (`dottest`) | checks that this machine's live configs are in place | **no** |
| `test/assertions.sh` | a restore into a clean Debian container ends up in the expected state | **no** (manual `docker run`) |

### How they compose

```mermaid
flowchart LR
    launchd([launchd, Sun 10:00]) --> SA[security-audit.sh]
    SA --> G[security/gate.sh status]
    SA --> DA[dev-audit.sh]
    SA --> GS[github-security-sweep.sh --check]
    DA --> M["audit/10…50-*.sh"]
    DA --> R[audit/render-report.sh]
    M --> L[audit/lib.sh]
    M --> P[security/patterns.sh]
    SA --> P
    SA -. "reports it writes" .-> CR
    DR[daily-report.py, 07:00] -. "reports it writes" .-> CR[app/control-room.py]
```

The control room is the one place the output is looked at (D125). Its modules import each other
by name, in one direction; an arrow reads "imports":

```mermaid
flowchart RL
    CR[control-room.py] --> web[web.py] --> flows[flows.py] --> daily[daily.py] --> dash[dashboard.py] --> kit[kit.py]
    CR --> agents[agents.py] --> daily
    CR --> models[models.py]
    daily --> status[status.py]
    flows --> fv[flows_views.py]
    flows --> fd[flows_dags.py]
    web --> mem["memwatch.py · memory_page.py"]
    DRC[../daily-report.py] --> daily
    NA[../notes-app.py] --> kit
```

`dev-audit.sh` is the model to copy: small modules with one question each, a shared lib, checks
that write TSV, and a separate renderer that can re-render an old TSV without re-running the sweep.

### How-it-works notes

Longer notes on how a whole system fits together, kept beside the scripts for the long term:

- [`git-mirror.md`](git-mirror.md): the weekly GitLab backup mirror (`bin/git-mirror`, D112, D113):
  flow, parts, safety rules, records, how to read a result, how to get a repo back, recurring care.

## Audit against the objective — 2026-09-24

**Already in line:** `dev-audit.sh` + `audit/`, `github-security-sweep.sh`, `containers-doctor.sh`
and `security-audit.sh` follow rules 1–5, 7, 8 and 10: each has a usage header, `--help`,
`0/1/2` exit codes, a read-only default, `$SCRIPT_DIR` resolution, env overrides and a hermetic
test in `test.sh`. `security-audit.sh` is a real composer — it calls other scripts instead of
re-doing their work.

**Gaps, most important first:**

1. **One language only.** Every script is bash. Nothing breaks because of that, but the
   harness is bash-only too: `test.sh` has no lint step for any other language. The first
   Python script has to add `ruff` (or similar) to `test.sh` in the same commit.
2. **`sync-dotfiles.sh` does five jobs** (rule 1). At 371 lines it has no header, no `--help`
   (rules 2, 3), and paths are hardcoded to `$HOME/dev/dotfiles` (rule 8). Its `push`
   subcommand runs `git add -A`, commits and pushes this *public* repo, so a copy tool also
   publishes. The `dotbackup` alias points at `push`, not `backup`, which is surprising.
   Split it: backup / restore / status stay, `extensions` becomes its own script, and `push`
   goes away (commit and push by hand, through the gate).
3. **Composers depend on hidden filenames** (rule 6). `security-audit.sh` rebuilds its callees'
   output names (`findings-$STAMP.tsv`, `github-security-$STAMP.tsv`) instead of being told the
   path. If one side changes its naming, or a run crosses a boundary its stamp depends on, the
   audit silently reads nothing. Fix: callees print the path they wrote, or take a full `--out FILE`.
4. **`mac-maintenance.sh` reports and mutates in one script** (rules 1, 7). There's no `--help`,
   no dry run and no test, and it writes its log to the top of `$HOME`. `docs/maintenance.md`
   runs it with `zsh`, but its shebang is bash. Split it into a read-only report and a cache
   mover with `--execute`.
5. **`dothelp.sh` is a second copy of the docs** (rule 2). Its hand-written text has already
   drifted: it lists `dottest` next to `./test.sh`, which run different things. It should
   print each script's header instead (`sed -n` the same range `--help` uses).
6. **Two test entry points, and two tests outside CI** (rule 10). `test-dotfiles-setup.sh` checks
   live machine state, so it cannot run in CI. That makes it a doctor, not a test: rename it
   (e.g. `dotfiles-doctor.sh`). It has 40 shellcheck findings and messages that still say
   `~/dotfiles`. `test/assertions.sh` is a real test but runs only by hand.
7. **Linting stops at the scripts on the list.** `test.sh` shellchecks an explicit list, so
   `mac-maintenance.sh`, `dothelp.sh`, `test-dotfiles-setup.sh`, `test-dev-audit.sh` and
   `test/assertions.sh` are never linted. Globbing `scripts/**/*.sh` would stop new scripts
   falling through the same gap.
8. **Tests and tools share one flat directory.** Six of the thirteen top-level scripts are tests.
   This is manageable today; move them to `tests/` once there are more (that also means
   updating the paths in `test.sh`).
9. **Small duplication.** The GitHub owner is hardcoded in both `security-audit.sh` and
   `github-security-sweep.sh` instead of being passed down. Untracked `*.bak` copies of
   `dothelp.sh` and `sync-dotfiles.sh` sit next to the originals; they are gitignored, so they
   only clutter the local tree.

## Adding a script

1. One purpose, one file: `scripts/<name>.<ext>`, executable, with a shebang.
2. Header: purpose line, usage lines, flags, exit codes, env overrides. Make `--help` print it.
3. Read-only unless given an explicit flag; mutating scripts get a dry run.
4. Add `test-<name>.<ext>` and a suite in [`../test.sh`](../test.sh); lint it there too.
5. Add a row to the table above, and to [`docs/maintenance.md`](../docs/maintenance.md) if it
   is scheduled.
