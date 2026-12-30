# Routine maintenance

Everything that keeps this Mac and `~/dev` healthy: what runs by itself, when, where its output
goes, how to run and test each piece by hand, and the short list of things only a person can do.
This is the README for the maintenance scripts; each script also carries its usage in `--help`.
Replaces the old `weekly-cleanup.md` and `mac-maintenance.md`.

## At a glance

| Job | Script | When | By hand | Safe mode | Output | Tests | launchd plist (repo copy) | Decisions |
|---|---|---|---|---|---|---|---|---|
| [Security & privacy audit](#weekly-security--privacy-audit) | `scripts/security-audit.sh` | Sundays 10:00 | `scripts/security-audit.sh --quick --no-notify` | read-only always; `--quick` skips the slow steps (`--templates` keeps step 8) | `~/dev/audit-reports/security-audit-YYYY-MM-DD.md` · `~/Library/Logs/security-audit/` | `./test.sh tools` | `macos/com.pieterdejong.securityaudit.plist` | D15, D28, D30, D55 |
| [Template drift](#template-dependency-drift) | `scripts/template-versions.py` | section 8 of each audit (check only) | `scripts/template-versions.py --quiet` | read-only; `--apply` bumps, needs the Node of the template's `.nvmrc` | `~/dev/audit-reports/template-versions-YYYY-MM-DD.{md,tsv}` | `./test.sh templates`, `ruff` | — | D55 |
| [Latest-stable test run](#latest-stable-test-run-of-the-projects) | `scripts/latest-deps.py` | Saturdays 22:00 | `scripts/latest-deps.py --project NAME` | `--dry-run` clones nothing; read-only toward the projects, except the Expo phase, which writes a passing Expo bump into a clean checkout, uncommitted (D78); `--apply NAME` writes a passing set, uncommitted | `~/dev/audit-reports/latest-deps/latest-deps-YYYY-MM-DD.{md,tsv}` and `expo-YYYY-MM-DD.{md,tsv}` · `~/Library/Logs/latest-deps/launchd.out` · section 10 of the audit · the daily report | `./test.sh latestdeps`, `ruff` | `macos/com.pieterdejong.latestdeps.plist` | D76, D78 |
| [Model lineup drift](#local-model-lineup) | `scripts/model-versions.py` | section 9 of each audit (check only), `--quick` included | `scripts/model-versions.py` | read-only always; never pulls | `~/dev/audit-reports/model-versions-YYYY-MM-DD.md` | `./test.sh models`, `ruff` | — | D61 |
| [New open-weight releases](#new-open-weight-releases-hugging-face) | `scripts/hf-models.sh` | section 9 of each audit (check only), `--quick` included | `scripts/hf-models.sh` | read-only always; never downloads | `~/dev/audit-reports/hf-models-YYYY-MM-DD.md` | `./test.sh hfmodels`, `shellcheck` | — | D90 |
| [Look-alike directories](#look-alike-directories) | `bin/dir-dupes` | section 13 of each audit, `--quick` included | `dir-dupes` | read-only always: reports, never moves or deletes | `~/dev/audit-reports/dir-dupes/dir-dupes-YYYY-MM-DD.{md,tsv}` · the `maintenance` screen (DUPLICATES) | `./test.sh bin`, `./test.sh tools` | — | D117 |
| [CI status](#ci-status) | `scripts/ci-status.py` | section 11 of each audit, `--quick` included | `scripts/ci-status.py --only REPO` | read-only always (`gh api` GETs) | `~/dev/audit-reports/ci-status/ci-status-YYYY-MM-DD.{md,tsv}` · the daily report's `## CI` | `./test.sh cistatus`, `ruff` | — | D79 |
| [Template canary](#template-canary) | `scripts/template-canary.sh` | by hand, after a template change | `scripts/template-canary.sh --dry-run` | `--dry-run` pushes nothing; otherwise pushes `canary/*` branches to the private canary repo only | `~/dev/audit-reports/template-canary/template-canary-YYYY-MM-DD.{md,tsv}` | `./test.sh canary` | — | D79 |
| [Deploy canary](#deploy-canary) | `scripts/deploy-canary.sh` | the 1st of the month, 12:00 (monthly since 2026-12-25) | `scripts/deploy-canary.sh --dry-run` | `--dry-run` pushes nothing; otherwise `deploy --yes` pushes 3 commits to the private canary repo only | `~/dev/audit-reports/deploy-canary/deploy-canary-YYYY-MM-DD.{md,tsv}` · `~/Library/Logs/deploy-canary/launchd.out` | `./test.sh deploycanary` | `macos/com.pieterdejong.deploycanary.plist` | D102, D103 |
| [Cloud canary](#cloud-canary) | `scripts/cloud-canary.sh` | Mondays 12:00 (installed 2026-12-24) | `scripts/cloud-canary.sh` | `--dry-run` uploads nothing; otherwise overwrites one tiny probe file per remote, never deletes | `~/dev/audit-reports/cloud-canary/cloud-canary-YYYY-MM-DD.{md,tsv}` · `~/Library/Logs/cloud-canary/launchd.out` · [notification and status line](#reports) | `./test.sh cloudcanary` | `macos/com.pieterdejong.cloudcanary.plist` | D118 |
| [GitLab backup mirror](#gitlab-backup-mirror) | `bin/git-mirror` | Sundays 11:00 (installed 2026-12-12) | `git-mirror --list`, `git-mirror --check` | `--list` and `--check` change nothing; otherwise creates private GitLab projects and pushes heads and tags | `~/Library/Logs/git-mirror/runs.log` (one line per run) · `~/dev/audit-reports/git-mirror/git-mirror-YYYY-MM-DD-HHMM.md` · `~/Library/Logs/git-mirror/launchd.out` | `./test.sh gitmirror` | `macos/com.pieterdejong.gitmirror.plist` | D112 |
| [Daily report](#daily-report-and-web-app) | `scripts/daily-report.py` | daily 07:00 | `scripts/daily-report.py --stdout` | `--stdout`/`--json` write nothing | `~/dev/audit-reports/daily/daily-YYYY-MM-DD.{md,json}` · [notification and status line](#reports) · Drive via the nightly `dev` backup | `./test.sh daily`, `ruff` | `macos/com.pieterdejong.dailyreport.plist` | D70 |
| [Control room: Maintenance tab](#daily-report-and-web-app) | `scripts/app/web.py` (a module of the control room) | always on, in the control room | `control-room open maintenance` | read-only always; `127.0.0.1:8750`, token in `~/.config/control-room/token` (600) | the control room's Maintenance tab | `./test.sh app`, `ruff` | — | D71, D95, D100, D125 |
| [Flows tab](#flows-page) | `scripts/app/flows.py` (+ `flows_views.py`, `flows_dags.py`), modules of the control room | drawn on request, kept for a minute | `control-room open flows` | read-only always; writes no file | the control room's Flows tab | `./test.sh flows`, `./test.sh views`, `./test.sh dags`, `ruff` | — | D89, D95, D114, D125 |
| [Control room](#control-room) | `bin/control-room` → `scripts/app/control-room.py` (with `scripts/app/agents.py`); launchd `com.pieterdejong.controlroom` | always on (`KeepAlive`), or on demand | `control-room` | read-only always; `127.0.0.1:8750`, token in `~/.config/control-room/token` (600) | browser bookmark (`--print-url`) | `./test.sh control-room`, `ruff` | `~/Library/Logs/control-room/launchd.out` | D96, D100 |
| [Notes search](#notes-search) | `bin/notes-app` → `scripts/notes-app.py`; launchd `com.pieterdejong.notesapp` | always on (`KeepAlive`), or on demand | `notes-app` | read-only always; `127.0.0.1:8749`, token in `~/.config/notes-app/token` (600) | browser bookmark (`--print-url`) | `./test.sh notes`, `ruff` | `~/Library/Logs/notes-app/launchd.out` | D73, D81 |
| [Audit tab](#dashboard) | `scripts/app/dashboard.py`, a module of the control room | drawn on request | `control-room open dashboard` | read-only always; writes no file | the control room's Audit tab | `./test.sh tools`, `./test.sh app`, `ruff` | — | D28, D125 |
| [Disk cleanup](#weekly-disk-cleanup) | `bin/weekly-disk-cleanup.sh` | Sundays 09:00 | `weekly-disk-cleanup.sh` | `--dry-run` | `~/dev/audit-reports/weekly-cleanup/weekly-cleanup-YYYY-MM-DD-HHMMSS.md` · `~/.weekly-disk-cleanup.log` · [notification and status line](#reports) | `./test.sh bin` (static + `--dry-run`, never a real run) | `macos/com.pieterdejong.weeklycleanup.plist` | D18, D20, D27, D60, D86 |
| [Mac maintenance](#mac-maintenance-manual) | `scripts/mac-maintenance.sh` | by hand | `scripts/mac-maintenance.sh` | `--dry-run` | `~/dev/audit-reports/mac-maintenance/mac-maintenance-YYYY-MM-DD-HHMMSS.md` · `~/maintenance-YYYYMMDD.log` · [notification](#reports) | `./test.sh maint` (real run on a fake HOME, notifier and LLM unloader stubbed) · `./test.sh llmidle` | — | D29, D60, D86, D91 |
| [X follower review](#weekly-x-follower-review) | `projects/twittertools/scripts/weekly_followers.sh` (outside this repo) | Mondays 09:00 · **not installed yet** | `scripts/weekly_followers.sh --no-mail` | none: every run is a paid API read (~$1.30) | `twittertools/logs/follower_watch.log` (no longer mailed: `mail-report` is retired, D60) | twittertools `./test.sh followers` (fake API, stub mail); plist: `./test.sh bin` | `macos/com.pieterdejong.twitterfollowers.plist` | D53 |
| [Memory history](#memory-history-memwatch) | `bin/memwatch` | every 10 minutes | `memwatch --sample` · `maintenance --trend` | `--apps` and `--trend` only read; `--sample` adds one line to its own log | `~/Library/Logs/memwatch/memwatch-YYYY-MM.jsonl` · the control room's Memory page · a notification while pressure lasts | `./test.sh memwatch`, `ruff` | `macos/com.pieterdejong.memwatch.plist` | D120 |
| [Reports](#reports) | `bin/notify-local`, `bin/maintenance-status`, the dashboard | end of each run above; every session start | `maintenance-status` | read-only | Notification Center · session start · the control room's Audit tab | `./test.sh bin`, `./test.sh tools` | — | D60 |
| [Docs backup](#daily-docs-backup) | `~/docs/.backup/backup_docs.py` (outside this repo; targets `~/docs`, `~/dev`, `~/media/convos`) | daily 03:00 | `python3 ~/docs/.backup/backup_docs.py --execute` | without `--execute` | `~/docs/.backup/logs/` | — | `macos/com.pieterdejong.docsbackup.plist` | [policy/backups.md](policy/backups.md) |
| [Media backup](#media-backup-to-s3-manual) | `bin/media-backup` (wrapper; logic in the private media repo) | by hand | `media-backup --execute` | dry run by default; `--offline` | `~/.cache/media-video-backup/upload-<ts>.log` | `./test.sh bin` (stub media repo, nothing uploaded) | — | D46 |
| [Remote Control](#remote-control-server-rcdev) | `bin/rcdev`, `bin/rc-projects` | always on (at login) | `rcdev status` | `RCDEV_DRY_RUN` | `~/Library/Logs/claude-remote-control/` | `./test.sh bin` | `macos/com.pieterdejong.rcdev*.plist` | D18 |
| [Commit/push gate](policy/security-and-privacy.md#2-the-commitpush-gate) | `security/gate.sh` | every commit and push | `security/gate.sh scan-tree` | `status` and `scan-tree` are read-only | terminal | `./test.sh gate` | — | D24 |

launchd runs a calendar job once on wake if the Mac was asleep at the scheduled time; if the Mac
was off, that week's run is skipped. launchd starts every job with a bare `PATH`, so each script
sets its own.

**Check what is loaded:** `launchctl list | grep com.pieterdejong` — our agents include
`securityaudit`, `weeklycleanup`, `dailyreport`, `docsbackup`, `rcdev`, `rcdev-projects`; the full
list, with the ones from project repos, is the private launchd register (D69). The second column
is the last exit status; the audit's and the daily report's are `1` whenever there is something to
act on, which is by design.

**Repo copies of the plists:** `macos/`. `weeklycleanup` and `docsbackup` hold absolute paths and
are stored with a literal `$HOME` marker that `dotfiles restore` expands
([D20](design-decisions.md#d20--sanitize-with-a-home-marker-not---2026-09-22)); the other three
run through `bash -c`, so their `$HOME` is expanded by the shell and the file is loadable as is.
`dotfiles status` reports each one as in sync or differing.

---

## Weekly security & privacy audit

`scripts/security-audit.sh`, scheduled by
[`macos/com.pieterdejong.securityaudit.plist`](../macos/com.pieterdejong.securityaudit.plist).
Read-only toward every repo. Why it is built this way: [design decisions D15](design-decisions.md#d15--a-weekly-local-audit-reports-outside-git--2026-09-14).

### What it checks

| # | Section | What it does | A finding means |
|---|---|---|---|
| — | Since last run | diffs this report's FAIL/WARN lines against the newest previous full report in the same directory: new · resolved · unchanged, with the new and resolved lines listed | **new** is what to read first; a week of "0 new" is the same known set, tracked in the private findings register |
| 1 | Gate | `security/gate.sh status` | commits on this machine may be unprotected — fix first |
| 2 | Local repos | `dotaudit --github` over every repo under `~/dev`; adds `--history` in the first week of each month | see the dotaudit report it links to; [dev-audit.md](dev-audit.md) explains each check |
| 3 | GitHub settings | `github-security-sweep.sh --check`: the settings in its `ENFORCED` list only ([D106](design-decisions.md)) | an owned repo lacks an enforced setting — run `github-security-sweep.sh --apply --only <setting>` |
| 4 | Uncloned repos | mirrors every owned GitHub repo with no local clone into `~/.cache/security-audit/mirrors/`, then runs gitleaks over full history and looks for the private personal values. History hits already triaged are listed by gitleaks fingerprint in `private/audit/gitleaks-ack.tsv` and reported as info ([D99](design-decisions.md)) | a secret or personal value is in a repo nobody has looked at locally. After rotating or showing a key dead and recording it in the findings register, add its fingerprints to the ack file |
| 5 | Bypasses | `SECURITY_GATE_BYPASS` uses in the last 7 days, with reasons | confirm each reason still holds |
| 6 | Loose files | credential-shaped files (`*.pem`, `*.key`, `.env*`, recovery codes, …) outside any repo (FAIL), or untracked and not ignored inside one (WARN). A file outside any repo that a `.gitignore` in its directory or an ancestor already ignores — generated env files in `templates/`, say — is listed as info | move it to the password manager, or add it to `.gitignore` |
| 7 | Account | SSH keys on the GitHub account, `gh` token scopes | remove any key you cannot place |
| 8 | Templates | `template-versions.py --summary --out <report dir>` over the ten curated templates; skipped under `--quick` unless `--templates` | a template has bumps to take, or a runner/action to update by hand — see [Template dependency drift](#template-dependency-drift) |
| 10 | Latest stable | `latest-deps.py --summary`: reads the newest Saturday report, runs nothing; also under `--quick` | a project is `broken-by-latest`, `needs-ci`, `already-failing` or `error`, or the newest report is over 8 days old — see [Latest-stable test run](#latest-stable-test-run-of-the-projects) |
| 11 | CI status | `ci-status.py --summary --out <report dir>/ci-status`: the newest default-branch run of each workflow in every own GitHub repo (read-only); also under `--quick` | a repo's CI is red (FAIL when the red workflow is a security, gitleaks or codeql one) or could not be read — see [CI status](#ci-status) |
| 12 | Code scanning | over the public repos in section 3's sweep report (read-only): open CodeQL alerts and private vulnerability reports waiting for triage; also under `--quick` ([D106](design-decisions.md)) | FAIL: a repo has an open critical/high alert, or someone reported a vulnerability privately — open the linked page. WARN: medium, low or non-security alerts in total. Info: how many public repos have a CodeQL analysis |
| 13 | Look-alike directories | `bin/dir-dupes --summary --out <report dir>/dir-dupes`: possible duplicate folders under `~/dev`, by name and git remote; also under `--quick`. Info lines only, so it never changes the FAIL/WARN counts ([D117](design-decisions.md)) | nothing to fix by a deadline: read the report (`maintenance` shows its top groups), then see [Look-alike directories](#look-alike-directories) |

The report lands in `~/dev/audit-reports/` (mode 600, never inside a git repo) with the
dotaudit and sweep reports from the same run beside it. A notification shows counts only:
`N FAIL (n new, n resolved), N WARN`. The script exits 1 on any FAIL; each run appends one line
to `~/Library/Logs/security-audit/security-audit.log` (date, FAIL, WARN, new, resolved, report).

How the delta is computed, so its numbers are read right
([D30](design-decisions.md#d30--the-audit-reports-what-changed-since-the-last-run-acceptance-stays-in-the-register--2026-10-10)):
the baseline is the newest earlier report that was not a `--quick` run; a `--quick` run compares
only the sections it ran and says so; date-stamped paths and the dotaudit totals are masked, so
the same finding on a new day is "unchanged"; only bullets under a numbered section count, so a
report's own delta list is never compared. The first report in a directory says there is nothing
to compare against. Acceptance of a known finding lives in the private findings register, not in
the script: the exit code and the counts stay honest.

### Look-alike directories

Section 13 runs [`bin/dir-dupes`](../bin/dir-dupes), which reads directory names under `~/dev`,
`~/dev/projects` and `~/dev/projects/scratch` and groups the ones that look alike. It is housekeeping,
not security, so every line it adds to the audit is info and the FAIL/WARN counts never move. Its
report goes to `~/dev/audit-reports/dir-dupes/dir-dupes-YYYY-MM-DD.md` (mode 600), with a `.tsv`
beside it that the `maintenance` screen reads: its DUPLICATES section shows the counts, the top three
groups and the report path, and a ⚠ line when the newest report is over 8 days old.

- **Strong**: the same name apart from case, `-`, `_` and a final `s`; the same letters in another
  order (8 or more); two folders whose git origin is the same repository.
- **Weak**: one letter apart (two from 10 letters on), or one name inside the other (5 letters or more).
- **Worktrees**: two checkouts of one repository where one is a git worktree. Listed, not counted as
  duplicates.
- **Empty folders**: listed.

A matching name is a lead, not proof. Each folder in a group comes with its size, last commit and git
remote. Duplicates whose names differ (a project renamed when merged into another) are not found.

```zsh
dir-dupes                 # the report, now
dir-dupes --all           # also the pairs reviewed as not duplicates
```

To act on a group: compare the folders (remote, README, `diff -rq`). If they are not duplicates, add
the pair to `private/audit/dir-dupes-ignore.tsv` with what you checked, and it stops showing. If one
is redundant, it goes to the Trash by hand, one folder at a time; the script never moves or deletes
anything. Skip-listed repos (`private/audit/skiplist.conf`, `skip:`) get no git command. Why:
[D117](design-decisions.md).

### Template dependency drift

Section 8 runs [`scripts/template-versions.py`](../scripts/template-versions.py) check-only and leaves its full table
beside the report as `template-versions-YYYY-MM-DD.md`. A WARN means a curated template is behind. To act on it:

```zsh
export PATH="$HOME/.nvm/versions/node/v26.13.0/bin:$PATH"   # the .nvmrc major; ~/.local/bin/node shadows nvm
~/dev/dotfiles/scripts/template-versions.py --quiet                     # what is behind
~/dev/dotfiles/scripts/template-versions.py --apply --dry-run           # what would run
~/dev/dotfiles/scripts/template-versions.py --apply --template ts-web/minimal-mvp
```

`--apply` tries every bump, majors included, behind the template's own `./init.sh` + `./test.sh --ci`. If that
fails, it restores and retries patch/minor only. A rejected major prints its error lines. Write the blocker
in the template's decision log and add a row to `~/dev/templates/VERSION_HOLDS.tsv` so the check reports it as
`held`; delete the row when the blocker goes. Every bump that sticks needs a line in the template's
`CHANGELOG.md`. rn-supabase is its own repo: `--apply` refuses it with a dirty tree, and it is committed through
the gate like any repo. Runner, action and `.nvmrc` rows are never applied; they are by-hand work. Why:
[D55](design-decisions.md#d55--template-dependency-drift-is-a-script-run-check-only-by-the-weekly-audit---apply-tries-majors-behind-a-restore--2026-11-03).

### Local model lineup

Section 9 runs [`scripts/model-versions.py`](../scripts/model-versions.py) check-only and leaves its table
beside the report as `model-versions-YYYY-MM-DD.md`. For each role in `config/llm/lineup`, it lists newer
models on ollama.com that run locally, have real use, and fit the role's size range (24 GB for chat roles,
2 GB for embed, at least half the current model's size). A WARN is a lead, not a swap. To act on one:

```zsh
~/dev/dotfiles/scripts/model-versions.py              # the full table
```

Read the model card, measure it here (prefill speed, memory next to the models that stay resident, answer
quality on the role's own checks), then change the lineup and run `llm update`. Thresholds: `MODEL_MAX_GB`,
`EMBED_MAX_GB`, `MODEL_MIN_RATIO`, `MODEL_MIN_DOWNLOADS`. Why: [D61](design-decisions.md#d61--the-weekly-audit-names-newer-local-models-for-the-llm-lineup-it-never-swaps-one--2026-11-10).

### New open-weight releases (Hugging Face)

Section 9 also runs [`scripts/hf-models.sh`](../scripts/hf-models.sh), which sees a release when the lab
publishes it, usually before ollama.com has it. For each org in [`config/llm/hf-watch`](../config/llm/hf-watch)
(edit it to watch another lab), it lists repos from the last 14 days that are a text, vision-language or
embedding model, not a quantized re-package (GGUF, AWQ, FP8, MLX, …), have at least 20 likes and at most 40B
parameters. Its table goes beside the report as `hf-models-YYYY-MM-DD.md`. The *On Ollama* column checks for
a library page under a name derived from the repo name. It is a lead, not a match.

```zsh
~/dev/dotfiles/scripts/hf-models.sh                    # the full table
HF_DAYS=60 ~/dev/dotfiles/scripts/hf-models.sh         # a wider window
```

A release here is a lead. When it is on Ollama, `model-versions.py` rates it against the lineup the next
week; to try it sooner, read its model card and measure it as above. "Check incomplete" means a fetch failed,
an org name returned nothing (a typo in `hf-watch`), or an org published more than 100 repos in the window.
Thresholds: `HF_DAYS`, `HF_MAX_PARAMS_B`, `HF_MIN_LIKES`. Why: [D90](design-decisions.md#d90--hugging-face-is-watched-for-new-open-weight-releases-ollama-stays-the-install-source--2026-11-23).

### CI status

Section 11 runs [`scripts/ci-status.py`](../scripts/ci-status.py), which reads through `gh api` (GET
only) what GitHub actually ran on each own repo's default branch. Forks, archived repos and skip-list
`skip:` repos are left out. For each active workflow it takes the newest run that finished (cancelled
and skipped runs don't count), so a red workflow can't hide behind a newer green one. The full table goes
to `~/dev/audit-reports/ci-status/ci-status-YYYY-MM-DD.{md,tsv}` (mode 600).

| Status | Means | What to do |
|---|---|---|
| `red` | The newest run of at least one workflow failed (also `timed_out`, `startup_failure`, `action_required`). The row names the workflow, each failed job and its first failed step. | Fix it in that repo, with its own CHANGELOG line. A red **security / gitleaks / codeql** workflow is a FAIL in the audit: read it as a possible leak first (`security-and-privacy.md` § leaks). |
| `stale` | Workflows exist, but none finished a run in the last 90 days (`CI_STALE_DAYS`), or ever. | Run it once (`gh workflow run`, or push). A workflow that never triggers is usually a branch filter that doesn't match the default branch. |
| `none` | No active workflow file. | The same gap dotaudit reports as `no-security-ci`; fix it there. |
| `error` | The API failed for this repo, so the report is incomplete (exit 2). | Rerun with `--only NAME`. Check `gh auth status`. |

```zsh
~/dev/dotfiles/scripts/ci-status.py                    # the full table on stdout
~/dev/dotfiles/scripts/ci-status.py --only REPO        # one repo
```

In the audit, a red security workflow is a FAIL and any other red repo a WARN. The counts are INFO.
Run dates are left out of those lines, so a repo that stays red counts as unchanged in *Since last
run*. The daily report shows the counts, and asks for action only on the day a new report lands. Why:
[D79](design-decisions.md#d79--ci-is-tested-in-three-layers-actionlint-at-commit-the-real-run-status-of-every-repo-and-a-canary-repo-for-the-templates--2026-11-17).

### Template canary

Six of the seven curated template directories are not git repos, so their own workflows never run until
a new project is pushed from them. [`scripts/template-canary.sh`](../scripts/template-canary.sh) runs
them on GitHub's runners in the private repo `pieteradejong/template-ci-canary`. For each template it:

1. copies it the way a new project starts, without `.git`, `node_modules`, venvs, build output or env
   files (`.env.example`/`.env.template` stay; the template's own `.gitignore` decides the rest);
2. commits the copy as one orphan commit on `canary/<stack>-<variant>`, **through the gate**, after
   adding `'canary/**'` to the copy's `branches: [main]` filters (the template is never changed);
3. force-pushes only that branch, never `main`, and only when `gh` says the repo is PRIVATE;
4. waits for every run on the commit (`CANARY_TIMEOUT`, 2400 s) and writes
   `~/dev/audit-reports/template-canary/template-canary-YYYY-MM-DD.{md,tsv}`.

`rn-supabase` is left out: it is its own repo with weekly CI, and section 11 reads that.

```zsh
~/dev/dotfiles/scripts/template-canary.sh --list       # templates and branches; touches nothing
~/dev/dotfiles/scripts/template-canary.sh --dry-run    # build and gate every branch; push nothing
~/dev/dotfiles/scripts/template-canary.sh --only ts-web/minimal-mvp
~/dev/dotfiles/scripts/template-canary.sh              # all 7, after any template change
```

A red row means that template's CI would fail in the next new project. Fix the template, run its
`./test.sh`, then rerun the canary for it. `commit blocked:` means the gate refused the copy, and
`cannot add a canary/** push trigger` means the workflow's filter isn't in the `[main]` form. It runs by
hand for now. Making it a weekly audit step waits on the repo being created (`TODO.md`).

### Deploy canary

`bin/deploy` ([deploy-pipeline.md](deploy-pipeline.md) § 5) is tested against stubs.
[`scripts/deploy-canary.sh`](../scripts/deploy-canary.sh) runs it for real every month on a throwaway
site, the private repo `pieteradejong/deploy-canary` with Vercel project `deploy-canary-padj`. The
site's source is [`canary/deploy-site/`](../canary/deploy-site/). One run is three real commits,
each taken by `deploy --yes --no-padj`:

1. **good** (`mode=pass`): production serves it → `green`;
2. **bad** (`mode=fail`): the site's `test.sh` fails only where `$CI` is set, so `deploy` pushes it
   and then sees `tests` go red. Vercel builds it, and production keeps the good commit for 5
   minutes → `held`;
3. **fix** (`mode=pass`): as good → `green`. It always runs after a bad commit was pushed, so main
   never stays red.

The report is `~/dev/audit-reports/deploy-canary/deploy-canary-YYYY-MM-DD.{md,tsv}` (mode 600),
headed by one state line, for example `green — good green · bad held · fix green`.
- **Exit 1, `red`:** the pipeline did the wrong thing. Production took the red commit, no build
  of it appeared, or a good commit didn't go live.
- **Exit 2, `blocked`:** one of `deploy`'s own preconditions refused before anything was pushed.
  That is usually a stale audit, a new FAIL, a red sweep or a missing `gh`/`vercel` login. Fix
  the precondition, then rerun.

```zsh
~/dev/dotfiles/scripts/deploy-canary.sh --dry-run    # commit the good phase in the clone, deploy --dry-run; push nothing
~/dev/dotfiles/scripts/deploy-canary.sh              # the full run (3 pushes to the canary repo)
launchctl kickstart gui/$(id -u)/com.pieterdejong.deploycanary   # once installed
```

The clone lives at `~/Library/Caches/deploy-canary/deploy-canary`, and its gitignored `.vercel/`
links it to the Vercel project. It is reset to `origin/main` on every run, after its origin is
checked. A stale `run.lock` beside it, left after a crash, is removed by hand. It runs at 12:00,
two hours after the Sunday audit, because `deploy` needs an audit at most 7 days old.

**First-time setup**, all done 2026-11-30, each step confirmed with Pieter:
1. `gh repo create pieteradejong/deploy-canary --private`;
2. clone it into the path above over HTTPS, copy `canary/deploy-site/` in, and push the first
   commit through the gate (`vercel-project init` needs the site's `.gitignore` in place).
   Push this one over SSH: the `gh` login has no `workflow` scope, and HTTPS can't push
   `.github/workflows/`. Do the same by hand whenever the site's workflows change (D103).
3. `vercel-project init --name deploy-canary-padj` there;
4. the first `deploy-canary.sh` by hand;
5. install the plist, and add the launchd register row.

Why: [D103](design-decisions.md#d103--a-weekly-deploy-canary-proves-deploy-both-ways-on-a-private-throwaway-site--2026-11-28).

### Install / operate

**The GitHub sections (3, 4, 7, 11, 12) run once a calendar month**, in the month's first audit. The
other weeks repeat their findings from the last report with the date they were checked, so an open
finding stays listed; a check that could not run is tried again the next week. After fixing a GitHub
finding, `--github` clears it now. Section 4 scans a repo again only when its branches or tags, the
rules, the script or gitleaks changed since a clean scan, or that scan is over 90 days old. A repo
with a finding is scanned every time ([D121](design-decisions.md#d121--github-is-checked-monthly-and-unchanged-content-is-not-checked-twice--2026-12-25)).

```zsh
cp ~/dev/dotfiles/macos/com.pieterdejong.securityaudit.plist ~/Library/LaunchAgents/
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.pieterdejong.securityaudit.plist

launchctl kickstart gui/$(id -u)/com.pieterdejong.securityaudit   # run now
~/dev/dotfiles/scripts/security-audit.sh --quick --no-notify      # fast manual run (skips 2 and 4)
~/dev/dotfiles/scripts/security-audit.sh --history                # force full-history dotaudit
~/dev/dotfiles/scripts/security-audit.sh --github                 # check GitHub now, not only once a month

launchctl bootout gui/$(id -u)/com.pieterdejong.securityaudit     # disable
```

Raw launchd output: `~/Library/Logs/security-audit/launchd.out`. The mirror cache can be
deleted at any time; the next run re-creates it.

### Dashboard

The control room's **Audit** tab ([`scripts/app/dashboard.py`](../scripts/app/dashboard.py)) is drawn
on each request from what is already on disk: every
`security-audit-*.md`, every dotaudit `findings-*.tsv`, and `~/.weekly-disk-cleanup.log`. Four
views: the FAIL/WARN trend (plus one sparkline per dotaudit check), a repo × check heatmap whose
cells open their findings, space reclaimed per cleanup run, and an action list of FAILs grouped by
the fix they need, with ticks kept in the browser's local storage.

```zsh
control-room open dashboard
~/dev/dotfiles/scripts/app/dashboard.py --stdout > /dev/null   # draw it without the server; writes nothing
```

The page is self-contained: inline SVG, no external scripts or fonts, and a
Content-Security-Policy that blocks network loads. It holds the same detail as the reports, so
it is never published. No file is written: the audit no longer regenerates anything, and a
`dashboard.html` left in `~/dev/audit-reports/` from before 2026-12-29 is stale and served by
nothing (D125). Why local and not a hosted page:
[D28](design-decisions.md#d28--the-maintenance-dashboard-is-a-local-file-built-from-the-reports--2026-10-07).

Forks and upstream clones appear in it like any other repo; their findings are not to be fixed
there (the do-not-touch register).

---

## Flows page

[`scripts/app/flows.py`](../scripts/app/flows.py) draws every backup and maintenance flow as the control
room's **Flows** tab (no external URL; D89). The page is drawn on request from the catalog and live
job state and kept for a minute; no `flows.html` is written (D125). It has these views:

- a flow map: data, then job, then where the copy lands, coloured by status;
- a **Scripts graph** (D95, `scripts/app/flows_views.py`): trigger (launchd label, Claude Code hook, by
  hand) → script → the scripts it calls, imports or runs → what it writes. Tap a box to trace
  everything upstream and downstream of it, with its path, its `./test.sh` suite and the D-numbers
  that name it. Edges are read from the scripts' code, not listed by hand;
- a **Run history** (D95): every run of the last 14 days per job (`FLOWS_DAYS`), green ok, red
  failed, blue ran with no known result, and a dashed red ring for a scheduled slot with no run.
  Below it a table per job: runs against slots, failed, missed, typical run time, last run. On a
  phone it opens at today and the job names stay in place;
- when jobs run: a 24 h timeline and a week grid;
- coverage: data sets × copies, with an off-site verdict per row and the list of what is backed up nowhere;
- maintenance cards, and one card per backup flow.

A *Needs attention* list sits on top. Which flows exist comes from the private catalog
`private/registers/flows.json`. Update it when a flow is added, moved or retired, in the same session
as the launchd register. Status comes from live state: backup state files, `launchctl list`,
`tmutil latestbackup`, report times and log tails. Log lines themselves are never shown.
`control-room open flows` opens it; `scripts/app/flows.py --json` prints the evaluated flows.
`#graph`, `#runs` (and the other view names) open a view directly.

Where the run history comes from, per flow in the catalog:

- `runs`: `{"glob": [patterns], "fail": regex, "ok": regex, "daily": bool}`. Each matching file is
  one run. Its start is a `YYYYMMDD_HHMMSS`, `YYYY-MM-DD-HHMMSS` or UTC `YYYYMMDDTHHMMSSZ` stamp in
  the file name (else the file's time), its end the file's time. Its result is the last ok/fail line
  in its last 64 KB; with only `fail`, no fail line means ok. `daily: true` also merges the daily
  reports' record for the same launchd label;
- a `newest` check: each matching report file is one run that wrote its output;
- otherwise the daily reports (`daily-*.json`): one last run and exit per launchd label per day.
  That record is coarse, so such a job is judged by day, not by slot;
- `trigger.since` (YYYY-MM-DD): the date the schedule took effect. No slot before it, and none
  before the first per-run file, is called missed.

The page names only the flow; file names and log lines never appear on it. The scripts graph
counts a reference only in code: Python docstrings, `print()` and `help=` text and shell comments,
`echo`/`printf` lines and heredoc bodies don't count. A one-word script (`bin/llm`, `tools/notes`)
counts only with its folder, and a script never points back at its own wrapper. An `import x` of a
module beside the script, or in a folder it puts on `sys.path`, is an edge too, so the control
room's modules (`scripts/app/*.py`) are in the graph (D125).

## Daily report and web app

[`scripts/daily-report.py`](../scripts/daily-report.py), scheduled by
[`macos/com.pieterdejong.dailyreport.plist`](../macos/com.pieterdejong.dailyreport.plist) at 07:00,
after the 03:00 docs backup. It writes one markdown report a day and a JSON copy, both mode 600, to
`~/dev/audit-reports/daily/`. The report has these sections:

- **Needs action:** a failed or missing job, a finding from a run inside the window, today's
  commits not yet on GitHub.
- **Scheduled jobs:** one row per agent in the launchd register (D69).
- **All launchd jobs:** every plist in `~/Library/LaunchAgents`, `/Library/LaunchAgents` and
  `/Library/LaunchDaemons`, ours and third-party, with state, last exit and program. A job that is
  new since the previous report, an own agent missing from the register, and a job whose program
  no longer exists go to Needs action (D78).
- **Backups:** one row per target in the backup-state register's `## Targets` table, with the
  status from each target's state file: `ok`, `failed`, `stale` (a scheduled target over 36 h old),
  `missing`, `dry run`, `manual` or `once` (D72).
- **Administrative work:** decisions, TODO items opened and ticked, `[Unreleased]` lines,
  register changes.
- **Git work:** commits per own repo.
- **Claude sessions:** session-log entries, and transcripts counted, never read.

The window runs from the previous report. Administrative work is a diff against the previous run's
snapshot in `~/.cache/daily-report/`, so the first run only records a baseline. No git command runs
in a `skip:` repo, and the backup report's file names are left out. The Google Drive copy is the
nightly `dev` target of the docs backup, which already syncs `~/dev/audit-reports/`.

```zsh
~/dev/dotfiles/scripts/daily-report.py --stdout   # today so far, writes nothing
~/dev/dotfiles/scripts/daily-report.py            # write the report (what the job does)
control-room open maintenance                     # the control room's Maintenance tab, opened in the browser
```

The control room's Maintenance tab ([below](#control-room); `scripts/app/web.py`) serves the reports:
- today's tiles and Needs action;
- a jobs × 30 days grid;
- the backup targets: a table of the latest day and a targets × 30 days grid (D72);
- trends of administrative work and activity;
- each day's report;
- *today so far*, collected live and written nowhere;
- memory per app.

It is read-only. Why it is built this way: [D70](design-decisions.md#d70--a-daily-markdown-report-of-what-the-jobs-did-and-what-work-was-done-local-backed-up-by-the-nightly-dev-sync--2026-11-14),
[D71](design-decisions.md#d71--maintenance-app-a-local-web-app-over-the-daily-reports-stdlib-only--2026-11-14),
[D72](design-decisions.md#d72--backups-are-listed-per-target-in-a-register-and-shown-in-the-daily-report-and-maintenance-app--2026-11-15).

## Control room

`control-room` ([`scripts/app/control-room.py`](../scripts/app/control-room.py), D100) is one local
app for agents, launchd, local models and maintenance. It is always on as launchd `com.pieterdejong.controlroom` on
`127.0.0.1:8750`. Open it with `control-room open`, or one tab with `control-room open launchd`
(`agents`, `models`, `maintenance`, `memory`, `live`, `dashboard`, `flows`), and bookmark the page.
`--print-url /launchd` prints a tab's bookmark instead of opening it. Tabs, each with the same nav:

- **Home**: four tiles (agents waiting / busy / idle; our launch agents running / failed / not
  loaded, and plists flagged; local models in memory, installed and lineup gaps; the latest daily report's to-act-on count and the newest audit), and
  one *Needs you* list from all three. `/api/summary` gives the same as JSON;
- **Agents**: below; at its end, Claude Code token counts for the last 7 days ([`scripts/app/usage.py`](../scripts/app/usage.py), D127),
  read as counts only from the session transcripts under `~/.claude/projects/`;
- **Templates** ([`scripts/app/templates.py`](../scripts/app/templates.py), D130): each curated template's last change and its pins
  against the latest stable releases, from the newest `template-versions-DATE.tsv`; it checks and bumps nothing. The report
  is written daily at 08:30 and at login by `com.pieterdejong.templateversions`, which skips itself when one under 20 hours
  old exists (D131). Run it now: `launchctl kickstart gui/$(id -u)/com.pieterdejong.templateversions`; stop it:
  `launchctl bootout gui/$(id -u)/com.pieterdejong.templateversions`;
- **"Last ran" notes** (D131): every job on the Launchd, Agents and Flows tabs says how long ago it last ran (`3 h ago`,
  `2 d ago`, `2 w ago`): the time it last wrote to its own log, else the daily report's last run;
- **Flows**: the views below, with a live strip above them (D129): which jobs have a process now and for how
  long, asked every 3 seconds from `/api/flows/live`; on the flow map a running job's lines move;
- **Launchd**: first a timeline per agent ([`scripts/app/timeline.py`](../scripts/app/timeline.py), D126): a square
  per day for the last 7 daily reports, the runs due in the next 24 hours read from the agent's plist, and the
  next run in words; the longest failing streak is on top. Then our agents, one row each with the live state, purpose, schedule from the register, and
  the latest daily report's last run and result, flagged when the register and the disk disagree.
  The state and the next step come from the one rule below (D123).
  Then every flagged plist (new, own but not in the register, program missing, disabled; D78), then
  the rest;
- **Models**: [below](#models-tab);
- **Maintenance**: [the daily report pages](#daily-report-and-web-app);
- **Flows**: [the flows page](#flows-page).

The old `agents-app` and `maintenance-app` commands are archived (D123); `control-room open agents`
and `control-room open maintenance` replace them.

**One rule for a job's state** ([`scripts/app/status.py`](../scripts/app/status.py), D123). The
control room, `maintenance-status` and the daily report ask the same file how a launchd job of ours
is doing, so their counts agree:

- **running**: it has a process;
- **ok**: its last run exited 0, or it has not run yet;
- **found**: it ran to the end and found something to read. Its exit code is one the private flows
  catalog accepts for it (a check's `"ok_exit": [0, 1]`). Not a failure;
- **known** 🟡: it failed, and its check in the catalog carries
  `"known_issue": {"note": "…", "until": "YYYY-MM-DD"}` with a date that has not passed. Without a
  date, or after it, the job is failed again. The daily report shows such a job as `known`, with its
  note and its run result, and leaves it out of *to act on*;
- **failed** 🔴: anything else, and a job marked `"running": true` that has no process.

`scripts/app/status.py --json` prints every job with its state, reason and next step, and `--lines`
the failed and known ones. `/api/summary` carries the same under `"jobs"`, and the Launchd tab shows
the next step as a command to copy. The app runs nothing itself.

### Models tab

The Models tab ([`scripts/app/models.py`](../scripts/app/models.py), D101) answers "which local
models are in memory, which are installed, and does that match the lineup?" It refreshes every 10 s.

- **In memory**: Ollama's loaded models (`/api/ps`), with GB in memory and when each one unloads
  (`OLLAMA_KEEP_ALIVE`, 5 min here). `llm free` unloads them; the tab never does;
- **Ollama, installed**: every model from `/api/tags`, with its role from `config/llm/lineup`
  ([docs/llm.md](llm.md)), its parameters, quantization, runner, size and pull date. Flags: "not in the
  lineup", and "in the lineup, not installed" (`llm update` installs the lineup);
- **Hugging Face cache**: one row per repo in `~/.cache/huggingface/hub` (`HF_HUB_CACHE`), with its
  size on disk, snapshots and last change. Shared blobs are counted when they are inside the cache;
- free disk against the 15 GB that `llm update` keeps (`LLM_MIN_FREE_GB`).

Home's *Needs you* adds: 🔴 Ollama not answering; 🟡 a lineup model not installed; 🟡 more than one
model, or more than 24 GB, in memory; and 🟡 free disk under 15 GB. Ollama is asked with GET only, on
loopback only (`OLLAMA_HOST` any other value is refused), and no HF file is read.

### Agents tab

The Agents tab ([`scripts/app/agents.py`](../scripts/app/agents.py), D96) answers "which
agents are running right now, and what for?" and refreshes every 5 s.

It lists, with equal weight and sorted by what needs you:

- **Claude Code sessions**: one card per live session, with its name (the session's purpose), project
  folder, 🟡 waiting for you / 🔵 busy / idle, when it started and was last active, and 📱 when it is
  reachable through Remote Control. A session counts as live when its pid exists and that process's
  start time matches the session file, so a recycled pid is not a session. Files of ended sessions are
  counted in a note;
- **our launch agents** (`com.pieterdejong.*`): running, waiting for its time, failed (a last exit
  outside the flow's `ok_exit`), or installed but not loaded. The purpose comes from the flows catalog,
  else the launchd register's *Runs* column;
- **third-party agents**: purpose from the register when it has a row, else the app or program;
- **apps** launchd started and **Apple's** own jobs, counted and shown behind their filter buttons.

Filters: *Needs you*, *Running now*, *Claude*, *Ours*, *Third-party*, *Apps*, *Apple*, and a text
filter. `#needs` etc. in the URL open a filter directly. `/api/agents` gives the same data as JSON;
`control-room --json` prints it without a server.

From `~/.claude/sessions` it reads only files named `<digits>.json`, at most 64 KB each. It never
opens the `.key` files, the sockets or a transcript, and it writes nothing. The guards cover every tab:
`127.0.0.1` only, the token (then an HttpOnly cookie `cr`), a Host allowlist, CSP `default-src 'none'`
with `connect-src 'self'` for the refresh, no POST.

## Notes search

```zsh
notes-app                      # search ~/notes in the browser
notes-app --notes ~/other      # another folder (or NOTES_DIR)
```

`notes-app` holds every plain-text note in memory and serves a search page on `127.0.0.1`, on a
free port, behind a per-run token. Every term must match, `"quoted words"` match as a phrase, and
title matches come first. It reads the folder and nothing else, writes nothing, and stops with
Ctrl-C. Why it is built this way:
[D73](design-decisions.md#d73--notes-app-local-read-only-full-text-search-over-the-notes-folder-on-maintenance-apps-handler--2026-11-15).

**Always on (D81).** The launch agent `com.pieterdejong.notesapp` keeps it running on
`http://127.0.0.1:8749/`. The token is stored in `~/.config/notes-app/token`, mode 600, created on
first start, and it never appears in the log.

```zsh
notes-app --port 8749 --token-file ~/.config/notes-app/token --print-url   # bookmark URL, open once
launchctl kickstart -k gui/$(id -u)/com.pieterdejong.notesapp              # restart
launchctl bootout gui/$(id -u)/com.pieterdejong.notesapp                   # stop (manual mode still works)
```

The first visit to the bookmark sets the `na` cookie. After that, `http://127.0.0.1:8749/` works on its
own. Delete the token file and restart the agent to rotate the token. The plist is
`macos/com.pieterdejong.notesapp.plist`.

```mermaid
flowchart LR
  B["Browser bookmark<br/>127.0.0.1:8749/?t=…"] -->|"token → HttpOnly cookie na"| A["notes-app.py<br/>(launchd notesapp, KeepAlive)"]
  T[("~/.config/notes-app/token<br/>mode 600")] -->|read at start| A
  A -->|"read only, re-index on change"| N["~/notes and the sources file"]
  A -.->|"start line, no token"| L["~/Library/Logs/notes-app/launchd.out"]
```

## Weekly disk cleanup

Reclaims space from caches that regenerate and Trash that was already discarded. Every real
run is also saved as a markdown report, with RAM measured before and after (see
[RAM and the markdown reports](#ram-and-the-markdown-reports)).

| Live location | Backed up here |
|---|---|
| [`bin/weekly-disk-cleanup.sh`](../bin/weekly-disk-cleanup.sh) | itself — the repo file *is* the live script; launchd runs this path. There is no second copy |
| `~/Library/LaunchAgents/com.pieterdejong.weeklycleanup.plist` | [`macos/com.pieterdejong.weeklycleanup.plist`](../macos/com.pieterdejong.weeklycleanup.plist) |

Files that must hold absolute paths (this plist, iTerm2's prefs, the editor settings) are
stored with a literal `$HOME` marker and expanded again by `sync restore` — see
[D20](design-decisions.md#d20--sanitize-with-a-home-marker-not---2026-09-22). The committed copies are
backups, not directly loadable files.

The script is never executed for real by the test suite — it empties Trash and prunes
caches. `./test.sh bin` asserts it statically instead: that it parses, that every
aggressive form in its `IDEAS` block is still commented out, that the live
Docker prune spares containers and volumes and stops a Colima it started, that every live `rm -rf` targets one
of the allowlisted paths below, with the Trash sweep's age filter and the node_modules
lockfile and 60-day guards the npx sweep's 7-day and in-use guards, and the headless-Chrome sweep's 3-day and running-headless guards intact; then it runs `--dry-run` against a fake HOME (readable and
unreadable Trash, and a fake `~/dev` with a stale, an active, a lockfile-less, a workspace and
a symlinked project) and checks that only the stale project is targeted, that nothing was
removed and that no log was written. `--dry-run` is the one mode that is safe to execute.

| Step | What it does | Why it is safe |
|---|---|---|
| npm cache | `npm cache verify`, then `npm cache clean --force` | re-downloaded on the next install |
| npx cache | `rm -rf` of `~/.npm/_npx/<hash>` entries untouched 7+ days, skipping any whose path is on a running process's command line (an MCP server started with `npx`). Prints `in use, kept: <hash>` and `Stale: N` | `npm cache clean` leaves this folder alone; the next `npx` run re-downloads the package. The in-use check spares a server that is running when the job starts (D27, 2026-11-08) |
| pip cache | `pip3 cache purge` | same |
| Docker | `docker image prune -a -f`, `docker builder prune -a -f`, `docker network prune -f`, then `colima ssh -- sudo fstrim -a`. If Colima is stopped, the step starts it first and stops it after; a Colima already running is left running ([containers.md](containers.md)) | removes only images no container uses (running or stopped), build cache and unused networks; never containers or volumes. The trim lets the VM disk image shrink on macOS (35 → 10 G on 2026-11-09). Starting Colima briefly restarts containers with a restart policy (D27, 2026-11-09) |
| Trash | deletes items that have been in `~/.Trash` 7+ days (`-ctime`; `-mtime` would purge an old file the moment it is trashed) | this week's deletions keep a recovery window |
| pip-tools cache | `rm -rf ~/Library/Caches/pip-tools/*` | pip-compile's download cache; `pip3 cache purge` never touches it |
| uv cache | `uv cache prune` (not `clean`) | drops only unreferenced entries |
| Homebrew | `brew cleanup -s --prune=all` | old versions and downloads; `brew autoremove` stays an idea |
| Stale node_modules | `rm -rf` of a `~/dev` project's top-level `node_modules` when the project has been untouched 60+ days (no file outside `node_modules/`/`.git/` modified and no commit, judged at the git root) **and** has a lockfile (`package-lock.json`, `npm-shrinkwrap.json`, `pnpm-lock.yaml`, `yarn.lock`, `bun.lock`/`bun.lockb`). Prints each one removed, then `Stale: N · kept (active): N · kept (no lockfile): N`. `NM_STALE_DAYS` overrides the 60 | a project left alone for two months gets back exactly what it had from `npm ci` (or the pnpm/yarn/bun equivalent); backups never held these folders (D26). Runs before the pnpm prune ([D47](design-decisions.md#d47--stale-project-node_modules-join-the-weekly-cleanup-behind-a-60-day-and-lockfile-guard--2026-10-27)) |
| pnpm store | `pnpm store prune` | only packages no project references |
| Xcode DerivedData | `rm -rf ~/Library/Developer/Xcode/DerivedData/*` | build cache |
| App-updater leftovers | `rm -rf` of `~/Library/Caches/*.ShipIt`, `*-updater` and `*/org.sparkle-project.Sparkle/Installation/*` untouched 3+ days | installers kept after the app updated (Squirrel/Electron and Sparkle apps alike); the 3-day rule spares an update staged for the next relaunch |
| Headless Chrome leftover profiles | `rm -rf` of `~/Library/Caches/Google/Chrome-headless/scoped_dir*` untouched 3+ days. The step is skipped when any process has `--headless` on its command line | throwaway per-run profiles that a killed headless Chrome run leaves behind; a new run makes a fresh one (D27, 2026-11-08) |
| Library caches, old files | `find <folder> -xdev -type f -mtime +30 -delete` for every folder in `~/Library/Caches`, except a folder in which a process of this user holds a file open (`lsof`): that one is skipped whole and printed as `in use, kept: <name>`. Ends with `Old files: N · folders in use: N` | only files nobody modified for a month, and never under a running app such as Spotify or a browser. `mac-maintenance.sh` clears whole folders by hand (D27, 2026-11-09) |
| Old maintenance logs | `find ~ -maxdepth 1 -name 'maintenance-*.log' -mtime +30 -delete` | logs only |

Each step runs independently; one failing does not stop the rest. The run ends with
`Free after:` and one `Reclaimed: N MB` line. A real run is captured into one per-run file,
appended to `~/.weekly-disk-cleanup.log` (trimmed to 1000 lines before each run), and its
`Reclaimed:` and `Self-check:` lines are shown as a macOS notification ([Reports](#reports));
`--no-notify` skips the notification, `--dry-run` never logs or notifies. Anything printed before the capture starts goes to
`~/.weekly-disk-cleanup.launchd.log`. The script puts Homebrew and `~/.local/bin` on `PATH` itself:
launchd's bare `PATH` found Xcode's old `/usr/bin/pip3`, which does not know pip's current cache
layout, so the pip step was a no-op.

```zsh
weekly-disk-cleanup.sh --dry-run    # sizes + what each step would run; changes nothing, no log, no notification
weekly-disk-cleanup.sh              # real run from a terminal: prints, logs, notifies, and has Full Disk Access for Trash
weekly-disk-cleanup.sh --no-notify  # real run, log only
launchctl start com.pieterdejong.weeklycleanup && cat ~/.weekly-disk-cleanup.log   # run the launchd job now (notifies too)
```

**Self-check.** Every real run ends by checking itself with `bin/weekly-cleanup-check --run`:
- every step heading in the script appears in the run (read from the script, so a new step is
  covered automatically);
- no error lines, such as `command not found`, permission errors, `lsof` or Docker daemon errors,
  or a failed `colima start`/`stop`;
- the npx, Library-caches, `Reclaimed` and `Done` lines are there;
- a Colima the run started was stopped again.

The verdict, `Self-check: OK` or `Self-check: N problem(s)` with one `PROBLEM:` line each, is
appended to the log and shown in the notification. It is also the exit code (1 on a problem), so
`launchctl print gui/$(id -u)/com.pieterdejong.weeklycleanup` shows `last exit code = 1` after a
bad run. Run without arguments, `weekly-cleanup-check` checks the last run in the log and also
whether that run is older than 8 days, which means the job is not running. `mac-maintenance.sh`
prints this as its `LAST WEEKLY CLEANUP` section. Its next section, `S3 MEDIA ARCHIVE`, is the
media repo's `s3-report.sh`: objects, size and storage class per prefix and per root, the monthly
cost, and a ⚠ when uploads have stalled while the daily pipeline agent is not loaded. It makes one
read-only list call and prints folder names only. The section is skipped when the media repo is
not cloned (`MEDIA_REPORT_BIN` overrides the path).

```zsh
weekly-cleanup-check                 # last run in ~/.weekly-disk-cleanup.log, plus its age
weekly-cleanup-check --run FILE      # one captured run
```

**Known limitation — Full Disk Access.** `~/.Trash` is TCC-protected and a plain launchd agent has
no Full Disk Access, so under launchd the Trash step cannot even list it. The step probes first
and, when it cannot read Trash, logs `no Full Disk Access to ~/.Trash (launchd) — skipped` and
moves on; it used to print empty sizes, which the dashboard read as zero reclaimed. Granting Full
Disk Access to `/bin/zsh` fixes it but applies to *every* zsh script — a broader grant than this
job. Without it, run the script by hand in a terminal for the full effect.

**Deliberately not automated:** pruning Docker containers or volumes (`docker system prune -a --volumes`); `~/Downloads` and media folders;
switching Google Drive from Mirror to Stream; old iPhone backups; unused `ollama` models;
`brew autoremove`; HuggingFace models; Playwright browsers; caches that an app holds open;
old nvm versions; project `.venv`; `node_modules` of projects active in the last 60 days or
without a lockfile. Each is a judgement call or costs a large re-download, not a mechanical
cleanup. Why: [D27](design-decisions.md#d27--the-weekly-cleanup-covers-every-cache-that-regenerates-for-free-and-nothing-else--2026-10-06), amended for stale `node_modules` by [D47](design-decisions.md#d47--stale-project-node_modules-join-the-weekly-cleanup-behind-a-60-day-and-lockfile-guard--2026-10-27).

---

## Remote Control server (rcdev)

One always-on `claude remote-control --name dev` server rooted at `~/dev`, so the Claude
mobile app and claude.ai/code can start new sessions on this Mac that reach every repo.
It shows up as **dev**. Spawned sessions start in `~/dev`, so name the repo in the
prompt ("in projects/foo, …"). They run in the default permission mode, so approve
prompts from the phone. `~/dev` is trusted; that trust covers the subdirectories.

| Live location | Backed up here |
|---|---|
| [`bin/rcdev`](../bin/rcdev) | itself, run in place, like everything in `bin/` |
| `~/Library/LaunchAgents/com.pieterdejong.rcdev.plist` | [`macos/com.pieterdejong.rcdev.plist`](../macos/com.pieterdejong.rcdev.plist). The plist holds no absolute path (`$HOME` is expanded by `bash -c` at run time), so `rcdev install` copies it as is |

```zsh
rcdev install     # install + start; it then starts at every login
rcdev status      # up/down, pid, memory (~100-150 MB idle)
rcdev restart     # after a Claude Code update
rcdev log         # tail ~/Library/Logs/claude-remote-control/dev.log
rcdev uninstall   # stop it and remove the agent
```

`KeepAlive` restarts it if it exits, at most once a minute (`ThrottleInterval`). The
log rotates once past 5 MB (`dev.log.1`). launchd starts with a bare `PATH`, so
`rcdev run` sets one: `~/.local/bin`, `bin/`, Homebrew, and nvm's default node. Secrets
from `~/.zshrc` are **not** loaded into spawned sessions.

Separate from this server: interactive `claude` sessions in a terminal are reachable from
the phone on their own (`remoteControlAtStartup: true` in `~/.claude/settings.json`),
and `rc-projects` runs ad-hoc per-project servers. Tests: `./test.sh bin` exercises the
whole lifecycle against a stub `launchctl` and a fake HOME; the real agent is never touched.

---

## Weekly X follower review

Every Monday at 09:00, `projects/twittertools/scripts/weekly_followers.sh` reads your X followers
and following through the API and saves them as a JSON snapshot in that repo's
`data/follower-snapshots/`. It then writes who followed you, who unfollowed you, and who you
followed and unfollowed since last week to its log. It used to email this through
`mail-report`; that sender is retired (D60), so the wrapper, which mails only when it finds
`mail-report`, now just logs. The code, its tests and the reasoning are in twittertools
(`DECISIONS.md` 29, `README.md` § Weekly follower review); this repo only holds the schedule (D53).

- **Install** (after the X credentials are in twittertools' `.env`, see its `TODO.md`):
  `cp macos/com.pieterdejong.twitterfollowers.plist ~/Library/LaunchAgents/ && launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.pieterdejong.twitterfollowers.plist`
- **Run now:** `launchctl kickstart gui/$(id -u)/com.pieterdejong.twitterfollowers`. Each run is
  a paid API read.
- **Exit codes** in the log: 0 ok · 1 API error · 3 no credentials ·
  4 incomplete snapshot (kept, but left out of the comparison).
- **Remove:** `launchctl bootout gui/$(id -u)/com.pieterdejong.twitterfollowers`, then delete
  the copy in `~/Library/LaunchAgents/`.

## GitLab backup mirror

How it all fits together, failure handling and restore: [`scripts/git-mirror.md`](../scripts/git-mirror.md).

[`bin/git-mirror`](../bin/git-mirror) keeps a private copy of every own GitHub repo on GitLab.com,
in the group `github-mirror2026` (D112). GitHub stays primary: CI, deploys and the security
workflow do not change. Each run fetches every repo's branches and tags into a bare cache
(`~/Library/Caches/git-mirror/`, never GitHub's `refs/pull/*`). It creates any missing GitLab
project with `visibility=private`, pushes with `--prune`, then checks that GitLab's refs equal the
cache's. A GitLab project that is not private is never pushed to.

A repo whose branches and tags are already the same on both sides is skipped: equal refs mean equal
content. `git-mirror --full` copies and verifies every repo; a run does that by itself when the last
full one is over 90 days old ([D121](design-decisions.md#d121--github-is-checked-monthly-and-unchanged-content-is-not-checked-twice--2026-12-25)).

Scope: `gh repo list` minus forks, minus the private exclude list
(`private/registers/git-mirror-exclude.txt`, one name and reason per line). Without that file the
script refuses to run. `git-mirror --list` shows what is in and out and why.

**Every run is logged**, by hand or by launchd:

| Where | What |
|---|---|
| `~/Library/Logs/git-mirror/runs.log` | one line per run: time, `trigger=launchd\|manual`, mode, repos, ok, created, empty, failed, drift, exit, seconds, report path. A run refused at setup is logged too, with a `note=`. |
| `~/dev/audit-reports/git-mirror/git-mirror-YYYY-MM-DD-HHMM.md` | the run's per-repo table (✓ in sync, ▷ empty, 🟡 drift, ✗ failed and why), mode 600 |
| `~/Library/Logs/git-mirror/launchd.out` | the agent's own stdout and stderr, appended |

A non-zero exit of the agent shows in the session-start status line (`maintenance-status`, the
check for any of our launchd jobs that failed).

```zsh
git-mirror --list                    # scope and exclusions; no API call
git-mirror --only repo-a,repo-b      # a first real run on a few repos
git-mirror                           # all repos in scope, unchanged ones skipped
git-mirror --full                    # every repo, also unchanged ones
git-mirror --check                   # GitHub vs GitLab by ls-remote; exit 1 on drift, changes nothing
tail -n 5 ~/Library/Logs/git-mirror/runs.log
launchctl kickstart gui/$(id -u)/com.pieterdejong.gitmirror   # run the weekly job now
```

Setup, once (Pieter's steps; the token never passes through a session):
1. Create the GitLab.com account and the group `github-mirror2026`, private. Under the group's
   Settings → Repository, set the initial default branch protection to *not protected*, so a pruned
   branch or a rewritten history can be mirrored.
2. Create a personal access token with scopes `api` and `write_repository` and an expiry date.
3. Store it: `security add-generic-password -s git-mirror-gitlab -a pieteradejong -w` (prompts for it).
4. Run `git-mirror --only <3 repos>`, then the full run, then install the plist (done 2026-12-12)
   (`macos/com.pieterdejong.gitmirror.plist`, install lines in its header) and update the launchd
   register.

**Canary:** `pieteradejong/mirror-canary` is a private GitHub repo with no data (a README, a timestamp,
one extra branch and one tag). Its local copy is at `~/Library/Caches/mirror-canary/`. It was the first repo
mirrored, and a clone back from GitLab matched GitHub ref for ref (D112 addendum). Restore by hand:
`GIT_ASKPASS=<helper that runs security find-generic-password -s git-mirror-gitlab -w> git clone --mirror
https://gitlab.com/github-mirror2026/<repo>.git`.

When the token expires, every run exits 2 with `GitLab group … not reachable (HTTP 401)`. Replace
it with step 3 (`-U` updates it).

---

## Daily docs backup

`~/docs/.backup/backup_docs.py --execute`, scheduled by
`~/Library/LaunchAgents/com.pieterdejong.docsbackup.plist` at 03:00 daily, low priority; the
repo copy is [`macos/com.pieterdejong.docsbackup.plist`](../macos/com.pieterdejong.docsbackup.plist)
(absolute paths stored as `$HOME`, like the cleanup's). Logs in `~/docs/.backup/logs/`;
`launchd.out` there has one `ok`/`FAILED` line per target per run. Targets: `gdrive` (`~/docs`),
`dev` (`~/dev`), and since 2026-10-12 `convos` (`~/media/convos` — the conversation recordings,
hash-checked in full every run; second copy in S3 Glacier Deep Archive via
`~/dev/projects/media/backup-convos-to-s3.sh`, run by hand). Principles and coverage:
[`policy/backups.md`](policy/backups.md). The script and its state live under `~/docs`, outside
this repo, so this page only schedules and points.

---

## Media backup to S3 (manual)

```zsh
media-backup              # dry run: inventory, cost estimate, what would upload
media-backup --offline    # inventory and cost only, no AWS calls
media-backup --execute    # upload + verify under caffeinate -i; hours on a first run
```

Copies all personal media to a private, versioned S3 bucket in Glacier Deep Archive. It runs the
convo recordings first, then every video and every non-convo audio file under the media folders
of `~`, `~/My Drive` included. Photos are not in scope yet. `bin/media-backup` is only the entry
point. The scripts, the bucket, the folder list, the runbook (resume, restore one file, prove
originals untouched) and the coverage numbers live in the private media repo (`README.md` §
Backing up all media, `ARCHITECTURE.md`) and its audit report, not here
([D45](design-decisions.md#d45--where-things-go-drawn-twice-a-generic-public-diagram-the-named-one-private--2026-10-26)).
Every step ends in an `OK` line per prefix, and the run exits 1 if any step fails. Re-running
resumes. Originals are only read, and nothing local or in S3 is ever deleted. The media repo's
tests check both statically and against a snapshot of a fake home. Not scheduled yet: a
scheduled job needs non-interactive AWS credentials, which is an open item
([D46](design-decisions.md#d46--media-backup-is-one-by-hand-command-in-bin-the-logic-stays-in-the-media-repo--2026-10-27)).

---

## Cloud canary

[`scripts/cloud-canary.sh`](../scripts/cloud-canary.sh) proves every Monday at 12:00 that this Mac can still
upload to, and download from, each cloud backup: S3, Google Drive and Backblaze B2. For each remote it runs
`cloud-check --write` (next section): upload a probe of under 100 bytes, download it, compare the bytes.

```mermaid
flowchart TD
  subgraph START["1 · Start"]
    L["launchd: com.pieterdejong.cloudcanary<br/>Mondays 12:00, or on wake"]
    H["By hand: scripts/cloud-canary.sh"]
  end
  L --> PRE
  H --> PRE
  CONF[("Private list<br/>label, remote, bucket")] --> PRE
  PRE{"List readable and<br/>rclone installed?"}
  PRE -- no --> E2["⚠ blocked<br/>exit 2"]

  subgraph CHECK["2 · Each remote in turn"]
    SIGN["Sign in:<br/>open the bucket"] -- ok --> UP["Upload<br/>.cloud-check/probe.txt"]
    UP -- ok --> DOWN["Download it"]
    DOWN -- ok --> CMP{"Same bytes?"}
    CMP -- yes --> OK["✓ ok"]
    CMP -- no --> BAD
    SIGN -- fails --> WHY{"Rate limit<br/>or network?"}
    UP -- fails --> WHY
    DOWN -- fails --> WHY
    WHY -- "yes, tries 1 and 2:<br/>wait 60 s" --> SIGN
    WHY -- "no, or try 3" --> BAD["✗ failed, with a reason"]
  end
  PRE -- yes --> SIGN
  UP <--> CLOUD
  DOWN <--> CLOUD
  CLOUD[("S3 · Google Drive · Backblaze B2<br/>the real backup location")]

  OK --> REP
  BAD --> REP
  subgraph RESULT["3 · Result"]
    REP["Report .md and .tsv<br/>audit-reports/cloud-canary/"] --> V{"All ok?"}
    V -- yes --> E0["✓ green · exit 0"]
    V -- "some failed" --> E1["✗ red · exit 1"]
    V -- "none reachable" --> E2B["⚠ blocked · exit 2<br/>the Mac is offline"]
  end

  subgraph SEEN["4 · Where a problem shows"]
    N["macOS notification"]
    ST["maintenance-status line<br/>at every session start"]
    DR["Daily report, 07:00<br/>also flags a missed Monday"]
  end
  E1 --> N
  E1 --> ST
  E2 --> N
  E2 --> ST
  E2B --> N
  E2B --> ST
  REP --> DR
```

```zsh
~/dev/dotfiles/scripts/cloud-canary.sh --dry-run     # sign in and list only; uploads nothing, writes no report
~/dev/dotfiles/scripts/cloud-canary.sh --only s3     # one remote, for example after a key change; no report
~/dev/dotfiles/scripts/cloud-canary.sh               # the full weekly run
launchctl kickstart gui/$(id -u)/com.pieterdejong.cloudcanary   # the same, under launchd
```

| Reason | Means | Do |
|---|---|---|
| `auth` | the provider refused the key | make or re-enter the key in `rclone config`, at its prompts |
| `rate-limit` | still over quota after 3 tries | on Drive: give rclone its own client ID (`TODO.md`) |
| `network` | the remote could not be reached | check the connection; every remote at once is exit 2 |
| `config` | no such rclone remote, or the bucket does not exist | check `rclone listremotes` and the private list |
| `write` | sign-in works, the upload is refused | the key is read-only, or a bucket rule blocks writes |
| `read` | the upload works, the download is refused | the key cannot read, or the object went to an archive class |
| `mismatch` | the bytes that came back are different | treat as serious: rerun, then compare a real backed-up file |
| `other` | none of the above | run `cloud-check --remote NAME --write` to see rclone's own error |

- **Writes:** one path per remote, `<bucket>/.cloud-check/probe.txt`, overwritten each time and never deleted. A
  versioned bucket keeps about 52 tiny versions a year.
- **The list** is `private/registers/cloud-canary.conf`, private because it names buckets. Adding a remote is one line.
- **Output:** `~/dev/audit-reports/cloud-canary/cloud-canary-YYYY-MM-DD.{md,tsv}` (mode 600, no bucket names) and
  `~/Library/Logs/cloud-canary/launchd.out`.
- **Not proven:** that the backed-up files themselves are complete or restorable. That is each backup job's own check.

Why: [D118](design-decisions.md#d118--a-weekly-cloud-canary-uploads-downloads-and-compares-a-probe-on-every-cloud-backup--2026-12-24).

---

## Cloud backup connection check (`cloud-check`)

`cloud-check` answers "can this Mac still reach that backup, and see what is in it?" for any rclone
remote. It defaults to `b2-media`, the Backblaze B2 copy of the media archive; the bucket name is
not in this repo. Run it after creating or rotating a key, and before a backup run:

```sh
cloud-check                                   # b2-media, its only visible bucket, read-only
cloud-check --write                           # also write and read back .cloud-check/probe.txt
cloud-check --remote s3archive --bucket NAME --no-size   # another remote; skip the object count
cloud-check --write --no-size --summary       # one tab-separated line, for scripts
```

| Step | Proves | A failure means |
|---|---|---|
| `[1/6]` rclone | installed, prints its version | `brew install rclone` |
| `[2/6]` remote | `rclone listremotes` has it; prints its type | create it with `rclone config`, keys typed at its prompts |
| `[3/6]` sign-in | the provider accepts the key (buckets listed, or the `--bucket` opened) | 401/403: wrong or swapped key, or deleted; a rate limit is named as such; otherwise network |
| `[4/6]` bucket | the bucket opens | more than one visible: pass `--bucket`; a bucket-limited key may need `--bucket` too; or the bucket does not exist |
| `[5/6]` content | the objects can be listed: count, GB, top level | the key cannot list objects |
| `[6/6]` write | `--write` only: probe uploaded (to S3 as `STANDARD`), downloaded, bytes equal | upload, download and different bytes are reported apart |

A failure at steps 1 to 4 skips the steps after it. The script never prints the remote's keys and
never reads the rclone config file; it never deletes, and the probe stays. On a versioned or Object
Lock bucket each `--write` run keeps one more tiny version of it. rclone calls use short timeouts
(`--contimeout 15s --timeout 60s`), so a dead network fails in seconds. Tests: `./test.sh bin`, with a
fake rclone (no network).

## Mac maintenance (manual)

```zsh
~/dev/dotfiles/scripts/mac-maintenance.sh --dry-run    # report + what would be moved; no log, no notification
~/dev/dotfiles/scripts/mac-maintenance.sh              # report, then quarantine; logs, writes a markdown report, notifies
~/dev/dotfiles/scripts/mac-maintenance.sh --no-notify  # same, log only
```

A real run ends with a notification: the `Moved: N item(s)` count, the RAM verdict and the
weekly cleanup's Self-check verdict, and the `LLM:` verdict ([Reports](#reports)).

First it unloads idle Ollama models (`scripts/llm-unload-idle.sh`, D91). Every model Ollama holds in
memory is unloaded through its API, unless a client has a connection open to the Ollama port; then
a request may be in flight, so all stay loaded and the section names the client. It runs before the
memory report, so that report shows the freed RAM. Run it alone with
`~/dev/dotfiles/scripts/llm-unload-idle.sh [--dry-run] [--force]`.

Then it reports uptime, memory (`bin/mem-report`), disk with the ten largest top-level folders of the home
folder (names only), the last weekly cleanup (`weekly-cleanup-check`: did the
launchd job run in the last 8 days, and did every step work) and the S3 media archive (media repo `s3-report.sh`), then moves every entry of `~/Library/Caches` into one dated
folder in `~/.Trash` (`mac-maintenance-caches-YYYYMMDD-HHMMSS`) — a restore window, instead of
`rm -rf`; the weekly cleanup's 7-day Trash rule reclaims the space later. Entries the weekly
cleanup already empties in place (`pip`, `pip-tools`, `Homebrew`) are left to it. An entry in
which a process of this user holds a file open (`lsof`) is listed as in use and left in place,
as is one that fails to move. On APFS a move of an open folder succeeds, so only the `lsof` check
protects a running app; quit apps first to have their caches cleared. When Trash is not readable or writable the step says so
and is skipped. The script never deletes: `./test.sh maint` asserts that statically, and runs the
real script against a fake HOME (it only ever touches paths under `$HOME`) to check the move,
the skip list, the log, idempotence and the edge cases. Not scheduled: a cache reset under
running apps is a decision, not a routine
([D29](design-decisions.md#d29--mac-maintenancesh-stays-at-the-cleanups-standard-and-under-test--2026-10-10)).
Why it is built this way, and what was rejected: the same entry. Planned next: a hot-process
snapshot in the report and a threshold-gated `BTLEServer` restart — the notes and the roadmap
items are in [`mac-overheating.md`](mac-overheating.md) and [`TODO.md`](../TODO.md) § Roadmap.

---

## Quick look: `maintenance`

`maintenance` (in `bin/`, so on PATH) shows how the Mac is doing right now, in a few seconds.
It changes nothing and writes no log or file. It opens with **DO NOW**: up to five things that
would make the Mac faster right away, the biggest gain first, each with a command to copy
([D105](design-decisions.md#d105--maintenance-opens-with-do-now-advice-it-prints-commands-and-runs-none--2026-12-03)):

```
▶ Mac performance · Thu 03 Dec 01:01
▶ [1/8] ⚡ DO NOW
  ⚠ Chrome holds 9.4 GB in 98 processes — close tabs or windows, or quit it:
      $ osascript -e 'quit app "Chrome"'
  ⚠ Swap 7.6 GB, compressed 26% of RAM, up 13 days — restart when convenient to clear it (Apple menu > Restart; tick Reopen windows)
▶ [2/8] UPTIME & LOAD
  Load        ✓ 4.57  █████████░░░░░░░░░░░  45% of the cores
▶ [3/8] CPU
  CPU         ✓ 36%  ███████░░░░░░░░░░░░░  (user 27%, sys 9%)
     99.7%  ████████████████████  Google Chrome Helper
▶ [4/8] 🧠 Memory
  Pressure    ✓ normal  ███████░░░░░░░░░░░░░  35% used
  …
▶ [8/8] 🧪 SCHEDULED JOBS
  ⚠ audit 2d ago: 10 FAIL (5 new)
  5 finding(s) need action — run maintenance-status for details
▶ Summary
  ✓ 6   ⚠ 2   ▷ 0   ✗ 0 · 5s
```

- **What DO NOW looks for.** The thresholds are at the top of `bin/maintenance`. Lines are ranked
  by roughly how much memory the action frees. Low disk and memory pressure go first.

  | Trigger | Advice |
  |---|---|
  | One app holds ≥ 3 GB across all its processes, compressed and swapped memory included (D120) (≥ 1.5 GB, and ✗, while memory pressure is warn or critical). A browser's helpers count toward the browser. | Close tabs or windows, or `osascript -e 'quit app "…"'` (a normal quit, never `kill`) |
  | Ollama holds models in memory | `llm-unload-idle.sh` (`--force` once a connected client is done) |
  | Colima is running with no container | `colima stop` |
  | Swap ≥ 4 GB (✗ from 8 GB), or compressed memory ≥ 25% of RAM | Up ≥ 7 days: restart when convenient. Otherwise: quit the biggest app. Swap drains only as apps quit or the Mac restarts. |
  | A process outside the OS folders at ≥ 80% of one core | Name it. A browser `Helper (…)` is one busy tab; `mds`/`mdworker` is Spotlight indexing and ends by itself. |
  | Free disk < 20 GB (✗ below 10 GB) | `weekly-disk-cleanup.sh --dry-run`, then a real run |
  | Any thermal note from `pmset` | Quit what is busy and give the Mac room to cool |

  When nothing triggers, DO NOW is one `✓ Nothing to do` line. It never runs its commands, and
  it never advises `sudo purge` ([D86](design-decisions.md#d86--cleanup-runs-write-markdown-reports-ram-is-reported-not-purged--2026-11-21)).

- **Thresholds**, set at the top of `bin/maint-pretty`:
  - load: ✓ up to the core count, ⚠ up to twice that, ✗ above;
  - CPU: ✓ below 70%, ⚠ below 90%, ✗ from 90%;
  - memory pressure: the kernel's own level;
  - thermal: ✓ when `pmset` has recorded no warning, ⚠ otherwise.
- **A ⚠ line marks its step ⚠** in the summary.
- **Privacy:**
  - processes are shown by executable or app name, never with their path or arguments;
  - of `maintenance-status`, only its summary line and a count of findings are shown, because
    the finding lines name files and repos.
- **Options:** `--disk` adds the ten largest home folders (a `du`, which takes minutes, with a
  heartbeat). `--plain`, `NO_COLOR=1` or a pipe give plain text.
- **For deeper work:** `mac-maintenance.sh --dry-run` for the full report, and
  `weekly-disk-cleanup.sh --dry-run` for what a cleanup would free.

## Memory history: `memwatch`

`bin/memwatch` answers which app is growing, and since when
([D120](design-decisions.md#d120--memory-is-measured-with-compressed-memory-included-and-sampled-every-10-minutes--2026-12-25)).
It counts compressed and swapped memory, which `ps` leaves out.

- **Every 10 minutes** launchd runs `memwatch --sample` (about 3 s; up to 30 s on a busy Mac, because launchd holds it back). It adds one JSON line: pressure, swap,
  compressor, free disk and the 15 biggest apps, by name only.
- **A notification** comes after 3 samples in a row at `warn` or `critical`, at most once every 6 hours. A gap of more
  than 45 minutes (the Mac asleep) starts the count again.
- **In the terminal:** `maintenance --trend` (or `--trend 30`) draws sparklines.
- **In the browser:** the control room's Maintenance tab → **Memory**: memory per app now, swap and compressed memory
  over 7 days with restarts marked, and memory by app over time. A hole in a chart is the Mac asleep or off.
- **Stop it:** `launchctl bootout gui/$(id -u)/com.pieterdejong.memwatch`. The samples stay; nothing prunes them (about
  4 MB a month at most).

## Reading the output in a terminal

When you run `weekly-disk-cleanup.sh` or `mac-maintenance.sh` in a terminal, `bin/maint-pretty`
draws the output as it arrives
([D93](design-decisions.md#d93--every-progress-indicator-says-where-it-is-at-least-every-10-s-in-one-colour-scheme-with-symbols-and-emoji--2026-11-25),
addendum 2026-11-26):

```
▶ 🧹 Weekly disk cleanup · Sun Nov 29 09:00:00 EST 2026
  Free before  █████████████████░░░  136.4 GB free of 926.0 GB · 85% used

▶ [1/15] 📦 npm cache
  size now: 1.6G
  ✓ 1.6G → 310M · freed 1.3 GB · 4s

▶ [8/15] 📦 pnpm store prune
  ▷ pnpm not found on PATH, skipped
  …
▶ Summary
  ✓ npm cache                          1.6G → 310M · freed 1.3 GB             4s
  ▷ pnpm store prune                   pnpm not found on PATH, skipped        0s
  ─────
  ✓ 14   ▷ 1   ✗ 0 · reclaimed 1300 MB · self-check ✓ · 2m07s
```

- **`[n/N]`** counts the script's own `echo "--- … ---"` headings, the same list
  `weekly-cleanup-check` expects. The RAM sections from `mem-report` have no number.
- **State**: `✓` green done, `▷` yellow skipped (with the reason), `✗` bold red for an error line
  from the self-check's list, or for a `PROBLEM:`. The `ok:` lines of the self-check show as `✓`.
- **A heartbeat**, `… still on Docker (40s) · <last line>`, appears whenever nothing arrives for
  10 s. The long steps are `Library caches`, the S3 report and the home-folder sizes.
- **Bars** show the disk in use, memory pressure (`✓ normal`, `⚠ warn`, `✗ critical`) and each
  row of a sorted size list (top processes, largest folders), scaled to the first row.
- **Long lists collapse**: "in use, kept" becomes one line with the count and three names; past
  three, `would run:` lines become `… +N more`. `MAINT_PRETTY_FULL=1` shows every line.
- **Category emoji** only with colour: 📦 package caches, 💾 disk and files, 🐳 Docker, 🧠 RAM and
  LLM models, ☁️ S3, 🧪 the self-check, 🧹 the run's title.

Only the terminal copy is drawn. The log, the markdown report, the self-check and the
notification read the plain text, and it is unchanged: the run is `tee`d to its file first, and
only the copy on screen goes through the view. launchd runs and captured runs (`> file`,
`| cat`) get no view at all. `NO_COLOR=1` keeps the view without colour or emoji, and
`MAINT_PRETTY=0` turns it off (`=1` forces it, for tests). If the view fails, it still reads
all of its input, so the log is never cut short. Tests: `./test.sh bin` (fixtures, the real dry
run drawn, the heartbeat, the drain) and `./test.sh maint` (the view on a fake HOME with a plain
log).

---

## RAM and the markdown reports

**RAM is reported, never freed** ([D86](design-decisions.md#d86--cleanup-runs-write-markdown-reports-ram-is-reported-not-purged--2026-11-21)).
macOS manages memory itself. The only way to force it, `sudo purge`, needs a password, which a
launchd job does not have, and the freed memory is refilled within minutes. So
[`bin/mem-report`](../bin/mem-report) only measures, and prints:

- the kernel's pressure level (`normal`, `warn` or `critical`) and the free percentage
- total RAM, free + inactive, wired and compressed memory
- swap used
- the five processes using the most memory (executable name only)

It ends in `Memory[ (before|after)]: <level>, swap <N> MB`. The weekly cleanup runs it before and
after its steps, and `mac-maintenance.sh` runs it once. If memory is short, `warn` or high swap
is the signal. Quit the apps at the top of the list, or restart.

**Every real run is saved as a markdown report** by [`bin/write-report`](../bin/write-report), next to
the audit's reports. The file has a summary of the verdict lines (`Reclaimed`, `Free after`,
`Moved`, `Memory`, `Self-check`) and the whole run in a fenced block:

| Job | Report |
|---|---|
| Weekly disk cleanup | `~/dev/audit-reports/weekly-cleanup/weekly-cleanup-YYYY-MM-DD-HHMMSS.md` |
| Mac maintenance | `~/dev/audit-reports/mac-maintenance/mac-maintenance-YYYY-MM-DD-HHMMSS.md` |

The folders are mode 700 and the files mode 600. The nightly `~/dev` backup carries them to
Drive, the same as the other reports. `--dry-run` writes none. The logs stay as they were:
`weekly-cleanup-check`, `maintenance-status` and the daily report read
`~/.weekly-disk-cleanup.log`. The daily report's cleanup row adds the newest report's RAM
verdict and its path. `REPORT_DIR` overrides the base folder; the tests point it at a temp folder.

---

## Reports

Nothing leaves the Mac. The maintenance jobs report in three local places
([D60](design-decisions.md#d60--maintenance-reports-stay-on-the-mac-notification-session-start-line-dashboard-email-retired--2026-11-09)):

1. **A macOS notification** at the end of every real run, through
   [`bin/notify-local`](../bin/notify-local). The weekly cleanup shows `Reclaimed: N MB · RAM
   normal, swap N MB · Self-check: OK` (or `N problem(s)`), and `mac-maintenance.sh` shows `Moved:
   N item(s) · RAM … · weekly cleanup OK`, each followed by the path of its markdown report. It stays
   in Notification Center until dismissed; the full text is in that report and in each job's log.
   `--no-notify` skips it. If no notification appears from a launchd run, check System Settings →
   Notifications → Script Editor (osascript posts as Script Editor).
2. **One line at the start of every Claude Code session** in `~/dev`, from
   [`bin/maintenance-status`](../bin/maintenance-status), printed by the SessionStart hook after
   `whatsup --brief`, and in `whatsup` at the workspace root:
   ```
   Maintenance: cleanup 1d ago, Self-check OK · ⚠ audit 1d ago: 10 FAIL (14 new) · ⚠ docsbackup: last run failed (exit 1)
   ```
   - The cleanup verdict comes from `weekly-cleanup-check`.
   - The audit count comes from the security audit's log.
   - Every other `com.pieterdejong.*` launchd job whose last run exited non-zero is listed.
   - A log older than 8 days reads `overdue`, which means the job is not running.
   - Below the line, one red `✗` (or yellow `⚠`) line per finding that needs action: secret files
     on disk, scanned live, and the latest audit report's FAILs. The same output, red, appears
     before the first prompt of every new terminal; `--quiet` keeps a clean state silent there
     ([D62](design-decisions.md#d62--warnings-name-each-finding-in-red-in-every-new-terminal-secret-files-are-scanned-live--2026-11-10)).
     What each line means and how to clear it: [warnings-runbook.md](warnings-runbook.md).
3. **The control room's Audit tab** (`control-room open dashboard`) has a *Self-check per run* table, with
   each cleanup run's verdict and `PROBLEM:` lines, and the last verdict on the *Last cleanup* tile.

`bin/mail-report`, the Gmail sender these replaced, is in `archive/`. It was never configured on
this Mac, so every run since 2026-10-18 logged `report not mailed (exit 3)`.

---

## Testing

```zsh
cd ~/dev/dotfiles
./test.sh            # everything; CI runs exactly this
./test.sh bin        # weekly-disk-cleanup.sh (static + --dry-run, notifier stubbed), weekly-cleanup-check, maintenance-status, notify-local, rcdev lifecycle, llm, media-backup (stub repo)
./test.sh tools      # security-audit.sh on a fixture workspace (incl. the delta section), the dashboard, sweeps, sanitizers
./test.sh maint      # mac-maintenance.sh, real run on a fake HOME; the notification goes to a stub that records it
./test.sh gate       # the commit/push gate
./test.sh docs       # these docs: links, anchors, index, CLAUDE.md in sync
./test.sh coverage   # every tracked script is linted, every scripts/test-* runs (D63)
./test.sh entry      # init.sh and run.sh
./test.sh daily      # daily-report.py over a fake HOME and ~/dev (jobs, skip/fork repos, TODO diff, privacy)
./test.sh control-room # the control room on a loopback port (Home, Launchd flags, Agents, nav, token, Host, CSP)
./test.sh app        # its Maintenance tab (token, Host check, paths, escaping, CSP, the nav in static pages)
./test.sh notes      # notes-app on a loopback port (search, escaping, ids, token, Host, CSP)
./test.sh --docker   # adds the restore test in a debian container (colima start first)
./init.sh --check    # what this repo needs, installing nothing
./run.sh             # warnings, gate status, dotfiles drift
```

What is only asserted statically, never executed for real: `weekly-disk-cleanup.sh` (it deletes).
Everything else in this table runs for real against a fixture HOME or workspace, so a test can
never touch the real `~/.Trash`, caches, reports, launchd agents, Keychain or mailbox.

### Latest-stable test run of the projects

On Saturdays at 22:00, [`scripts/latest-deps.py`](../scripts/latest-deps.py) tests every own project under
`~/dev/projects` that has a manifest and a `./test.sh` against the latest stable packages. The exact pins
stay as they are. Each project gets a throwaway `git clone --shared` of its committed HEAD in
`~/Library/Caches/latest-deps/`. In it the script runs `./init.sh` and `./test.sh` as pinned, then bumps every
exact npm and PyPI pin to latest stable and runs both again. If that fails, it retries with patch/minor only.
Then it deletes the clone. Nothing in the project or its `.git` is written. Forks, upstream clones, repos with
no origin, every project the do-not-touch register names, `scratch/`, and the private skip list
(`private/registers/latest-deps-skip.txt`, `name<TAB>reason`) are skipped, each with its reason in the report.

| Verdict | Meaning | What to do |
|---|---|---|
| `ok` | pinned and latest both pass | `latest-deps.py --apply NAME`, then `./init.sh && ./test.sh`, a CHANGELOG line, a DECISIONS entry for any major |
| `ok-patch-minor` | the majors break it; patch/minor alone pass | `--apply NAME` takes only the patch/minor set; look at the named majors |
| `broken-by-latest` | pinned passes, latest fails | read the log tail in the `.md`; fix, or hold the version in `private/registers/latest-deps-holds.tsv` (D55 format) |
| `already-failing` | the pinned run fails, so latest can't be judged | fix the project's own suite first (often a missing `.env` or a network step) |
| `needs-ci` | `test.sh` runs the gate and has no `--ci`, and latest failed | add a `--ci` flag that skips the local gate scan, as in the templates |
| `error` | clone, setup or a registry fetch failed, or a command timed out | rerun with `--project NAME`; `LATEST_DEPS_CMD_TIMEOUT` (900 s) |

```zsh
~/dev/dotfiles/scripts/latest-deps.py --dry-run                 # scope, skips and planned bumps; clones nothing
~/dev/dotfiles/scripts/latest-deps.py --project NAME            # one project now
~/dev/dotfiles/scripts/latest-deps.py --summary                 # what the audit's section 10 reads
~/dev/dotfiles/scripts/latest-deps.py --apply NAME              # write the passing set, uncommitted
```

#### Known vulnerabilities in the tested clones (D92)

Each clone's tracked lockfiles also go through `osv-scanner --offline`, as pinned and with the
bumps that passed (the offline database is the one `dev-audit.sh --only deps --osv-download`
fetches). The report's *Vulns* column reads `43→0`: 43 known vulnerability groups as pinned, 0
with the tested bumps. `?` means no bump passed, and blank means they could not be counted.
`--summary`, and so section 10 of the audit, adds
`WARN  NAME: a tested bump clears N of M known vulnerabilities — latest-deps.py --apply NAME`.

`whatsup` shows the other side in the repo you are working in. When the newest dotaudit report
has a WARN or FAIL `vulnerable-deps` row for it, `--brief`, and so the SessionStart hook, prints:

```
⚠ deps: 6 critical, 26 high, 10 medium, 1 low/unscored across 1 lockfile(s) (dotaudit 2026-11-24) — latest-deps.py --project NAME, then --apply NAME
```

It reads the report and runs no scan, so the line stays until the next dotaudit run after the fix.
A clone that won't delete (a left-over process still writing into it) is retried, then moved into
`~/Library/Caches/latest-deps/.trash`, which the next run clears.

#### Expo on latest stable (D78)

After that run, the same job moves every Expo app to the latest stable Expo. That covers apps at a
project's root or up to two levels down (`mobile/`, `apps/mobile/`), plus `LATEST_DEPS_EXPO_EXTRA`
(default: the `rn-supabase` template). expo goes to npm's `latest`, a new SDK major included, and
every package its `bundledNativeModules.json` names goes to that version. Range pins become exact.
The bump is tested in a clone first. If that passes and the checkout is clean, it is written into
the checkout, uncommitted, and `./init.sh` and `./test.sh` run there. A failure restores
`package.json` and `package-lock.json`. Nothing is ever committed.

| Verdict | Meaning | What to do |
|---|---|---|
| `applied` | the bump is in the checkout, uncommitted, and its `./test.sh` passed | review the diff, add a CHANGELOG line (and a DECISIONS entry for an SDK major), commit |
| `reverted` | passed in the clone, failed in the checkout; manifests restored | read the log tail in `expo-DATE.md`; often a local-only step |
| `passed-dirty` | passed in the clone; not written, because the checkout has uncommitted work | commit or stash, then `latest-deps.py --expo-only --project NAME` |
| `broken-by-latest` | latest Expo fails in the clone | do the SDK migration, or hold it: `NAME<TAB>expo<TAB><59.0.0<TAB>reason<TAB>ref` in `latest-deps-holds.tsv` |

A project whose GitHub owner isn't `pieteradejong` joins through `private/registers/latest-deps-owners.txt`.
A project whose `./test.sh` needs specific arguments (eu27: `--no-live`) gets a line in
`private/registers/latest-deps-args.tsv`.

```zsh
~/dev/dotfiles/scripts/latest-deps.py --expo-only --dry-run     # the Expo plan; clones nothing
~/dev/dotfiles/scripts/latest-deps.py --expo-only --project NAME
```

Installed 2026-11-16 with `cp macos/com.pieterdejong.latestdeps.plist ~/Library/LaunchAgents/ &&
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.pieterdejong.latestdeps.plist`; its row in the
launchd register is `yes`. Why: [D76](design-decisions.md#d76--every-own-project-is-tested-weekly-against-latest-stable-in-a-throwaway-clone-the-pins-stay-put--2026-11-16).

## Decisions

One line each; the entries in [`design-decisions.md`](design-decisions.md) carry the context,
the rejected alternatives and the `Verified:` line.

- [D15](design-decisions.md#d15--a-weekly-local-audit-reports-outside-git--2026-09-14) — a weekly local audit, reports outside git.
- D17 — one test entry point (`test.sh`); secrets for tests generated at run time.
- D18 — `bin/` on `PATH`, run in place; `scripts/` stays off `PATH`.
- [D20](design-decisions.md#d20--sanitize-with-a-home-marker-not---2026-09-22) — absolute paths stored with a `$HOME` marker.
- D21 — `scripts/` is small single-purpose tools in any language, composed.
- D24 — nothing reaches GitHub unchecked; the gate enforces the repo standards.
- [D27](design-decisions.md#d27--the-weekly-cleanup-covers-every-cache-that-regenerates-for-free-and-nothing-else--2026-10-06) — the cleanup covers every cache that regenerates for free, and nothing else.
- [D28](design-decisions.md#d28--the-maintenance-dashboard-is-a-local-file-built-from-the-reports--2026-10-07) — the dashboard is a local file built from the reports.
- [D29](design-decisions.md#d29--mac-maintenancesh-stays-at-the-cleanups-standard-and-under-test--2026-10-10) — `mac-maintenance.sh` stays, at the cleanup's standard and under test.
- [D30](design-decisions.md#d30--the-audit-reports-what-changed-since-the-last-run-acceptance-stays-in-the-register--2026-10-10) — the audit reports what changed since the last run; acceptance stays in the register.
- [D31](design-decisions.md#d31--job-results-are-mailed-through-gmail-smtp-with-keychain-credentials-a-missing-mailbox-never-fails-a-job--2026-10-12) — job results are mailed through Gmail SMTP with Keychain credentials; a missing mailbox never fails a job. *Superseded by D60.*
- [D46](design-decisions.md#d46--media-backup-is-one-by-hand-command-in-bin-the-logic-stays-in-the-media-repo--2026-10-27) — media backup is one by-hand command in `bin/`; the logic stays in the media repo.
- [D53](design-decisions.md#d53--the-weekly-x-follower-review-is-a-launchd-job-in-dotfiles-its-code-stays-in-twittertools--2026-10-29) — the weekly X follower review is a launchd job here; its code stays in twittertools.
- [D60](design-decisions.md#d60--maintenance-reports-stay-on-the-mac-notification-session-start-line-dashboard-email-retired--2026-11-09) — maintenance reports stay on the Mac: a notification, a session-start line, the dashboard; email retired.
- [D61](design-decisions.md#d61--the-weekly-audit-names-newer-local-models-for-the-llm-lineup-it-never-swaps-one--2026-11-10) — the weekly audit names newer local models for the llm lineup; it never swaps one.
- [D62](design-decisions.md#d62--warnings-name-each-finding-in-red-in-every-new-terminal-secret-files-are-scanned-live--2026-11-10) — warnings name each finding, in red, in every new terminal; secret files are scanned live.
- [D63](design-decisions.md#d63--initsh-and-runsh-join-testsh-and-testsh-checks-its-own-coverage--2026-11-10) — `init.sh` and `run.sh` join `test.sh`, and `test.sh` checks its own coverage.
- [D70](design-decisions.md#d70--a-daily-markdown-report-of-what-the-jobs-did-and-what-work-was-done-local-backed-up-by-the-nightly-dev-sync--2026-11-14) — a daily markdown report of jobs and administrative work; local, on Drive through the nightly `~/dev` backup.
- [D71](design-decisions.md#d71--maintenance-app-a-local-web-app-over-the-daily-reports-stdlib-only--2026-11-14) — `maintenance-app`: a local, read-only, token-guarded web app over the daily reports; stdlib only.
- [D72](design-decisions.md#d72--backups-are-listed-per-target-in-a-register-and-shown-in-the-daily-report-and-maintenance-app--2026-11-15) — backups listed per target in a register, shown in the daily report and `maintenance-app`.
- [D73](design-decisions.md#d73--notes-app-local-read-only-full-text-search-over-the-notes-folder-on-maintenance-apps-handler--2026-11-15) — `notes-app`: local, read-only full-text search over the notes folder.
- [D96](design-decisions.md#d96--agents-app-an-always-on-page-of-every-agent-running-now-and-what-it-is-for--2026-11-26) — `agents-app`: every agent running now and what for (now the control room's Agents tab).
- [D100](design-decisions.md#d100--control-room-agents-app-and-maintenance-app-merged-into-one-local-app-notes-app-stays-separate--2026-11-27) — `control-room`: agents, launchd and maintenance in one local app.
- [D123](design-decisions.md#d123--one-rule-for-a-jobs-state-read-by-every-status-reader-the-two-shims-archived--2026-12-26) — one rule for a job's state, read by the control room, `maintenance-status` and the daily report; `control-room open`; the two shims archived.
- [D124](design-decisions.md#d124--the-phone-view-is-its-own-react-native-app-fed-one-reduced-summary-a-day-through-supabase--2026-12-26) — the phone view: a React Native app in its own repo, fed one reduced summary a day through Supabase.
- [D76](design-decisions.md#d76--every-own-project-is-tested-weekly-against-latest-stable-in-a-throwaway-clone-the-pins-stay-put--2026-11-16) — every own project tested weekly against latest stable in a throwaway clone; the pins stay put.
- [D78](design-decisions.md#d78--expo-follows-latest-stable-and-is-applied-unattended-the-daily-report-lists-every-launchd-job--2026-11-16) — Expo follows npm latest, SDK majors included, and a passing bump is written into a clean checkout, uncommitted; the daily report lists every launchd job on the Mac.
- [D103](design-decisions.md#d103--a-weekly-deploy-canary-proves-deploy-both-ways-on-a-private-throwaway-site--2026-11-28) — a weekly deploy canary proves `deploy` both ways (good green, bad held, fix green) on a private throwaway site.
- [D118](design-decisions.md#d118--a-weekly-cloud-canary-uploads-downloads-and-compares-a-probe-on-every-cloud-backup--2026-12-24) — a weekly cloud canary uploads, downloads and compares a probe on every cloud backup.

## Open items

The backlog for these jobs — what to verify after the next scheduled runs, what needs a person,
and tooling still to do — is [`TODO.md`](../TODO.md) at the repo root. Findings that name repos
stay in the private findings register and are referenced there by ID.

---

## Monthly, by hand (15 minutes)

1. Read the latest `security-audit-*.md`. Every FAIL gets fixed or a written reason in the
   private findings register. Start with the `Since last run` section.
2. Review the bypass reasons in section 5 of the audit; delete old lines from
   `~/.local/state/security-gate/bypass.log` once reviewed.
3. Rotate anything the audit flagged as leaked — rotate first, then clean up.
4. `~/dev/dotfiles/test.sh` still passes; `security/gate.sh status` is all `ok`;
   `dotfiles status` shows every plist in sync.
5. `brew upgrade gitleaks git` — then bump `gitleaks-version` and `gitleaks-sha256` in
   `.github/workflows/security-reusable.yml` and `gitleaks-reusable.yml` if gitleaks changed.
6. Note the date in `TODO.md` when done; the last completed date is otherwise unrecorded.
