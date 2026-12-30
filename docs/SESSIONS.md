# Sessions — dotfiles

One dated section per session that changed this repo, newest first (`~/dev/CLAUDE.md` § Session
workflow, step 6; D68). This repo is public: nothing private goes here. Workspace-level sessions
are logged outside it.

## 2026-12-30 — Every tab in Home's look, and a public version with invented data (D133, D134)

- **One look** (D133): a shared layer of rules gives every tab Home's type, corners and state symbols; navy is the accent.
- **A public version** (D134): `scripts/app/simulate.py` runs the real app over an invented machine and saves eight
  days of every tab as static pages, each with a "Simulated data" banner and "© 2026 Coevian" in banner and footer.
  The pages and their checks are in a new repo, `control-room-demo`.
- **Checked:** 63 tests OK here; the demo repo's `./test.sh` 4 of 4; mobile audit of the static pages 0 FAIL, 0 WARN.
- **Unverified:** the demo repo's CI (GitHub did not start the jobs: an account billing message); the whole `./test.sh`.
- **Open** (in `TODO.md`): the demo repo is still private, because the GitHub settings check exits 1 and its fix needs
  an OK; a host for a live URL; the billing message.

## 2026-12-30 — A Templates tab, a daily template check, "last ran" on every job, and a new look (D130–D132)

- **Templates tab** (D130): an eighth control-room tab, `/templates`. Per curated template: last commit, a verdict, the
  share of pins that are current, and on tap the components that are behind with pinned and latest stable versions.
  It draws the report `template-versions.py` writes and checks nothing itself.
- **Daily check** (D131): the new launchd job `com.pieterdejong.templateversions` runs at 08:30 and at login;
  `--if-older 20` makes it do nothing when a report under 20 hours old exists. Installed and seen running twice (one
  check, one skip). Registered in the private launchd register and flows catalog.
- **"Last ran" notes** (D131): one wording (`kit.ago`) on the Launchd timeline and table, the Agents cards and the
  Flows cards, from each job's own log time or the daily report.
- **A new look** (D132): one set of colour tokens for every tab, `docs/STYLES.md`, a contrast test, and Home redrawn
  (labels, large figures, chips, one line per failing job). The other tabs have the colours and wait for their parts.
- **Unverified:** the job at a real login and at 08:30; the whole `./test.sh` in one run; the iOS Simulator pass.
- **Open** (in `TODO.md`): whether every job should get a "needed?" check; notes for jobs without a log; a CI column
  on the Templates tab.

## 2026-12-29 — Flows tab: which jobs are running now (D129), and the access cookie (D128)

**Asked:** are data flows shown in real time? Build step 1 (running flows lit up), put steps 2 and 3 in the TODO list.
Before that: two "forbidden" pages, and a simulated public version for Vercel (ideas discussed, not built, four choices open).

**Done:** `/api/flows/live`, the live strip and the moving lines on the flow map; the control room's access cookie lasts
30 days and its 403 page says what to run.

**Checked:** 20 and 49 tests OK; related suites exit 0; mobile audit on `/flows`: `0 FAIL · 0 WARN`, exit 0.

**Not verified:** the live view with a real job running; which cause the two forbiddens had; the whole `./test.sh`.

**Open (TODO.md):** real-time steps 2 and 3; jobs run by hand; a replay mode; the simulated Vercel version waits for choices.

## 2026-12-29 — Agents tab: Claude Code token counts (D127)

**Asked:** "can we add token usage?", then yes to token counts read from the session transcripts. Also asked, for later:
investigate colour schemes and themes, and animation of what is live in the system (both in `TODO.md`).

**Done:** `scripts/app/usage.py` and its section on the Agents tab; a total on each live session's card; 5 new tests.

**Checked:** 49 tests OK; 8 suites exit 0; mobile audit on `/agents`, six device profiles: `0 FAIL · 0 WARN`, exit 0.

**Not verified:** the whole `./test.sh` in one run.

**Open (TODO.md):** cost, plan limits and a history longer than 7 days are not built.

## 2026-12-29 — Launchd tab: a timeline of the last 7 days and the next 24 hours (D126)

**Asked:** "I only need one local system dashboard", then: keep the tabs, and suggest a useful way to visualize launchd.
A one-page plan was drafted and dropped; the timeline was built.

**Done:** `scripts/app/timeline.py` and its section on the Launchd tab; 4 new tests.

**Checked:** 44 tests OK; 7 suites exit 0; mobile audit on `/launchd`, six device profiles: `0 FAIL · 0 WARN`, exit 0.

**Not verified:** the whole `./test.sh` in one run.

**Open (TODO.md):** the daily report's plist reader lacks the `plutil` fallback; hour-level history needs a run log.

## 2026-12-29 — One visual surface: the control room draws every page (D125)

**Asked:** say what is in `scripts/`, with two goals: simplify and visualize. Then: one decision to make. Pieter chose the
control room as the only visual surface, with the reporting scripts as one importable set of modules.

**Done:** eight files moved into `scripts/app/` under importable names; a new `kit.py` holds the page shell, the nav, the
server guards and the token file. The 11 loads by file path are gone and imports run one way. The Audit and Flows tabs are
drawn on request; the audit and the daily report no longer write `dashboard.html` or `flows.html`. `bin/flows` is archived.
The Scripts graph reads imports as edges. The Audit page got phone-sized controls and wrapping, found by the mobile audit.

**Checked:** 19 `./test.sh` suites, each exit 0; every tab 200 on a throwaway server; mobile audit `0 FAIL · 0 WARN`:

| Device | Pages | FAIL | WARN |
|---|---|---|---|
| iphone-se, iphone-se-landscape, iphone-17-pro, pixel-7, ipad-mini, pixel-7-throttled | `/`, `/agents`, `/launchd`, `/models`, `/maintenance`, `/dashboard`, `/flows` | 0 | 0 |

**Not verified:** the monthly `tests` workflow on GitHub (D121). The `ci` run on the push was green.

**Open (TODO.md):** the two stale pages in `~/dev/audit-reports/` wait for Pieter; the three stylesheets are still three;
three more proposals from the survey are listed as proposed, not agreed.

**Records:** D125 · CHANGELOG `[Unreleased]` (5 Changed, 1 Removed) · TODO (3 lines) · `scripts/README.md`,
`docs/maintenance.md`, `docs/backups-dag.md`, `docs/warnings-runbook.md`, `bin/README.md`, `archive/README.md`.

## 2026-12-26 — Command center, step one: one rule for a job's state (D123)

**Asked:** centralize the monitoring of AI agents, launchd and other jobs, and system performance; plan first. Then: yes to
cloud sources, alerts and a read-only app, compare the two shims, and start the plan.

**Done:** the control room stays the centre. A new `scripts/app/status.py` decides a job's state for the control room,
`maintenance-status` and the daily report, so they now name the same failed jobs. A known issue with an end date is a state
of its own. `control-room open [TAB]` replaces the two shims, which are archived. The control room was restarted and serves
`/memory`.

**Found on the way:** the control room and `maintenance-status` each called 4 jobs failed, and not the same 4. Python's
HTTP server looks up the name of its own address on every start; that was why the `control-room` suite took 9 minutes on
GitHub's runner (8 s after the fix). Home answered 500 on a machine without the private launchd register; fixed.

**Open:** `TODO.md`, the D123 lines: `app` green on the runner to confirm, the known-issue choice per job, and plan steps 3 to 6.

## 2026-12-25 — GitHub monthly, and nothing unchanged is checked twice (D121)

**Asked:** what runs on GitHub, make it weekly at most and probably monthly, and don't check again what was already checked,
byte for byte.

**Done:** the full tests in CI and the deploy canary run monthly; the audit asks GitHub once a month and repeats its findings
in between. `git-mirror`, the audit's scan of uncloned repos and the slow `./test.sh` suites skip what is unchanged by hash.
The secret scan stays on every push.

**Found on the way:** the audit said nothing when it could not list the GitHub repos; it now FAILs.

**Open:** `TODO.md`, the D121 lines.

## 2026-12-25 — Memory history: `memwatch`, `maintenance --trend` and a Memory page (D120)

**Asked:** why the Mac is slow, then improvements to the maintenance scripts, launchd and visualizations, built in the repo
that fits best. That is this one: the command, the tab and the plists were already here.

**Done:** `bin/memwatch` samples memory every 10 minutes under launchd (`com.pieterdejong.memwatch`, installed);
`maintenance` counts compressed memory; `maintenance --trend` and the control room's `/memory` page draw the history.

**Found on the way:** resident size hid most of the problem (Chrome: 6.4 GB shown, 31 GB held). The dashboard's chart
colours fail a colour-blindness check.

**Open:** `TODO.md`, the D120 lines.

## 2026-12-24 — Weekly cloud canary: upload to and download from S3, Drive and B2 (D118)

**Asked:** weekly canaries in the maintenance scripts that test upload and download for S3, Google Drive and Backblaze
B2; then, a Mermaid diagram of it in the maintenance doc.

**Done:** `scripts/cloud-canary.sh` with its suite, launchd job and daily report row; `cloud-check` gained `--summary`,
failure reasons and three fixes (D118); the diagram is in `docs/maintenance.md` § Cloud canary.

**Found on the way:** `cloud-check --write` could never have passed on Drive, because it compared rclone's stderr notice
along with the probe. Bash 3.2 takes a `✓` straight after `$G` as part of the variable name, so it is `${G}✓`.

**First real run:** 0/3, exit 1 (D118, Verified): two refused keys, and Drive over
its shared quota. After giving the canary the nightly backup's retry setting, Drive passed: upload, download, same bytes.

**Open:** the S3 and B2 keys and the Drive client ID (`TODO.md`).

## 2026-12-23 — Look-alike directories: `bin/dir-dupes`, weekly, on the maintenance screen (D117)

**Asked:** scan directory names for possible duplicates, and add it as a maintenance script. Pieter then chose
weekly, no action, and the report on the `maintenance` screen.

**Done:** `bin/dir-dupes` (read-only; strong, weak, worktree and empty groups, with size, last commit and remote as
evidence; a private ignore file for reviewed pairs). It runs as section 13 of `scripts/security-audit.sh` (info lines only),
and `bin/maintenance` has a DUPLICATES section that reads the newest report. Tests are in `scripts/test-bin.sh` and
`scripts/test-security-tools.sh`; docs are in `bin/README.md` and `docs/maintenance.md`. `security-audit.sh --help` now prints the
whole header.

**Found on the way:** the first version joined every pair that shared a folder, so one short name contained in many
others chained unrelated folders into one "strong" group. Strong and weak pairs are now grouped separately. An empty
ignore file made awk's `NR == FNR` read every pair as an ignore entry; it now tests `FILENAME`.

**Not done, on purpose:** no `maintenance-status` line for a stale report (the audit-overdue line covers it), and no
cleanup of any folder. What to decide is in the workspace `TODO.md`.

## 2026-12-19 — Website and app design guidelines, starting with text legibility (D115)

**Asked:** add text legibility to the website and app design guidelines in `~/dev`, and confirm they can be found. There
were none, so `docs/policy/design-guidelines.md` was created.

**Done:** the doc, its row in `claude/dev-CLAUDE.md` (copied to `~/dev/CLAUDE.md`), and a pointer in the mobile-vetting
checklist.

**Open:** nothing checks contrast across repos (`TODO.md`, D115).

## 2026-12-13 — Backup jobs as Airflow-style DAGs on the flows page (D114)

**Asked:** a DAG of the backup flow, modelled after Airflow. Step 1 is documentation and
visualization covering all four backup jobs. Whether to run a real Airflow is a TODO.

**Done:**
- The plan first proposed a separate public spec and CLI. Before building it, the existing flows
  page (D89, D95) turned up, and Pieter chose a DAGs tab on that page instead.
- `scripts/flows-dags.py`: five DAGs (55 tasks) from the private catalog's new `dags` section, a
  Graph view and a Grid view per DAG, pools, datasets, and a drift check against `TARGETS`.
- `scripts/test-flows-dags.py` (`./test.sh dags`, 13 cases); `docs/backups-dag.md`; links from the
  README and `docs/policy/backups.md`.
- The mobile audit found 0 FAIL and 0 WARN; the graph sizing was fixed after looking at the
  screenshots.

**Open:** the first daily rebuild check, catalog upkeep, and the decision on whether to run the
DAGs for real (`TODO.md`, D114).

## 2026-12-12 (later) — Full GitLab mirror, weekly canary, launchd install (D112, D113)

**Asked:** a small test that the backup works ("maybe a canary?"). Then a plan to mirror all repos and run the job weekly; Pieter chose a staged rollout, keeping all 7 exclusions, and a weekly canary. Later: "maintain security and privacy gates" while fixing the gate's refusals, and "add a markdown note to my maintenance scripts folder".

**Done:**
- Canary repo `mirror-canary`: mirrored, then restored from GitLab, and identical.
- The gate learned GitLab visibility, and treats the mirror group as a personal-data destination (D113).
- Rollout: stage 1 passed 10/10. The full run covered 173 repos: 163 in sync, 1 empty, 9 refused by the gate (old secrets, all already open findings).
- Every full run now has a canary restore phase; `canary=` is in `runs.log`, the report and the daily report.
- `scripts/git-mirror.md`, a how-it-works note.
- The plist is installed, and a `launchctl kickstart` run passed with `canary=ok`.

**Open (TODO):** clear the 9 refused repos (Pieter); read the first scheduled Sunday run; renew the token before 2027-01-11; review the exclude list.

## 2026-12-12 — GitLab backup mirror of every own GitHub repo (D112)

**Asked:** "suggest some alternatives to github where i can mirror my current github repos". In plan
mode Pieter chose: a mirror for redundancy (GitHub stays primary), all own repos, a hosted service.
Then he approved the plan and added "make sure we document the launchd runs (log it)".

**Done:**
- Hosts compared: GitLab.com, Codeberg, sourcehut, Azure DevOps Repos, Bitbucket, CodeCommit, and
  `git bundle` to Drive. GitLab.com was chosen. GitLab Free gives 10 GiB per project. Codeberg caps
  private content at 100 MB and is aimed at free-software projects (D112, Rejected).
- `bin/git-mirror`: a private push mirror with fetch, create, push and verify steps, plus `--list`,
  `--check`, `--only` and `--summary`. Every run is logged: a `runs.log` line, a report and
  `launchd.out`.
- `scripts/test-git-mirror.sh`, registered as `./test.sh gitmirror` (36 cases, offline). It caught
  a real bug before shipping: `--check` called an empty repo drift.
- `macos/com.pieterdejong.gitmirror.plist` (Sundays 11:00), written but not installed.
- `docs/maintenance.md` § GitLab backup mirror, a `bin/README.md` row, a CHANGELOG line. In the
  private repo: the exclude list, the processor decision and the launchd register row.
- `git-mirror --list` against the real account: 172 repos in scope, 24 excluded.

**Changed from the plan:** git-mirror keeps its own bare cache rather than reusing the security
audit's, because that cache holds only repos with no local clone and carries `refs/pull/*`. The
private exclude list is required.

**Open (TODO):** Pieter's GitLab account and token, then the first real run (`GIT_ASKPASS` and the
real API are not verified yet), the plist install, and a review of the exclude list.

## 2026-12-11 — Every `test.sh` run is verbose, with emoji (D111)

**Asked:** "ensure all test.sh runs are quite verbose about what they're doing, including emojis";
then document everything, commit and push.

**Done:**
- Skills repo, branch `verbose-testsh`: `test-sh/references/verbose-test.sh`, the whole runner to
  copy. `testsh-lint` gains `verbose`, `position`, `preamble` and `emoji`. The skills repo's own
  `test.sh` was ported onto the runner. Skills decision #4.
- Here: D111, `repo-standards.md` § Scripts (the verbose bullet, the colour and heartbeat blocks
  to copy, the emoji rule), one CHANGELOG line.
- Lint of all 114 in-scope `test.sh` files under `~/dev`: 8 pass, 106 fail. Worktrees, backups,
  `audit-reports/` and do-not-touch repos were left out.

**Sweep (same day, at Pieter's go-ahead):** a 10-agent workflow ported 98 `test.sh` files in 91
repos. 89 were converted, every one lint-clean on the runner's checks, and 2 were skipped (a dirty
`CHANGELOG.md`). Of the converted: 45 pushed, 39 committed locally, 5 not under git (originals
backed up to the session scratchpad first). Most local-only commits were held by the push gate's
`no-tests-ci` (D108): no workflow runs `./test.sh`. Others were held by older unpushed commits, an
archived repo, or a missing remote. Every red suite after the port was red before it, or became
visible because the old script stopped at its first failure. Per-repo table (private):
`~/dev/audit-reports/2026-12-11-verbose-testsh-sweep.md`.

**Open (TODO):** the gate-held pushes, the deploy-on-push branches waiting for a merge OK, the 15
files not converted.
`templates/*/test.sh` is not under git, and `projects/forparents` held another session's
uncommitted `test.sh` edits; neither was converted.

## 2026-12-11 — Instruction files tuned for speed; every task ends pushed (D110)

**Asked:** does CLAUDE.md make sure every change is committed and pushed; then tune the instruction
files for the fastest development that keeps security and privacy, keep them consistent, commit
and push everything, and document it all in markdown.

**Done:**
- Committed and pushed the D108 work left uncommitted on 2026-12-09 (`ed97ea6`), after a green full `./test.sh`.
- New `Stop` hook `claude/hooks/stop-git-check.sh`, with 11 test cases, registered in the repo and the live settings.
- `claude/CLAUDE.md`, `claude/dev-CLAUDE.md`, `claude/cowork-CLAUDE.md` and `claude/templates-CLAUDE.md`,
  each copied to its live location, plus `~/CLAUDE.md`, edited in place: end every task clean, CI in the background,
  sweep weekly rather than per push, less ceremony, one home per rule. `docs/model-selection.md` and
  `docs/docs-lookup.md` are new. The policy docs and the `mobile-vetting` skill match, and the skills
  repo's `deps-vet`, `log` and `ship` follow it.
- D110, two CHANGELOG lines, two D108 TODO items ticked, one new TODO item.

**Open:** the pre-push sweep found one private repo without Dependabot alerts (named in the
workspace TODO). Fixing it needs `github-security-sweep.sh --apply`, which waits for Pieter's
confirmation. CI on `tests-rule` was already red on the runner before this session (TODO, D109).

## 2026-12-10 — `cloud-check`: test a cloud backup connection and access to its content

**Asked:** a maintenance script that tests the new Backblaze B2 connection and access to the files in it.

**Changed:** new `bin/cloud-check` (six steps: rclone, remote, sign-in, bucket, content, optional `--write`
probe; read-only by default; any rclone remote, default `b2-media`). 18 cases in `scripts/test-bin.sh` with a
fake rclone, the publishability check, and the shellcheck list in `test.sh`. Documented in `bin/README.md` and
`docs/maintenance.md` § Cloud backup connection check; CHANGELOG Added. No design-decision entry: the choices
are specific to one private backup and are recorded in that private repo.

**Verified:** `./test.sh bin` (see the commit). A live run against `b2-media` stops at sign-in with
`401 unauthorized`: the script reports it correctly; the key itself still has to be re-entered (tracked
outside this public repo).

## 2026-12-10 — Every change is logged in markdown, in every session (D109)

**Asked:** make CLAUDE.md say that every design decision, TODO and changelog entry is logged in
markdown, and push it.

**Done:** the global and home instruction files widen § Changelog in every project to § Every change
is logged in markdown: decisions, changelog, TODO and session summary, pointing to `~/dev/CLAUDE.md`
§ Session workflow. Workspace step 3 says "every design decision". D109, a changelog line.

**Open:** none from this session. The uncommitted D108 work on this branch was left as it was.

## 2026-12-09 — Every pushed repo with code is tested in CI (D108)

**Asked:** what CLAUDE.md says about thorough CI/CD for anything pushed, then plan and build a rule
that enforces tests. Pieter chose CI to run the tests rather than a hook, blocking on each repo's next push,
and requiring that `test.sh` runs a test command.

- `security/gate.sh` `check_tests_at`: a push is blocked with `no-test-sh`, `test-sh-shallow` or
  `no-tests-ci`. The check runs locally and in `security-reusable.yml`. Docs-only, personal-data
  and non-own repos are exempt.
- `security/patterns.sh` now holds `PROJECT_MANIFEST_ERE`, `QUALITY_RUNNER_ERE` and the new `TESTS_CI_ERE`, shared
  with dotaudit (`20-policy.sh` `no-tests-ci` WARN; a missing `test.sh` and `test-sh-shallow` are now WARN).
- `scripts/ci-status.py`: a red tests workflow is a FAIL.
- `claude/CLAUDE.md` § Commit and push and `claude/dev-CLAUDE.md` § Hard rules: watch CI after a
  push, red is not done. Both are copied to the live files.
- `docs/policy/repo-standards.md` § Scripts and the enforcement table, CHANGELOG, D108.
- The `skills` repo (branch `tests-rule`): the ship preflight predicts the three blocks, and step 9
  watches CI. It also fixes two SC2337 `pipefail` races that kept its `shell` step red.
- Tests: gate suite 229/229, including 17 new cases. ci-status 32/32. dotaudit suite and full
  `./test.sh`: see D108 `Verified:`.
- Not done: `codex-agents-sync` doesn't exist (existing TODO). D108 `Verified:` waits for CI.
  The repos that the rule now blocks are listed in TODO.md.

## 2026-12-09 — Commit and push without asking (D107)

**Asked:** add to CLAUDE.md "be aggressive about committing and pushing", then commit all, push,
and document everything.

- New § Commit and push in `claude/CLAUDE.md` (copied to `~/.claude/CLAUDE.md`). The "confirm
  before push" lines in the floor, `~/CLAUDE.md` § Ask first, `claude/dev-CLAUDE.md` (copied to
  `~/dev/CLAUDE.md`) and `docs/policy/security-and-privacy.md` now point to it. Decision D107.
- `claude-config-check.py`: floor PASS; 2 FAILs in the hooks check (an `aws` SessionStart command
  and the `127.0.0.1:7777` http hook not on its list) predate this session.
- Committed everything uncommitted at Pieter's request, including other sessions' D106 and
  changelog-rule work that the 2026-12-06 session had left for them, and pushed `daily-report`
  with the 3 commits that were waiting.
- **Open:** the 2 hooks FAILs (in `TODO.md`).

## 2026-12-06 — `.zshrc` on GitHub: checked, synced, committed

**Asked:** find `~/.zshrc` and the maintenance scripts, then say whether they are safe to commit to GitHub and safe to push.

- `~/.zshrc` is backed up as `shell/.zshrc` in this public repo. Its secrets are in the gitignored `~/.zshrc.secret`.
  gitleaks found nothing in the live file or in the uncommitted changes, and `security/gate.sh scan-tree` exited 0.
  `github-security-sweep.sh --check` exited 0 (115 ok, 0 need changes).
- The repo copy was 20 lines behind. Only `shell/.zshrc` was copied, not a full `sync-dotfiles.sh backup`, which would
  also rewrite the Brewfile, editor settings and the private repo. `cmp` shows identical bytes.
- `./test.sh`: every suite passed except `docs`, which failed on two CLAUDE.md sync checks. Pieter chose to copy the live
  `~/dev/templates/CLAUDE.md` into the repo and to remove the `## File identity` section from the live
  `~/.claude/CLAUDE.md`, because its `same` helper (`lib/same.sh`, D97) doesn't exist. `./test.sh docs` now passes 12/12.
- Commits, split by hunk at Pieter's choice: D104+D105 (other sessions' work, in the approved plan), then this
  sync. D106 and the 2026-12-06 changelog-rule hunks are left uncommitted for their own sessions.
- **Open:** the push waits for Pieter's OK. The 2026-11-30 audit has 7 new FAILs, all in other repos: gitleaks
  history in `config` and `CustomTwitterClient`, and red CI in `edgeapp` and `Google-Drive-Manager`. Building `same`
  and restoring the section is in `TODO.md`.

## 2026-12-03 — GitHub advanced security baseline in the sweep (D106)

**Asked:** plan and apply the advanced GitHub security recommendations across all repos. A
post-quantum crypto migration was scoped first, then dropped by Pieter as alarmist.

- `scripts/github-security-sweep.sh` gains five settings: CodeQL default setup, private
  vulnerability reporting, secret-scanning extras, token default set to read, and a `baseline-main`
  ruleset (no deletion or force-push). It also gains `--only` and `--pushed-since` for a staged
  rollout.
- `--check` still enforces only `ss dep`, and it refuses both new flags. An earlier version that
  let `--check` take `--only` was refused by the auto-mode classifier as undermining oversight.
- `scripts/security-audit.sh` section 12 lists open code-scanning alerts and private
  vulnerability reports.
- Not swept: required checks (EN-3), SHA-pinning enforcement (107 repos call the reusable workflow
  at `@main`), and paid features on private repos. D106 § Rejected gives the reasons.
- Real dry run, GETs only: 0 errors. Would change: 115 public repos for `pvr`, `ruleset` and `ext`;
  `codeql` 103; `wfperm` 53. The enforced settings were already on everywhere.
- Tests: `./test.sh tools` 220 passed, with 33 new cases. A full `./test.sh` run passed every suite
  except `docs`, which fails only on the two existing `CLAUDE.md` sync checks. `bin` was rerun
  after an invocation mistake (`NO_COLOR=1` overrides the FORCE_COLOR cases): 315 passed.
- Records: D106, CHANGELOG, policy §10, `docs/maintenance.md`, `scripts/README.md`.
- **Open:** nothing applied on GitHub, and nothing committed. Both need Pieter's OK; the staged
  `--apply` steps are in `~/dev/TODO.md` § GitHub advanced security baseline.

## 2026-12-03 — `maintenance` opens with DO NOW performance advice (D105)

**Asked:** the `maintenance` script should start with actionable recommendations that improve
performance right away, such as memory and paging. Pieter chose *tell only*: commands are printed,
never run.

- `bin/maintenance` now measures first and prints second. A new first section, ⚡ DO NOW, gives up
  to five ranked actions, each with a command to copy. They cover:
  - per-app memory, with helpers counted toward their app: a normal `osascript` quit;
  - idle Ollama models;
  - an idle Colima;
  - swap or compression: restart after 7+ days up, otherwise quit the biggest app;
  - a process hogging a core;
  - low disk;
  - heat.

  The later sections are unchanged. `bin/maint-pretty` gives the step its ⚡.
- The first real run found Chrome at 9.4 GB across 98 processes, which the per-process list showed
  as 1 GB. It also found 7.6 GB swap after 13 days up.
- Tests: 12 new cases in `./test.sh bin` (315 passed). `coverage`, `shellcheck`, `maint`, `logs`
  and `scan` pass. `docs` fails only on two existing live-vs-repo `CLAUDE.md` sync checks, which
  this session did not touch (`TODO.md`).
- Records: D105, CHANGELOG, `bin/README.md`, `docs/maintenance.md` § Quick look.
- **Open:** not committed; that needs Pieter's OK (`TODO.md`).

## 2026-11-30 — First real canary runs: three `deploy` bugs fixed, run 4 all green, agent installed (D102, D103)

**Asked:** run the canary once the audit is clear, then install the weekly job. Progress was
reported as bars throughout.

- **Audit:** a full `security-audit.sh` (17:47–19:03): 5 FAIL, none of them new.
- **Canary runs**, against `deploy-canary-padj.vercel.app`:
  - Run 1, `blocked`: `vercel-project check` named no production URL before the first
    production deployment → `309af05`.
  - Run 2: good green, bad held, fix red. The check named the team-scoped alias (behind the
    login), because the alias list isn't in a stable order → `e553d1b`. The same commit makes a
    red row give `deploy`'s `✗` reason.
  - Run 3: good green, bad held, fix red. After a held deployment, `targets.production` has only
    team-scoped aliases → `33b70c2`, falling back to `<name>.vercel.app`.
  - Run 4: **good green · bad held · fix green**, exit 0.
- **Tests:** `test-bin` 303/0 and `test-deploy-canary` 41/0. Each new case fails against the code
  before its fix. `shellcheck` and `coverage` pass.
- **Installed:** `com.pieterdejong.deploycanary` (Sundays 12:00). `launchctl bootstrap` exited 0,
  the installed copy is byte-identical to the repo's, and the private launchd register has its
  row and a Changes line. `dotaudit --only launchd` reports nothing on it.
- **Records:** D102 and D103 `Verified:` (with the production-URL decision); CHANGELOG § Fixed;
  `docs/maintenance.md`; TODO.
- **Open (`TODO.md`):**
  - the first Sunday run (2026-12-06);
  - phase B (daily report and flows);
  - D102's padj step on a real run.

## 2026-11-30 — The canary's blocker cleared: llm-compiler's flaky Gitleaks workflow (D103)

**Asked:** how to fix the llm-compiler Gitleaks FAIL that blocked the canary, then fix it.

- **Cause:** not a leak. llm-compiler's own `gitleaks.yml` runs `gitleaks-action@v2`, pinned by
  tag. Before it scans, the action calls the GitHub API without a token. On 2026-11-16 and
  2026-11-30 that call hit the shared runner's rate limit, so the weekly run failed on a commit
  that hadn't changed since October. The log shows the rate-limit warning and no scan output.
  That was read from the failed log with every line that could carry a secret filtered out.
- **Fixed in llm-compiler:**
  - `gitleaks.yml` removed; `security.yml` (the shared workflow) gains its Monday 06:00 UTC
    schedule (`8ad4bfb`);
  - its decision #1 and session log (`f803762`).
  The repo's uncommitted `ROADMAP.md` edit and its vault files were left alone.
- **Verified:** on `8ad4bfb` the push run, a manual `workflow_dispatch` run (the same path as the
  schedule) and Privacy Guard are all green.
- **Next:** a full `security-audit.sh`, started 17:47 and still running. Then the first real
  canary run, then installing the launch agent (`TODO.md`).

## 2026-11-30 — Uncommitted work committed, `feat/deploy-project` merged, mobile test gap closed

**Asked:** commit everything still uncommitted, merge the branch, and make sure `test.sh` is thorough.

- **Committed:**
  - the other sessions' D93–D96 and D98–D101 work from 2026-11-24 to 11-27, untouched since
    2026-11-27 16:31 (`345c402`);
  - the mobile test fix (`de8bb40`);
  - the merge of `feat/deploy-project` (`2fcc165`), with conflicts only in append-only files and
    both sides kept.
- **Test gap closed:** `scripts/test-mobile-vetting.sh` passed "nothing flagged" for good.html and
  edge.html even when the audit wrote no report. The pinned Playwright 1.63.0 needed WebKit 2359,
  which wasn't installed; it is now, through the pinned CLI. A new `clean` helper requires
  `report.json` to exist. With no browsers, both checks now fail.
- **Tests:** full `./test.sh` before the commits and again on the merged tree. On the merged tree,
  33 suites pass and `restore` is skipped (it needs `--docker`). `docs` fails only its 2 "synced"
  checks, which come from the unmerged branches `same-bytes` and `template-repos` (`TODO.md`).
- **Open:**
  - the first real canary run, which waits on the llm-compiler FAIL;
  - installing the plist after it is green;
  - merging `same-bytes` and `template-repos`.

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

## 2026-11-27 — Control room: a Models tab for local models (D101)

- Why: Pieter asked for a section to list the installed and running models.
- Changed:
  - new `scripts/app/models.py`;
  - in the control room: the 🧠 Models tab, `/api/models`, a fourth Home tile and the models'
    *Needs you* items, plus the nav tab in `maintenance-app.py`;
  - `bin/control-room --help`;
  - phone card cells are labelled, and small sizes show as kB or MB.
- Tests: `test-control-room.py` has 32 cases, including 8 against a stub Ollama that records
  every request. The nav test, `test-bin.sh` and `test.sh` are updated.
- Records: D101, CHANGELOG Added, three TODO items, `docs/maintenance.md` § Models tab, and
  `docs/llm.md`.
- Verified:
  - suites: `control-room`, `app`, `ruff`, `shellcheck`, and `bin` with 249 passed;
  - the mobile audit, 0 FAIL and 0 WARN on `/` and `/models`, on real data and on the stub;
  - live Ollama data on a spare port.
  - with Pieter's OK, the always-on service was kickstarted: `/models` on 8750 answers 200 with
    the cookie and 403 without it.
- Not verified: a model seen live in "In memory" and gone 5 min later (`TODO.md`).

## 2026-11-27 — Control room: agents, launchd and maintenance in one local app (D100)

- Why: Pieter asked for one front end for maintenance, launchd and agents, simple first with
  stretch goals, merging agents-app and maintenance-app and leaving notes-app separate.
- Changed:
  - new `scripts/app/control-room.py` and `bin/control-room`, with Home, Agents, Launchd,
    Maintenance and Flows tabs and one nav;
  - `scripts/app/agents-app.py` became the module `scripts/app/agents.py`, and
    `scripts/maintenance-app.py` became a module with the shared handler and nav;
  - `bin/agents-app` and `bin/maintenance-app` are one-week shims;
  - launchd `com.pieterdejong.agentsapp` was replaced by `com.pieterdejong.controlroom` on the
    same port. Its plist is in `archive/`;
  - mobile fixes on the Maintenance pages;
  - two bug fixes found on the way: an empty plist crashed the daily report's launchd inventory,
    and a trailing shell comment made a false Scripts-graph edge;
  - tests: `test-control-room.py` (24 cases), `test-maintenance-app.py` now runs against the
    control room, and `test-bin.sh` covers the shims;
  - `test.sh`, `docs/maintenance.md`, the READMEs, CHANGELOG, D100, and a pointer in D96.
- Verified: see D100's `Verified:` block. Mobile audit 0 FAIL and 0 WARN on 6 tabs and 6
  devices. The live service answers on `127.0.0.1:8750` only.
- Not verified: Pieter opening the new bookmark (`TODO.md`).
- Open: the stretch goals, archiving the shims after 2026-12-04, and the commit, which is
  shared with D89, D95 and D96 and with other sessions' changes (`TODO.md`).

## 2026-11-27 — A partial `dotaudit` run no longer passes for a full one (D98)

- Why: the session-start status showed a workspace audit with 0 FAIL and 0 WARN, two days after
  a full run with 226 FAIL. That report came from a `dotaudit --only launchd` run, which wrote
  the full run's file names and scope line. An earlier partial report had the same problem.
  A same-day partial run would also have replaced the findings that the weekly security audit
  counts.
- Changed:
  - `--only C` now writes `audit-DATE-C.md` and `findings-DATE-C.tsv`;
  - the rendered report's title and scope line say partial;
  - `audit-dashboard.py` reads full-run findings only;
  - `.gitignore` covers the new names;
  - new test section 16 in `scripts/test-dev-audit.sh`, a partial-run fixture in
    `scripts/test-security-tools.sh`, and the new names in section 11's ignore check;
  - `docs/dev-audit.md`, CHANGELOG `[Unreleased]` → Fixed, D98.
- Also looked at, with no change here: three scheduled jobs showed a failed last run. The
  latest-deps failure is left over from the crash D92 already fixed, and clears at its next
  scheduled run. The other two are outside this repo; their follow-ups are in the workspace
  `TODO.md`.
- Verified: see D98's `Verified:` block.
- Not verified: section 16 was not run against the old code.
- Open: the commit, because these files also hold other sessions' uncommitted work (`TODO.md`).
  The two existing partial reports in the audit-output folder keep their old names (D98,
  Rejected).

## 2026-11-27 — `maintenance`: one command for how the Mac is doing (D93 addendum)

- Why: Pieter asked for a single `maintenance` command with a terminal report of current
  performance, memory included. It had to be built from the existing coloured scripts and kept
  free of private and security-sensitive details. He also asked for the visualization plans to be
  added to the README goals.
- Changed:
  - new `bin/maintenance`: read-only, about 2 s;
  - `bin/maint-pretty`: Load, CPU and Thermal lines, `%` bars, and a ⚠ step state;
  - 9 checks in `scripts/test-bin.sh`, and the new script added to the shellcheck list in `test.sh`;
  - README goal 3 and § Visualization plans, `bin/README.md`, `docs/maintenance.md` § Quick look,
    CHANGELOG, a D93 addendum, and TODO.
- Verified: `./test.sh bin` 240/0 and shellcheck pass; in a pty the view switches on by itself
  and runs in 4.0 s. Not yet checked in iTerm2 itself.
- Not committed: it waits for Pieter.

## 2026-11-26 — A terminal view for the maintenance scripts (D93 addendum)

- Why: Pieter asked for ways to make the shell output easier to read with emoji, colour and other
  visuals. A plan was approved, then built.
- Changed: new `bin/maint-pretty`, a display filter. `weekly-disk-cleanup.sh` and
  `mac-maintenance.sh` pipe their terminal copy through it (decided at the top of each, with
  `MAINT_PRETTY` to override). The weekly script uses one view through a FIFO, so the summary
  comes after the self-check. The log, report, self-check and notification text is unchanged.
  `repo-standards.md` § Scripts adds 🐳 🧠 ☁️ 🧹 to the category emoji.
- Tests: `./test.sh bin` 230/0 (15 new), `./test.sh maint` all pass (3 new), `shellcheck` and
  `zsh-syntax` pass. A pty dry run of the weekly script drew 15 numbered steps, 9 heartbeats and
  the summary.
- Found on the way: the weekly dry run spends 1m30s in *Stale node_modules*, and the Mac
  maintenance run spends 3m10s of 3m32s on the DISK section's home-folder scan. Two bash 3.2 traps
  were fixed in the filter (`$var` followed by a non-ASCII character, and `read -t` leaving the
  old value).
- Open (TODO.md): one real terminal run of the weekly script (the FIFO path) and a look in
  iTerm2, and a faster or counted node_modules step.
- Not committed: the tree also holds other sessions' uncommitted work.

## 2026-11-26 — `agents-app`: every agent running now and what it is for (D96)

- Why: Pieter asked for a front-end web app that shows right away which agents are running and why.
  He chose everything with equal weight, always on with a bookmark, and an `app` folder inside the
  maintenance scripts.
- Changed: new `scripts/app/agents-app.py`, `scripts/app/test-agents-app.py` and `bin/agents-app`.
  New `macos/com.pieterdejong.agentsapp.plist`, installed. `test.sh`: the `agents` suite and the
  lint lists. Docs in `docs/maintenance.md` § Agents app and both READMEs, including `scripts/app/`
  in the layout. The private launchd register gained a row and a change line, and the flows catalog
  gained an `agents-app` flow.
- Verified: `./test.sh agents` 20 cases. The full `./test.sh`: 33 suites pass in 1112 s (`restore`
  skipped, needs `--docker`). The
  live app answers 403 without the token and 200 with it, on `127.0.0.1:8750` only. The mobile
  audit gives 0 FAIL and 0 WARN after the fixes. Real data: 21 sessions, 12 of ours, 18 third party.
- Records: D96, CHANGELOG `[Unreleased]` Added, TODO (bookmark and reboot check, a format check
  for the session files, closing idle sessions).
- Not committed (see the D95 commit item in TODO). The pre-edit copy of the launchd register is in
  the session scratchpad.

## 2026-11-26 — Scripts graph and Run history on the flows page (D95)

- Why: Pieter asked for a local app to visualize the maintenance scripts, with a graph and a
  timeline, run daily, with a thorough `test.sh` and no original touched.
- Changed: new `scripts/flows-views.py` (Scripts graph and Run history), wired into
  `scripts/flows-map.py` (two tabs, `#tab` deep links, `FLOWS_REPO`, `FLOWS_DAYS`).
  `scripts/maintenance-app.py` serves `/flows`. New `scripts/test-flows-views.py`, and a `/flows`
  case in `scripts/test-maintenance-app.py`. `test.sh`: the `views` suite and the lint list. Docs in
  `docs/maintenance.md` § Flows page and both READMEs. The private catalog gained `runs` on 9 flows
  and `since` on 1.
- Verified: `./test.sh views` 32 and `flows` 9 pass, and `app` 15. The mobile audit: 0 FAIL,
  0 WARN on 18 runs, screenshots looked at. Real data: 41 call edges, 17 jobs with history.
  Full `./test.sh`: all suites pass once D94's `75-unused-deps.sh` joined the shellcheck list
  (it had failed `coverage` and `entry`). `restore` was skipped (needs `--docker`).
- Records: D95, CHANGELOG `[Unreleased]` Added, TODO (browser check after the next daily
  report, the failures it surfaced, catalog upkeep, the D94 coverage gap).
- Not committed. The flows page itself (D89) is still uncommitted on branch `daily-report`, beside
  other sessions' uncommitted work in `test.sh` and `daily-report.py`.

## 2026-11-25 — No unneeded dependencies: rule, `deps-vet` skill, test.sh step, dotaudit (D94)

- Why: Pieter asked for a workspace rule to vet for unneeded dependencies, triggered by any
  manifest change, first touch of a repo, before commit or deploy, and in the audit. He asked for
  it as a skill, with removal only on his approval.
- Changed: a hard rule in `claude/dev-CLAUDE.md` (copied live). `supply-chain.md` §1a. In
  `repo-standards.md`: a § Dependencies line, the `unused-deps` step in § Scripts, and an
  Enforcement row. New `scripts/audit/75-unused-deps.sh`, wired in `dev-audit.sh`. Cases in
  `scripts/test-dev-audit.sh`. Rows in `docs/dev-audit.md`. A `templates/vercel-stack/test.sh`
  `unused-deps` step. The skill itself is in `~/dev/skills`.
- Verified: `test-dev-audit.sh` 189 passed. `test-docs.py` 12 passed. The real `--only deps` run
  over 62 repos gave 43 `unused-deps` findings. The template step failed on an added `left-pad`.
- Records: D94, CHANGELOG `[Unreleased]` Added, TODO (work through the findings, a mutation check
  of the audit module, Go).
- Not committed. Other in-progress work (D93) shares several of these files. The pre-edit copy of
  the template's `test.sh` is in the session scratchpad.

## 2026-11-25 — Progress you can see at a glance: colours, symbols, emoji, heartbeat, status line (D93)

- Why: Pieter asked for CLAUDE.md to require that every progress indicator show state visually
  and often, in colour, with emoji where they inform. Only `test.sh` had a colour rule (D67), and
  its captured runner went silent for the length of a step.
- Changed: `claude/CLAUDE.md` § Progress you can see at a glance (copied live).
  `repo-standards.md` § Scripts: no script goes quiet for more than 10 s.
  `templates/vercel-stack/test.sh` `run_step` heartbeat. New `claude/hooks/statusline.sh`, set as
  `statusLine` in the repo and live `settings.json`. 7 checks in `scripts/test-logs.sh`, and the
  hook is on `test.sh`'s shellcheck list.
- Verified: `./test.sh logs` 309 passed. `./test.sh docs` passed. A 23 s step in a template
  harness printed heartbeats at 10 s and 20 s. `NO_COLOR` gave 0 escape codes, and
  `HEARTBEAT=0` turned the heartbeat off. The status line takes about 70 ms per call. `cmp` of the
  global CLAUDE.md copies: identical.
- Records: D93, CHANGELOG `[Unreleased]` Added, TODO (live status line and cadence check, and a
  heartbeat lint).
- Not committed. The templates folder is not a git repo; the pre-edit copy of its `test.sh` is in
  the session scratchpad.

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

## 2026-11-24 — Idle Ollama models unloaded by maintenance, `llm-unload-idle.sh` (D91)

- Why: the Mac froze with three Ollama models loaded at once (57 GB on 32 GB of RAM). The one-model
  limit is a local-llm decision. This adds the maintenance side.
- Changed: new `scripts/llm-unload-idle.sh`, which unloads loaded models unless a client is connected
  to the Ollama port. `mac-maintenance.sh` gains a `LLM MODELS` section before the memory report,
  and the `LLM:` verdict in its notification. New suite `./test.sh llmidle`. `./test.sh maint` stubs
  the unloader. Docs: CHANGELOG `[Unreleased]`, D91, `docs/maintenance.md`, `scripts/README.md`,
  `README.md`.
- Verified: live against the daemon with a 0.3 GB embedder (dry-run, busy with `nc` connected, a
  real unload, then nothing loaded). `./test.sh llmidle` 19 passed, `./test.sh maint` 73 passed, and
  the full `./test.sh`: all 31 suites passed in 1123 s (`restore` skipped, needs `--docker`).
- Open: none from this change. Not committed: the tree also holds other sessions' uncommitted work.

## 2026-11-23 — New open-weight releases on Hugging Face, `hf-models.sh` (D90)

**Asked:** a bash maintenance script that checks whether newer open-weight AI models exist.
Planned in plan mode. `model-versions.py` (D61) already checked ollama.com against the lineup, so
Pieter chose *wider sources*: Hugging Face, where labs publish first.

**Changed:**
- New `scripts/hf-models.sh` and `config/llm/hf-watch` (12 labs). It reports repos from the last
  14 days that are a text, vision or embedding model, not a quantized re-package, have 20+ likes
  and at most 40B parameters, and says whether ollama.com has each one yet.
- `security-audit.sh` section 9 runs it after `model-versions.py`. The section title is unchanged,
  so the dashboard's history stays continuous.
- New suite `./test.sh hfmodels` (52 checks), and a section 9 stub case in `tools`.
- Docs: `docs/maintenance.md` (table row and section), `scripts/README.md` (rows for
  `hf-models.sh` and the missing `model-versions.py`), and a D61 pointer to D90.

**Found while building:**
- The probe showed that labs tag their own instruct models `base_model:finetune:`, so only
  quantized repos are dropped.
- ollama.com answers `HEAD` with 405, so the check uses `GET`.
- An unknown org returns `[]` with status 200, so an empty org is reported as "check
  incomplete".
- The first 60-day live run let through a 1T Mistral (no safetensors count) and an NVFP4 repack.
  Size from the name and FP4 in the quant filter fixed both.

**Records:** D90, a CHANGELOG `[Unreleased]` entry, and a TODO item under *Verify after the next
scheduled runs*.

**Unverified:** section 9 in the scheduled Sunday audit (2026-11-29) is NOT YET checked (`TODO.md`).
Nothing is committed: the tree also holds other sessions' uncommitted work on `daily-report`.

## 2026-11-22 — Backup and maintenance flows page, daily-report crash fixed (D89)

**Asked:** a visualization, or several, showing which backup and maintenance flows run on this
Mac. Planned in plan mode. Pieter chose a local HTML file over a hosted artifact, regenerated from
live state rather than drawn once.

**Changed:**
- New `scripts/flows-map.py`. It writes one local page with a flow map, a schedule, a coverage
  matrix, maintenance cards and a *Needs attention* list, from a private catalog plus live job state.
- New `bin/flows`, and new suite `./test.sh flows` (9 cases).
- `daily-report.py`: it catches `ExpatError` on plists, which fixes the crash that had stopped
  every report since 2026-11-20. It now also regenerates the page after each written report.
  2 new cases in `./test.sh daily`.
- Docs: `scripts/README.md`, `bin/README.md`, and `docs/maintenance.md` § Flows page.

**Verified:**
- `./test.sh flows` passes, and so does `./test.sh daily` (21 cases).
- `scripts/flows-map.py` on the real catalog: 33 flows, 10 need attention.
- The mobile audit reported 0 FAIL and 0 WARN on six devices, throttled load included. A first
  pass found 41 tap targets under 44 px; making the map boxes 44 px tall and stopping the SVG from
  scaling down fixed them. The screenshots of every tab were checked.
- `FLOWS_MAP= scripts/daily-report.py --stdout` runs with no traceback.
- The full `./test.sh` passed every suite (restore skipped, it needs `--docker`). The `bin` suite failed once only because that run had `NO_COLOR=1` set, which breaks its colour case; rerun without it, 214 passed.

**Open:**
- The first scheduled daily report regenerating the page (`TODO.md`, D89).
- The failing backup flows the page surfaced. These are workspace items, each needing a decision
  from Pieter, kept in the workspace TODO.

## 2026-11-22 — Security & privacy floor in the global CLAUDE.md, `claude-config-check.py` (D88)

**Asked:** a strict vet of `~/.claude/CLAUDE.md` for privacy and security rules, plus a script or
markdown that codifies the best practices if one is needed.

**Found:**
- The global file is the only instruction file that loads in every session, and it had no security
  rules. A session started outside `~` got none.
- The deny list covered 3 of the credential stores the home rules name. The originals deny was
  narrower than the rule, and the repo and live copies had drifted.
- The live settings held undocumented `http` hooks to a localhost port with nothing listening on
  it, and nothing compared the live config to the repo.

**Changed:**
- `claude/CLAUDE.md` § Security & privacy floor, copied to `~/.claude/CLAUDE.md`.
- `claude/settings.json` deny list, with the same list applied to the live file (only the `deny`
  key changed).
- New `scripts/claude-config-check.py` and `scripts/test-claude-config-check.py` (21 cases).
  `./test.sh claudecfg` is the new suite, and dotaudit `gate` reports FAILs as `claude-config`, with
  a test section in `test-dev-audit.sh`.
- `ai-and-external-services.md` §5, `docs/dev-audit.md`, `scripts/README.md`, CHANGELOG, D88.

**Verified:** `./test.sh` suites `claudecfg`, `docs`, `coverage`, `ruff`, `shellcheck`, `tools` and
`logs` pass. On the real machine, `claude-config-check.py` reports 1 FAIL (`hooks`) and the rest
PASS.

**Open** (in the workspace TODO): the http hooks decision, the commit, a fresh-session deny check,
the full `./test.sh` run, a private term file for `public-safe`, and a Bash credential-path guard
hook.

## 2026-11-22 — dotaudit vets repos for deps, deploy and quality (D87)

**Asked:** ideas for vetting every repo for security, privacy, deployability and production
quality, checked against `~/dev/CLAUDE.md`. Then: build the first tier into the dotfiles scripts,
verify everything with `test.sh`, never touch originals, and add the originals rule to the global
`~/.claude/CLAUDE.md`.

**Found:**
- `dotaudit` already covered most of security and privacy. Nothing checked vulnerable
  dependencies, deployability from a fresh clone, or whether `test.sh` tests anything.
- The backup-decision hard rule had no check.
- Report bugs: the summary printed `0\n0`, the `gate` and `launchd` findings never reached the
  markdown, and `--only <typo>` exited 0.

**Changed:**
- New `scripts/audit/70-deps.sh`: `osv-scanner --offline`, one batch call, per-repo fallback, and
  `--osv-download`.
- New `80-deploy.sh` and `90-quality.sh`, scoped by the repo inventory's Shape.
- New `45-backup-decision.sh`, under `disk`.
- Shared helpers in `audit/lib.sh`.
- `dev-audit.sh`: the new categories, `--only` validation, and full `--help`.
- `render-report.sh`: awk counts and the missing sections.
- `scripts/test-dev-audit.sh` sections 14–15 use stub tools and include an originals-unchanged
  assertion.
- `claude/CLAUDE.md` (and the live copy) gains § Original files.
- Docs: `docs/dev-audit.md`, `repo-standards.md` § Enforcement, CHANGELOG and D87.
- Installed `osv-scanner` 2.7.1 with Homebrew.

**First results** (counts only):
- deps: 22 FAIL, 20 WARN, 12 INFO.
- deploy: 44 WARN, 13 INFO.
- quality: 40 WARN, 102 INFO.

**Open:** `~/dev/TODO.md` § Vet every repo has the commit (needs an OK and a branch choice, because
the D85/D86 work is still uncommitted on `daily-report`), the triage, and Tiers 2–4.

## 2026-11-21 — Disk and RAM reports for the cleanup jobs (D86)

**Asked:** do the maintenance scripts clean disk and RAM, and do they write reports? If not, they
should, saved where the other reports go.

**Found:** Disk is cleaned: the weekly launchd job, and `mac-maintenance.sh` by hand. RAM was not
cleaned or reported, apart from one line. The only output was two logs and a notification, with
nothing in `~/dev/audit-reports/`.

**Changed:**
- New `bin/mem-report`, a read-only RAM section. Pieter chose report only, no `purge`.
- New `bin/write-report`, which saves a run to `~/dev/audit-reports/JOB/`, mode 600.
- `bin/weekly-disk-cleanup.sh` measures RAM before and after and writes a report.
- `scripts/mac-maintenance.sh` uses `mem-report`, lists the largest home folders, and writes a
  report.
- `scripts/daily-report.py` links the newest cleanup report.
- Tests in `test-bin.sh`, `test-mac-maintenance.sh` and `test-daily-report.py`.
- Docs: `docs/maintenance.md` § RAM and the markdown reports, both READMEs, CHANGELOG and D86.
  The `bin/README.md` row also dropped its stale "mailed" wording (retired in D60).

**Unverified:** the first real weekly run under launchd (D86 `Verified: PARTIAL`).

**Open:** one item in `TODO.md`: check Sunday's report.

## 2026-11-21 — `~/.claude.json` approvals backed up (D85)

**Asked:** how to change trusted folders, to trust `~/dev` and `~/dev/projects`, whether
`~/.claude.json` is backed up, then to back it up through dotfiles.

**Changed:** `scripts/sync-dotfiles.sh` gains `sanitize_claude_json` (backup), `merge_claude_json`
and `restore_claude_json` (restore) and a `status` line. The export keeps only per-project
approvals and goes to the private repo. Two new cases in `scripts/test-security-tools.sh`. Also
updated: README, CHANGELOG, D85, and a row in the local backup doc. Outside the repo,
`~/dev/projects` was marked trusted in `~/.claude.json` (`~/dev` already was).

**Unverified:** a real restore on a fresh machine (D85 `Verified: PARTIAL`).

**Open:** two items in `TODO.md` § Needs Pieter (commit the private export; test a restore).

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
