# Sessions — dotfiles

One dated section per session that changed this repo, newest first (`~/dev/CLAUDE.md` § Session
workflow, step 6; D68). This repo is public: nothing private goes here. Workspace-level sessions
are logged outside it.

## 2026-11-30 — Deploy canary set up; first run blocked by a new audit FAIL (D103)

**Asked:** commit and push everything, create the repo, create the Vercel project and run the
canary.

- **Pushed:** `feat/deploy-project` to its own remote branch. It is not on `main`, and its
  upstream was wrongly `origin/main`. `github-security-sweep.sh --check` exited 0 first.
- **Canary setup:** the private repo `pieteradejong/deploy-canary` (Dependabot alerts turned on;
  the sweep is clean again), and its first commit through the gate. That commit went over SSH,
  because the `gh` token has no `workflow` scope. Then `vercel-project init --name
  deploy-canary-padj`, with `check` all ✓.
- **Audit:** a full `security-audit.sh` was run because the 2026-11-29 report labelled 5 old
  gitleaks FAILs as new. The 2026-11-30 report has them as unchanged, but it has 2 new FAILs:
  - the new canary repo's Dependabot alerts, now fixed;
  - llm-compiler's Gitleaks CI, red that day. That is another repo's finding, left for Pieter.
- **Canary dry run:** `blocked` (exit 2) on that FAIL, as designed; nothing was worked around.
  It also found two report bugs, both fixed:
  - shifted columns on skipped rows;
  - blocked rows that lacked `deploy`'s reason.
- **Tests:** `./test.sh deploycanary` (40/0), plus `shellcheck`, `coverage` and `bin`, all pass. A
  mutation that reverts the column fix fails exactly the new case.
- **Records:** D103 `Verified:` and a decision on the `workflow` scope; CHANGELOG § Fixed;
  `docs/maintenance.md` setup steps; TODO (the first real run, and the audit-diff mislabel).
- **Open:**
  - the first real canary run, which waits on the llm-compiler FAIL;
  - installing the plist;
  - phase B (daily report and flows);
  - merging into `daily-report`.

## 2026-11-28 — Deploy canary (D103)

**Asked:** a canary test for `deploy`. Pieter chose a run that proves a good commit and a held
bad one, run weekly and unattended, shown with the maintenance tools, on a private repo.

- **Built:**
  - `canary/deploy-site/`: a static page whose `test.sh` is red only on CI;
  - `scripts/deploy-canary.sh`: good, bad and fix phases, each a real `deploy --yes --no-padj`,
    with the verdicts green, held, red and blocked;
  - `scripts/test-deploy-canary.sh`: the new `./test.sh deploycanary` suite;
  - `macos/com.pieterdejong.deploycanary.plist`: Sundays 12:00, written but not installed.
- **Changed from the plan:**
  - The clone is persistent, not fresh each run: the gitignored `.vercel/project.json` links it
    to the Vercel project.
  - The Vercel project is `deploy-canary-padj`, because `deploy-canary.vercel.app` already answers.
  - It is its own suite, `deploycanary`, because the coverage rule wants one test per
    `run_suite` line.
- **Verified:** 38/38 cases pass. All 7 mutations are caught. `deploycanary` and `coverage`
  pass. shellcheck, actionlint and `plutil -lint` are clean.
- **Open (`TODO.md`):**
  - the daily report and flows entries, after the merge;
  - creating the repo and the Vercel project, then the first real run;
  - installing the plist, then the first Sunday run.
  Nothing was pushed or created on GitHub or Vercel.

## 2026-11-27 — `deploy`: one command to GitHub and Vercel (D102)

**Asked:** a single `deploy` script that takes an app to both GitHub and Vercel.

- **Found:** a full draft, `deploy-project`, from 2026-11-19. It was never committed: it sat as
  uncommitted work on `feat/deploy-project` in the worktree `dotfiles-wt-deploy-project`. Its
  number D81 had since gone to notes-app, and the `go-live` skill pointed at it although it wasn't
  on PATH.
- **Done:**
  - The draft was saved as a WIP commit and rebased onto `daily-report` (`8a61587`). The
    conflicts were all append-only, and both sides were kept.
  - It was renamed `bin/deploy` (Pieter's choice), kept private-only for repo creation, and
    renumbered D102.
  - The `go-live` skill in `~/dev/skills` now names `deploy` and D102.
- **From the 2026-11-19 draft session:**
  - The first fixtures were placeholder workflows, which this machine's gate refused to commit.
    They are now real-shaped and committed through the gate; nothing was bypassed.
  - The refusal line now says what already happened, rather than "nothing was pushed" after a
    push.
- **Verified:**
  - `bash scripts/test-bin.sh` → 241 passed, 0 failed, 50 of them `deploy` cases.
  - Mutation (skip list ignored, on a scratch copy) → 4 failures.
  - `shellcheck bin/deploy` is clean.
  - `./test.sh coverage`, `shellcheck` and `logs` pass. `./test.sh docs` fails only its three
    "synced" checks, because this branch's `claude/*.md` (unchanged here) lag the live copies.
- **Open (`TODO.md`):** merge into `daily-report` once that checkout's uncommitted work is
  committed, then the first real `deploy --yes`. Nothing was pushed.

## 2026-11-24 — `latest-deps.py` survives a clone that won't delete; vulnerabilities at session start (D92)

- Why: a private project carried 43 open Dependabot alerts for three weeks with a fix available.
  dotaudit flagged them daily, but `latest-deps.py`, which should have offered the tested bump, had
  crashed in both weekly runs before writing a report.
- Changed: `latest-deps.py` retries a clone delete, then moves the clone aside to `.trash`. Each
  project's run is wrapped, so a crash becomes an `error` verdict. Clones get offline osv-scanner
  counts (`vulns` column, `--summary` WARN with the `--apply` command). `bin/whatsup` shows the
  newest dotaudit report's vulnerable-deps row for the current repo.
- Verified: `./test.sh latestdeps` 24 passed. The leftover-writer test reproduces the old crash
  (`Errno 66`, 5 of 5 runs) and passes on the new code (5 of 5). `./test.sh logs` 301 passed.
  Full `./test.sh` on the working tree: all suites passed in 1061 s (`restore` skipped: needs
  `--docker`). A real `latest-deps.py --project local-llm --no-expo` run wrote its report in 85 s:
  `ok`, 11 bumps (2 major), Vulns `0→0` (that repo's HEAD already had the fixed pin).
- Records: D92, CHANGELOG `[Unreleased]` (Added and Fixed), `docs/maintenance.md` § Latest-stable
  test run, `bin/README.md`, `scripts/README.md`.
- Committed alone on `daily-report`. The other uncommitted work in this checkout was not staged.

## 2026-11-19 — `pwd-gen` review and randomness tests (D82)

**Asked:** where `pwd-gen` lives, whether it is hardened against tampering, what else to
optimize it for, then to fix the missing randomness test.

**Changed:** `scripts/test-pwd-gen.py` gains three chi-square tests on the real tool (exact
character distribution, position-by-class independence, passphrase word uniformity), all at
α ≈ 1e-9, and two power tests on known-bad generators. `test.sh` labels updated. D82 and a
CHANGELOG line added. `bin/pwd-gen` itself is unchanged.

**Verified:** 34 tests OK. A modulo-biased `secrets.py` planted beside a copy of the tool fails
the character and word tests. Five clean runs sit near their df.

**Then (same session), D83.** Asked: write down the goal (almost impossible to hack, easy to
paste), suggest changes, clear the clipboard, make `test.sh` thorough, then commit and push all.
- New `docs/pwd-gen.md`: the goal, a three-part threat model (guessing, tampering at generation,
  leakage afterwards), status against it, and seven ranked suggestions.
- `bin/pwd-gen` clears the clipboard after 30 s if unchanged (`--clear-after`), runs under
  `python3 -I`, and pins the wordlist by SHA-256.
- 10 new tests. Each new behaviour was mutated once and its test went red.

**Open:** a live clipboard check, the seven suggestions, and `pipefail` in `test.sh`. All are in
`TODO.md` § Tooling.

## 2026-11-19 — `notes-app` always on (D81)

**Asked:** keep the notes search available as a local web app at all times. In the same session,
the notes folder started syncing to the cloud on every save; that backup change is outside this repo.

**Changed:**
- `scripts/notes-app.py` gains `--token-file` (a mode-600 token, made once and never printed) and
  `--print-url`.
- New launch agent `macos/com.pieterdejong.notesapp.plist` (`KeepAlive`, `127.0.0.1:8749`),
  installed.
- `scripts/test-notes-app.py` gains `TokenFileTest` (6 cases).
- Docs: D81, `docs/maintenance.md` § Notes search (Mermaid flowchart), `bin/README.md`,
  `CHANGELOG.md`, `TODO.md`.

**Verified:**
- `./test.sh notes` → 40 OK; `./test.sh app` OK.
- Live: 403 without the token and with a wrong one, 200 with the cookie; a search finds a newly
  saved note; the token is in no log.

**Open (`TODO.md`):**
- After a reboot, check that the agent comes back with the same token.
- D73's first use in the browser.

Not committed or pushed: dotfiles changes wait for Pieter's OK.

## 2026-11-17 (evening) — `mac-maintenance.sh` reports the S3 media archive

**Asked:** "add to a maintenance script a report of what is in there" (the S3 media archive), after a disk survey and
a video backup catch-up in the media repo.

**Changed:** `scripts/mac-maintenance.sh` gets a `S3 MEDIA ARCHIVE` section that runs the media repo's `s3-report.sh`
(`MEDIA_REPORT_BIN`). There are 4 new checks in `scripts/test-mac-maintenance.sh`, and `docs/maintenance.md`,
CHANGELOG and D80 are updated.

**Verified:** `./test.sh maint` → 59 passed; `shellcheck -S warning` clean; a real `--dry-run` prints the section.

**Not verified / open:** nothing new here. The media-side open items are in the media repo's `TODO.md`.

**Shipped (2026-11-19):** the earlier D79 work (`3098be8`) and this change (`1d234a6`) were committed separately
after a full `./test.sh` (all suites passed, `restore` skipped). They were pushed to `daily-report`
(`f242d15..1d234a6`). The sweep `--check` exited 0, after `--apply` enabled Dependabot alerts on one private repo.

## 2026-11-17 — CI tested in three layers: actionlint, real run status, a template canary (D79)

**Asked:** is there any way to test CI/CD for the templates and all other repos? Then: plan it, test
it thoroughly, document everything in markdown. Pieter chose a private canary repo over `act`.

**Changed here:**
- The gate runs `actionlint` on changed workflows and blocks new errors (`workflow-lint`), and
  dotaudit WARNs on existing ones.
- New `scripts/ci-status.py`, which reads every own repo's default-branch CI, run per workflow.
  It feeds audit section 11 and the daily report's `## CI`.
- New `scripts/template-canary.sh`, which runs the 7 non-repo templates' workflows on GitHub
  through a private canary repo.
- `actionlint` added to `init.sh`, `test.sh` and CI. New suites `actionlint`, `cistatus`,
  `canary`.
- Docs: D79, a changelog line, `docs/maintenance.md` (*CI status*, *Template canary*, section
  11, two job rows), `scripts/README.md`, the check tables in `docs/dev-audit.md` and
  `repo-standards.md`, and `claude/templates-CLAUDE.md` (copied to `~/dev/templates/CLAUDE.md`).

**Verified:** gate 212 passed; dotaudit 107; ci-status 32 OK, with 14 of 14 mutations caught;
canary 56 passed through the real gate, with 14 of 14 mutations caught; tools 176; daily 18 OK;
`./test.sh actionlint` clean across 8 templates. Full `./test.sh`: 25 of 27 suites passed; `scan` and `ruff` caught two bugs in this session's code, both fixed and rerun (D79). The real `ci-status.py` read 154 repos: 17 red,
5 stale, 56 none, 76 green. A real `template-canary.sh --dry-run` built all 7 branches through the
gate and pushed nothing.

**Open (`TODO.md`):** create the canary repo and do its first real run; whether the audit runs the
canary unattended; commit and push this work; check section 11 after the 2026-11-22 audit. The red
repos are workspace items, outside this repo.

## 2026-11-16 — Workflow skills live in a private repo (D77)

**Asked:** more Claude skills for the most repeated requests, kept in a private repo.

**Changed here:** D77 (skills may live outside this repo; amends D75), a changelog line, and
three lines in `claude/dev-CLAUDE.md` § Session workflow naming the `log` and `ship` skills
(copied to `~/dev/CLAUDE.md`). The skills themselves, their scripts and tests are not in this repo.

**Verified:** `./test.sh docs` → 12 passed; `./test.sh claudemd` → passed; `doc-dupes` → clean.

**Open (`TODO.md` § Tooling):** a fresh session loading the skills unasked; `codex-agents-sync`
not available on this branch; these edits are uncommitted.

## 2026-11-16 — Expo on latest stable, applied unattended; every launchd job in the daily report (D78)

**Asked:** keep Expo on the latest stable version in the maintenance script, with `test.sh`
proving it works, and put anything launchd in the report.

- **Decisions** (D78): Expo goes to npm `latest`, SDK majors included, replacing the
  pinned-SDK rule of D55 and D76. A passing bump is written into a clean checkout, uncommitted,
  after the clone test and a second `./test.sh` in the checkout; a failure restores the
  manifests. The daily report lists every launchd plist on the Mac. Pieter chose unattended
  application over the recommended report-only.
- **Scripts.** `template-versions.py` `expo_latest`; `latest-deps.py` Expo phase (`--no-expo`,
  `--expo-only`), owners and args registers, a checkout-scoped runner; `daily-report.py`
  *All launchd jobs*.
- **Tests.** `./test.sh` → all suites passed in 781 s. New: 5 Expo cases in `latestdeps`, the
  Expo case with a hold in `templates`, and a launchd case and Expo counts in `daily`. The daily
  fixtures no longer read the real `/Library`. Real dry run: two Expo apps to move, three current.
  Real report: 35 launchd jobs, 6 with a missing program.
- **Installed** `com.pieterdejong.latestdeps` at Pieter's go-ahead; the launchd register is updated.
- **Open** (`TODO.md`): the first Saturday run with the Expo phase (2026-11-21), and the six
  leftover launchd jobs.

## 2026-11-16 — Weekly test of the projects against latest stable (D76)

**Asked:** the maintenance scripts should always test the projects against the latest stable
packages, with the decisions documented.

- **Decisions** (D76): a throwaway clone and a report, never a commit to the projects; every own
  repo with a `test.sh`, minus forks, do-not-touch, scratch and a skip list; its own Saturday
  launch agent, which the Sunday audit and the daily report read. Two runs per project, pinned
  then latest, so failures that are already there aren't blamed on the bump.
- **Script** `scripts/latest-deps.py`. It imports `template-versions.py` for the registry lookups,
  holds and bumps. The launch agent `macos/com.pieterdejong.latestdeps.plist` is written, not
  installed. `security-audit.sh` gains section 10, and `daily-report.py` reads the verdict counts.
- **Tests.** New suite `./test.sh latestdeps` (9 offline cases), plus new cases in `tools` and
  `daily`. Real dry run: 50 in scope, 64 skipped. A real run on two projects gave `2 ok`, with
  nothing written in either.
- **Open** (`TODO.md`): the agent install (needs Pieter), the first Saturday run, and `--ci`
  for the projects marked `needs-ci`.

## 2026-11-16 — Claude skill `mobile-vetting` (D75)

**Asked:** a skill so that any web app is fully vetted for mobile, with recommendations rather than
questions, everything documented in markdown, and thorough tests.

- **Skill** `claude/skills/mobile-vetting/`, symlinked into `~/.claude/skills`. It has
  `SKILL.md` (triggers and steps) and `references/checklist.md` (every check id and its fix).
  `scripts/mobile-audit.mjs` checks five devices plus a throttled load: 19 check ids, report.md and
  report.json, screenshots, exit 0/1/2. `scripts/ios-simulator.sh` drives the real iOS Safari, and
  `templates/` holds the drop-in Playwright spec and device projects. `@playwright/test` is pinned
  at 1.63.0, with one WebKit download.
- **Rule.** A hard rule in `claude/dev-CLAUDE.md` (copied to `~/dev/CLAUDE.md`) and an Enforcement
  row in `repo-standards.md`. README tree updated.
- **Tests.** New suite `./test.sh mobile`: 108 cases over 11 invented fixture pages, a stub `xcrun`
  and the template in Playwright's runner. A 27-mutant sweep caught 26. The two real gaps it found
  (no viewport-less page, an exemption never decisive) got fixtures. The survivor left is an
  equivalent mutant (D75).
- **Real runs** on two web apps found false positives, now fixed as exemptions with fixtures. The
  screenshots showed two defects no check caught, and those became `word-split` and
  `body-scroller`. Findings are in those projects' TODO entries.
- **Unverified / open** (`TODO.md` § Tooling): simulator pass on a real simulator, CI browser
  install, symlink in the restore script, unprompted triggering in a new session.

## 2026-11-15 — Backups in the daily report and `maintenance-app`; `notes-app` (D72, D73)

**Asked:** back up the notes folder to a second, encrypted provider (the first copy already existed),
document the backups the same way the launchd jobs are shown in the local web app, and, as a
stretch goal, a local web app that makes the notes searchable.

- **Backups view.** `daily-report.py` reads a `## Targets` table in the private backup-state
  register plus each target's state JSON, and reports per target: `ok`, `failed`, `stale`,
  `missing`, `dry run`, `manual` or `once`. `maintenance-app` shows the tile, the table and a
  30-day grid. Decision D72.
- **Notes search.** `bin/notes-app` and `scripts/notes-app.py`: an in-memory index, AND/phrase
  search, title-first ranking, highlighted snippets, read-only. It subclasses `maintenance-app`'s
  handler, whose cookie name and CSP are now per app. Decision D73.
- **Tests.** `daily` 14 (+2), `app` 14 (+2), new `notes` suite with 21 cases; `ruff`,
  `shellcheck`, `coverage`, `docs` and `entry` pass.
- **Outside this repo:** the backup script got the encrypted target, a check that each target's
  remote is configured, and 6 new cases in its own tests (40 passed). The provider sign-in is
  interactive and is left to Pieter (`~/dev/TODO.md`).
- **Unverified:** both apps in the browser (`TODO.md`); the encrypted target's first real run waits
  on the sign-in. D72 and D73 are `Verified: PARTIAL`.
- **Later: personal data never in git (D74).** A root hard rule, gate rules `personal-originals`
  and `personal-data-store`, the dotaudit check `tracked-data`, and global-gitignore entries.
  Tests: `gate`, `dotaudit` and `docs` pass. The backup file list is unchanged, and the real
  workspace has 0 `tracked-data` findings. A privacy screen also caught real note titles in a
  test fixture before any commit; they were replaced with invented ones. `notes-app` gained
  multiple sources, including a JSON Lines export (`--source`, a local sources file).
- **Not committed or pushed.**
## 2026-11-14 — Daily report and `maintenance-app` (D70, D71)

**Asked:** a daily markdown report of what the maintenance scripts and launchd jobs did, kept
local with a notification and backed up to Google Drive, covering every job, git work and Claude
sessions, with the emphasis on administrative work; then a local web app that visualises it.

- **Report.** `scripts/daily-report.py` plus the launch agent `com.pieterdejong.dailyreport` at
  07:00, installed and loaded. It writes `~/dev/audit-reports/daily/` (mode 600), which the
  nightly `~/dev` backup already carries to Drive. `maintenance-status` shows its to-act count.
  Decision D70.
- **Web app.** `bin/maintenance-app` and `scripts/maintenance-app.py`: stdlib, loopback only, a
  per-run token, read-only. Its default port is any free one, because 8765 was taken by another
  local server. Decision D71.
- **Tests.** New suites `daily` (12 cases) and `app` (12 cases); `bin` gained 4
  `maintenance-status` cases and is at 191 passed.
- **Before the work,** another session's uncommitted changes (D64, D65, D67, D69) were committed
  as they stood (`adda30d`). `claude/CLAUDE.md` and `claude/dev-CLAUDE.md` were brought up to the
  newer live copies, so the docs sync check passes again; the live files were not changed.
- **Corrected in-session:** an earlier "`test.sh` exits 0 on failure" was wrong. That was `tail`'s
  status in a pipe, and `test.sh` exits 1 correctly.
- **Unverified:** the first scheduled 07:00 run, the report on Drive after the next backup, and a
  browser check of the app (the Chrome extension was not connected). All three are in `TODO.md`.
  D70 and D71 are `Verified: PARTIAL`.
- **Not pushed;** branch `daily-report`. Nothing goes to GitHub without Pieter's OK.
