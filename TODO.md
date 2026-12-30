# TODO — dotfiles

Open work on this repo's tooling and the jobs it schedules (`docs/maintenance.md`). Security
findings that name repos live in the private findings register and are referenced here by ID
only; this file is public. Workspace-wide items: `~/dev/TODO.md`. Decisions: `docs/design-decisions.md`.

## Verify after the next scheduled runs

- [ ] 2026-12-30 — D131: after the next login and the next 08:30, check `com.pieterdejong.templateversions` on the Launchd tab: one check a day (the log says "fresh … nothing checked" on the other runs), and the Templates tab shows today's date.
- [ ] 2026-12-30 — D131: "check per job whether an update is needed" was built for the template check only (it skips itself when its report is under 20 h old). Pieter to say if every launchd job should get such a check.
- [ ] 2026-12-30 — D131: jobs that write no log (most third-party agents) get no "last ran" note; the hour-level run log (already listed under Tooling) would cover them.
- [ ] 2026-12-30 — D130: the Templates tab has no CI or canary column per template, and its choices (8-day stale mark, majors first) were taken by default.

- [ ] D125, 2026-12-29: on the next `tests` run on GitHub, check that `app`, `control-room`, `flows`, `views`, `dags`, `tools` and `daily` pass with the modules under `scripts/app/`. A runner has no `private/`, so the Flows tab there has no catalog.
- [ ] D123, 2026-12-26: on the next `tests` run on GitHub, check that `app` passes (Home no longer answers 500 without the private launchd register). The only red suite left should be `gate`, for `no actionlint: a warning, not a block` (the 2026-12-12 D109 line below).
- [x] D123, 2026-12-26: on the next `tests` run on GitHub (monthly, or by hand), read how long the `control-room`, `app` and `notes` suites take. Expect seconds, not 9 minutes. If they are still slow, the hostname lookup was not the cause: look next at what Home reads that the runner lacks (the 2026-12-10 line below). Done 2026-12-26, run 52039634830 (by hand, `46e8504`): `control-room` 8 s (it was 533 s), `notes` 1 s, the whole run 834 s. Two suites were red there: `app` (Home 500 without the private register; fixed the same day, to confirm below) and `gate` (the actionlint line below).
- [x] D123, 2026-12-26 (Pieter): decide per failing job whether it is a known issue. `gitmirror` exits 1 until the 9 refused repos are cleared (GM-1): give its check in the private flows catalog a `known_issue` with a note and an `until` date, or leave it red. `cloudcanary` and `docsbackup` have their own lines here. Done 2026-12-26: `gitmirror` is known until 2027-01-31 (D123 addendum).
- [ ] D123, 2026-12-26: command center, next steps of the plan, one session each. (3) Agents: Codex, Antigravity, Gemini, Cursor, Claude desktop and Ollama, by process and app name only, with uptime, memory and CPU; then cloud Claude sessions and scheduled tasks. (4) One Jobs tab: launchd, Homebrew services, CI runs per repo through `gh` (cached hourly), Vercel deploys; this is also the *Now* tab chosen on 2026-12-23. (5) A System tab: the `memwatch` sampler also records load, CPU, thermal state and battery, with 24-hour and 7-day sparklines; `/memory` folds into it. (6) Home in three rows (agents, jobs, system) with one problems-first list; then the *Timing* tab.
- [ ] D123 addendum, 2026-12-26: alerts. Pieter chose one phone push a day, not one per event. Build it once he has picked how it reaches the phone (a message to himself through Messages on this Mac, or an outside push service, which D60 would have to allow). A Mac banner for a newly failed job can go through `bin/notify-local` meanwhile.
- [x] D123 addendum, 2026-12-26: the phone view. Pieter (same day, later): the mobile daily dashboard is a React Native app, with Supabase optional; and install Tailscale. Not built, no decision entry yet. To settle first: (1) how the app gets its data: the Mac uploads a reduced daily summary to Supabase (works while the Mac sleeps, gives a real push; job names and states leave the Mac, so D60 needs an exception), or the app reads `/api/summary` over Tailscale (nothing leaves his devices; only while the Mac is awake); (2) what may leave the Mac: states and counts only, never session names, folders or notes; (3) how the app gets on the phone (a development build or TestFlight, which need an Apple Developer account for push). The app is its own project from `~/dev/templates/rn-supabase` (the `new-project` skill), not part of this repo. Settled 2026-12-26 (D124): Supabase, the simplest possible; the app is scaffolded and committed locally in `~/dev/projects/command-center` (`84dccca`), and its open items are in that repo's `TODO.md`.
- [ ] D124, 2026-12-26: build the uploader here: reduce `/api/summary` to the app's version-1 shape (`src/services/summaries.ts` in the app's repo), sign in as the owner and upsert the day's row from the 07:00 daily report job. The owner's password goes in the macOS Keychain. Needs the hosted Supabase project first. Add a `./test.sh` suite with a stub server, and a row in the launchd register only if it becomes a job of its own.
- [ ] 2026-12-26 (Pieter): install Tailscale, in your own terminal, because the installer asks for the Mac password: `brew install --cask tailscale-app`. Then sign in, allow its extension in System Settings, and install the iPhone app. After that the control room needs a list of extra host names it answers to (it refuses any Host but `127.0.0.1` and `localhost` today), and the launchd register a row if Tailscale adds a launch agent.
- [ ] D123 addendum, 2026-12-26: before 2027-01-31, clear the 9 repos `git-mirror` refuses (the 2026-12-12 D112 line below), or move the known issue's date in the private flows catalog. After that day `gitmirror` shows as failed again.
- [ ] D123, 2026-12-26: `daily-report.py` still reads its own log readers' `ok_exit` next to the one rule. Move those two lists (`securityaudit`, `latestdeps`) into the catalog only, once a run of the daily report has shown the same job states as before.
- [x] 2026-12-25: Pieter wants the GitHub work weekly at most, probably monthly, and nothing checked twice when its content is identical. Proposed, waiting for his OK: the `tests` CI job monthly and by hand instead of on every push (43 push runs in 30 days, 1 green); `git-mirror` skips a repo whose GitHub and GitLab refs already match; the audit's uncloned-repo scan and each `./test.sh` suite skip when inputs, rules and tool versions hash the same as at the last pass; the deploy canary and settings sweep monthly. The secret scan stays on every push. Replaces the parallel-jobs idea under D109. **Approved and built 2026-12-25 (D121).**
- [ ] D121, 2026-12-25: merge `tests-rule` into `main`. GitHub runs a schedule from `main`'s `ci.yml` only, so until then `main` still runs the full tests every Monday, with the old 20-minute limit.
- [ ] D121, 2026-12-25: after the `git-mirror` run of 2026-12-27, check in `runs.log` that it took minutes, not hours (30812 s on 2026-12-20), and that the report says most repos are `unchanged`.
- [x] D121, 2026-12-25: after the first monthly `tests` run on GitHub, check that it finishes inside the 60-minute limit. No run has finished there since the suite outgrew 20 minutes. Done 2026-12-26: a run by hand (52039634830) finished in 834 s, after D123's fix to the server start.
- [ ] D120, 2026-12-25: after a week (2027-01-01), open the control room's Memory page and `maintenance --trend`: are the samples 10 minutes apart, and are the alerts useful or too many (thresholds at the top of `scripts/memwatch.py`)?
- [x] D120, 2026-12-25: restart the control room so it serves `/memory`: `launchctl kickstart -k gui/$(id -u)/com.pieterdejong.controlroom`. Done 2026-12-26: `/memory` answers 200.
- [ ] D120, 2026-12-25: not built yet, Pieter to pick: flag Claude sessions older than 3 days and Finder above 1 GB in `maintenance`; a disk forecast chart; `Nice` and `LowPriorityIO` for `weeklycleanup`; a time limit and its own slot for `gitmirror` (its 2026-12-20 run overlapped `deploycanary`).
- [ ] D120, 2026-12-25: the audit dashboard's chart colours (`--c1`…`--c8` in `scripts/audit-dashboard.py`) fail the colour-blindness check: orange and green look alike. Move them to the Memory page's set.
- [ ] D118, 2026-12-24: get the cloud canary green on all three remotes (Drive passed 2026-12-24; S3 and B2 are left), then fill in D118's Verified line. Pieter: the new AWS key and the B2 key (steps in the media repo's `TODO.md`, 2026-12-10 items), and Drive's own client ID (the "personal Google Drive client_id" item below). After each: `scripts/cloud-canary.sh --only s3` (or `b2`, `drive`).
- [ ] D118, 2026-12-24: after Monday 2026-12-28 12:00, check that `~/dev/audit-reports/cloud-canary/cloud-canary-2026-12-28.md` exists and that Tuesday's daily report has the `cloudcanary` row.
- [ ] D118, 2026-12-24: decide on the unmerged branch `cursor/cloud-storage-health-d3ff` (2026-12-09): a read-only cloud tile for the control room. If wanted, let it read the canary's newest `.tsv` instead of calling the providers itself.
- [x] Fix the daily report crash: `scripts/daily-report.py:559` (`until - fin`) raises `TypeError: can't subtract offset-naive and offset-aware datetimes`, so a backup state file's `finished` has a timezone. No report on 2026-12-05 to 11, 14 to 16 and 18 to 22. Normalise `finished` to local naive time, add a case to `scripts/test-daily-report.py`, and find which state file it is — 2026-12-22, D70. Done 2026-12-22: it was the `messages-local` state file, which writes UTC
- [x] After the 07:00 run on 2026-12-23, check that `~/dev/audit-reports/daily/daily-2026-12-23.md` exists and `launchd.out` has no new `TypeError` — 2026-12-22, D70. Done 2026-12-23: report written at 07:00, flows page rebuilt, no new crash
- [ ] Control room, two new tabs (Pieter chose both, in separate tabs; layout and build not approved yet). *Now* is for spotting trouble: one row per job with last result, why it is red (crashed, blocked, found something, known issue) and the next step, and every page shows its age. *Timing* is for understanding: real run lengths as bars over Mac sleep, run time per job over the weeks, and what goes stale when a job breaks — 2026-12-23, D95, D100
- [ ] For *Timing*: `pmset -g log` reached back only about 3 days on 2026-12-23, so sleep periods must be saved daily to show a past Sunday. The weekly jobs have no per-run start time in `flows.json`: take the slot as the start and the log as the end, or record both — 2026-12-23, D95
- [ ] Unblock the deploy canary: on 2026-12-13 and 2026-12-20 the good phase was refused because `github-security-sweep.sh --check` failed, so bad and fix never ran. Run the sweep without `--check` to see what is missing, then decide on `--apply` — 2026-12-22, D103
- [ ] Docs backup: the `notes-onedrive` target fails every night because its remote is not configured, so the job always exits 2 and a real failure would look the same. Configure the remote or drop the target — 2026-12-22, `docs/policy/backups.md`
- [ ] Sunday jobs overlap: `git-mirror` took 4628 s, 12977 s, then 30812 s (2026-12-12, 13, 20), and on 2026-12-20 it ran alongside the audit and the deploy canary while the Mac slept part of the time. Find why it slows down, then consider spreading the start times — 2026-12-22, D112
- [x] Four loaded agents have no plist copy in `macos/`: `convospipeline`, `messagesbackup`, `notesarchive`, `notessync`. Check whether their own repos hold one; if not, add it there or here — 2026-12-22, D69. Done 2026-12-22: all four are kept with their own job (`messagesbackup` as a `.plist.in` template)
- [ ] Proposed, awaiting Pieter: tests for how the scheduled jobs fail. (1) `daily-report.py` exits 1 both on a crash and on "something to act on", and `maintenance-status` skips that exit code: give a crash its own code and report it. (2) One bad backup row, job or register must not stop the report. (3) `test-daily-report.py` cases for odd state files: UTC, missing keys, wrong types, empty. (4) An opt-in read-only `./test.sh live` that runs the readers on the real state files. (5) `plutil -lint` and program-exists checks for every `macos/` plist — 2026-12-22, D70
- [ ] 2026-12-13, D114: after the 07:00 daily report on 2026-12-14, open the flows page's DAGs tab and check it was rebuilt: `docs_backup` shows that night's run, and the drift line still reads ✓ 11/11.
- [ ] 2026-12-13, D114: catalog upkeep. When a backup job's steps change (a new `backup_docs.py` target, a new messages source, the restic upload going live), update its DAG in `private/registers/flows.json` § `dags` in the same session.
- [x] 2026-12-12, D112 (Pieter): create the GitLab.com account and the private group `github-mirror2026`, with initial default branch protection *not protected*. Make a token (`api`, `write_repository`, with an expiry) and store it with `security add-generic-password -s git-mirror-gitlab -a pieteradejong -w`. Steps in `docs/maintenance.md` § GitLab backup mirror.
- [ ] 2026-12-12, D112 (Pieter): the GitLab token `github-mirror` expires **2027-01-11**, one month out. Before then, make a new one (scopes `api`, `write_repository`, expiry up to a year) and store it with `security add-generic-password -U -s git-mirror-gitlab -a pieteradejong -w`. A run with an expired token exits 2 with HTTP 401, logged in `runs.log`.
- [x] 2026-12-12, D112 option: make the canary weekly. Done the same day: built into every full run (D112 addendum, full run). A check commits a fresh timestamp to `mirror-canary`, runs `git-mirror --only mirror-canary`, clones it back from GitLab and compares refs, like the deploy canary (D103). Today's restore test was by hand (D112 addendum).
- [x] 2026-12-12, D112: after the token exists, run `git-mirror --only` on 3 repos Canary done 2026-12-12 (D112 addendum); real repos still to do. (one private, one public, one with tags). Check that the GitLab projects are private and `git-mirror --check` is clean, which verifies the `GIT_ASKPASS` path over HTTPS. Then do the full run and fill in D112's `Verified:`.
- [x] 2026-12-12, D112: once the full run is green, install `macos/com.pieterdejong.gitmirror.plist`, update the private launchd register (Installed `yes`, a Changes line), and after the first Sunday run read `~/Library/Logs/git-mirror/runs.log`.
- [ ] 2026-12-12, D112 (Pieter): review the private exclude list (`private/registers/git-mirror-exclude.txt`, private decision #19). Two repos on it hold code only and may be safe to mirror.
- [ ] 2026-12-12, D112 (Pieter): 9 repos are refused by the gate for old secrets in history. All 9 are already open findings in the private register (GM-1 lists them). Clear each one (rotate, or mark it dead or a false positive, then acknowledge its fingerprint), then run `git-mirror --only <repo>`. Until then the weekly job exits 1, and `maintenance-status` shows it as failed.
- [ ] 2026-12-19, D112: read the first scheduled Sunday run, the last line of `~/Library/Logs/git-mirror/runs.log`. Expect `trigger=launchd … canary=ok`, with failed at most 9.
- [ ] 2026-12-12, D112 options: ~~add a `git-mirror --summary` line to the daily report~~ (done: the `gitmirror` row); Codeberg as a second mirror for the public repos only; weekly `git bundle` files into the Drive backup as a host-independent copy.
- [ ] 2026-12-11, D110: watch the first sessions under `stop-git-check.sh`: if it asks about files a session never touched (another session's dirty tree in the same repo) more than once per state, narrow it to transcript-touched repos only.
- [ ] 2026-12-10, D109: dotfiles CI `tests` on `tests-rule` is red in CI only (local `./test.sh` green). Run 48606234769 never got a `macos-latest` runner; run 48612697251 did, then hit the job's 20-min `timeout-minutes`: the `control-room` suite took 533 s on the runner (12 s locally), and `app` failed `test_flows_page_served_and_linked` (`GET /` → 500, not 200; passes locally). `main`'s last tests run (2026-12-07) took 5 min. Find what the control room's Home reads that the runner lacks, fix the slow suite, then re-run. 2026-12-11: same cause on runs 48826016161 (D108) and 48830305803 (D110): `control-room` ran 17:04:19→17:13:13 (534 s), the job was cancelled at 20 min during `notes`; all security jobs green, local `./test.sh` green. 2026-12-12: same on run 48975758806 (D112, `08e7807`): `control-room` 12:51:38→13:00:30 (532 s), `app` `500 != 200`; `gitmirror` and every other suite green, all security jobs green.
- [x] 2026-12-24, D109: CI for the cloud canary (D118). Run 51547759518 (`51f5911`) got no macOS runner in 15 min, so no test ran; its security jobs passed. Read run 51550377816 (`ee9edaa`). Done 2026-12-24: on the runner `cloudcanary` passed 25/0 and `bin` 362/0. The job is still red for the two causes in the 2026-12-12 D109 item: the `no actionlint` case, and the 20-min cap, reached during `control-room`.
- [ ] 2026-12-12, D109: CI `tests` runs 49026373092 and 49036735451 (`26038eb`, `737d621`) were both cancelled at the 20-min `timeout-minutes` cap, with `gitmirror` starting at minute 18. The suite is not hanging: it takes 61 s locally, and the full local `./test.sh` passed in 1483 s. One more CI-only failure: `no actionlint: a warning, not a block` (`actionlint-missing` WARN absent on the runner). Fix: raise the cap, or split the job into suites in parallel (see the 2026-12-10 line above). Seen again 2026-12-13 on run 49183751529 (`5bc1dc2`, D114): every suite through `dags` passed by minute 10, then `control-room` alone took 9 min (00:25→00:34 UTC) and the cap hit during `notes`. `control-room` is the first suspect. 2026-12-22: run 51153946448 (`718d440`) hit the cap again; run 51163747474 (`6658b46`, the daily report fix) never got a `macos-latest` runner ("not acquired … capacity constraints"), so that fix is tested locally only (`daily`, `ruff`, `docs`). 2026-12-23: run 51480456866 (`44e1b95`, dir-dupes D117) was cancelled at the cap too, after `git-mirror`. The new dir-dupes, DUPLICATES and audit section 13 checks passed in CI (`bin` 343 passed, 0 failed); the `no actionlint` failure is still the only one. The full local `./test.sh` took 1908 s.
  - 2026-12-20: still so. Run 50717724886 (`d653f49`, D116) cancelled at 20 min; the 6 runs on `tests-rule` since 2026-12-12 were all cancelled, while security, gate and gitleaks pass. The full local `./test.sh` took 2029 s, 1004 s of it `dotaudit`.
  - 2026-12-25: still so. Run 51872308485 (`805291d`, D120) was cancelled at 20 min with no job log to read, so `memwatch` is not yet seen passing on the runner; security, gate and gitleaks pass. All 38 suites pass locally, `dotaudit` alone taking 875 s. Running the suites as parallel jobs would fix it: `./test.sh NAME` already runs one.
- [x] 2026-12-09, D108: the D108 work on branch `tests-rule` is uncommitted because full `./test.sh` was red in two suites: `shellcheck` (likely the new SC2337 warning) and `bin` (`maintenance-status` tests read a real secret-file finding on disk instead of a fixture). Fix both, then commit and push. Done 2026-12-11: both suites green, committed as `ed97ea6` and pushed (D110 session).
- [ ] 2026-12-09, D108: fill in D108's `Verified:` once dotfiles' CI on branch `tests-rule` is green, and merge `tests-rule` (it builds on `daily-report`, which is not on `main` yet).
- [ ] 2026-12-09, D108: the next push to each own repo flagged `no-project-scripts`/`test-sh-shallow`/`no-tests-ci` in the 2026-12-08 audit (8 without `test.sh`, 3 shallow) is blocked until it has a `test.sh` and a CI tests job. Fix each when next touched, with the `test-sh` skill; dotaudit lists them. A do-not-touch repo with a manifest is blocked too: decide whether the gate should exempt it.
- [ ] 2026-12-09, D108 known gaps: decide whether the gate should (a) block a tests workflow whose `push:` trigger is limited to certain branches, and (b) count a repo with tracked `*.sh`/`*.py` and a `test.sh` as a code repo even without a manifest.
- [x] 2026-12-09, D108: `claude/dev-CLAUDE.md` is 227 lines (claude-md-check limit 200; it was 222 before D108). Trim it or raise the limit. Done 2026-12-11: 193 lines after D110 moved model selection and docs lookup out.
- [ ] 2026-12-09, D107 session: `claude-config-check.py` fails its hooks check on 2 entries not on its list: an `aws` SessionStart command and the `127.0.0.1:7777` http hook on 9 events. Add them to the list if they are wanted, or remove them from settings.
- [ ] D93 addendum, 2026-11-27: run `maintenance` once in iTerm2 and look at the drawn view: colour, bar alignment, the ⚠ on SCHEDULED JOBS. Then compare its load and CPU % with Activity Monitor, and record the result in the addendum's `Verified:`.
- [ ] D93 addendum, 2026-11-27: the planned visualization items in README § Visualization plans: `maintenance --trend` sparklines from the saved reports, the summary table in markdown reports, and `weekly-cleanup-check`/`maintenance-status` through the view.
- [ ] 2026-11-27: commit `bin/maintenance` with the terminal-view work above, when Pieter asks. It is untracked; its tests are in `scripts/test-bin.sh` and it is in the shellcheck list in `test.sh`.

- [ ] D93 addendum, 2026-11-26: run `weekly-disk-cleanup.sh` for real once from iTerm2 (not `--dry-run`). That is the FIFO path, so check that the self-check and `Report:` lines come before the `▶ Summary` table, the prompt returns after it, `~/.weekly-disk-cleanup.log` has the plain run with no `▶`, and the notification text is unchanged. Also look at both scripts' view in iTerm2 itself: colour, emoji alignment, bars. Record it in the D93 addendum's `Verified:`.
- [ ] D93 addendum, 2026-11-26: the pty dry run spent 1m30s in *Stale node_modules* (48 folders under `~/dev`), the longest weekly step. In `mac-maintenance.sh`, the DISK section's top-10 home-folder `du` took 3m10s of a 3m32s dry run. Consider a per-folder counter (`12/48 projects`, `4/30 folders`) inside each, or faster checks (for DISK, a cached or `-d 1` APFS-aware size). The heartbeat now shows the wait but does not shorten it.
- [ ] D93 addendum, 2026-11-26: commit the terminal-view work when Pieter asks: `bin/maint-pretty` (untracked) plus its edits in `bin/weekly-disk-cleanup.sh`, `scripts/mac-maintenance.sh`, `scripts/test-bin.sh`, `scripts/test-mac-maintenance.sh`, `test.sh` and the docs. All of these files also hold other sessions' uncommitted changes, so decide the split first.
- [ ] 2026-11-26, found while running `./test.sh docs` for the D93 addendum: it fails 1 check, because `~/dev/templates/CLAUDE.md` (edited 09:37 by another session) no longer matches `claude/templates-CLAUDE.md`. Decide which copy is right, make the source match, and copy it over.
- [x] D96, 2026-11-26 (replaced 2026-11-27 by the D100 item below: agents-app is now the control room's Agents tab, and its launchd job and token are gone): open `agents-app` from the bookmark (`agents-app --port 8750 --token-file ~/.config/agents-app/token --print-url`) on the Mac, and on the phone if it can reach the Mac. Check that it updates every 5 s, that the four 🟡 *waiting for you* sessions are the ones you expect, and that the filters work. After the next reboot or login, check that `com.pieterdejong.agentsapp` came back on port 8750 with the same token. Record both in D96's `Verified:`.
- [ ] D100, 2026-11-27: make the new bookmark: run `open "$(control-room --port 8750 --token-file ~/.config/control-room/token --print-url)"` in your own terminal and bookmark the page; the old agents-app bookmark no longer works. Check that Home's 🟡 waiting sessions and 🔴 failed agents match what you expect, the Agents tab refreshes every 5 s, and the Launchd and Maintenance tabs open. After the next reboot or login, check that `com.pieterdejong.controlroom` came back on port 8750 with the same token. Record both in D100's `Verified:`.
- [x] D100, 2026-11-27: on or after 2026-12-04, archive the shims `bin/agents-app` and `bin/maintenance-app` (move them to `archive/` with a row in its README, and drop them from `test.sh`, `test-bin.sh` and `bin/README.md`). Done 2026-12-26 (D123); `control-room open [TAB]` replaces them.
- [x] D100, 2026-11-27 (done the same day: 32 of 33 pass; `docs` fails only on the CLAUDE.md sync checks from other work, in D100's `Verified:`): the full `./test.sh` after the control-room merge was running when D100 was written; record its summary in D100's `Verified:`.
- [ ] D101, 2026-11-27 (kickstarted and checked the same day: 200 with the cookie and 403 without it on `/models` and `/api/models`, in D101's `Verified:`): after the next `llm` prompt, check that "In memory" shows that model and that it is gone 5 min later. Record this in D101's `Verified:`.
- [ ] D101, 2026-11-27: Models-tab stretch goals, each only when Pieter asks. M1: newer-model leads from the newest `model-versions` / `hf-models` reports (better: have those scripts also write a small JSON). M2: other servers' OpenAI-compatible `/v1/models` on the endpoints `bin/llm` probes (LM Studio 1234, llama-server 8080). M3: an unload button; it breaks read-only and needs a decision. M4: a sparkline of GB in memory over the day. M5: other model stores (`~/.cache/whisper`, `~/.cache/torch`, LM Studio, project `models/` folders).
- [ ] D101, 2026-11-27: the D95/D100 commit item below also carries D101: `scripts/app/models.py` and the edits to `control-room.py`, `test-control-room.py`, `maintenance-app.py`, `test-maintenance-app.py`, `bin/control-room`, `test-bin.sh`, `test.sh` and the docs.
- [ ] D100, 2026-11-27: stretch goals, one at a time and each only when Pieter asks. S2: a per-agent page with its run-history strip and its last log lines, redacted and capped. S3: phone access (Tailscale or a LAN bind; it needs its own decision). S4: a menu-bar badge reading `/api/summary`. S5: a push on a newly failing agent. S6: actions (kickstart, re-run), which break read-only and need a decision. S7: server-sent events instead of the 5 s poll. S9: search across tabs. S10: a "problems only" view on Home. Plan: `~/.claude/plans/clever-watching-church-of-d049e7a2-0efe-4f90-9f94-3992bec6e10d.md`.
- [ ] D96, 2026-11-26: `~/.claude/sessions/<pid>.json` is Claude Code's internal format. Add a check that warns when a live session file lacks `pid`, `procStart` or `status` (e.g. a `--json` self-check in the daily report), so a format change shows up instead of the page going quiet.
- [ ] D96, 2026-11-26: the app shows 21 Claude sessions, 16 idle, some for 4–5 days. Close the ones that are done (an idle session keeps its process and Remote Control link).
- [ ] D95, 2026-11-26: after the 07:00 daily report on 2026-11-27, open `~/dev/audit-reports/flows/flows.html` (or `maintenance-app` → *Flows, scripts & runs*) and check the *Scripts graph* and *Run history* tabs in a real browser: tap a script and see its upstream and downstream highlighted, check that the run strip shows the 27th's runs, and on the phone check that it opens at today. Record it in D95's `Verified:`.
- [ ] D95, 2026-11-26: the run history shows what to act on: *Dev → Drive* failed 15 of 16 runs (the known `check` difference), *Notes sync on save* 10 of 17, *Docs → Drive* 6 and *Notes → Drive* 5 of 15. *Daily report* missed 2026-11-20 to 22 (the D89 crash). Look at the docs-backup failures by target before they become normal.
- [x] D95, 2026-11-26 (done the same day: listed beside `70-deps.sh`; `coverage`, `shellcheck`, `entry` pass): `./test.sh coverage` failed on `scripts/audit/75-unused-deps.sh` (D94's new module is in no lint list). Add it to the sh list in `test.sh`, with D94's other uncommitted work.
- [x] D95, 2026-11-26: commit the flows work when Pieter asks. Done: the code went in earlier commits, and the last piece, `private/registers/flows.json`, was committed to the private repo 2026-12-13 with the D114 `dags` section. D95 (`scripts/flows-views.py`, `scripts/test-flows-views.py` and the edits to `flows-map.py`, `maintenance-app.py`, `test-maintenance-app.py`, `test.sh` and the docs) depends on D89's still-untracked `scripts/flows-map.py`, `bin/flows` and `scripts/test-flows-map.py`, so they go in together. `test.sh` and `daily-report.py` also hold other sessions' uncommitted changes: decide the split first. `private/registers/flows.json` is untracked in the private repo. Since 2026-11-27 the same commit carries D96 and D100: `scripts/app/` (`agents.py`, `control-room.py`, `test-control-room.py`), `bin/control-room`, the two shims, `macos/com.pieterdejong.controlroom.plist`, `archive/com.pieterdejong.agentsapp.plist`, and the edits to `maintenance-app.py`, `daily-report.py`, `flows-views.py` and `test-bin.sh`.
- [ ] D95, 2026-11-26: catalog upkeep: when a flow's job changes, update its `runs` glob and `trigger.since` in `private/registers/flows.json` (now 9 flows with `runs`, 1 with `since`), or its run history goes blank or reports missed slots.
- [ ] D93, 2026-11-25: in a new Claude Code session, check that the status line shows model · repo · branch with the coloured `✓` / `● N` / `↑N` state, and `ctx N%` once context passes 60 %. Check that the `context_window.used_percentage` field arrives (if not, the ctx part stays hidden). In the next long task, check that Claude sends a `🔵 [n/N]` update at least every ~5 tool calls. Record both in D93's `Verified:`.
- [ ] D93: a check that a repo's long-running scripts follow the heartbeat rule (e.g. in the `test-sh` linter: a captured runner without a heartbeat → WARN). Until then the rule is enforced only by review.

- [ ] 2026-11-24 — After Saturday's `latest-deps` run: the report exists in `~/dev/audit-reports/latest-deps/`, the log has no traceback, and the *Vulns* column is filled. Check whether anything landed in `~/Library/Caches/latest-deps/.trash`, and if so which process left it (D92, Verified covers the tests only).
- [ ] 2026-11-24 — `latest-deps.py` plans bumps from the project's working tree (`plan_bumps(name, src, …)`) but tests a clone of the committed HEAD. With an uncommitted pin change, the planned set and the tested clone disagree, and a bump for a pin changed only in the working tree is silently missed. Plan from the clone instead (D92 session).
- [ ] D90, 2026-11-23: after the Sunday audit (2026-11-29 10:00), check `~/dev/audit-reports/security-audit-2026-11-29.md` § 9 for the `HF …` lines (or the single `HF: nothing new` INFO) and the `hf-models-2026-11-29.md` pointer, and that the file exists at mode 600. Check that the launchd run reached huggingface.co (no "check incomplete: … fetch failed"). Record it in D90's `Verified:`.
- [ ] D89, 2026-11-22: after the next 07:00 daily report (2026-11-23), check that `~/dev/audit-reports/daily/daily-2026-11-23.md` exists (the first since the 2026-11-20 crash), that its stdout in `~/Library/Logs/daily-report/launchd.out` has the `Flows map:` line, and that `~/dev/audit-reports/flows/flows.html` has that morning's time. Check that the Daily report card is no longer `stale`. Record it in D89's `Verified:`.
- [ ] D86, 2026-11-21: after the Sunday weekly cleanup (2026-11-22 09:00), check that `~/dev/audit-reports/weekly-cleanup/weekly-cleanup-2026-11-22-*.md` exists at mode 600 with `Reclaimed`, `Memory (before)`, `Memory (after)` and `Self-check: OK` in its summary. Check that the notification names the report, and that the next daily report's `weeklycleanup` row shows the RAM verdict and the path. Record it in D86's `Verified:`.
- [ ] D84, 2026-11-20: in a new Claude Code session, check that a finished turn shows a "Finished in <dir>" Mac banner right away, and that a finished task sends a push to the phone while Remote Control is connected. If no banner appears, check System Settings → Notifications for Script Editor. Record it in D84's `Verified:`.
- [ ] D79, 2026-11-17: after the Sunday audit (2026-11-22), check section 11 *CI status*: counts match a by-hand `scripts/ci-status.py`, `~/dev/audit-reports/ci-status/ci-status-2026-11-22.{md,tsv}` exist at mode 600, and red security workflows are FAIL lines. Check the next daily report's `## CI` line and its one Needs-action line. Record it in D79's `Verified:`.

- [ ] D78, 2026-11-16: after the first Saturday run with the Expo phase (2026-11-21), read `~/dev/audit-reports/latest-deps/expo-2026-11-21.md`. Commit any `applied` bump in its repo with a CHANGELOG line (and a DECISIONS entry for an SDK major). Check that `reverted` and `broken-by-latest` checkouts are byte-identical. Check the daily report's *All launchd jobs* section and its Expo counts the next morning. Record it in D78's `Verified:`.
- [ ] D76, 2026-11-16: check the `latestdeps` agent's first Saturday run (2026-11-21): the report in `~/dev/audit-reports/latest-deps/`, how long it took, nothing left in `~/Library/Caches/latest-deps`, `git status` clean in the projects. Then section 10 in the Sunday audit (2026-11-22) and the daily report's `latestdeps` row. Record it in D76's `Verified:`.
- [ ] D76, 2026-11-16: add a `--ci` flag (skip the local gate scan) to every project the first report marks `needs-ci`, and fix or skip-list the `already-failing` ones. Each is a change in that project's repo, with its own CHANGELOG line.
- [ ] D74, 2026-11-15: `~/dev/CLAUDE.md` § Where this file reaches says to re-run `codex-agents-sync` after editing it, but no such tool exists in dotfiles (searched `bin/`, `scripts/`, `claude/`). Either write it (build `~/.codex/AGENTS.md` from the workspace file, the global file and the do-not-touch register) or correct the sentence. Until then Codex lacks the new data rule. Record it in D74's `Verified:`.
- [ ] D72, 2026-11-15: open `maintenance-app` after the next daily report (07:00) and check the
      Backups tile, table and grid over the real register. The new encrypted target shows
      `missing` until its remote is set up (`~/dev/TODO.md`). Record it in D72's `Verified:`.
- [ ] D73, 2026-11-15: use `notes-app` in the browser: search a word, a phrase, open a note, and
      check the highlighting and the light/dark styling. Record it in D73's `Verified:`.
      2026-11-19: now always on at `127.0.0.1:8749` (D81). Get the bookmark with
      `notes-app --port 8749 --token-file ~/.config/notes-app/token --print-url`.
- [ ] D81, 2026-11-19: after the next reboot or login, check that `com.pieterdejong.notesapp` came
      back up (`launchctl print gui/$(id -u)/com.pieterdejong.notesapp | grep state`) and that the
      bookmark still works with the same token. Record it in D81's `Verified:`.
- [x] D102, 2026-11-27, done 2026-11-30 (`2fcc165`): merge `feat/deploy-project` (worktree `dotfiles-wt-deploy-project`,
      rebased onto `daily-report` `8a61587`) into `daily-report`, once `~/dev/dotfiles`' uncommitted
      work (D93–D101) is committed. Both append to `design-decisions.md`, `CHANGELOG.md`,
      `SESSIONS.md`, `TODO.md` and `test.sh`, so keep both sides. Until then `deploy` isn't on PATH.
- [ ] 2026-11-30: `./test.sh docs` fails 2 "synced" checks. The live `~/.claude/CLAUDE.md` has
      § File identity (`same`, D97, on the unmerged branch `same-bytes`), and the live
      `~/dev/templates/CLAUDE.md` has the template-repos text (branch `template-repos`). Merge those
      branches into `daily-report`; that clears both checks.
- [x] D102, 2026-11-27, done 2026-11-30 (canary run 4 green, after 3 fixes to the production URL): first real `deploy` run. Since 2026-11-28 the deploy canary's first run
      (D103, below) is that run: it pushes and goes live on its own repo, never on a real
      project. Record it in D102's `Verified:` too. The padj step stays stub-only, because the
      canary repo is private.
- [ ] D103, 2026-11-28, after the merge above: add `ev_deploycanary` to `scripts/daily-report.py`
      `sources`, with cases in `scripts/test-daily-report.py` (green, red, blocked, no report yet);
      add a `deploy-canary` flow to `private/registers/flows.json` (schedule `sun` `12:00`,
      launchd check `ok_exit [0]`, `newest` report glob); then `./test.sh daily views flows`.
- [x] D103, 2026-11-28, done 2026-11-30: `gh repo create pieteradejong/deploy-canary --private`,
      the clone, the first commit through the gate (pushed over SSH: the `gh` token has no `workflow`
      scope), `vercel-project init --name deploy-canary-padj`, and `check` exits 0.
- [x] D103, 2026-11-30, done 2026-11-30 (run 4: good green · bad held · fix green, exit 0): the first `scripts/deploy-canary.sh` by hand. On 2026-11-30 it was
      `blocked`: the 2026-11-30 audit has a new FAIL, llm-compiler's Gitleaks CI red that day.
      That FAIL was not a leak. llm-compiler's tag-pinned `gitleaks.yml` hit GitHub's API rate
      limit before scanning. It was fixed in llm-compiler on 2026-11-30 (`8ad4bfb`, its
      `docs/DECISIONS.md` #1): CI is green, and a full audit was rerun the same evening.
      Run it once the audit's "new" list has no FAIL. Expect `good green · bad held · fix green`, and
      check that the bad phase's hold detection matches how Vercel reports a held build. Record
      it in D103's `Verified:`.
- [ ] 2026-11-30, `scripts/security-audit.sh` § Since last run: the 2026-11-29 report listed 5
      gitleaks FAILs as new (chatbox, chatterbox, chatterbox-server, databases, web-historian),
      though all 5 are in the 2026-11-24 report. The 2026-11-30 report has them as unchanged.
      Find why the diff missed them (41 new, 24 resolved hints at a changed finding key). It
      matters because `deploy` refuses on any "new" FAIL.
- [ ] 2026-11-30: other owned repos may still call `gitleaks/gitleaks-action@v2` beside the shared
      security workflow. It makes an unauthenticated API call that fails on shared-runner rate
      limits and reads as "CI red" in the audit (llm-compiler's decision #1). Find them with
      `grep -l gitleaks-action ~/dev/projects/*/.github/workflows/*`, skipping forks and
      do-not-touch repos, and remove each duplicate, one repo at a time with Pieter's OK.
- [x] D103, 2026-11-28, done 2026-11-30: install `macos/com.pieterdejong.deploycanary.plist`
      (`launchctl bootstrap`), and add its launchd register row and a § Changes line (D69).
- [ ] D103, 2026-11-30: check the first Sunday 12:00 run under launchd, on 2026-12-06: the report in
      `~/dev/audit-reports/deploy-canary/`, `~/Library/Logs/deploy-canary/launchd.out` (the
      `gh` keychain login from a launch agent), and, after phase B, the daily report row and the
      control room.

- [ ] D70, 2026-11-14: check the first scheduled 07:00 run of `com.pieterdejong.dailyreport` (Sun
      2026-11-15): `~/dev/audit-reports/daily/daily-2026-11-15.md` exists, its window starts at the
      2026-11-14 run, Administrative work is a real diff (no baseline note), the notification
      appeared, `launchctl list` shows exit 0 or 1. Record it in D70's `Verified:`.
- [ ] D70, 2026-11-14: after the 03:00 backup that follows, `rclone lsf
      gdrive:Backups/dev-backup/audit-reports/daily/` lists the reports. Note that the `dev` target
      currently ends FAIL (check differences), which the report flags daily. Record it in D70.
- [ ] D71, 2026-11-14: open `maintenance-app` in the browser and check the four views over the
      real report (the Chrome extension was not connected, so only HTTP checks ran). Record in D71.
- [ ] D70, 2026-11-14: `security-audit.log` holds a 2026-11-10 line pointing at a report in a
      Claude scratchpad. A test or by-hand run appended to the real log, and `maintenance-status`
      reads its last line. Find which run and make it use a fixture log.
- [ ] D71, 2026-11-14: optional follow-ups: a *Daily* tile on `dashboard.html`, and backfilling
      history from old logs (the app starts at the first daily report).
- [ ] D63, 2026-11-10: run `./test.sh --docker` once (`colima start`; pulls `debian:bookworm-slim`),
      and see the `toolchain`, `coverage` and `scan` suites pass in CI on the next push.
- [ ] D63, 2026-11-10: decide on `ruff format`: 10 Python files would be reformatted. Either one
      `./run.sh format` commit, then a `ruff format --check` step in `test.sh`, or leave it.
- [ ] D62, 2026-11-10: a fresh Claude Code session in `~/dev` shows the `✗` detail lines at start,
      and the Sun 2026-11-15 10:00 audit's section 6 (through `security/lib/loose-files.sh`) reads
      as before. Then fill in D62's `Verified:` line.

- [ ] D37 live check, 2026-10-17 — in a fresh Claude Code session under `~/dev/projects/chrome-bookmarks`
      every prompt shows the three `followup` lines; a reply naming open work with no `TODO.md`
      touched is blocked once by `stop-log-check`; the same at `~/dev` itself. Record in D37's
      `Verified:` (the suite covers it; the live check is what proves the hook is wired).
- [ ] First weekly `dotaudit` with `docs-redundant`, Sun 2026-10-18 — baseline was 0 findings over
      50 log files on 2026-10-17 (`doc-dupes --all`); record the count in D37.

- [ ] Sun 2026-10-11 09:00 — first launchd run of the rewritten `bin/weekly-disk-cleanup.sh`
      (D27 plus the Trash probe). `~/.weekly-disk-cleanup.log` should show every D27 step, the
      pip step reclaiming under launchd, the Trash step saying `no Full Disk Access … skipped`,
      and a `Reclaimed:` line. Record in D27's `Verified:`.
- [ ] Sun 2026-10-11 10:00 — first report with `## Since last run` (D30). Check it against the
      2026-10-04 report by eye; the notification shows new/resolved counts. Record in D30.
- [ ] Open `~/dev/audit-reports/dashboard.html` after that audit (D28 `Verified: NOT YET`).
- [ ] `scripts/mac-maintenance.sh --dry-run` on this Mac, then a real run; record in D29.
- [ ] Sun 2026-10-18 09:00 — first launchd run of the cleanup that mails its result (D31). The
      mail should arrive with subject `weekly-disk-cleanup on <host>: Reclaimed N MB` and the
      same text as `~/.weekly-disk-cleanup.log`; no Keychain prompt should have appeared, and
      the log must not end in `WARN: report not mailed`. Record in D31's `Verified:`.
- [ ] Sun 2026-11-01 09:00 — first launchd run with the stale-node_modules step (D47).
      `~/.weekly-disk-cleanup.log` should show `--- Stale node_modules …`, about 43 folders, and
      `Stale: 0` (nothing is 60 days idle yet). Check that `git` and `find` worked under launchd's
      PATH (no errors in that section). Record in D47's `Verified:`.

## Needs Pieter

- [x] 2026-12-29: simulated public version of the control room on Vercel (invented data, replayed in a loop, in a folder `simulated/`). Agreed in principle, not built. Four choices open: a week with a failure and a fix, or steady activity; frames drawn by the real code, or drawn in the browser; inside `dotfiles/simulated/`, or its own repo; indexed by search engines, or by link only. The first public deploy needs an OK. — built 2026-12-30 (D134): a week with a failure and a fix, frames drawn by the real code, its own repo `control-room-demo`, by link only. What is left is in the three lines below.
- [ ] 2026-12-30 — D134, needs Pieter: `control-room-demo` is private on GitHub. Going public waits on `github-security-sweep.sh --check` (exit 1: Dependabot alerts off on three private repos, this one included); `--apply` changes GitHub settings and needs an OK. Then the go-public checklist's last step and the visibility change.
- [ ] 2026-12-30 — D134, needs Pieter: GitHub did not start the demo repo's CI jobs ("recent account payments have failed or your spending limit needs to be increased"). Check Billing & plans; re-run the `ci` workflow there and read it.
- [ ] 2026-12-30 — D134: choose a host for a live URL (GitHub Pages or a Vercel project); the first deploy needs an OK. Also open in the demo repo's own `TODO.md`: indexing, the `LICENSE` holder next to "© Coevian" on the pages, samples for the simulated Memory page. Rebuilding the pages when the app changes is by hand (`./build.sh`).
- [ ] 2026-12-29, D128: after `control-room open`, does the plain address `http://127.0.0.1:8750/` still say forbidden in the browser you use? If yes, say which browser and how you opened it: the cause of the two forbiddens was not observed.
- [ ] D125, 2026-12-29: two stale pages are left in `~/dev/audit-reports/`: `dashboard.html` and `flows/flows.html`. Nothing writes or serves them any more. Move them to the Trash, or say to leave them; a delete needs your OK.
- [ ] D79, 2026-11-17: approve creating the private canary repo: `gh repo create pieteradejong/template-ci-canary --private --description "Generated: curated template CI runs (dotfiles D79)"`, with a README saying it is generated and the GitHub baseline (`github-security-sweep.sh --check`). Then run `scripts/template-canary.sh --only ts-web/minimal-mvp`, check the run in `gh run list -R pieteradejong/template-ci-canary`, then run all 7. Record the result in D79's `Verified:`. A red template there is fixed in `~/dev/templates`, with its own changelog line.
- [ ] D79, 2026-11-17: decide whether the weekly audit runs the template canary unattended (each run pushes 7 `canary/*` branches to the private repo). If yes, make it a section 12 behind the existing `--templates`-style flag and record the standing OK in D79. Until then it runs by hand after a template change.
- [ ] D79, 2026-11-17: this session's work is uncommitted on branch `daily-report`: the gate, dotaudit, `ci-status.py`, `template-canary.sh`, audit section 11, daily report, `test.sh` suites, docs. Commit and push through `ship` once Pieter OKs it (public repo). After the push, check that this repo's CI goes green with `actionlint` in the brew install.

- [ ] D78, 2026-11-16: six launchd plists point at programs that no longer exist (the daily report's *All launchd jobs*, flag `program missing`): two Homebrew agents in `~/Library/LaunchAgents` (mongodb-community@5.0, rabbitmq) and four daemons in `/Library/LaunchDaemons` (an old postgresql@14, istatmenus installer helper, an ExpressVPN daemon, an Edge updater). Decide which to remove. The `/Library` ones need `sudo` (`launchctl bootout system/<label>`, then the plist to the Trash), and every removal is one approval per step.
- [x] D76, 2026-11-16: approve installing the launch agent `com.pieterdejong.latestdeps` (Saturdays 22:00): `cp macos/com.pieterdejong.latestdeps.plist ~/Library/LaunchAgents/ && launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.pieterdejong.latestdeps.plist`, then flip its row in the launchd register to `yes` with a dated § Changes line. Done 2026-11-16 (D78 session): installed, register row `yes`, `launchctl list` shows it.
- [x] **Committed 2026-10-23.** `claude/settings.json` had an uncommitted `statusLine` block (model · directory, via `jq`) from an earlier session; commit it with a CHANGELOG line or drop it. Left out of the 2026-10-22 merge on purpose — 2026-10-22, D41 merge (`c6d3ed2`)
- [ ] Push branch `prompt-followup` (D37, commit `007a3a0`) and fast-forward `main`, 2026-10-17 —
      waits for Pieter's go-ahead (push is outward-facing). The D38 `pwd-gen` work was left in the
      working tree and is committed separately by its own session; D37's hunks of `CHANGELOG.md`,
      `TODO.md`, both READMEs, `test.sh` and the decision log were staged alone (`git hash-object` +
      `update-index`, no pwd-gen line in the commit) rather than committed together, so each decision
      has its own commit.
      The branch also carries D38 (`3033ca6`) and D39 (`fd09cb4`, model-selection section in
      `claude/dev-CLAUDE.md`), 2026-10-17; one push covers all three.

- [x] **Mail reports: the one-time setup** (`docs/maintenance.md` § Email reports): a Gmail App
      Password, `security add-generic-password -U -s dotfiles-mail-report -a <address> -w`,
      then `mail-report --test`. Until then every real run logs `WARN: report not mailed
      (mail-report exit 3)` and otherwise behaves as before.
      Closed 2026-11-09, never done: superseded by D60 (reports stay on the Mac, `mail-report`
      archived).

- [ ] **rclone: create a personal Google Drive client_id** before the shared one is retired
      (rclone says "during 2026"), or the daily docs backup stops. Seen in
      `~/docs/.backup/logs/launchd.out` on 2026-10-10. https://rclone.org/drive/#making-your-own-client-id
- [ ] **Docs backup failing**: `com.pieterdejong.docsbackup` last exit 1, `dev: FAILED rc=1` in
      `~/docs/.backup/logs/launchd.out` (`~/docs/.backup/backup_docs.py`), so the `~/dev` part of
      the daily backup is not completing. Flagged by the first `maintenance-status` line (D60) on
      2026-11-09; not yet investigated. Clears when the status line stops listing `docsbackup`.
- [x] Audit §3: three private repos lack Dependabot alerts, every week since 2026-09-27 —
      `scripts/github-security-sweep.sh --apply` (outward-facing: confirm first).
      **Done 2026-11-12** (12 repos by then): `--apply` → `12 applied, 0 error(s)`; `--check` →
      `0 need changes`, exit 0. Alert triage follow-ups are in `~/dev/TODO.md`.
- [ ] Audit §3 refills: a new or recreated private repo starts with Dependabot alerts off (10 of
      the 12 fixed on 2026-11-12 were created after the 2026-09-14 sweep). Turn alerts on at repo
      creation (first-commit checklist, `security-and-privacy.md` §4, or the creation script) —
      2026-11-12, `audit-reports/github-security-2026-11-12-apply.tsv`.
- [ ] `scripts/security-audit.sh` §3 FAIL text names secret scanning, push protection and
      Dependabot alerts even when only one is missing; print the actions actually pending (TSV
      column 6) — 2026-11-12.
- [ ] `scripts/github-security-sweep.sh`: a private repo reporting secret scanning `disabled`
      (not `unavailable`) gets a PATCH that will likely fail on this plan; treat it like
      `unavailable` or add a stub test for it — 2026-11-12, read from the code, not reproduced.
- [ ] Pieter: `origin-backend-take-home-assignment` (public) had Dependabot alerts on 2026-10-25
      and off by 2026-11-01, cause unrecorded (re-enabled 2026-11-12). Check the repo's settings
      audit log if it matters — `audit-reports/github-security-2026-11-01.tsv`.
- [x] Audit §6: the recovery-codes file at the root of `~/dev` — into the password manager, then
      delete it (open since 2026-09-07; also in `~/dev/TODO.md`). **Done 2026-11-08** by Pieter;
      verified: no match on disk, and the live section-6 scan has no FAIL (D62).
- [ ] Pieter: regenerate the GitHub recovery codes (Settings → Password and authentication) so
      copies of the deleted file in backup history are useless — 2026-11-10,
      `docs/warnings-runbook.md` § secret file on disk, step 3.
- [x] Pieter's OK to commit D62 in the live checkout. `CHANGELOG.md`, `TODO.md`,
      `docs/design-decisions.md`, `docs/maintenance.md`, `scripts/security-audit.sh` and `test.sh`
      also hold another session's uncommitted D61 work, so either both go in together or my hunks
      are staged alone — 2026-11-10, D62. **Done 2026-11-11:** "commit and push all"; D61, D62 and
      D63 went in together on `gate-hardening` after a green `./test.sh`.
- [ ] Audit §4: findings AU-1 and AU-2 in the private register (old secrets in GitHub history) —
      revoke or confirm dead, record the output. These are eight of the ten weekly FAILs.
- [ ] Full Disk Access for the cleanup under launchd: grant it to `/bin/zsh` (broad) or keep
      sweeping Trash by hand. Current: by hand.
- [ ] `macos/com.pieterdejong.rcdev.plist` differs from the live agent (`run` vs `run dev`);
      `dotfiles status` reports it. Decide which is canonical and copy it over.
- [ ] `./test.sh dotaudit`: two failures seen on 2026-10-10 before any maintenance change
      (`unpinned-deps-skipped` reported on the clean fixture; `unpinned-deps` count). Not part of
      the maintenance work.
- [ ] Commit `private/claude/claude-json.json` (first `~/.claude.json` export) in the private repo, and check after the next Claude Code restart that `sync-dotfiles.sh status` still says `claude-json.json: in sync` — 2026-11-21, D85
- [ ] Test `sync-dotfiles.sh restore` merging `claude-json.json` on a fresh machine or a throwaway `HOME`, then move D85 to `Verified: YES` — 2026-11-21, D85

## Roadmap

Planned additions, each with its reference doc. Nothing here is built yet. Source:
[`docs/mac-overheating.md`](docs/mac-overheating.md), the 2026-10-10 diagnosis of this Mac at
~100°C with `BTLEServer` at 82% CPU.

- [ ] **Thermal check in `mac-maintenance.sh`**: a `--- HOT PROCESSES ---` block in the report
      (the `top -o cpu -l 2` snapshot). Read-only, so it needs no decision entry. Doc § 2.
- [ ] **`restart_if_hot BTLEServer 50`** in `mac-maintenance.sh`, through `act` so `--dry-run`
      prints instead of kills; tested in `scripts/test-mac-maintenance.sh` with a fake `top` and
      `pgrep` on `PATH`. Needs a decision entry (D32; D31 went to the mailed reports): the
      script's first step that touches a running process, and the first `sudo` in any
      maintenance script. Doc § 4.
- [ ] **Sudoers rule** `/etc/sudoers.d/btleserver`, outside the repo, by hand with `visudo`;
      record it in `docs/reinstall-commands.md` once added. Doc § 5.
- [ ] **Every-30-min watchdog agent**, only if the spike recurs after a reboot. Would be the sixth
      `com.pieterdejong.*` plist and the first on an interval: At-a-glance row in
      `docs/maintenance.md`, `sync-dotfiles.sh status` coverage, same D32 entry. Doc § 6.
- [ ] **Find the device**: Bluetooth off for a minute to confirm, then unpair one at a time. The
      watchdog treats the symptom. Doc § 3.

## Tooling

- [ ] 2026-12-30 — D133: measure the rendered pages' contrast in a browser (the test computes from the tokens), check the Audit and Memory chart colours on the new grounds, and look at every tab's phone screenshot one by one.

- [x] 2026-12-30 — done the same day through one shared layer (D133); browser-measured contrast and the chart colours stay open, listed below. D132: roll the new look out tab by tab after Pieter's OK on Home: Launchd, Agents, Templates, Maintenance, Models, Flows, Audit. Per tab: chips instead of emoji dots and round pills, the label recipe, rules instead of boxes, 16 px body (Flows is 15 px). Then measure the rendered pages' contrast in a browser, and check the Audit and Memory chart colours against the new grounds.
- [x] 2026-12-30 — navy confirmed by Pieter; emoji stay as tab marks (D133). D132: choices Pieter has not confirmed: navy as the accent (terracotta and the templates' blue were the others), and emoji kept in the nav and tile labels only.

- [ ] 2026-12-29, D129, real-time flows step 2: show how fast data moves on a running flow. Sample the job's processes every few seconds for network and disk bytes (`nettop`, the process accounting calls; no admin rights expected, not yet tested on this Mac) and draw bytes per second as line thickness or a rate on the flow.
- [ ] 2026-12-29, D129, real-time flows step 3: show the transfer's own progress (files done, bytes left, time remaining). The backup wrappers would have to expose what their tool reports; touches each backup job.
- [ ] 2026-12-29, D129: a flow run by hand from a terminal is not seen as running (only launchd jobs are), and the live view is empty most of the day because jobs run for minutes, mostly at night. Consider a "last run, replayed" mode.
- [ ] 2026-12-29, D127: the token section shows counts only. Not built: cost in money (needs a price table kept current), plan limits, and a longer history than 7 days (Claude Code deletes old transcripts, so that needs a daily total written to a file).
- [ ] 2026-12-29, asked by Pieter: control room, investigate colour schemes and themes that make the pages give clear insight and look good (one palette for all tabs, light and dark, checked for colour-blind readers). Related: the three stylesheets not yet merged (D125).
- [ ] 2026-12-29, asked by Pieter: control room, show through animation what is happening live in the system (a job starting or finishing, a session going busy or waiting, a model loading). Investigate first: which events can be seen as they happen, and motion that respects `prefers-reduced-motion`.
- [ ] 2026-12-29, D126: `daily.stdout_path()` reads a plist with Python's parser, which refuses three of our plists that launchd accepts (a comment holding `--`: controlroom, notesapp, notesarchive), so the daily report finds no log path for them. `timeline.load_plist()` has the `plutil` fallback; use it there too.
- [ ] 2026-12-29, D126: the Launchd timeline's past is one square per day because only 2 of 17 jobs write a time per run. If hour-level history is wanted, have each wrapper append `time exit` to one run log.
- [ ] D125, 2026-12-29: the control room still has three stylesheets with three sets of colour names: `app/dashboard.py` (Audit, Maintenance, notes), `app/agents.py` (Home, Agents, Launchd, Models) and `app/flows.py` (Flows). The page shell and the nav are shared; the colours and the chip, card and table styles are not. Merging them changes how pages look, so it is its own session, with the `mobile-vetting` audit and a look at every tab.
- [ ] 2026-12-29, from the survey of `scripts/` that led to D125; proposed, not agreed: (1) one `scripts/lib/` bash file for the colour variables and `pass`/`fail`/`header`, which 16 to 18 scripts each define for themselves; (2) build the tool table of `scripts/README.md` from the script headers, which are already the documentation; (3) split `scripts/test-bin.sh` (2,100 lines) and `scripts/test-security-tools.sh` (1,000 lines) by the tool they test.
- [ ] 2026-11-25 (D94): work through the `unused-deps` WARNs one repo at a time with the
      `deps-vet` skill, removing only what Pieter approves. Not a sweep: each repo is touched when
      it is next worked on, and gets its `unused-deps` `test.sh` step then.
- [ ] 2026-11-25 (D94): mutation-check `scripts/audit/75-unused-deps.sh` (the suite is over
      10 minutes, so it was run once green but no assertion was seen to go red), and check that a
      fresh session loads `deps-vet` unasked from a "bump this package" prompt.
- [ ] 2026-11-25 (D94): extend `deps-vet` to Go (`go mod tidy -diff`) if a Go repo becomes active.
      Today it vets JS/TS and Python only.

- [ ] 2026-11-19 (restore-testing review): a fresh restore from the repo alone very likely leaves a
      broken shell. Found by reading, not run. `shell/.zshrc` sets `ZSH="$PERSONAL_HOME_DIR/.oh-my-zsh"`,
      and `PERSONAL_HOME_DIR` is set only in the live `~/.zshrc.secret`, not in
      `.zshrc.secret.template`, `.zprofile` or `.zshenv`. Nothing installs oh-my-zsh or the
      `~/powerlevel10k` clone that line 364 sources: the Brewfile's `powerlevel10k` lives under
      `/opt/homebrew/share`. Fix: derive the variable from `$HOME`, and add an oh-my-zsh and p10k
      bootstrap to restore or `init.sh`.
- [ ] 2026-11-19 (restore-testing review): `./test.sh --docker restore` fails 15/16. The assertion
      greps `.zshrc.secrets` (plural), but `.zshrc` sources `.zshrc.secret`. It has gone unnoticed
      because neither CI nor the default run executes the suite (`skipped: needs --docker`). Fix the
      grep, and make a skipped `restore` visible: run it in CI on ubuntu, where Docker exists.
- [ ] 2026-11-19 (restore-testing review): `tools/Brewfile` was last written 2026-09-22. This Mac
      has 9 formulas it lacks (actionlint, fclones, fswatch, hadolint, qrencode, restic, uv, zbar,
      zizmor) and 3 casks (azure-cli, raspberry-pi-imager, redis-stack-server), and it lists
      rabbitmq, which is not installed. A Mac rebuilt from it fails `./test.sh` (actionlint is
      required). Nothing alerts on this. Add a drift check to `mac-maintenance.sh` or the daily
      report.
- [ ] 2026-11-19 (restore-testing review): `sync-dotfiles.sh status` compares 8 of the files that
      restore writes. It skips `.zprofile`, `.gitignore_global`, `ssh/config`, both editor
      settings, the iTerm plist and 5 of 10 launch agents. Today live `~/.zshrc` has 6 lines that
      are not in the repo (an archived function, a PATH line added by an installer), and the
      `rcdev` plist differs. Make `status` cover exactly what `restore` writes, from one shared
      list.
- [ ] 2026-11-19 (restore-testing review): no test reproduces a working Mac. Proposal, awaiting
      Pieter: (1) the drift checks above, daily; (2) the Docker restore in CI on every push;
      (3) a weekly GitHub Actions `macos-latest` job: restore into a fresh `$HOME`, then
      `brew bundle` (core subset), `init.sh`, `./test.sh` and `test-dotfiles-setup.sh`; (4) a
      monthly local Tart macOS VM for the full new-Mac path (clone, restore, full Brewfile,
      `init.sh`, a login shell, the launch agents loaded, `./test.sh`). Each needs its own decision
      entry.

- [x] 2026-11-19 (D38): `pwd-gen` hardening review. (1) no `-I`, (2) unpinned wordlist,
      (3) clipboard never cleared → done 2026-11-19, D83. (5) no uniformity test → done, D82.
      (4) weak-output floor → now suggestion 3 below.
- [ ] 2026-11-19 (D83): live-check `pwd-gen --copy` on the real clipboard: paste works, the
      clipboard is empty after 30 s, and something copied in between survives. Also check whether
      the clear reaches Universal Clipboard on another Apple device. Record it in D83's `Verified:`.
- [ ] 2026-11-19 (`docs/pwd-gen.md` § Suggested changes): pick from the seven suggestions. They are:
      copy by default on a TTY, a concealed pasteboard type, a strength floor, a
      double-click-safe preset, `--copy` with `-n` > 1, `passwordrules` input, and site-safe
      passphrases. Each is its own change with a CHANGELOG line.
- [ ] 2026-11-19 (test-sh skill lint): `test.sh` has `set -u` but no `pipefail` (lint `strict`).
      Add `set -uo pipefail` as its own change, and check that no suite relies on a failing pipe
      stage being ignored. The lint's `cd-first`, `summary` and `step-what` FAILs are naming
      mismatches (`BASH_SOURCE`, the `════ summary` table, `suite_what`), so either teach
      `testsh-lint.sh` those names (skills repo) or rename here.
- [ ] 2026-11-16 (D77): confirm in a fresh session that the workflow skills load unasked (they are
      linked and their private repo is pushed). Open items for the skills themselves:
      `~/dev/skills/TODO.md`.
- [ ] 2026-11-16 (D77): this session's edits here (D77, the changelog line, `claude/dev-CLAUDE.md`,
      this file, `docs/SESSIONS.md`) are uncommitted, on a branch that already held other
      uncommitted work. Commit them with that work or on their own.
- [ ] 2026-11-16 (D77): `codex-agents-sync` is not on this branch (it is in the `dotfiles-wt-claude-md`
      worktree), so `~/.codex/AGENTS.md` was not rebuilt after the § Session workflow edit to
      `claude/dev-CLAUDE.md`. Re-run it once that branch lands.
- [ ] 2026-11-16 (D75): CI runs `./test.sh mobile`, but without the skill's npm deps and WebKit its audit
      and template cases skip, leaving only the static and simulator-stub cases. Add to `ci.yml`:
      `npm ci --prefix claude/skills/mobile-vetting` and
      `npx --prefix claude/skills/mobile-vetting playwright install --with-deps webkit chromium`. On Linux
      the Chrome lookup finds nothing and Playwright's Chromium is used. Then make a skip a failure under CI.
- [ ] 2026-11-16 (D75): `scripts/sync-dotfiles.sh restore` should create the
      `~/.claude/skills/mobile-vetting` symlink and run its `npm ci`. It was made by hand this session, and
      `init.sh` never writes into `$HOME`. Add a case to `scripts/test-dotfiles-setup.sh`.
- [ ] 2026-11-16 (D75): `scripts/ios-simulator.sh` has only run against stub `xcrun`. This Mac has no
      iPhone simulator runtime. Install one (Xcode → Settings → Components), run it on a real page, and
      check the boot, screenshot and shutdown steps.
- [ ] 2026-11-16 (D75): a new Claude Code session under `~/dev` lists `mobile-vetting` and loads it on its
      own for a UI change (trigger check), without being named. This session only saw it appear in the
      skill list.

- [ ] 2026-11-14: `scripts/test-dev-audit.sh` § 9 (full run against `~/dev`, fork exhaustion) passes no
      skip list. On CI, which has no `private/`, `dev-audit.sh` exits 2 at once, so the case passes without
      testing anything. Give it the fixture skip list, or skip it explicitly when `private/` is absent. Found
      while fixing the launchd cases' CI failure (`1fbf26b`).
- [ ] `stop-log-check` counted committed files and another session's uncommitted files as this session's changes: `vercel-live-reusable.yml` and `vercel-project` were committed under D42, and `media-backup` is D46. In the same turn it said no `CHANGELOG.md`, decision or `TODO.md` change was made, although D52's session had edited all three. Same family as the re-ask item in `~/dev/TODO.md`. Added 2026-10-29.
- [ ] Schedule `scripts/claude-md-check.py`: in the weekly maintenance job (mailed with the rest), or in `whatsup` at `~/dev` (it adds about 2s of probes to every session start). Added 2026-10-29, D52.
- [ ] D52 live check: a fresh Claude Code session under `~/dev/templates/` lists `templates/CLAUDE.md` among the loaded memory files. Then set D52 `Verified` to yes. Added 2026-10-29.
- [ ] `stop-log-check`: `LOGS_OPEN_WORK_ERE` matches `TODO` anywhere, so a reply saying "no decision, changelog or TODO entry is needed" was blocked as naming open work (2026-10-29, the D52 session). Match `TODO` only as an item marker, or skip it in a negated clause, and add the sentence as a case in `scripts/test-logs.sh`. Added 2026-10-29.
- [ ] A `bin/` command for the do-not-touch register's non-personal-remotes `find` loop, so the check is one word instead of a pasted snippet. The command goes here; the register (private) points to it. Added 2026-10-29, D52 review.
- [ ] Spot-check D41 in the next session that looks up library docs: did it try `<domain>/llms.txt` first, and fall back silently on a 404? Then set D41 `Verified` to yes. Added 2026-10-20, `docs/design-decisions.md` D41.
- [ ] `security-audit.sh`: callees should print the path they wrote instead of the composer
      rebuilding `findings-$STAMP.tsv` (`scripts/README.md`, audit item 3).
- [ ] `test.sh`: shellcheck an explicit list → a glob, so a new script cannot fall through
      (audit item 7). `dothelp.sh`, `test-dotfiles-setup.sh`, `test-dev-audit.sh` are unlinted.
- [ ] `sync-dotfiles.sh`: `status` covers all five plists; `backup` and `restore` copy only the
      two with absolute paths. The other three are loadable as is — copy them by hand for now.
- [ ] Monthly checklist (`docs/maintenance.md` § Monthly): last completed — not recorded.
- [ ] Ideas deliberately not automated: the `IDEAS` block at the end of `bin/weekly-disk-cleanup.sh`.
- [x] Commit `bin/pwd-gen` + `config/pwd-gen/` + `scripts/test-pwd-gen.py` (D38), 2026-10-17 — the tree
      also holds the uncommitted `doc-dupes` work (D37) in the same files (`CHANGELOG.md`, both
      READMEs, `test.sh`, the decision log); decide whether to commit both together or split the
      hunks, then push after confirming.
      → Split, 2026-10-17: D37 went alone as `007a3a0` on `prompt-followup`; the pwd-gen hunks are
      what remains unstaged in this tree.
      → Committed 2026-10-17 on `prompt-followup` as its own commit (D38); push still needs Pieter's
      confirmation, together with the D37 push/merge item above.
- [x] `./test.sh logs` failed once as of 2026-10-17 07:50: `todo-cross-file: reported against the file checked,
      with both states` (`scripts/test-logs.sh:516`, the uncommitted `doc-dupes` work of D37). Seen while
      verifying D38; not caused by `pwd-gen`. Fix or confirm fixed before the D37 commit.
      → Resolved 2026-10-17 07:55 by the D37 commit `007a3a0`: `./test.sh logs` → 264 passed, 0 failed.

### Byte-level comparison (planned 2026-11-13, waits for the branch merges)

Planned in session 2026-11-13. Pieter chose *merge first, then build*: `merge-originals` (D51,
`bin/originals` with SHA-256 manifests and `verify`) and `claude-md-reach` (D66) both rewrite the
files this work touches (`scripts/test-bin.sh`, `scripts/test-docs.py`, `docs/design-decisions.md`).
The merge itself is `~/dev/TODO.md` "merge dotfiles branch `claude-md-reach`" (2026-11-12, D66).
Byte-level checks already in place: `test-docs.py` synced checks (`read_bytes() ==`),
`test-bin.sh:755,760` (`cmp -s`), `test-entrypoints.sh:75`, `test-security-tools.sh:587`,
`test-dotfiles-setup.sh:156` and `sync-dotfiles.sh:340` (`diff -q`); `sync-dotfiles.sh:352` also
accepts a match after `expand_home_paths`, which is weaker than "in sync" suggests.

- [ ] `scripts/test-docs.py` synced hints always say "copy the repo file to the live one". When the
      live file is the newer one (as `~/dev/CLAUDE.md` vs `claude/dev-CLAUDE.md` was on 2026-11-13),
      following that hint deletes the newer rules. Make the hint say which side is newer, show the
      first differing line, and name the copy in the right direction. The check itself stays
      byte-exact. Add a test with `DEV_CLAUDE_MD` pointing at a newer fixture. After both merges —
      2026-11-13
- [ ] `bin/same`, a read-only comparison tool (bash 3.2): `same A B` (lstat type, size, `cmp`;
      names CRLF/BOM/final-newline/whitespace-only differences), `-r` trees (`.git` skipped), `--meta`
      (mode, flags, xattr names), `--nfc` (NFC/NFD name clashes), `--dupes DIR…` (size → SHA-256 → `cmp`,
      hardlinks reported as already linked, never deletes). No manifest mode: that is
      `originals verify`'s job. Tests in their own file or in `test-bin.sh` after the merge; decision
      entry rejecting `fdupes`/`jdupes` (extra dependency, delete modes). After `merge-originals` —
      2026-11-13
- [ ] Hash-check the irreplaceable gitignored data in `~/docs/.backup/dev-includes.txt`.
      `backup_docs.py` runs `rclone check`, which compares local and remote as they are now, so a
      silent local change is synced and passes. Decide whether `originals verify` covers it (move or
      adopt the data into `originals_read_only/`) or whether a manifest is needed for paths that
      can't move (the memorial repo is do-not-touch: nothing may be written inside it). Record it
      as `~/docs/BACKUP.md` D24. After `merge-originals` — 2026-11-13
- [ ] `projects/media` verify checks only the size of each S3 object (`backup-media-to-s3.sh`
      verify block). Content proof is a single sampled file, through `restore-drill.sh`. Option:
      upload with `--checksum-algorithm CRC64NVME` (aws-cli 2.40 already checks in transit by
      default) and compare `head-object --checksum-mode ENABLED` with a local CRC64NVME for every
      key; fallback is presence only, with content proof left to the drill. Waits until the 12
      uncommitted files in `projects/media` (seen 2026-11-13) are committed; the item moves to
      media's `TODO.md` then — 2026-11-13
- [ ] `scripts/claude-md-check.py` on `gate-hardening` reports 3 FAIL in `claude/CLAUDE.md`: gh 2.103
      vs 2.104.0, Docker Compose 5.6 vs 5.7.1, Supabase CLI 2.122 vs 3.1.0. The live
      `~/.claude/CLAUDE.md` already has 5.7 and 3.1 (newer, likely from `claude-md-reach`). Re-run
      after the merge, then `--apply` whatever is still stale — 2026-11-13

## Privacy coverage of this repo (2026-10-29 review)

This repo is public. Pieter asked whether anything checks that it holds no sensitive data. The
gate, CI and the weekly audit do, but with the gaps below. They were mapped read-only on 2026-10-29.
`gate.sh scan-tree` on that day's tree was clean. Specifics live in the private findings register
and are cited here by ID only. Each fix earns its own decision entry when it is built.

- [ ] Full-history personal-data scan of dotfiles itself. Nothing reads this repo's history for
      personal data: `security-audit.sh` step 4 skips repos with a local clone (`:153`), dotaudit's
      history pass reads file names only, and CI history is gitleaks (secrets) only. Run step 4's
      `git log -p --all` scan of shapes and personal values on local public repos too, starting
      with this one. It would have reported SA-2.2h and the 16 historical home-path lines (SA-2.5,
      accepted under D11). Added 2026-10-29.
- [ ] The gate never applies `CONTENT_RULES` or `SECRETISH_RE`; only dotaudit does, weekly. Either
      wire them into `scan_added` in `security/gate.sh`, or correct the `security/patterns.sh`
      header, which says the gate uses them. Added 2026-10-29.
- [ ] Block binary plists in the gate (`bplist00` magic). Early `macos/*.plist` commits were binary,
      which gitleaks and `scan_added` cannot read. HEAD is XML now, but nothing stops a binary one
      coming back. Add a case to `scripts/test-security-gate.sh`. Added 2026-10-29.
- [ ] The fixture exemption also skips the personal-values check: in `gate.sh:182-184` the
      `EXAMPLE_PATH_ERE` filter runs before the personal-pattern check at `:215`. Fix this together
      with GW-1, which narrows the match to path segments. Also: fixture emails on domains outside
      the placeholder list (`company.io`, `npmjs-mail.io`) should move to `example.*`.
      Added 2026-10-29.
- [ ] New shape rules in `security/patterns.sh`, each with gate tests: private IPv4 ranges,
      `.local`/`.internal` hostnames, AWS ARNs and S3 bucket URLs outside mermaid diagrams, and
      SSH `Host`/`IdentityFile` lines. Street addresses (asked for by policy §5): decide whether a
      regex is worth its false positives. Added 2026-10-29.
- [ ] `scripts/sync-dotfiles.sh` copies these raw, with no sanitizer: `.zshrc`, `.zprofile`,
      `.p10k.zsh`, `.gitignore_global`, `Brewfile` and `rectangle.plist`. The gitconfig sanitizer
      strips home paths but not the email; the ssh config one keeps `Host` aliases and
      `IdentityFile`. Run all of them through home-path and email sanitizing. Added 2026-10-29.
- [ ] A private name denylist the gate reads, next to `private/security/personal-patterns.conf`:
      private repo names, clients, family. Today nothing reads `docs/`, `CHANGELOG.md`, `TODO.md` or
      the decision log for meaning, only for shapes. Decide whether this is worth its upkeep.
      Added 2026-10-29.
- [ ] Docs and code disagree: the `patterns.sh` header (`:5-11`) says the personal-patterns file is
      loaded "only" by the gate, but `security-audit.sh` loads it too; and `audit/30-privacy.sh:35`
      lists `PHONE_RE` but never calls it. Added 2026-10-29.

Found in the 2026-11-02 review (plan `~/.claude/plans/velvety-brewing-robin.md`). Not built that
day because Claude Code's auto-mode classifier refused edits to `security/gate.sh` as "Security
Weaken". Built on 2026-11-04 (the edits went through), except the GitHub settings.

- [x] The gate judges itself. `ci.yml` passes `policy-ref: ${{ github.sha }}`, so a commit that
      weakens `gate.sh` or `gitleaks.toml` is checked by the weakened rules. Add a second
      `security-reusable.yml` job pinned to the previous tip (PR base, or `github.event.before`,
      with `main` as the fallback). Added 2026-11-02. Done 2026-11-04: `security-prev` job (D56).
- [ ] D56 `Verified: NOT YET`: after the next push, check that both `security` and
      `security-prev` ran and passed, and that `security-prev`'s policy checkout is the previous
      tip's SHA. Added 2026-11-04.
- [ ] GitHub side of `main`: no branch protection and no ruleset (404 and empty, 2026-11-02).
      Non-provider patterns, validity checks and Dependabot are off. Proposal: a ruleset that
      blocks deletion and non-owner force-push, and the two scanning settings turned on. This is
      outward-facing, so it needs Pieter's yes. Added 2026-11-02.
- [x] Filename rules missing from `GATE_FILE_RULES`: `.git-credentials`, `*.tfstate*`, `*.kdbx`,
      `*.keychain-db`, `.docker/config.json`, `*.ovpn`. Added 2026-11-02. Done 2026-11-04 (`CHANGELOG.md`).
- [x] Two regex holes. `EMAIL_PLACEHOLDER_RE`'s `^(user|…|name|you|your)[-_.@]` exempts real
      addresses such as `name.surname@<real domain>`. `scan_range` reads diffs with `--no-merges`,
      so lines a merge commit adds are never scanned for personal data. Added 2026-11-02.
      Done 2026-11-04: prefix rule is bare-local-part only; merges read as remerge diffs (D57).
- [x] Tests for the personal-values list need a fixture list. Don't add an env override for its
      path (the classifier flagged that as a weakening, and rightly so: anyone could point it at
      `/dev/null`). Copy `security/` into the test sandbox with its own `private/` instead.
      Added 2026-11-02. Done 2026-11-04: fixture copy in `scripts/test-security-gate.sh`.
- [x] `./test.sh pwdgen` (`scripts/test-pwd-gen.py`) is flaky: it failed once in a full
      `./test.sh` run on 2026-11-04, then passed three runs in a row and on the committed tree. It
      is probably a randomness-dependent assertion. Find it and make it deterministic. Added 2026-11-04.
      → Likely cause, 2026-11-12 (read from the code, not reproduced): the EFF list holds four
      hyphenated words (`drop-down`, `felt-tip`, `t-shirt`, `yo-yo`) and the default separator is
      `-`, so `test_passphrase_from_shipped_list` (splits on `-`, expects 6 parts) and
      `test_separator_flag` (asserts no `-`) fail when one is drawn, about 0.5% of runs. It is
      also a product bug: a six-word passphrase can read as seven. Left out of D64 at Pieter's
      choice.
      → Done 2026-11-12 (D65): `pwd-gen` no longer draws a word that contains the separator;
      cause reproduced with a half-hyphenated list, suite passed 15 runs in a row.

## Open decisions

- [ ] 2026-12-25, D114: complete the folder → cloud picture on the flows page (proposed to Pieter, not approved yet). Gaps in `private/registers/flows.json`: no B2 destination or flow, `git-mirror` has no `sources`/`dests` so it draws no edge, and two one-time copies listed in `~/docs/BACKUP.md` § Targets are absent. Then draw one folder → cloud DAG across all jobs. This is the graph a runner (next item) would use.
- [ ] 2026-12-13, D114: decide whether to run the backup DAGs for real. Options: Apache Airflow standalone (scheduler + webserver + metadata DB as launchd services, ~200 pip deps), or a small stdlib Airflow-shaped runner started by the existing launchd agents (task states, retries, trigger rules, SQLite run history). Step 1 (documentation and the DAGs tab) is done. Revisit when cross-job ordering starts to matter, e.g. when the messages `restic_backup` goes live or a job should wait on another's dataset.

- [ ] Add the media bucket name and AWS account id to `private/security/personal-patterns.conf`?
      This only works if the media repo is also added to `personal-data-repos.conf`, otherwise its
      pushes are blocked, 2026-10-26 — D45 Rejected
- [ ] Sun 2026-11-15 09:00 — first launchd run with the self-check and the new cleanup steps
      (npx, headless Chrome, Library caches, Docker with Colima start/stop). The run now checks
      itself: run `weekly-cleanup-check` (or read the `Self-check:` line at the end of
      `~/.weekly-disk-cleanup.log`). Expect `Self-check: OK`; if not, each `PROBLEM:` line names
      the step. Also check that the run's macOS notification appeared (Notification Center) and
      that the session-start `Maintenance:` line reads `cleanup 0d ago, Self-check OK`. Record the
      result in the D27 addenda's and D60's `Verified:` — 2026-11-09, D27 addenda 2026-11-08/09,
      D60 (`private/reports/disk-survey-2026-11-08.md`)
- [ ] Sun 2026-11-15 10:00 — first scheduled audit with section 9 *Local model lineup*: check
      `~/dev/audit-reports/security-audit-2026-11-15.md` § 9 (one line per lineup role) and
      `model-versions-2026-11-15.md` beside it, and that a markup change on ollama.com shows as
      "check incomplete", not as "nothing newer". Record it in D61's `Verified:` — 2026-11-10, D61
- [ ] Pieter: push `83830af` (SESSIONS note on the 2026-11-19 ship of D79/D80) on `daily-report`, or leave it for the next push, 2026-11-19 — docs/SESSIONS.md 2026-11-17 (evening)
- [ ] Commit D98 (`dotaudit --only` keeps its own names). Files: `scripts/dev-audit.sh`, `scripts/audit/render-report.sh`, `scripts/audit-dashboard.py`, `scripts/test-dev-audit.sh`, `scripts/test-security-tools.sh`, `.gitignore`, `docs/dev-audit.md`, `CHANGELOG.md`, `docs/design-decisions.md`. Every one of these already held other sessions' uncommitted work (about 2,900 lines across 35 files), so the commit has to be split by hunk or made together with that work. Needs Pieter's OK — 2026-11-27, D98
- [x] Commit the Slack-connector deny rules (`claude/settings.json`, D104, CHANGELOG) once Pieter approves; the live `~/.claude/settings.json` already has them — 2026-12-01, D104.. Committed 2026-12-06 with D105 at Pieter's OK.
- [x] Commit D105 (`maintenance` DO NOW): `bin/maintenance`, `bin/maint-pretty`, `scripts/test-bin.sh`, `bin/README.md`, `docs/maintenance.md`, `docs/design-decisions.md`, `CHANGELOG.md`, `docs/SESSIONS.md`, `TODO.md`. `design-decisions.md`, `CHANGELOG.md` and `TODO.md` also hold the uncommitted D104 hunks, so commit both together or split by hunk. Needs Pieter's OK — 2026-12-03, D105. Committed 2026-12-06 with D104 at Pieter's OK; the D106 and changelog-rule hunks in the same files were left uncommitted.
- [x] `./test.sh docs` fails on two sync checks: the live `~/.claude/CLAUDE.md` (changed 2026-11-27) and `~/dev/templates/CLAUDE.md` (changed 2026-11-26) differ from `claude/CLAUDE.md` and `claude/templates-CLAUDE.md`. Decide which side is right and sync — 2026-12-03, found while verifying D105. Done 2026-12-06: the live templates file was copied into the repo. The live global file's `## File identity` section was removed because it pointed to `same` (`lib/same.sh`, D97), which doesn't exist. `./test.sh docs` passes 12/12.
- [ ] Build `same` (`lib/same.sh`: byte-identity check, same `lstat` type, length and bytes, no symlink following), add it as D97 (still unused), then put the `## File identity` section back in `claude/CLAUDE.md` and `~/.claude/CLAUDE.md`. Removed 2026-12-06 because it pointed to a helper that doesn't exist — docs/SESSIONS.md 2026-12-06
- [x] Convert the ~105 remaining in-scope `test.sh` files to the verbose runner (`~/dev/skills/test-sh/references/verbose-test.sh`): one port, test run, commit, push and CI watch per repo. Waits for Pieter's go-ahead on a multi-agent run. Skip forks, upstream clones, do-not-touch repos and any repo whose origin owner is not pieteradejong; 13 repos have no origin, so commit only — 2026-12-11, D111 Done 2026-12-11: 89 repos converted (45 pushed, 39 local commits, 5 not under git), 2 skipped; per-repo table in `~/dev/audit-reports/2026-12-11-verbose-testsh-sweep.md`.
- [ ] Bring `templates/*/test.sh` (not under git) and `projects/forparents/test.sh` (another session's uncommitted edits on 2026-12-11) onto the verbose runner — 2026-12-11, D111
- [ ] Push the ~25 verbose-runner commits that the push gate held with `no-tests-ci` (D108): each repo needs a workflow that runs `./test.sh --ci` on push before the commit can go out. Not bypassed. List in `~/dev/audit-reports/2026-12-11-verbose-testsh-sweep.md` — 2026-12-11, D111
- [ ] Verbose-runner commits held by older unpushed commits that are not this session's (gate: `author-email`, `home-path`, `email`, `no-license`, `no-security-ci`), by an HTTPS remote with no credentials, or by an archived GitHub repo (3, local only by design). Repos named in the audit report — 2026-12-11, D111
- [ ] Merge the `verbose-testsh` branches made in repos that deploy on push (6 pushed, 2 local) once Pieter OKs the production deploy; their tests CI runs only on main or a PR — 2026-12-11, D111
- [ ] The remaining 15 `test.sh` files: 11 had another session's uncommitted edits, 2 repos had a dirty `CHANGELOG.md`, plus dotfiles' own suite and `dotfiles/canary/deploy-site`. Convert each once its tree is clean — 2026-12-11, D111
- [ ] Two nested `run.sh` files still have no `test) exec ./test.sh` case (`run-delegates`); four nested `scripts/test.sh` now hand off to their repo's root runner, so `testsh-lint` flags them when pointed at that dir. Decide whether the lint should skip a delegating `scripts/test.sh` — 2026-12-11, D111
- [ ] Decide whether the mobile-vetting audit should also measure text contrast (a WARN at first), so every repo gets the legibility check — 2026-12-19, D115
