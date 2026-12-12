# How the GitLab backup mirror works

A long-term reference for the weekly backup of every own GitHub repo to GitLab. It covers what each
part does, why it is built this way, what to do when it fails, and how to get a repo back. The day-to-day
commands are in [`docs/maintenance.md` § GitLab backup mirror](../docs/maintenance.md#gitlab-backup-mirror),
and the reasons behind each choice are in decisions [D112](../docs/design-decisions.md) (the mirror) and
[D113](../docs/design-decisions.md) (the gate change). The script itself is
[`bin/git-mirror`](../bin/git-mirror), and its header (`git-mirror --help`) is the reference for flags,
exit codes and environment overrides.

## The idea in one paragraph

GitHub stays the primary home of every repo: CI, deploys and the security workflow all depend on it.
Once a week, a launchd job on this Mac fetches the branches and tags of every own repo into a local
cache, then pushes them to a **private** project of the same name in the GitLab group
`github-mirror2026`. Each push goes through the same security gate as any other push. Then the job
restores a canary repo from GitLab, to prove the backup can be read back, not only written. If the
GitHub account is ever lost, every repo still exists on GitLab, at most a week old.

## The flow

```mermaid
flowchart LR
    LD["launchd<br/>Sundays 11:00"] --> GM["bin/git-mirror"]
    GM --> C1["0. Canary<br/>new timestamp committed<br/>and pushed to GitHub"]
    C1 --> GH[("GitHub<br/>primary")]
    GM --> F["1. Fetch<br/>heads + tags only"]
    GH --> F
    F --> CACHE[("Local bare cache")]
    CACHE --> MK{"GitLab project<br/>exists?"}
    MK -- no --> NEW["Create it<br/>visibility=private"]
    MK -- yes --> PV{"Private?"}
    NEW --> PV
    PV -- no --> STOP["Refuse: not pushed"]
    PV -- yes --> GATE{"Security gate<br/>pre-push"}
    GATE -- blocked --> FAIL["Row ✗ failed<br/>with the gate's reason"]
    GATE -- clean --> PUSH["Push --prune"]
    PUSH --> GL[("GitLab<br/>private mirror")]
    GL --> VER["Verify<br/>refs equal the cache"]
    GL --> RES["2. Canary restore<br/>clone back, compare,<br/>fsck"]
    VER --> LOG["runs.log line<br/>+ report"]
    RES --> LOG
```

## The parts

| Part | Where | Job |
|---|---|---|
| The script | `bin/git-mirror` | the whole run: scope, canary, fetch, create, push, verify, restore, log |
| Schedule | `macos/com.pieterdejong.gitmirror.plist`, installed in `~/Library/LaunchAgents/` | Sundays 11:00, an hour after the security audit and an hour before the deploy canary. A missed run happens on wake. |
| Scope | `gh repo list`, minus forks, minus the exclude list | which repos are backed up |
| Exclude list | `private/registers/git-mirror-exclude.txt` (private: it names repos) | repos that never leave GitHub. The script refuses to run without this file. |
| Cache | `~/Library/Caches/git-mirror/<repo>.git` | bare copies, fetched with `refs/heads/*` and `refs/tags/*` only (never GitHub's `refs/pull/*`) |
| Canary | `pieteradejong/mirror-canary` (private, no data), clone in `~/Library/Caches/mirror-canary/` | gets a new timestamp each run, then is restored from GitLab |
| Mirror | GitLab group `github-mirror2026`, Free plan, every project private | the backup copy |
| Token | login Keychain, item `git-mirror-gitlab` | GitLab access, scopes `api` and `write_repository`, with an expiry date |
| Gate | `security/gate.sh`, `security/lib/visibility.sh` | the same checks as every push. It asks the GitLab API whether a project is private (D113). |
| Gate exemption | `private/security/personal-data-repos.conf`, line `gitlab.com/github-mirror2026/*` | in the private mirror group, personal data in old history only warns. Secrets still block. |

## Safety rules built in

These hold on every run, by hand or scheduled:

- **Private only.** Every project is created with `visibility=private`, public repos included, so the
  mirror adds no second public surface. Before every push the script reads the project back, and a
  project that is not private is never pushed to.
- **The gate is never bypassed.** Mirror pushes pass the same security gate as any push. A repo with a
  secret in its history is refused, and it stays refused until the secret is rotated and the finding
  settled. Copying a leaked key to a second host would make the leak worse.
- **The gate fails closed.** It asks gitlab.com, and only gitlab.com, whether a project is private.
  No token, an error, a timeout or `internal` visibility all count as public, which blocks.
- **The token is never exposed.** It goes from the Keychain to curl on stdin, and to git through a
  `GIT_ASKPASS` helper that reads the Keychain itself. It is never in a command line, a log, a report
  or git config, and git's credential helpers are switched off for the push.
- **Exclusions are mandatory.** A missing exclude list stops the run, so a lost file cannot send an
  excluded repo out.
- **The canary is guarded.** It must be private on GitHub, its clone's origin must be the canary
  repo, and its clone must have no uncommitted changes. Otherwise the canary is skipped and marked
  failed. It never touches any other repo.

## Where each run is recorded

Every run is recorded, by hand or by launchd, so the history can be read later:

| Record | What it holds | Who reads it |
|---|---|---|
| `~/Library/Logs/git-mirror/runs.log` | one line per run: time, `trigger=launchd\|manual`, mode, counts, `canary=ok\|fail\|skipped`, exit, report path. A run refused at setup is logged too, with a `note=`. | you; the daily report |
| `~/dev/audit-reports/git-mirror/git-mirror-YYYY-MM-DD-HHMM.md` | the run's table: one row per repo (✓ in sync, ▷ empty, 🟡 drift, ✗ failed and why) and the canary result. Mode 600, kept out of git (it names repos). | you |
| `~/Library/Logs/git-mirror/launchd.out` | the scheduled job's own output, appended | debugging a launchd run |
| Daily report (`scripts/daily-report.py`) | `gitmirror` row: `N/N in sync · … · canary ok`. It flags anything to act on when a run failed, the canary failed, or the run is overdue. Counts only, never repo names. | the morning report, the control room |
| Session-start status line (`bin/maintenance-status`) | `⚠ gitmirror: last run failed (exit N)` | every new Claude session |
| Flows page (`bin/flows`) | the job, its schedule, last report and status | the overview of all backups |

## Reading a result

| You see | It means | Do |
|---|---|---|
| `exit=0 … canary=ok` | every repo in scope matches GitLab, and the canary came back intact | nothing |
| `exit=1 … failed=N … canary=ok` | the backup works; N repos were refused, usually by the gate. Since the first run (2026-12-12) a handful have been refused for old secrets that are open findings, so exit 1 is the normal weekly state until they are cleared | clear the findings one repo at a time (the next row). The private findings register lists them |
| `✗ failed … BLOCK gitleaks` | the gate found a secret in that repo's history | rotate the key, or show it is dead or a false positive. Record it in the private findings register and acknowledge its fingerprint. The next run pushes it. |
| `✗ failed … HTTP 401`, or exit 2 `group … not reachable` | the token expired or was revoked | make a new token, then `security add-generic-password -U -s git-mirror-gitlab -a pieteradejong -w` |
| `🟡 drift` | GitLab's refs differ from the cache after a push | rerun `git-mirror --only <repo>`. If it persists, check the GitLab project's protected branches. |
| `canary=fail` | the backup could not be read back as written | read the report's canary line. Treat it as urgent: the backup may not be restorable. |
| `▷ empty` | the GitHub repo has no commits | nothing |
| exit 2 `exclude list missing` | the private exclude list is gone | restore it from the private repo |
| exit 2 `another run is in progress` | a lock from a running, or crashed, run | if no `git-mirror` is running, remove `~/Library/Caches/git-mirror/.lock` |

## Getting a repo back from GitLab

This is the reason the mirror exists. With the token in the Keychain:

```sh
# a helper that hands git the token from the Keychain, never on the command line
printf '#!/bin/sh\ncase "$1" in Username*) echo oauth2 ;; *) exec security find-generic-password -s git-mirror-gitlab -w ;; esac\n' > /tmp/askpass
chmod 700 /tmp/askpass
GIT_ASKPASS=/tmp/askpass git -c credential.helper= clone --mirror \
  https://gitlab.com/github-mirror2026/<repo>.git <repo>.git
rm /tmp/askpass
```

`<repo>.git` then holds every branch and tag as of the last weekly run. Push it to a new host with
`git push --mirror <new-url>`. Each new push passes the gate again. Without the Mac, sign in at
gitlab.com, open the group `github-mirror2026`, and download or clone each project from there.

## Recurring care

| When | What |
|---|---|
| Before the token expires (date in GitLab → Access tokens) | make a new token with the same scopes and store it with `-U` |
| When a repo should stop being mirrored | add it to the exclude list with a reason. Delete its GitLab project by hand if it should go from there too: the script never deletes projects. |
| When the daily report or status line shows `gitmirror` failed | read the newest report and use the table above |
| Once a quarter | check the GitLab Free plan's limits and terms (10 GiB per project as of 2026-12) against the group's storage use |

## What it deliberately does not do

- It never deletes a GitLab project. A repo deleted on GitHub keeps its last copy on GitLab.
- It does not mirror issues, pull requests, wikis or releases, only git history. The backup is of
  code, not of GitHub's other data.
- It does not run CI on GitLab. The copies are archives, not working repos.
- It never pushes from GitLab back to GitHub.
