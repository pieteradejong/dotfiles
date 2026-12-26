# Repo standards

What every repo on the account carries, and how projects in the workspace are shaped.
Security rules are in [security & privacy](security-and-privacy.md); per-repo state is in the
private companion repo (`../../private/registers/licensing.md`,
`../../private/registers/github-baseline.md`), not published.

---

## Licensing

Pick the license when the repo is created. A public repo with no LICENSE is "all rights
reserved": nobody may legally use, copy or contribute to it — almost never the intent.

| What the repo contains | License |
|---|---|
| Code (the default) | MIT |
| Data, datasets, editorial or written content | CC0-1.0, or CC-BY-4.0 when attribution matters |
| Code and content together | Split LICENSE: MIT for the code, the content reserved or CC |
| Private or commercial work | All Rights Reserved |
| A fork or upstream clone | Upstream's license, exactly as-is |

- **Public ⇒ LICENSE file in the first commit.** Private repos don't need one; MIT anyway is
  harmless and saves a scramble if the repo ever flips public.
- **Canonical copyright line: `Copyright (c) <year> Pieter de Jong`** — no other spelling of the
  name. `<year>` is the year of the first commit, not the year the file was added.
- **Where that line goes:**
  - **MIT:** in `LICENSE`, where the template has a slot for it.
  - **GPL, Apache, CC:** these texts may not be edited, so the line goes in a `NOTICE` (or
    `COPYRIGHT`) file at the root, next to the verbatim `LICENSE`. For GPL, add the short "This
    program is free software…" notice under it.

  The gate's `license-holder` accepts either place, but only `LICENSE` for MIT (D43).
- **The manifest matches the LICENSE.** `npm init -y` writes `"license": "ISC"` — set `"MIT"`. Add
  `license` to `pyproject.toml`. Always fix the manifest to match the file, never the reverse:
  the file is what people read and GitHub reports.
- **Never relicense a fork or an upstream clone**, and skip them in every bulk sweep. Upstream
  choosing no license means there are no rights for you to grant; rewriting someone else's
  copyright line is the licensing mistake that's hard to undo.
- **Third-party material keeps its own terms.** Vendored files ship their license text. A
  take-home assignment's prompt and starter code belong to the issuer — MIT on your solution
  doesn't cover them; leave such repos unlicensed unless the two are separated.
- **A LICENSE file is not a license.** Check it parses: names a license or asserts rights, and is
  more than a line. (Captured terminal output once passed a file-exists check for months.)
- **CC licenses use the verbatim legal text.** A prepended header breaks GitHub's detection;
  attribution goes in the README.
- **Define a split license by exclusion** ("everything except …") so a new directory can't
  silently fall outside the grant. GitHub reports it as "other"; that's correct.
- **Templates ship a LICENSE with `<YEAR>` and `<HOLDER>` placeholders** that `init.sh` fills in.

## GitHub standard — tiers

Forks and archived repos are excluded.

### Tier A — every repo, including dormant ones

| # | Rule | Why |
|---|---|---|
| A1 | `README.md` says what the repo is in its first paragraph | An unidentifiable repo is a liability at cleanup time |
| A2 | GitHub description is set | The only thing visible on the profile listing |
| A3 | Public ⇒ LICENSE ([licensing](#licensing)) | No LICENSE = all rights reserved |
| A4 | `.gitignore` with the [baseline](#gitignore-baseline) | Secrets and cruft stay out |
| A5 | Dormant repos are **archived** | Separates "unmaintained by choice" from "abandoned" |
| A6 | Security CI (`security-reusable.yml`) and the GitHub baseline settings ([security](security-and-privacy.md#9-secret-scanning-in-ci--the-standard-for-every-repo)) | Server-side backstop to the local gate |

Decide the archive question before a LICENSE sweep, so dormant repos aren't licensed and then archived.

### Tier B — additionally, any repo pushed within ~12 months

| # | Rule | Why |
|---|---|---|
| B1 | `.github/workflows/ci.yml` on push and PR to the **default branch** | The core CI ask |
| B2 | CI runs lint + type-check + test for the language | A checkout-only workflow is theatre |
| B3 | CI is green, or its failure is recorded with an owner | A permanently red badge trains you to ignore it |
| B4 | Default branch is `main` | A `main`/`master` split silently breaks copied workflow triggers |
| B5 | Actions pinned to a full commit SHA, current major in a `# vX.Y.Z` comment ([supply chain](supply-chain.md)) | A tag can be moved to new code after review; old majors stop working |
| B6 | Deploy target declared: Pages workflow, hosting project, or "none" | Otherwise deploys are tribal knowledge |

### Tier C — additionally, public repos adjacent to private data

The [five-layer guard](security-and-privacy.md#12-five-layer-guard-for-paths-that-must-never-be-committed).

## Project hygiene

### `.gitignore` baseline

Every project has one **before the first commit**, covering at minimum:

- `.env` and `.env.*`, with `!.env.example` if one exists
- Build and cache dirs: `__pycache__/`, `.venv/`, `venv/`, `node_modules/` (and `**/node_modules/`),
  `.mypy_cache/`, `.ruff_cache/`, `.pytest_cache/`, build output
- OS and editor cruft: `.DS_Store`, `.vscode/`, `.idea/`
- Logs, and any project-specific data or output directory holding generated or personal data

Verify it with `git check-ignore`, not by reading it ([`.gitignore` facts](security-and-privacy.md#7-gitignore-facts)).
Never add rules to a fork's `.gitignore`; keep it identical to upstream.

### Scripts: `init.sh`, `test.sh` and `run.sh`

Every project exposes the same entry points, whatever the stack. **If it isn't in a script, it
doesn't exist** — a README step a human translates into commands is done differently each time.

```bash
./init.sh        # everything needed to work on it; exit 0 = ready; idempotent
./test.sh        # every check the repo has, in one place; exit 0 = green = safe to commit
./run.sh         # the default thing (dev server, main command)
./run.sh build   # production build
./run.sh test    # delegates to ./test.sh — never a second list of test commands
./run.sh lint    # linters
./run.sh format  # auto-format
```

Production-shaped projects add `prod`, `debug`, `type-check`.

- **`test.sh` is canonical.** It runs every check the repo has — toolchain version, dependencies
  match the lockfile, no tracked `.env`, shell syntax and shellcheck of its own scripts, lint and
  format where configured, type-check, unit tests, build — each as a named step. `run.sh test` is
  `exec ./test.sh "$@"`, and CI runs `./test.sh` (with `--ci`, `--integration` or similar flags),
  not its own list of commands. Checks that need Docker, a database or the network sit behind a
  flag and are reported as skipped, never silently absent.
- **Every pushed repo with code is tested in CI** (D108). A repo with a code manifest
  (`PROJECT_MANIFEST_ERE` in `security/patterns.sh`) must have a `test.sh` that runs a real test
  command, and a workflow that runs `./test.sh` on every push. The push gate, local and in CI, blocks
  `no-test-sh`, `test-sh-shallow` and `no-tests-ci`. Existing repos meet it on their next push, not
  in a sweep. `dotfiles` itself runs its suite monthly in CI, because it takes longer than a push is
  worth; its secret scan stays on every push (D121). The gate checks the wiring and runs nothing; CI runs the tests. After a push, the
  run is watched: red CI is not done (`claude/CLAUDE.md` § Commit and push), and `ci-status.py`
  reports a red tests workflow as a FAIL.
- **A repo with a manifest has an `unused-deps` step** (D94): pinned `npx --yes knip@<exact> --dependencies`
  for `package.json`, pinned `uvx deptry==<exact> .` for Python, failing on an unused or
  misplaced package. It needs the registry on first run only; offline, it prints as skipped with
  that reason. The block to copy is `check_unused_deps` in `templates/vercel-stack/test.sh`. Existing
  repos get it when next touched, not in a sweep.
- **Not every repo is runnable.** A library, data pipeline or infra repo has `init.sh` and
  `test.sh`; `run.sh` only where there is a default action. A repo whose interface is a `Makefile`
  wraps it (`./run.sh data` → `make data`) rather than duplicating it.
- **Exit codes are the interface.** `set -euo pipefail`; be deliberate where it's turned off.
- **`init.sh` is idempotent** — a second run neither fails nor rebuilds from scratch. It reuses the
  virtualenv or `node_modules` it finds (`--clean` rebuilds), creates `.env` from `.env.example` or
  `.env.template` with mode 600, and never prints what it put there. Dependency dirs are disposable.
- **Virtualenv dir:** `.venv/` for new projects; an existing `venv/` stays. Scripts name it once
  (`VENV=.venv`) and call `"$VENV/bin/python" -m …` rather than sourcing `activate`.
- **Committed scripts are bash 3.2** (macOS `/bin/bash`): `#!/usr/bin/env bash`, no associative
  arrays, shellcheck-clean at `-S warning`, `cd "$(dirname "$0")"` first, a comment header on lines
  2 onward that `-h`/`--help` prints before anything installs.
- **No absolute paths** — use `$HOME` or paths relative to the script.
- **Self-contained.** No sourced helper library from another repo: a clone on its own, and CI,
  must run `./test.sh` unchanged. Reference implementations: `projects/german-industry` (compact,
  one toolchain) and `projects/forparents` (`run_step` suite with a summary table, every step runs
  even after a failure).
- **`test.sh` says what it runs** (D67). Each step is announced with its name and one line on
  what it proves, then the command itself (left out when the step is a shell function), and
  closes with a result line: `✓ pass` with the time and the step's last line of output, or
  `✗ FAIL` with the exit code, the last 40 lines, the path of the full log and the command that
  reruns that one step. A skipped step is printed with its reason. The run ends with a table of
  every step, the counts and the total time. `./test.sh --list` prints the steps and what each
  proves without running anything; `./test.sh <step>` runs one. The one-line descriptions live in
  one function (`step_what`), not at the call sites.
- **`test.sh` is verbose, with state emoji** (D111). On top of D67: a preamble before the first
  step (project, `branch @ sha` and the uncommitted count, mode, tool versions, log dir, the planned
  steps), `[n/N]` on every step line, the function a step calls when it is not a command, the last
  3 output lines of a passing step, `-v`/`--verbose` to stream every step (the default under CI),
  `-q` for one line. Emoji sit beside the symbols: 🧪 suite, 🔵 step, ⏳ heartbeat, `✅ ✓ pass`,
  `❌ ✗ FAIL`, `⚠️ ▷` skip, 🟢/🔴/🟡 in the table and the closing line; on by default,
  `NO_EMOJI=1` off. The runner to copy whole is `~/dev/skills/test-sh/references/verbose-test.sh`;
  `testsh-lint` checks `verbose`, `position`, `preamble` and `emoji`.
- **Colour means one thing each, and is decided once.** Bold cyan for a step header, dim for the
  command, timing and detail, green for pass, bold red for fail, yellow for skip. Off when
  `NO_COLOR` is set; on when `FORCE_COLOR` is set or under GitHub Actions; otherwise on only when
  stdout is a terminal. A script never writes an escape code outside that switch. For `test.sh`
  the block to copy is the top of `~/dev/skills/test-sh/references/verbose-test.sh` (D111); for
  other scripts, the top of `templates/vercel-stack/test.sh` (captured output) or
  `templates/py-fastapi/minimal-mvp/test.sh` (output streams). A repo gets it when its `test.sh`
  is next touched. The same scheme holds for every script, not only `test.sh` (D93), and for
  Claude's own updates (`claude/CLAUDE.md` § Progress you can see at a glance).
- **No script goes quiet for more than 10 s** (D93). This holds for any script or step that can
  run longer than about 5 s: `init.sh`, `run.sh`, audits, syncs, backups, `bin/*`.
  - A step whose output is captured prints a dim heartbeat at least every 10 s:
    `… still running build (20s) · <the log's last line>`. A step that streams its own output
    counts as progress while lines keep coming.
  - Where the count of steps or items is known, show the position: `[3/12] ▶ deps`, and in a loop
    a counter (`120/1400 files`) at least every 10 s or every 10 %, with an ETA when the rate is
    steady.
  - Every result line carries the elapsed time. A run of more than one step ends with a table and
    the ✓/⚠/✗ counts.
  - Emoji in a terminal header name a category (🧪 📦 🔒 🚀 💾 🐳 🧠 ☁️ 🧹), always next to the word.
    State emoji (🔵 ⏳ ✅ ❌ ⚠️ 🟢 🔴 🟡) go beside the state symbol, never instead of it:
    `✓ ✗ ⚠ ▷ ▶ …` stay, because tests and logs grep for them. In `test.sh` emoji are on by default,
    pipes and logs included, and `NO_EMOJI=1` turns them off (D111, superseding D93's "only when
    colour is on" for `test.sh`); other scripts keep D93's rule until they adopt the runner.
  - The heartbeat helper to copy is `run_step` in `~/dev/skills/test-sh/references/verbose-test.sh`. Scripts are
    converted when next touched; forks and do-not-touch repos are left alone.
- **Back up before anything destructive**, and log what happened.
- **Prefer conventions that fail loudly.** A broken script fails today; a wrong architecture doc
  fails silently, years later.

### Self-contained projects

- Prefer the stdlib or one small library over a framework or SDK for a script or small tool.
- Prefer a dependency already used elsewhere in the workspace over a second that does the same job.
- Vendoring small single files (KBs to low MBs) to avoid a runtime network dependency is fine;
  vendoring SDKs, browser binaries, model weights or datasets "just in case" is not.
- Fetch large things on demand from the project's init step into a gitignored cache directory.
- **Never download or commit multi-hundred-MB or GB-scale files** (weights, datasets, video,
  database dumps, container images) without stating size and source and getting confirmation.
- Retiring a project: save the idea in a keepsake note before deleting the code.

### Per-project `CLAUDE.md` shape

When a project warrants one ([when](ai-instructions.md#per-project-files-are-lazy)):

- **Overview** — what the project is, one paragraph.
- **Commands** — exact install, run, test, lint, build commands. Not prose.
- **Architecture** — only what a newcomer would otherwise read the whole tree to learn.
- **Gotchas** — sharp edges not discoverable from the code.

## Dependencies

- **Pin exactly — no `^`, no `~`.** A range makes behaviour depend on install day; a pin keeps a
  project untouched for two years installable. This covers `package.json` (not
  `peerDependencies`, which declare compatibility), `requirements*.txt` and `pyproject.toml`
  (`==`; poetry's `python` constraint and `[build-system]` are exempt). There are no published
  libraries here; if one appears, its range-pinned metadata is a decision entry, not a quiet
  exception.
- **Record proven combinations** in a dependency matrix, each with the date verified and the reason
  for any unusual pin. An undated matrix is a wish list; if it has drifted, say so at its top.
- **One package manager per project.** `npm` by default; `pnpm` or `yarn` only if already in use.
- **No unneeded dependencies.** Unused, misplaced, natively replaceable and trivial packages are
  vetted for and removed on approval ([supply chain §1a](supply-chain.md#1a-keeping-dependencies-needed), D94).
- **Scaffolding from a template:** copy it, run `./init.sh` successfully, and only then change versions.
- **Pinning freezes vulnerabilities too.** Dependabot alerts come from the
  [GitHub baseline](security-and-privacy.md#10-github-baseline-settings); upgrade deliberately in response.

## Media and large binaries

Video, audio, model weights and multi-hundred-MB datasets are **never committed, even to a private
repo.** GitHub rejects files over 100 MB, the gate blocks any file over 50 MB, any video, audio or
weights file at any size, and any image over 5 MB (`MEDIA_EXT_ERE` and `IMAGE_MAX_BYTES` in
`security/patterns.sh`). History never shrinks.

1. `.gitignore` the extensions.
2. Keep `<project>/assets/README.md` listing each asset's name, size, sha256, and where the
   canonical copy lives.
3. Serve media from a host built for it (object storage, a CDN, an unlisted video host), not the repo.

Git LFS is a fallback, not the default: it moves the bytes, not the cost. Gitignored media is **not
backed up by git** — give it an explicit backup ([backups](backups.md)).

## Lint and format conventions

| Stack | Lint | Format | Types | Tests |
|---|---|---|---|---|
| Python | `ruff check` | `black` (+ `ruff --fix`) | `mypy` | `pytest` |
| TypeScript / JS | ESLint | Prettier | `tsc --noEmit` | Vitest or Jest |

- Wire each through `./run.sh lint | format | type-check | test`; CI runs the same commands.
- Pin formatter versions in the manifest; a new major can reformat files the local version accepts.
- Strict types where the language allows, including Python annotations.

## Changelog

Every repo whose behaviour someone can notice keeps a `CHANGELOG.md` in
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) shape. A repo that has none gets one, with an
`[Unreleased]` heading, the first time a session changes it. A behaviour-relevant change — a
command, flag, output, schedule, check or default that a user or a scheduled job can see — gets
one line under `[Unreleased]` in the same session, under `Added`, `Changed`, `Fixed` or
`Removed`, naming the decision entry when there is one. Skipped: formatting, typos, pure
refactors, and `projects/scratch/`, forks, upstream clones and do-not-touch repos. A release
moves the block under a version and date.

Checked at three points, all reading `security/lib/logs.sh` so they agree on what counts: in a
repo that has a `CHANGELOG.md`, the commit gate blocks a behaviour-relevant change staged without
a change to it (`no-changelog-entry`) or a changelog with no `[Unreleased]` heading
(`changelog-no-unreleased`),
and warns when a line cites a decision number with no entry (`decision-ref-missing`); the Claude
Code Stop hook (`claude/hooks/stop-log-check.sh`) refuses to end a turn, once per set of changed
files, until the entry exists — or the file, where there is none — or the assistant has said why
none is owed; `dotaudit` reports repos with code and no changelog (`no-changelog`). A missing
changelog is existing debt, so the gate does not block on it: the gate blocks what a commit
introduces. Doc-only paths (`*.md`, `docs/`, `LICENSE`,
tests, `.gitignore`) never owe an entry: `CHANGELOG_EXEMPT_ERE` in `security/patterns.sh`. Not
checked in CI: a squash or a web edit arrives there without its session. `whatsup` shows the
`[Unreleased]` block and what the current session changed without one.

## Enforcement

A rule is in force when it has a row here. Each row names where the rule is written and what checks
it, so "is this enforced?" has one answer. `scripts/test-docs.py` fails when a check id the policy
module (`scripts/audit/20-policy.sh`) can emit is missing from this table, or when the workspace
`CLAUDE.md` stops pointing here.

- **Gate** (`security/gate.sh`) blocks what a commit or push *introduces*. An old repo's existing
  debt never blocks an unrelated commit.
- **CI** (`security-reusable.yml`) runs the same gate (`gate.sh ci`) on GitHub over every push and
  PR, so commits that skipped this machine's hooks are held to the same rules.
- **dotaudit** (`scripts/audit/`, weekly) reports what is *already there*, across every repo.
- **Standards** bind repos owned by `pieteradejong` (or with no GitHub remote yet). Forks and clones
  of someone else's code get the secret and privacy rules only.

Every path by which content reaches GitHub, and what stands in each one:

```mermaid
flowchart LR
    subgraph src["Where a change comes from"]
        A["Assistant on this Mac"]
        H["You on this Mac"]
        X["Another machine · web editor · bot<br/><small>or a commit made with -n</small>"]
    end

    subgraph mac["This Mac"]
        GB["guard-git-bypass.sh<br/><small>no -n, no hook config,<br/>no SECURITY_GATE_*</small>"]
        GW["guard-github-write.sh<br/><small>no content via the GitHub API</small>"]
        PC["gate.sh pre-commit<br/><small>secrets · files · personal data<br/>standards: what the commit adds</small>"]
        PP["gate.sh pre-push<br/><small>same, over pushed commits<br/>+ security CI · LICENSE if public<br/>personal data blocks, private too</small>"]
    end

    subgraph gh["GitHub"]
        PPR["Push protection<br/><small>public repos</small>"]
        R[("Repository")]
        CI["security-reusable.yml<br/><small>gitleaks · full history<br/>gate.sh ci · this push or PR</small>"]
    end

    AU["dotaudit, weekly<br/><small>existing debt in every repo:<br/>FAIL / WARN / INFO</small>"]

    A --> GB --> PC
    A -. "gh api, MCP writes" .-> GW
    GW -. "denied" .-> A
    H --> PC --> PP --> PPR --> R
    X --> R
    R --> CI
    CI -. "red check" .-> R
    AU -. "reads every local clone" .-> mac
```

The solid path is the one prevented. The dashed CI hop only detects, because GitHub can't require
the check before merge on this plan (findings EN-3). dotaudit reports what was there before any of
this existed.

| Rule | Written in | Gate (commit / push) | CI | dotaudit check id |
|---|---|---|---|---|
| No secrets | [security §2](security-and-privacy.md#2-the-commitpush-gate) | `gitleaks` block / block | gitleaks full history + gate | `gitleaks-disk`, `gitleaks-history`, `secret-assignment`, `history-*` |
| No `.env`, key or credential files | [security §2](security-and-privacy.md#2-the-commitpush-gate) | block / block | gate | `env-file`, `private-key`, `ssh-key`, … (rule names in `patterns.sh`) |
| No personal data on GitHub, private repos included | [security §2](security-and-privacy.md#2-the-commitpush-gate) | warn (block if public) / **block** | gate | `home-path`, `email`, `ssh-config` |
| Committer identity is the noreply address | [security §6](security-and-privacy.md#6-committer-identity) | warn / **block** | gate | `committer-email` |
| No file over 50 MB | [media](#media-and-large-binaries) | block / block | gate | `large-files` |
| No media or weights, no image over 5 MB | [media](#media-and-large-binaries) | `media-file` block / block | gate | `tracked-media` |
| No personal data sets in git, private repos included | [security §1](security-and-privacy.md#1-principles-and-data-tiers) | `personal-originals`, `personal-data-store` block / block | gate | `tracked-data` |
| Exact version pins | [dependencies](#dependencies) | `unpinned-dependency` block / block | gate | `unpinned-deps`, `unpinned-deps-skipped` |
| One package manager per project | [dependencies](#dependencies) | `multiple-lockfiles` block / block | gate | `multiple-lockfiles` |
| Actions pinned by commit SHA | [tier B5](#tier-b--additionally-any-repo-pushed-within-12-months) | `unpinned-action` block / block | gate | `unpinned-action` |
| Workflows pass actionlint | [design-decisions D79](../design-decisions.md) | `workflow-lint` block (new errors only; `actionlint-missing` warn) / same | — (no actionlint on the runner: warn) | `workflow-lint` (WARN) |
| Security CI in every repo | [security §9](security-and-privacy.md#9-secret-scanning-in-ci--the-standard-for-every-repo) | — / `no-security-ci` block | — | `no-security-ci` |
| Public ⇒ LICENSE naming the canonical holder | [licensing](#licensing) | — / `no-license`, `license-holder` block | gate | `no-license`, `license-malformed`, `copyright-drift`, `license-mismatch` |
| `.gitignore` baseline | [baseline](#gitignore-baseline) | — | — | `no-gitignore`, `gitignore-env`, `gitignore-env-uncommitted`, `gitignore-gaps` |
| Behaviour change ⇒ `CHANGELOG.md` line under `[Unreleased]` | [changelog](#changelog) | `no-changelog-entry`, `changelog-no-unreleased` block, `decision-ref-missing` warn / — ; the assistant: `stop-log-check.sh` | — (local only: CI cannot see the session) | `no-changelog` |
| Decision entries carry `Verified:` | [ai-instructions § Decisions](ai-instructions.md#decisions-need-verification) | `decision-unverified` block / — ; the assistant: `stop-log-check.sh` | — | `decisions-unverified` |
| Open work ⇒ a `TODO.md` item, never only the closing summary | [ai-instructions § Open items](ai-instructions.md#open-items-live-in-todomd) | — / — ; the assistant: `prompt-followup.sh` on every prompt, `stop-log-check.sh` at turn end | — | — |
| Work committed and pushed before a turn ends | `~/.claude/CLAUDE.md` § Commit and push; D107, D110 | — / — ; the assistant: `stop-git-check.sh` at turn end | — | — |
| Logs hold no duplicate entries | [ai-instructions § Redundancy](ai-instructions.md#logs-are-checked-for-redundancy) | — / — ; the assistant: `stop-log-check.sh` runs `doc-dupes` on the logs touched | — | `docs-redundant` |
| `init.sh` and `test.sh` in every repo with code, `run.sh` where runnable | [scripts](#scripts-initsh-testsh-and-runsh); D108 | — / `no-test-sh` block (`test.sh` only) | gate | `no-project-scripts` (WARN without `test.sh`) |
| `test.sh` actually tests, and has the standard shape | [scripts](#scripts-initsh-testsh-and-runsh); D87, D108 | — / `test-sh-shallow` block | gate | `test-sh-shallow` (WARN), `test-sh-shape`, `no-tests` |
| CI runs `test.sh` on every push; red CI is not done | [scripts](#scripts-initsh-testsh-and-runsh); D108 | — / `no-tests-ci` block; the assistant: watches the run after each push | gate; the tests job itself | `no-tests-ci`; `ci-status.py` FAIL on a red tests workflow |
| No unneeded dependencies | [supply chain §1a](supply-chain.md#1a-keeping-dependencies-needed); D94 | — | `test.sh` `unused-deps` step | `unused-deps`, `unused-deps-skipped` |
| No known-vulnerable dependencies | [supply chain](supply-chain.md#4-vulnerability-response); D87 | — | Dependabot alerts | `vulnerable-deps`, `deps-skipped` |
| A deployable repo rebuilds from a fresh clone: lockfile, runtime pin, `.env.example` | [dependencies](#dependencies); [deploy pipeline](../deploy-pipeline.md); D87 | — | — | `lockfile-missing`, `runtime-unpinned`, `env-example-missing`, `env-example-drift`, `docker-expected`, `vercel-no-tests-job` |
| A large gitignored data folder has a backup decision | `~/dev/CLAUDE.md` hard rule; D87 | — | — | `data-no-backup-decision` |
| `private/` never in public dotfiles | [security §2](security-and-privacy.md#2-the-commitpush-gate) | block / block | `private-guard` job | — |
| Never bypass the gate | [security §3](security-and-privacy.md#3-bypass-procedure) | the assistant: `guard-git-bypass.sh`; people: the bypass log | gate (no bypass) | `gate-bypassed`, `gate-disabled`, `gate-not-registered` |
| Content reaches GitHub only through git | [security §14](security-and-privacy.md#14-assistant-guardrails) | the assistant: `guard-github-write.sh` | — | — |
| GitHub push protection and secret scanning on | [security §10](security-and-privacy.md#10-github-baseline-settings) | — | — | `github-security-sweep.sh --check` |
| Audit output never inside a git repo | [security §13](security-and-privacy.md#13-audit-tool-design-rules) | assistant only | — | — |
| Confirm before outward-facing actions | [AI and external services](ai-and-external-services.md) | assistant only | — | — |
| Never relicense or reshape a fork | [licensing](#licensing) | standards skip forks | — | forks skipped |
| Web UI vetted for mobile before it ships (before a deploy, after a layout change) | `~/dev/CLAUDE.md` hard rule; `claude/skills/mobile-vetting` (D75, D110) | assistant only (the skill's audit, exit 0) | — | — |
| README, description, archive, default branch, deploy target (A1, A2, A5, B4, B6) | [tiers](#github-standard--tiers) | — | — | not checked: `private/registers/github-baseline.md` by hand |

---

## Appendix — shell pitfalls that shipped

Each one produced a wrong result silently.

| Pitfall | Fix |
|---|---|
| `set -e` is suppressed inside a function called in `&&`, `\|\|` or a condition | Check important commands explicitly; `return 0` where a last command may fail |
| `((count++))` returns non-zero when the old value is 0 — exits under `set -e` | `count=$((count + 1))` |
| `git diff --quiet` exits 1 when there *are* changes | Use it only as a condition: `if ! git diff --quiet; then` |
| `grep -c` prints `0` **and** exits 1, so `\|\| echo 0` yields two lines | `n=$(grep -c … \|\| true)` |
| Argument parsing after work has started | Parse `$@` first in `main()` |
| `done < <(cmd)` per item across hundreds of repos leaks processes until forks fail — later commands return empty | Build the list once into a temp file; read with plain redirects |
| A per-item subprocess (`git ls-files --error-unmatch` per path) | One set operation: `comm -23` on two sorted lists |
| A pipe into a `while` loop runs it in a subshell; counters are lost | `done < <(…)` or a temp file |
| A module-level global overwritten when every module is sourced before any runs | `local` inside the function |
| `find -maxdepth` too shallow — the report looks complete | Treat depth as a correctness bound; verify the count independently |
| Scanner writes to a path it refuses (`--report-path /dev/stdout`) → no output looks clean | Assert a known-bad fixture is detected and stderr is empty |
| Hardcoded `/Users/<name>/…` | `"$HOME"` or `$(dirname "${BASH_SOURCE[0]}")` |
| macOS `/bin/bash` is 3.2: no associative arrays, `mapfile`, `${var,,}`; BSD tools lack `xargs -r`, `grep -P`, `sed -r`, `find -printf` | Write to 3.2; test on macOS and Linux |
| An edit made to the repo copy in a copy-based sync, plus a doc saying it's done — next sync reverts the edit, not the doc | Edit the live source; verify the change, not the note about it |
| A zero count ("no findings") from a sweep | Confirm against an independent count before believing it |
