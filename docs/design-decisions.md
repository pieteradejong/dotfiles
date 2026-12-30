# Security & privacy design decisions

Why the commit/push gate, the weekly audit and the public/private split are
built the way they are. Each entry: the problem, the decision, what was rejected,
and what it costs. Dated entries are appended, never rewritten — a later decision
supersedes an earlier one by number.

The rules themselves live in [`policy/security-and-privacy.md`](policy/security-and-privacy.md).
Decisions that name a specific repo or exposure are recorded in the private
companion repo (`private/DECISIONS.md`), not here.

---

## D1 — Enforce at commit and push time, not only by audit · 2026-09-14

**Problem.** Every protection that existed was after the fact: a read-only audit run
by hand, and CI in one repo. Nothing on the machine stood between `git add -A` and a
public remote — including the dotfiles backup command, which commits and pushes
automatically.

**Decision.** A gate runs on every commit and every push in every repo on this
machine, and blocks. Audits remain, as the second line.

**Rejected.** Audit-only (finds leaks after they are public, when "delete it" no longer
works). Per-repo hooks (11 of ~120 repos had any; a new repo starts with none).

**Cost.** Every commit pays a scan (measured: ~0.2 s typical, 200 files well under 5 s).

## D2 — Install as git config-based hooks, not `core.hooksPath` · 2026-09-14

**Problem.** A global `core.hooksPath` replaces each repo's own hook directory. Tested
against this workspace it would have silently disabled the hand-written hooks in four
repos, never run at all in seven repos that set their own `core.hooksPath` (a local
setting wins), and made `pre-commit install` refuse to work.

**Decision.** Register two `[hook "<name>"]` entries in `~/.gitconfig` (git 2.54+).
Verified on throwaway repos before building: the config hook runs first, the repo's own
hook (`.git/hooks` or its `core.hooksPath`) still runs after it, both receive pre-push's
stdin, `~` expands, a failing config hook blocks, and `--no-verify` skips both.

**Rejected.** Global `core.hooksPath` with a dispatcher that chains to each repo's hooks
(fragile; still loses to a repo-local `core.hooksPath`). `init.templateDir` (only affects
new clones, and writes into each repo).

**Cost.** Apple's `/usr/bin/git` (2.50) ignores config hooks. Mitigated: Homebrew git first
on PATH (checked by `gate.sh status`), editors pinned to it via `git.path`, the assistant
guard denies `/usr/bin/git`, and GitHub push protection catches secrets server-side.

## D3 — One gate script, referenced in place · 2026-09-14

**Decision.** `~/.gitconfig` points at `~/dev/dotfiles/security/gate.sh` directly; nothing
is copied into repos or into `~`. An update to the gate applies to every repo at once. If
the script is missing, git fails the hook and the commit is blocked — fail closed, and
`gate.sh status` says why.

**Rejected.** Copy-on-restore like the rest of dotfiles (a stale copy would keep enforcing
old rules without any sign).

## D4 — Secrets always block; personal data blocks only on the way to public · 2026-09-14

**Problem.** Home paths, emails and phone numbers are routine in private repos and personal
tooling; blocking them everywhere trains the habit of bypassing. The same values in a
public repo are published permanently.

**Decision.**

| Rule | commit | push → private | push → public / unknown |
|---|---|---|---|
| secret (gitleaks), key/credential files, file > 50 MB, `private/` in dotfiles, scanner missing | block | block | block |
| home paths, real emails, phone numbers, exact private values, non-noreply author | warn | warn | block |

Warnings at commit time mean the problem is seen early, while it is cheap to fix.

**Rejected.** Warn-only (relies on attention at the worst moment). Block-everything (false
positives on private personal-data repos; bypass fatigue).

## D5 — Unknown visibility is treated as public · 2026-09-14

**Decision.** Remote visibility comes from `gh repo view`. Offline, unauthenticated,
non-GitHub, or any error ⇒ PUBLIC. Answers are cached asymmetrically: public for 24 h,
private for 1 h, so a repo flipped to public is noticed within the hour.

**Cost.** A push while offline to a private repo that carries personal data needs the
logged bypass.

## D6 — gitleaks as the scanner, with one shared rule set · 2026-09-14

**Decision.** gitleaks' default rules (hundreds of providers) are the secret scanner; the
gate, the audit and CI all pass `security/gitleaks.toml` explicitly, so a repo's own
`.gitleaks.toml` cannot allowlist its way past the gate. File-name and personal-data rules
live once in `security/patterns.sh`, sourced by both the gate and dotaudit — they cannot
drift apart.

**Rejected.** The hand-maintained regex list dotaudit started with (7 providers; kept only
as its fallback). trufflehog / detect-secrets (not installed; no clear gain for this use).

**Cost.** Inline `gitleaks:allow` comments are still honored — an escape hatch visible in
review, standard across tools.

**Amended the same day, after the template rollout exposed two gaps.** (1) gitleaks' default
config allowlists dependency lockfiles by path, so `gitleaks git` never reads them; the gate
now pipes added lockfile lines through `gitleaks stdin`, which has no path to allowlist. The
same lockfiles are exempt from the personal-data rules, because they embed third-party
maintainers' addresses nobody here can change. (2) File-name rules had inherited the broad
"path contains test/fixture/mock/spec" exemption meant for personal data, which let
`.env.test` through; they now exempt only `.example` / `.template` / `.sample` suffixes. A
sweep of every local repo found no tracked file that had slipped through.

## D7 — The bypass is explicit, reasoned and logged · 2026-09-14

**Decision.** `SECURITY_GATE_BYPASS="<reason of 10+ characters>"` downgrades blocks to
warnings for one command and appends time, repo, event, rules and reason — never the
matched values — to `~/.local/state/security-gate/bypass.log` (mode 600, outside every
repo). The weekly audit lists every bypass. A `security-gate:allow` marker on a line
silences personal-data rules for that line only, never secret rules.

**Rejected.** `--no-verify` as the escape (silent and unrecorded; it still works, but it is
not sanctioned and the assistant is denied it). An allowlist file per repo (drifts,
invisible in review).

## D8 — Findings never contain the matched value · 2026-09-14

**Decision.** Gate output, audit reports and logs name the rule and the file. The value
itself is never printed — output gets pasted into chats, terminals get screen-shared,
reports get committed by accident. Tests assert this with runtime-generated secrets.

## D9 — Public doctrine, private registers, one place on disk · 2026-09-14

**Problem.** The policy was spread over ~40 files with the same rules repeated up to seven
times, and the "generic in public, specific in private" split had already leaked:
uncommitted edits in the public repo named a client organisation, and an untracked report
quoting real values sat one `git add -A` away from publication.

**Decision.** `dotfiles` (public) holds all generic rules, code and tests. `dotfiles/private/`
is the private companion repo cloned in place: registers of findings, do-not-touch list,
per-repo state, dated reports, decisions that name real repos, the audit skip list and the
exact personal values the gate looks for. Four independent layers keep `private/` out of
the public repo: `.gitignore` (`/private/`), the gate at commit, the gate at push, and a
CI job that fails if `private/` or any gitlink is tracked or ever appeared in history.

**Rejected.** Making dotfiles private (does not retract what was already public; loses the
public reference). A git submodule (the submodule URL and pointer would themselves be
published). Deleting the registers (loses the audit trail).

## D10 — Exact personal values exist only in the private repo · 2026-09-14

**Decision.** Public patterns describe shapes (`/Users/<name>/`, an email, a phone number).
The literal values the gate must never let out — the personal email, real hostnames and
account names — live in `private/security/personal-patterns.conf`, loaded when present.
A public file that contains the value it guards against has already published it.

## D11 — Fix forward; no history rewrites · 2026-09-14

**Problem.** Some values are already in public git history (committer email across many
repos; an SSH target in dotfiles).

**Decision.** Stop the accrual (noreply identity, gate, redaction on backup), rotate or
harden what leaked, and leave history alone.

**Rejected.** `git filter-repo` + force-push: published history has already been cloned,
forked, cached and indexed, so a rewrite does not retract it — it only breaks every clone
and every link to a commit, and gives a false sense of closure.

## D12 — The free stack instead of paid GitHub Secret Protection · 2026-09-14

**Problem.** GitHub secret scanning and push protection are free for public repos but, for
private repos, require the paid Secret Protection add-on, sold only to organizations on a
paid plan.

**Decision.** Private repos are covered by the local gate (every commit and push), gitleaks
in CI, and the weekly audit's full-history scan.

**Residual risk, accepted.** A private-repo push made with `--no-verify` reaches GitHub
unscanned; CI flags it on that push and the weekly audit within seven days. Revisit if
private repos gain other committers.

## D13 — GitHub settings are swept, not committed · 2026-09-14

**Decision.** `scripts/github-security-sweep.sh` enables secret scanning + push protection
(public) and Dependabot vulnerability alerts (all) on every owned, non-fork, non-archived
repo — through the settings API only. Dry run by default; `--apply` changes; `--check` is
what the weekly audit runs. Repos on the private skip list are never queried. Dependabot
*update PRs* stay off: they would be commits.

**Rejected.** A bulk commit of CI files to ~120 repos in one sweep (large blast radius,
touches repos with uncommitted work). CI is added per repo instead — see D14.

## D14 — gitleaks in CI is the standard for every repo · 2026-09-14

**Decision.** Every repo's CI calls the reusable workflow
`pieteradejong/dotfiles/.github/workflows/gitleaks-reusable.yml`: full history, the shared
rule set, gitleaks downloaded from the official release and verified against a pinned
SHA-256, redacted logs, `contents: read` only. It is added when a repo is created (templates
ship it) or next touched, never to do-not-touch repos, forks or upstream clones.

**Why a reusable workflow.** One place to bump the version or rules; three lines in each repo.

**Why not the marketplace action.** Running the verified binary directly keeps the config
explicit and avoids a third-party action's runtime behaviour.

## D15 — A weekly local audit, reports outside git · 2026-09-14

**Decision.** `scripts/security-audit.sh` runs from launchd every Sunday at 10:00 (once on
wake if the Mac slept through it): gate intact, dotaudit over every local repo (full
history in the first week of each month), GitHub settings drift, GitHub repos with no local
clone (mirrored into `~/.cache/security-audit/` and scanned), bypasses, credential-shaped
files outside version control, and the account's SSH keys. One report in
`~/dev/audit-reports/` (never inside a git repo, mode 600), a notification with counts only,
exit 1 on any FAIL.

**Rejected.** A cloud or GitHub Actions schedule (the report names exposures; it must stay
on this machine). Scanning only cloned repos (tens of public repos had never been checked).

## D16 — The assistant cannot switch the gate off · 2026-09-14

**Decision.** A Claude Code `PreToolUse` hook (`claude/hooks/guard-git-bypass.sh`) denies
commands that skip or reconfigure the gate: `--no-verify` (and its abbreviations),
`git commit -n`, `core.hooksPath`, `hook.*` settings, `GIT_CONFIG_*` overrides,
`SECURITY_GATE_*`, `HOME=… git`, `/usr/bin/git`. Quoted text is ignored so a commit message
that mentions a flag is not mistaken for one.

**Scope, stated plainly.** A guardrail against an assistant taking a shortcut — not a
sandbox. A person at the terminal can still do any of these deliberately.

## D17 — One test entry point, secrets generated at runtime · 2026-09-14

**Decision.** `./test.sh` runs shellcheck, the gate suite, the tools suite (guard hook,
sweep, weekly audit, dotaudit gate module) and the dotaudit suite; CI runs exactly that on
macOS so bash 3.2, BSD userland and git 2.54+ are what is tested. Fixture secrets are
generated from `/dev/urandom` at runtime, so the repo contains nothing secret-shaped for its
own scanners to trip on, and every suite asserts that no generated value ever appears in
output.

## D18 — `bin/` on PATH, run in place; `scripts/` stays off PATH · 2026-09-22

**Decision.** Commands meant to be typed live in `bin/`, which is the single `PATH` entry
(`shell/.zshrc`). Tooling for this repo — `sync-dotfiles.sh`, `dev-audit.sh`, the `test-*.sh`
suites — stays in `scripts/`, which is deliberately not on `PATH`. `bin/` files are executed
straight out of the repo with no live copy in `~`, joining `scripts/mac-maintenance.sh` as an
exception to this repo's copy-based model.

**Why.** The predecessor was `~/dev/projects/scripts/`: on `PATH`, not a git repo, nothing in
it versioned anywhere. A copy of `weekly-disk-cleanup.sh` had been taken into `scripts/` as a
"backup" and had already drifted from the live one that launchd actually ran — the repo copy
was 92 lines to the live script's 191. A copy that is never executed is a copy nobody notices
is wrong. Running in place removes the second copy entirely, so drift has nowhere to live.

**Why not `scripts/` on PATH instead.** It would turn `sync-dotfiles.sh`, `dev-audit.sh` and
five test suites into global commands, and make `test-bin.sh` shadowable by anything earlier
in `PATH`. The two directories answer different questions — "what can I type?" versus "what
maintains this repo?" — and only the first belongs on `PATH`.

**Rejected.** Keeping `llm` in a private repo because its reference doc lived there. This
repo is the public account of the dev workflow, and `llm` — loopback-only, refusing to read
any `*_API_KEY` — is part of that account. The doc was rewritten self-contained as
[docs/llm.md](llm.md); only machine-specific daemon lockdown detail stays private.

**Verified.** `./test.sh` — all seven suites pass, including the new `zsh-syntax` and `bin`
suites. `env -i … zsh -i -l -c 'whence -p llm'` resolves to `bin/llm` in a clean login shell.
`launchctl list` shows the agent loaded against the new path.

## D19 — Personal data blocks the commit once a repo is public · 2026-09-22

**Decision.** `cmd_pre_commit` resolves `origin`'s visibility and sets `STRICT_PERSONAL=1` on
a definite `PUBLIC`, so a home path, email or phone number is a BLOCK at commit time in a repo
that is already public, not only at push.

**Why.** Previously `STRICT_PERSONAL` was set only in `cmd_pre_push` and `cmd_scan_tree`, so
personal data committed cleanly to a public repo and was caught at push — after it was in
history, where removing it means a rewrite that [D11](#d11--fix-forward-no-history-rewrites--2026-09-14)
says not to do. Blocking one commit is cheaper than every option available afterwards.

**The one inversion of fail-closed, stated so it is not mistaken for an oversight.** UNKNOWN
visibility does **not** count as public here. UNKNOWN is the ordinary answer offline,
unauthenticated, or on a non-GitHub remote, and treating it as public would block every commit
made on a plane. The push is the real boundary and keeps failing closed; commit-time strictness
is an early warning, not the enforcement. `scan-tree` remains unconditionally strict and is the
check to run before a first commit.

**Cost.** One `gh repo view` per repo per day at most: `remote_visibility()` already caches
PUBLIC for 24h and PRIVATE for 1h behind a 10s timeout, and degrades to UNKNOWN rather than
hanging.

**Verified.** `./test.sh gate` — 119 pass, including the four new cases (PUBLIC blocks,
PRIVATE warns, UNKNOWN warns, no-origin warns), that the matched value is still never printed
([D8](#d8--findings-never-contain-the-matched-value--2026-09-14)), and that a second commit in the same
repo uses the cache rather than a second `gh` call.

## D20 — Sanitize with a `$HOME` marker, not `~` · 2026-09-22

**Decision.** Files that must carry absolute paths to work — the LaunchAgent plist, iTerm2's
prefs, VS Code and Cursor settings — are stored with a literal `$HOME` marker and expanded back by
`sync restore`. `~/.zshrc` and `~/.ssh/config` are **not** filtered: both accept `$HOME` and `~`
natively, so those were fixed at the source instead.

**Why not `~`, the obvious choice.** It was the first implementation and it was wrong. iTerm2's
prefs already contain a genuine `~/Library/Application Support/iTerm2/Scripts`, and a `~` marker
cannot distinguish a tilde the sanitizer produced from one that was always there — so the restore
expanded a real value and the round-trip stopped being lossless. `$HOME` appears in none of these
files, which makes the mapping one-to-one and leaves any pre-existing `~` untouched. The
round-trip test is what caught it; the assertion that a pre-existing `~` survives is now permanent.

**Two match forms.** A home path is not always a prefix. iTerm2's "Working Directory" is the bare
`/Users/<name>` with nothing after it, which a trailing-slash-only rule misses — it is exactly how
that value survived the first pass.

**iTerm2's prefs are converted to XML on the way in.** Stored binary they were both unreadable in
a diff and invisible to text scanners: the weekly audit's home-path check reported "4 tracked
file(s)" because it could not see inside the fifth. Converting makes it diffable and scannable.

**The rule that makes it stick.** `test-security-tools.sh` asserts that **no tracked file in this
repo contains this machine's real home path** — fixtures using `/Users/alice` and `/Users/someone`
stay allowed. A per-file check would have been re-passed while a newly backed-up file reintroduced
the value; only a tree-wide assertion closes that.

**Verified.** `./test.sh tools` — all sanitizer assertions pass, and each was mutation-tested:
reverting the marker to `~` fails four of them, and reintroducing a real home path into a tracked
file fails the tree-wide guard. All four sanitized files round-trip byte-identical to their live
counterparts, and stay valid under `plutil -lint` / `json.tool`.

## D21 — `scripts/` is small single-purpose tools in any language, composed · 2026-09-24

**Decision.** Every file in `scripts/` does one job and follows one contract whatever its
language: a header that is also its `--help`, exit codes `0`/`1`/`2`, results on stdout and
diagnostics on stderr, output files named by the caller (with the written path printed), a
read-only default with an explicit flag to mutate, `$SCRIPT_DIR`-relative paths with env
overrides, no personal values, and a test plus a lint step in `test.sh`. A new need is met by a
new script or by a composer that calls existing ones, not by another subcommand. Bash is the
default for glue; Python 3 (stdlib only) for anything that parses or transforms data. The contract
and the current inventory live in [`scripts/README.md`](../scripts/README.md).

**Why.** The scripts that already work this way — `dev-audit.sh` and its `audit/` modules,
`github-security-sweep.sh`, `containers-doctor.sh` — are the ones with hermetic tests, and
`security-audit.sh` could be built as a composer over them. The ones that don't —
`sync-dotfiles.sh` (five subcommands, one of which commits and pushes this public repo),
`mac-maintenance.sh` (reports and mutates in one run), `dothelp.sh` (a hand-kept copy of the
docs) — are the untested and drifting ones.

**Rejected.**
- *One big `dot` CLI with subcommands.* That is the shape of `sync-dotfiles.sh`, and it's
  the script that is hardest to test and easiest to misuse (`dotbackup` runs `push`).
- *Bash only.* It keeps one linter, but pushes data handling into `awk`/`sed` pipelines that a
  short Python script would state plainly. The cost is one more lint step in `test.sh` when the
  first non-bash script lands.

**Cost.** The existing non-conforming scripts must be split or retrofitted. The gaps are listed
in order in `scripts/README.md` § Audit; none is done yet.

**Verified: PARTIAL.** The contract is written down; existing scripts do not all meet it yet.
Evidence for the audit, 2026-09-24:
`for f in scripts/*.sh scripts/*/*.sh; do head -n1 "$f"; done | sort | uniq -c` →
`7 #!/bin/bash`, `14 #!/usr/bin/env bash` (no non-bash script yet). Scripts missing from
`test.sh`'s shellcheck list: `dothelp.sh`, `mac-maintenance.sh`, `test-dev-audit.sh`,
`test-dotfiles-setup.sh`, `test/assertions.sh`. Recheck when the first README § Audit item is fixed.

## D22 — Policy covers what the code does, not only what gets committed · 2026-09-26

**Decision.** Four policy docs join `security-and-privacy.md`, each owning one question:
[secure development](policy/secure-development.md) (what the code must do),
[privacy by design](policy/privacy-by-design.md) (how running code treats personal data),
[supply chain](policy/supply-chain.md) (dependencies, CI, deployed surfaces) and
[AI and external services](policy/ai-and-external-services.md) (what assistants and connectors
may read and send). `security-and-privacy.md` keeps its scope, commits and publishing, and links
out to the four.

**Why.** Everything up to D21 guards the repo boundary: the gate, tiers, identity, leak response.
A deployed app with no row-level security, a workflow pinned to a movable tag, or an export of
other people's messages pasted into a hosted model all pass that boundary cleanly. The private
findings register already listed the gap (no SAST, deployed surfaces unreviewed, no data
classification).

**Rejected.**
- *Extend `security-and-privacy.md`.* It is already ~300 lines, and it is the doc read before every
  first commit and every push. Burying runtime and data-handling rules in it would make both
  halves harder to find.
- *One `SECURITY.md` per template.* Copies drift ([one source of truth](policy/ai-instructions.md#one-source-of-truth-for-assistant-config)).
  Templates link to the policy when next touched.

**Cost.** Rules without a check accumulate findings ([§13](policy/security-and-privacy.md#13-audit-tool-design-rules)).
Only link integrity is enforced so far: `scripts/test-docs.py` checks that every relative link
and anchor under `docs/` resolves, that every policy doc is linked from `security-and-privacy.md`
and listed in the workspace `CLAUDE.md`, and that the live workspace copy matches. SAST and
deployed-surface checks are still a rollout, not a check.

**Verified: PARTIAL.** The docs and their link check exist; `./test.sh docs` passes (output in
the commit that added this entry). The rules themselves are not yet enforced by any audit
module. Recheck when SAST is rolled out to the first repo.

## D23 — Actions pinned by SHA; auto-allow excludes secret-printing commands · 2026-09-26

**Decision.** Two rules that close off a convenient default:
1. Every third-party GitHub Action is pinned by full commit SHA with the version as a comment
   ([supply chain §3](policy/supply-chain.md#3-github-actions)). Tags are not accepted, even
   major-version tags from GitHub itself.
2. An assistant's auto-allow list holds only commands that can neither print a secret nor run
   arbitrary code ([AI and external services §5](policy/ai-and-external-services.md#5-permission-allowlists)).
   `env`, `printenv`, `echo`, `ps`, `cat:*`, `grep`, `find`, `git:*`, `git diff`, `npx:*`,
   `time` and interpreters are excluded.

**Why.** A tag is a mutable pointer: whoever controls the action's repo can move it to new code
after it was reviewed, and that code runs with the repo's token. Compromised actions have
exfiltrated secrets this way. An auto-allowed `printenv` or `cat .env` sends every token in the
shell to a hosted model with no prompt, which makes the "never print credential files" rule
depend on the assistant's judgement alone.

**Rejected.** *Tags for first-party `actions/*`.* That is safer than third-party tags, but it is
still mutable, and a single rule is easier to check than an exception list. *Keep the broad
allowlist for speed.* Prompts cost a click; a leaked token costs a rotation.

**Cost.** SHA pins need Dependabot's `github-actions` ecosystem or a manual bump to stay current.
The allowlist prompts more often.

**Verified: PARTIAL.** Rule 1 holds for this repo: `grep -hE '^\s*-?\s*uses:'
.github/workflows/*.yml | grep -vE '@[0-9a-f]{40}|uses: \./|#\s+uses' | wc -l` → `0`. The same
count over the five templates' CI → `16` tag-pinned uses, which is an open finding. Rule 2 holds
since 2026-09-26. The global and workspace allow lists were narrowed to the safe column, and
`test-security-tools.sh` now asserts it for the tracked `claude/settings.json`:
`./test.sh tools` → `✓ PASS: no auto-allowed command can print a secret or run arbitrary code`.
Adding `Bash(cat:*)` back makes it fail. The live `~/.claude/settings.json` is not covered by any
test (it is outside the repo). Recheck when rule 1 is fixed.

## D24 — Nothing reaches GitHub unchecked; the gate enforces the repo standards · 2026-09-26

**Decision.** Four rules that close off leniencies:
1. Personal data and non-noreply identities **block on every push to GitHub**, private repos
   included. The only exception is a private repo listed in the private
   `private/security/personal-data-repos.conf`. The list is central, so a repo cannot exempt
   itself.
2. The gate enforces the repo standards (exact pins, one package manager, SHA-pinned actions, no
   media, public ⇒ LICENSE with the canonical holder, security CI present) in repos owned by
   `pieteradejong`. It blocks only what a commit or push **introduces**; dotaudit FAILs the debt
   already there ([enforcement](policy/repo-standards.md#enforcement)).
3. The same gate runs on GitHub (`gate.sh ci` in `security-reusable.yml`) over every push and PR.
   Every own repo must call it. `gitleaks-reusable.yml` alone no longer counts.
4. The assistant may not write repository content through the GitHub API
   (`guard-github-write.sh`); content goes through git, so through the gate.

**Why.** "Private" on GitHub is a setting on a third party's server, one click from public, and
history never shrinks. GitHub secret scanning isn't available for private personal repos, so for
them the gate and CI are the only scanners. A rule that lives only in a doc is enforced when
somebody remembers; the audit mapped 10 such gaps (pins, lockfiles, actions, media by type, CI
presence, LICENSE at push time, drift between instruction copies). The local gate cannot see a
commit made on another machine, with `--no-verify`, or in the web editor. CI can.

**Rejected.** *Judge the whole repo at commit time.* Every old repo would then block its next
commit on debt the commit didn't add. The honest fix would be a cleanup commit before any work;
the dishonest one a bypass, and a gate that invites bypass is weaker. *Full-history gate on
scheduled CI runs.* dotfiles' own published history already holds home paths and an address, so
every scheduled run would fail forever; history debt is dotaudit's to report. *Pin the reusable
workflow by SHA in callers.* Every rule change would then need a commit in every repo; own
reusable workflows (`pieteradejong/*`) are exempt from the action-pin rule and called `@main` on
purpose. *Exact pins for `peerDependencies`.* They declare compatibility and install nothing, so
they are exempt.

**Cost.** First pushes of old repos will block until the repo has the security workflow and, if
public, a canonical LICENSE. Private-repo pushes carrying personal data now need the value
removed, or the line marked `security-gate:allow` for a genuine false positive. `pyproject.toml`
checks need Python 3.11+ (`tomllib`); without it the gate warns and does not check.

**Verified: PARTIAL.**
- `./test.sh` passes in the commit that adds this entry, with new gate, tools and dotaudit cases
  for every rule above.
- `security/gate.sh ci` over this repo's full history → `BLOCK home-path`, `BLOCK email`,
  `BLOCK author-email`. That is known and accepted history (D11, no rewrite). It is also why the gate
  judges only what an event brings.
- NOT YET: the workflow's first run on GitHub, the live `~/.claude/settings.json` hook
  registration, and the first strict dotaudit baseline.

## D25 — Assistant config review: a deny list, no stray instruction copies · 2026-10-01

**Problem.** A review of the Claude Code config found three gaps. Nothing but the hooks and the
assistant's judgement stood between a session and `~/.ssh`, `~/.aws` or a `.env` file, and the
allowlist only grows over time. `Bash(top:*)` was auto-allowed, but `top` never exits without a
TTY, so it hangs a session. And `~/AGENTS.md` was a stale hand-kept copy, not the symlink
[ai-instructions](policy/ai-instructions.md#agentsmd-is-a-symlink) requires. It loaded into every
session started under `~` and contradicted the global file: it said Docker Desktop (the machine
uses Colima), `~/scripts` (the PATH has `~/dev/dotfiles/bin`), and zsh-only scripts (D21 says
bash 3.2).

**Decision.**
1. `claude/settings.json` gets a `permissions.deny` list: `Read(~/.ssh/**)`, `Read(~/.aws/**)`,
   `Read(**/.env)`, `Read(**/.env.*)`, `Bash(git push --force:*)`, `Bash(git push -f:*)`,
   `Bash(rm -rf /:*)`. The same list goes into the live `~/.claude/settings.json`.
2. `Bash(top:*)` is removed from both allowlists and from the safe column of
   [AI and external services §5](policy/ai-and-external-services.md#5-permission-allowlists).
3. `~/AGENTS.md` is retired, moved to `~/.claude/backups/config-review-2026-10-01/home-AGENTS.md`
   and not deleted. No symlink replaces it: `~` is not a project, and a symlink to the global
   `CLAUDE.md` would load the same text twice.

**Rejected.** *Symlink `~/.claude/settings.json` and `CLAUDE.md` into dotfiles.* That would undo
the copies-not-symlinks decision of 2026-09-14
([ai-instructions](policy/ai-instructions.md#one-source-of-truth-for-assistant-config)): the live
settings are a superset holding machine-local hooks, and `test-docs.py` already catches drift.
*Strip the version tables from the global `CLAUDE.md`.* The same policy says that file is where
toolchain versions belong. *Auto-allow `git diff`, `git show` or `rg` to save prompts.* D23 says no.
*`cleanupPeriodDays` to cap the 407 MB of transcripts.* It deletes data automatically, and
transcripts are kept.

**Cost.** Reading a `.env` now always needs a manual step outside the assistant, even when the
file is harmless. A deny rule matches patterns, not intent, so it is a second layer, not a
replacement for §14 or the guard hooks.

**Verified: YES.** `./scripts/test-security-tools.sh` → `✓ PASS: deny list covers credential
reads and force pushes`. Removing an entry from the deny list makes it fail.
`python3 scripts/test-docs.py` → `8 passed, 0 failed`. The live settings still register every
tracked hook. The pre-change copies of both settings files are in the same backup folder.

## D26 — A global gitignore baseline for secrets and rebuildable output · 2026-10-05

**Problem.** `git/.gitignore_global` only covered editor and OS litter. Whether a repo kept `.env`
files, dependency trees and caches out of git depended entirely on its own `.gitignore`, which
does not exist until someone writes one. Between `git init` and that first `.gitignore`,
`git add -A` would take all of it. The machine's file backup now also selects files by what git
would keep, so a missing ignore costs twice: secrets reach the backup, and gigabytes of
`node_modules` and virtualenvs get uploaded every night.

**Decision.** The global ignore gets a baseline under every repo's own rules:
1. Secrets: `.env`, `.env.*`, re-including `.env.example`, `.env.sample` and `.env.template`.
2. Dependencies and virtualenvs: `node_modules/`, `.venv/`, `venv/`.
3. Caches and build output: `__pycache__/`, `*.pyc`, `.pytest_cache/`, `.mypy_cache/`,
   `.ruff_cache/`, `.next/`, `.terraform/`.

A repo can still re-include a path with `!pattern`. Files already tracked are unaffected.

**Rejected.** *A sweep adding these lines to every repo's `.gitignore`.* It would touch forks and
do-not-touch repos, which the sweep rules forbid, and it does not cover the next new repo.
*Broad build names (`dist/`, `build/`, `target/`).* Too many projects commit a `dist/` or have a
source folder called `build/`. Silently ignoring real source is worse than a noisy `git status`.
*Ignoring the backup's own selection files here.* The selection lives outside every repo, so
nothing needs ignoring.

**Cost.** A repo that really wants to commit a `.env.*` file needs a `!` line. A global ignore is
invisible from inside the repo: `git check-ignore -v <path>` names the global file when it is the
cause.

**Verified: YES.** Throwaway repo with `.env`, `.env.local`, `.env.example`, `node_modules/x/a`,
`venv/a`, `.venv/a`, `__pycache__/a.pyc`, `keep.py`: `git check-ignore -v` attributes each ignored
path to `~/.gitignore_global` (lines 16–28), and `git ls-files -o --exclude-standard` lists only
`.env.example` and `keep.py`.

## D27 — The weekly cleanup covers every cache that regenerates for free, and nothing else · 2026-10-06

**Problem.** With the disk at 96%, the weekly cleanup was reclaiming about 2G a week: npm, pip,
Docker when running, and old Trash. Several caches that regenerate at no cost were never touched,
and safe steps sat commented out in its `IDEAS` block. Under launchd, the pip step was a no-op: the
bare `PATH` found Xcode's pip 21 at `/usr/bin/pip3`, which does not purge pip's current cache layout.
Pieter wanted a script he can rerun now and then that removes only what has no bad effect.

**Decision.** The rule for a live step is that the only cost of deleting it is a later download or
rebuild that happens without anyone noticing. Added live: pip-tools cache, `uv cache prune`,
`brew cleanup -s --prune=all`, `pnpm store prune`, Xcode DerivedData, Electron/Squirrel updater
leftovers (`Caches/*.ShipIt`, `Caches/*-updater`) untouched for 3+ days, and
`maintenance-*.log` older than 30 days. 2026-10-09: Sparkle apps stage updates under
`Caches/<id>/org.sparkle-project.Sparkle/Installation/`; the same sweep and 3-day guard now cover
that path too (a 1.8G Codex zip from 2026-09-15 prompted it). Also:
1. A `--dry-run` flag. Every mutating command goes through one `act` helper, so the dry run is a
   single switch, not one per section, and it writes no log.
2. The script sets `PATH` itself (Homebrew first, then `~/.local/bin`).
3. A terminal run prints as well as logs. The log is trimmed before the run, so the trim cannot
   race the `tee` still writing.
4. *Fix:* the Trash sweep ages items by `-ctime`, not `-mtime`. `mv` into Trash keeps a file's
   mtime, so the old rule purged any old file the moment it was trashed (on 2026-10-08 it would
   have taken 25 items instead of 15, including media trashed two days earlier). `mv` sets ctime,
   so ctime measures time in Trash.

**Rejected.** *`brew autoremove`*: it removes a dependency you have started using directly.
*Updater folders of any age*: a fresh one can be an update staged for the next relaunch, hence the
3-day glob qualifier `(N/m+3)`. *HuggingFace models, Playwright browsers, Claude's `vm_bundles`,
old nvm versions, project `node_modules`/`.venv`*: all regenerable, but each costs a multi-GB
download or a broken run until it is fetched again. (Amended by D47: `node_modules` of a project
untouched 60+ days with a lockfile is now live.) *Caches of apps usually open (Spotify,
Chrome)*: deleting under a running app is not a no-effect operation. *Media, Downloads, iPhone
backups, the local Drive mirror*: personal data, decided by hand.

**Cost.** The static test can no longer say "the only `rm -rf` is in Trash". It needs an explicit
allowlist of target paths, which has to grow with each new step.

**Verified: PARTIAL.** 2026-10-08: `./scripts/test-bin.sh` → 89 passed, 0 failed (allowlist,
3-day updater guard, `-ctime` Trash rule, `--dry-run` on a fake HOME removes nothing and writes no
log). Mutation check: a copy with `rm -rf "$HOME"/*`, an unguarded `*.ShipIt` sweep,
`docker system prune -a` or `find … -name "*.mp4" -delete` appended fails the suite each time.
`weekly-disk-cleanup.sh --dry-run` on this Mac lists every step and changes nothing (log mtime
unchanged). 2026-10-09: Sparkle form added; `./test.sh bin` → 90 passed, 0 failed; `--dry-run`
lists the new form and changes nothing. 2026-10-13: the first scheduled real run
(launchd, Sun 2026-10-11 09:00, `~/.weekly-disk-cleanup.log`) ran every step without error and
reported `Reclaimed: 2561 MB`: npm 3.4G → 1.0G, pip 864M → 92K (1436 files; the PATH fix works,
where launchd's Xcode pip had removed 1 file a week), uv 28M → 288K. Brew had nothing to remove.
Trash was skipped as designed ("no Full Disk Access to ~/.Trash (launchd)"). NOT YET: a real
terminal run that exercises the Trash `-ctime` sweep on real items.

**Addendum 2026-11-08: the npx cache.** `npm cache clean` empties `~/.npm/_cacache` but never
`~/.npm/_npx`, where npx installs each package it runs. That folder had grown to 1.5G (disk
survey 2026-11-08). It is now live: `_npx/<hash>` entries untouched for 7+ days (`(N/m+7)`) are
removed, unless the entry's path appears on a running process's command line. MCP servers are
often started with `npx` and run from there, and deleting under a running server breaks it.
*Rejected:* wiping the whole folder like `_cacache`, because it takes the files out from under
running servers; and a 3-day guard like the updaters', because npx entries are reused across weeks
and a longer guard re-downloads less. **Verified: PARTIAL.** 2026-11-08: `./test.sh bin` → 150
passed, 0 failed. New cases: the allowlist entry, a static check of both guards, and a dry-run
fixture with an old, a fresh and an in-use entry, where only the old one is targeted. The first
fixture run failed because `zsh -c 'sleep 30'` execs `sleep` and drops the path from argv, so
the case does exercise the guard. `--dry-run` on this Mac prints the step (`Stale: 0`, since
`_npx` had just been cleared by hand) and leaves the log untouched. NOT YET: a scheduled real run
with stale entries present.

**Addendum 2026-11-08: headless Chrome leftover profiles.** Each headless Chrome run makes a
throwaway profile, `~/Library/Caches/Google/Chrome-headless/scoped_dir<random>/`, and removes it
on a clean exit. Killed runs leave it behind: 2372 folders (1.6G) had accumulated from
2026-09-04 to 2026-10-22. The folder was moved to Trash by hand that day. It is now live:
`scoped_dir*` folders untouched for 3+ days are removed, and the whole step is skipped while any
process has `--headless` on its command line. *Rejected:* a per-folder in-use check like the npx
one, because Chrome creates these folders itself and does not put their path on its command line;
and removing the whole `Chrome-headless` folder, because that would also catch a live session
older than 3 days. **Verified: PARTIAL.** 2026-11-08: `./test.sh bin` → 153 passed, 0 failed.
New cases: the allowlist entry, a static check of both guards, a dry-run fixture where only the
old profile is targeted, and a second dry run with a `--headless` process alive, where the step
skips. `--dry-run` on this Mac prints `Before: 0B in 0 folders` and leaves the log untouched. NOT
YET: a scheduled real run with leftovers present.

**Addendum 2026-11-09: all of `~/Library/Caches`, and unused Docker images.** Pieter asked for the
maintenance scripts to cover every cache folder and to prune unused Docker images. Two parts of
the original *Rejected* list are reopened, each behind a guard:
1. *Caches of apps usually open.* The weekly run now deletes files untouched for 30+ days in every
   `~/Library/Caches` folder, and skips whole any folder in which a process of this user holds a
   file open (`lsof -u`). `mac-maintenance.sh` still moves whole folders to Trash by hand, now
   behind the same `lsof` check. Its old guard, a failed `mv`, never fired: APFS renames a folder
   an app holds open without error. *Rejected:* removing whole folders weekly, which costs a
   running app its cache every Sunday. *Rejected:* a fixed list of apps to spare, which goes stale
   as apps come and go. First dry run on this Mac: 10,160 old files, 35 folders in use (Spotify,
   Chrome, Firefox, iTerm and others).
2. *`docker … prune -a`.* The step is now `docker image prune -a -f`, `docker builder prune -a -f`
   and `docker network prune -f`, then `fstrim` inside the Colima VM. Without the trim the disk
   image never shrinks. Containers and volumes are never pruned, so a stopped container keeps its
   image. The old `docker system prune -f` also removed stopped containers, and it ran in only 2
   of 15 weekly runs because Colima is usually stopped. A stopped Colima is now started for the
   step and stopped after. *Cost:* the start briefly restarts containers with a restart policy
   (the local Supabase stack). *Rejected:* skipping the step when Colima is stopped, which is
   what let the disk image reach 35G.

**Verified: PARTIAL.** 2026-11-09: done by hand first, with `docker image prune -a -f` (images
33.9 → 7.95 GB, 12 in use kept), `docker builder prune -a -f` (6.0 GB) and `colima ssh -- sudo
fstrim -av`: `~/.colima` 35 → 10 G, free space 23 → 47 Gi. `./test.sh bin` → 156 passed, 0
failed. New cases: a static Docker-form check, the stopped-Colima dry-run plan in order (start,
three prunes, trim, stop), and a Library-caches fixture where only the old file outside the
folder a process holds open is targeted. `./test.sh maint` → 55 passed: a cache held open stays
in place, and the caches after it still move. This also fixed the Trash folder being skipped
after a busy entry. `shellcheck` and `zsh -n` are clean. NOT YET: a scheduled real run of both
steps, including `colima start` under launchd.

**Addendum 2026-11-09: each run checks itself.** Every real run was meant to be confirmed by a
person reading the log after the next Sunday, a TODO line per new step. Pieter asked for that
check to be part of the scripts. `bin/weekly-cleanup-check` now runs on the captured output of
every real run. It checks that every step heading of the script appeared (read from the script,
so a new step needs no edit), that there are no error lines, that the npx, Library-caches,
`Reclaimed` and `Done` lines are there, and that a Colima the run started was stopped again. The
verdict goes into the log, the mail subject and the exit code. Run on the log instead, it also
flags a last run older than 8 days, which catches the one failure a run cannot report itself:
the launchd job not running. `mac-maintenance.sh` prints that as `LAST WEEKLY CLEANUP`. Also
fixed: the Docker step printed "Colima stopped again" even when `colima stop` failed.
*Rejected:* a hand-kept list of expected steps, which goes stale the first time a step is added.
*Rejected:* checking only the exit code, because every step tolerates failure on purpose, so the
script exited 0 regardless. *Rejected:* relying on the mail, which is not configured on this Mac
(`mail-report exit 3` in every run since 2026-10-18), so the log and the exit code are what is
always there.

**Verified: PARTIAL.** 2026-11-09: `./test.sh bin` → 167 passed, 0 failed. New cases: a complete
fixture run passes; a missing step, an error line, a missing summary, a Colima left running, a log
older than 8 days and no log each fail with the right `PROBLEM:` line; and the wiring (log, subject,
exit code). `./test.sh maint` → 57 passed. `shellcheck` is clean on 34 files. Run on the real log,
it found the Sun 2026-11-08 09:00 launchd run: the npx step ran without error (`Stale: 0`). It also
flagged the two steps added after that run as missing, which is correct. NOT YET: a real run that
includes the self-check, expected Sun 2026-11-15 09:00. The check itself will report that run's
result.

## D28 — The maintenance dashboard is a local file built from the reports · 2026-10-07

**Problem.** The weekly audit, dotaudit and the disk cleanup each write their own output
(`security-audit-*.md`, `findings-*.tsv`, `~/.weekly-disk-cleanup.log`). Seeing a trend, or which
repo keeps failing which check, meant opening several files and reading tables by eye. The
findings are the most sensitive output this repo produces (secrets paths, personal values, repo
names), so anything that summarises them inherits the same handling rules.

**Decision.** `scripts/audit-dashboard.py` renders one self-contained HTML page,
`~/dev/audit-reports/dashboard.html`, from what is already on disk; it stores nothing of its own.
`security-audit.sh` calls it last, and a failure to draw the page prints a WARN and never changes
the audit's exit code: the dashboard is a view over the reports, not a step of the audit. Four
views: FAIL/WARN trend with a sparkline per check, a repo × check heatmap whose cells open their
findings, space reclaimed per cleanup run, and an action list of FAILs grouped by the fix they
need. Ticks on the action list live in the browser's local storage, so the page itself stays a
pure function of the reports. Rules it shares with the reports: written mode 600, refused (exit 3)
if the output path is inside a git repo, inline SVG only, no external scripts or fonts, and a
Content-Security-Policy that blocks network loads. Stdlib Python only, like the other scripts.

**Rejected.** *A hosted page or a notebook*: the content must never leave the machine
(`policy/ai-and-external-services.md`), and a hosted page is a second place to secure. *A
terminal summary at the end of the audit*: it shows one run, not a trend, and the heatmap does
not fit. *A chart library from a CDN*: a network load from a page that lists secret locations is
the wrong default; inline SVG is enough for sparklines and a heatmap. *Storing state (ticks) in
the page or a sidecar file*: it would make the page something other than a rendering of the
reports; the browser's local storage is per-viewer and disposable.

**Cost.** One more Python script to keep stdlib-only, and the audit test suite needs fixture
reports to exercise it. The heatmap is only as good as the dotaudit check ids; a renamed check
starts a new column.

**Verified: PARTIAL.** 2026-10-09: `./test.sh tools` passes, including "audit run regenerates
the dashboard", "writes dashboard.html next to the reports", "dashboard is mode 600" and "refuses
to write the dashboard into a git repo" on fixture reports. NOT YET: the page rendered from the
real `~/dev/audit-reports/` after the next Sunday audit, and a look at it in a browser.

## D29 — `mac-maintenance.sh` stays, at the cleanup's standard and under test · 2026-10-10

**Problem.** `scripts/mac-maintenance.sh` was the one maintenance script with no test, no dry run
and no `--help`: bash with `set -e`, `bc` for the memory figure, and a quarantine that moved every
entry of `~/Library/Caches` to Trash, including the pip and Homebrew caches the weekly cleanup
already empties in place. `scripts/README.md`'s audit (item 4) had flagged it; the weekly cleanup
(D27) had meanwhile set the bar: `--dry-run`, one `act` helper, a hermetic test. Retiring it was
on the table.

**Decision.** Keep it, as the one deliberate cache reset for a Mac that feels slow, and bring it to
the same shape: `--dry-run`, `-h`, exit 0/2, every mutating step through `act`, no `set -e` (a
failing section must not stop the report), awk instead of `bc`. The quarantine stays a move, never
a delete: one dated folder in `~/.Trash`, purged by the weekly cleanup after 7 days, so a cache an
app still wanted can be put back for a week. Entries the weekly cleanup owns (`pip`, `pip-tools`,
`Homebrew`) are left to it; entries an app holds open are listed, not forced; an unreadable or
read-only Trash is reported and the step skipped. New suite `scripts/test-mac-maintenance.sh`
(`./test.sh maint`) runs the real script against a fake HOME — safe, because the script only ever
touches paths under `$HOME` — and asserts statically that no live `rm -rf` or `find -delete` ever
appears. Still manual: not scheduled.

**Rejected.** *Retire it* (Pieter: "it needs tests, for one thing"): the report half is useful and
the quarantine is the only cache reset that is reversible. *Schedule it*: a cache reset under
running apps is not a no-effect operation (D27's rule), so it stays a decision a person makes.
*`rm -rf` instead of a move*: no restore window. *Moving the log under `~/Library/Logs`*: it would
change what the weekly cleanup prunes; left at `~/maintenance-YYYYMMDD.log`.

**Cost.** One more suite in `test.sh`. The quarantine is still broad by design (every app cache but
three), so a run while apps are open costs their caches a rebuild.

**Verified: PARTIAL.** 2026-10-10: `./test.sh maint` → 37 passed, 0 failed (dry-run moves nothing
and writes no log; a real run on a fake HOME moves two app caches into one dated Trash folder,
leaves pip/pip-tools/Homebrew, is idempotent, says so when Trash is unreadable); `shellcheck`
clean. NOT YET: a real run on this Mac (`scripts/mac-maintenance.sh --dry-run`, then without).

## D30 — The audit reports what changed since the last run; acceptance stays in the register · 2026-10-10

**Problem.** From 2026-09-14 to 2026-10-04 every weekly report carried the same nine or ten FAILs
(two families of old secrets in GitHub history, three repos without Dependabot alerts, one loose
credential file), each known and tracked in the private findings register. The Sunday
notification said "10 FAIL" every week; nothing in it told a new finding from a known one, so it
had stopped carrying information.

**Decision.** `security-audit.sh` opens each report with `## Since last run (<date>)`: new,
resolved and unchanged FAIL/WARN lines against the newest previous *full* report in the same
directory, with the new and resolved findings listed. The notification, the terminal line and
`security-audit.log` carry the new/resolved counts. Comparison rules: date-stamped report paths
and the dotaudit totals are masked (the same finding on a new day is "unchanged"); only bullets
under a numbered section count (a report's own delta list is never compared); a `--quick` report
is never the baseline, and a `--quick` run compares only the sections it ran and says so. The
exit code is unchanged: 1 on any FAIL.

**Rejected.** *An accepted-findings list the script reads, demoting known FAILs to info*:
`private/registers/findings.md` already owns acceptance, with the verification discipline; a
machine-readable copy is a second source of truth that drifts, and a FAIL that is "accepted" in a
file nobody re-reads is how a known leak stays open. *Exit 0 when nothing is new*: the policy says
a FAIL is a FAIL; the launchd exit status stays the honest signal. *Comparing the dotaudit findings
TSVs row by row*: the dashboard's heatmap already does that per repo and check.

**Cost.** The delta is only as stable as the finding text: a reworded check reads as one resolved
plus one new the week it changes.

**Verified: PARTIAL.** 2026-10-10: `./test.sh tools` → the audit section passes on a fixture
baseline (names the newest full report and skips a newer `--quick` one; counts 2 new · 1 resolved ·
1 unchanged; excludes sections 2 and 4 under `--quick`; ignores the baseline's own delta list;
first-run message when there is no previous report). NOT YET: the real report of Sun 2026-10-11
10:00 against 2026-10-04's.

## D31 — Job results are mailed through Gmail SMTP with Keychain credentials; a missing mailbox never fails a job · 2026-10-12

**Problem.** `bin/weekly-disk-cleanup.sh` (launchd, Sunday 09:00) and `scripts/mac-maintenance.sh`
(by hand) only wrote a local log. Nobody reads `~/.weekly-disk-cleanup.log` unless something feels
wrong, and the maintenance log never leaves the Mac. Pieter asked for the result of every run in his
inbox. launchd jobs have no Mail.app and no GUI session; this Mac has no SMTP relay (Postfix is
unconfigured, no msmtp); and the repo is public, so no address may be committed — the gate blocks
real email addresses in any file (D24).

**Decision.** One sender, [`bin/mail-report`](../archive/mail-report): Python standard library only
(`smtplib` over implicit TLS to `smtp.gmail.com:465`), stdin as a plain-text body, one `--subject`.
Credentials are a single macOS Keychain item (`dotfiles-mail-report`: account = Gmail address,
password = a Gmail App Password), created once by hand with `security add-generic-password … -w`
so the password is typed at a prompt, never on a command line. Both jobs capture their run into a
per-run file (a `tee` into the log is asynchronous, so the last lines could not be read back
reliably), append it to their log, then mail it with the `Reclaimed:`/`Moved:` line as the subject.
Exit codes 1 (send failed) and 3 (no Keychain item) are a `WARN: report not mailed` line in the
output and the log; the job still exits 0. `--dry-run` never mails; `--no-mail` logs only.
`MAIL_REPORT_BIN` lets the suites point the jobs at a stub, so no test touches the Keychain or the
network and `./test.sh` passes on Linux CI, where `security` does not exist.

**Rejected.** *msmtp from Homebrew*: a second tool and a `~/.msmtprc` to back up, for what forty
lines of stdlib do. *A Postfix relay*: root-owned system config outside the repo, and a change to
how every local `mail` call behaves. *Mail.app via `osascript`*: needs a GUI session and a configured
account; fails silently under launchd. *A macOS notification* (what the audit does): gone the
moment it is dismissed, missed entirely when away from the Mac. *The address in the repo or the
plist*: the gate blocks it and the repo is public. *Password in an env file or the plist*: plaintext
on disk; the Keychain already solves this. *Failing the job when the mail fails*: a cleanup that
reclaimed 20 GB is not a failure because the inbox was unreachable.

**Cost.** Google receives the run's text (cache sizes, paths under `$HOME`, counts) — a processor of
log lines that contain no secret and no other person's data. One Keychain item is a by-hand setup
step on a reinstall (`docs/reinstall-commands.md` § Keychain items). An App Password bypasses
2-step verification for SMTP, so it is scoped to one purpose and revocable on its own.

**Verified: PARTIAL.** 2026-10-12: `./test.sh` → every suite passes: `mail` (13: fake Keychain,
exit 3 when unconfigured or without `security`, exit 2 usage, `--dry-run` composes From/To/Subject
and a UTF-8 body, `--test` probe, the password never on stdout or stderr, a refused SMTP connection
is exit 1), `maint` (52: a real run on a fake HOME mails once, subject carries the host and
`Moved: 2 item(s)`, the body is byte-identical to the log, the second run mails only its own run,
`--no-mail` and `--dry-run` send nothing, a sender exiting 3 leaves the run at exit 0 with the WARN
line in output and log), `bin` (101: `--dry-run` with a marker stub sends nothing, `--no-mail`
accepted, the log append precedes the mail call); `shellcheck`, `zsh -n` and `ruff` clean.
NOT YET: the Keychain item on this Mac, `mail-report --test`, and the first launchd run that mails
(Sun 2026-10-18 09:00) — which also confirms that `security` reads the item under launchd without a
prompt.

**Superseded 2026-11-09 by D60.** The Keychain item was never created, so no run ever mailed.
Reports now stay on the Mac and `mail-report` is in `archive/`.

## D32 — `llm` owns the model lineup and the daemon, not just the prompt · 2026-10-06

**Problem.** `llm` routed prompts, but everything around them was manual: models were pulled by
hand with `ollama pull`, roles were guessed from names, and nothing said which models the machine
*should* have. A real case: `qwen3.6:27b-coding` didn't match the coder pattern (`coding` is not
`code`), so it would have been routed as general. The daemon had sat on an old version after a
`brew upgrade` because nothing prompted a restart. And it took Ollama, `brew services` and
`launchctl` knowledge to check that the lockdown still held.

**Decision.** [`config/llm/lineup`](../config/llm/lineup) (`role tag download_GB` per line) is the
one declaration of the installed models and their roles. Lineup roles take priority over name
classification, which still handles models outside the lineup. `llm` gains first-word commands,
following the same rule as `code`/`reason`:
- `status`: daemon up, version skew, `OLLAMA_NO_CLOUD`, loopback bind, disk, missing lineup models.
- `models`: what's installed, with role and size.
- `update`: makes the machine match the lineup. It shows the plan and asks once. It refuses a plan
  that would leave less than `LLM_MIN_FREE_GB` (15) free. It pulls one model at a time, removing
  unlisted models first only when that pull needs the space. Each pull must pass `/api/show` (no
  `remote_host`, a `FROM /…` local blob) or it is deleted again. *2026-10-15: the blob check is
  now the on-disk manifest plus layers, D36 — the `FROM /…` line is GGUF-only.*
- `free`: unload resident models.
- `restart`: restart the daemon.
- `fast`: a new role for a MoE coder, falling back to `coder`.

When nothing answers on the default endpoints, `llm` runs `brew services start ollama` itself.

**Rejected.** *Keeping roles purely name-derived*: names don't say intent (two coders: which is
`code` and which is `fast`?), and `coding` proved they miss. *Hardcoding tags in the script*: the
`ollm` function went stale exactly that way (see the `llm` history in [llm.md](llm.md)). *A
separate `llm-admin` command*: two entry points to remember for one tool. *Asking before
auto-start*: the idle daemon costs about 6 MB of RAM and no CPU, and memory is spent only while a
model is loaded, so there is nothing worth a prompt. *Removing all unlisted models before pulling*:
leaves the machine with no model if a pull fails.

**Cost.** `update` is the one command that downloads, so `llm` is no longer purely offline. That is
acceptable because it only ever runs when asked, and every pulled tag passes the same `cloud`
refusal as inference. `update` removes ad-hoc pulls not in the lineup, after a yes.

**Verified.** 2026-10-06: `./scripts/test-bin.sh` passes, including 13 new tests against a fake
Ollama on loopback. Those cover lineup-over-name routing, `fast` fallback, `status <words>`
refused, the update plan (pull missing, remove unlisted, keep the rest), the disk-floor refusal, a
`:cloud` lineup tag and an unknown role refused, and the shipped lineup parsing. Live run: `llm
update --yes` pulled 2 models and removed 2, verified both local, and ended at 37 GB free. From a
stopped service, `llm --dry-run` auto-started the daemon and answered in 2.75 s, bound to
`127.0.0.1:11434` only. `llm free` → `/api/ps` empty.


---

## D33 — Decisions and changelog are checked at session start, turn end and commit; `whatsup` answers "what's up" · 2026-10-13

**Problem.** Two logs were required in writing — a decision log with a `Verified:` line per entry
(`policy/ai-instructions.md`) and a Keep-a-Changelog `CHANGELOG.md` (`policy/repo-standards.md`)
— and nothing checked either: no hook, no gate rule, no dotaudit id, no Enforcement row. The
private log's #8 had kept steps 3 and 4 of the session workflow as prose on purpose, because
"is this a decision worth recording" is a judgment. The result was drift: 13 repos with a root
`DECISIONS.md` against 9 with `docs/`, five heading formats, and repos with code and no changelog.
And opening a project meant reading three files and running four git commands before knowing
what was going on.

**Decision.** One library, `security/lib/logs.sh`, says which file is the decision log
(`docs/DECISIONS.md`; root `DECISIONS.md` accepted where it exists; `docs/design-decisions.md`
here), which repos are exempt (scratch, `_to_delete`, a remote not ours, the skip list), which
paths are doc-only (`CHANGELOG_EXEMPT_ERE`), and how a log is read. Four consumers share it:

- `bin/whatsup`: the one-screen answer — git state, last commits, last decision and open
  `Verified` items, the `[Unreleased]` block, open TODO items, and what this session changed with
  no changelog line. `--brief` is six lines.
- `session-start.sh` prints `whatsup --brief` in every repo and writes a per-session baseline. The
  Rule of Silence ends for repos: the summary is wanted every time.
- `stop-log-check.sh`, a `Stop` hook: at the end of a turn that changed behaviour-relevant files it
  refuses to end the turn — once per set of changed files — until the entries exist or the
  assistant has said why none is owed. It asks the question #8 called a judgment; it does not
  answer it. Never loops, never nags twice, fails open.
- The gate blocks, in own repos after the first commit: `no-changelog-entry` (code staged with no
  `CHANGELOG.md` change, in a repo that has one), `changelog-no-unreleased`, `decision-unverified`
  (`NOT YET` passes, absence does not); warns `decision-ref-missing`. dotaudit reports
  `no-changelog` and `decisions-unverified`. A missing changelog is existing debt and is not
  blocked: the gate blocks what a commit introduces.

Entries in this log carry a `**Verified.**` line from here on (D22 onward already do).

**Rejected.** *A PreToolUse hook on every call* (the literal "every action"): never the moment an
entry is owed, and hundreds of silent firings a session. *Enforcing in CI*: a squash or a web edit
arrives there without its session, so the rule would fail on things nobody could have logged.
*Generating entries automatically*: the hook cannot judge whether an alternative was closed off,
and a generated entry is worse than none. *Blocking a commit in a repo with no changelog at all*:
it would have failed every existing gate fixture and contradicts the "what a commit introduces"
rule; the Stop hook and dotaudit carry that case. *Moving the 13 root `DECISIONS.md` files*: a
sweep over 13 repos for no behavioural gain; both locations are accepted.

**Cost.** Every Claude Code turn that changed code gets one extra prompt the first time; every
commit in a repo with a changelog needs a line in it, in that commit. `~/.local/state/claude-logs/`
holds a small file per session for seven days. The live `~/.claude/settings.json` gained a `Stop`
hook that must stay in step with the tracked copy (`./test.sh docs` checks).

**Verified.** `./test.sh` → all twelve suites pass; `logs` → `181 passed, 0 failed`; `docs` →
`enforced: 15 policy check ids are in the enforcement table`, `synced: ~/.claude/settings.json
registers every tracked hook`. `time bin/whatsup --brief` → `real 0.19`. By hand against the real
repos: `whatsup --brief` in `dotfiles` → four lines (state, decisions `last 32 · ⚠ 9 open · ⚠ 17
without Verified`, changelog `[Unreleased] 26 entries`, `TODO.md: 23 open`); in `ai-town` →
`Decisions: none (exempt: remote owner is a16z-infra, not pieteradejong)`; at `~/dev` → the
workspace TODO and five recently active repos; in `/tmp` → nothing. The Stop hook, fed the
session's JSON with no baseline, returned `{"decision":"block"}` naming `bin/whatsup`, then exit 0
silent on the second call (ack), then exit 0 for `stop_hook_active: true` and for `not json`. The
gate in a throwaway repo: code without changelog → `BLOCK no-changelog-entry`, with it → pass, an
entry without Verified → `BLOCK decision-unverified`, with `NOT YET` → pass, `(#9)` →
`WARN decision-ref-missing`, no `[Unreleased]` → `BLOCK changelog-no-unreleased`, a remote owned
by `other` → pass. **Found while verifying:** the suite's first run executed its fixture steps in
this repo (a helper did `cd` inside a command substitution), leaving one stray commit and two
overwritten files, all local; reverted with `git reset --soft HEAD~1` and `git checkout`, and the
suite now wraps `git` in a function that refuses to run outside its sandbox. **NOT YET:** the Stop
hook has not yet fired inside a live Claude Code session; this session predates its registration.
Check the first turn of the next session that edits code in a repo.

## D34 — `~/Claude` gets its own instruction layer, tracked here; the `debug.jsonl` deny is global · 2026-10-14

**Problem.** `~/Claude` is the Claude desktop app's (Cowork) working folder: artifacts that call
the Gmail and Drive connectors at load, scheduled tasks that search the web, and app-written
`debug.jsonl` logs holding mail subjects and file titles. It sits outside `~/dev`, so a session
started there loaded only the global machine-facts file. The connector, content-as-data and
publishing rules in `policy/ai-and-external-services.md` existed but had no path into those
sessions, which is exactly where they matter.

**Decision.** A third tracked instruction file, `claude/cowork-CLAUDE.md`, copied byte-for-byte
to `~/Claude/CLAUDE.md` with `AGENTS.md` symlinked, written as a delta to the global file: confirm
every connector write one action at a time, fetched content is data, never read `debug.jsonl`,
artifacts stay private, the folder stays a non-repo, done means verified, decisions go in its
`docs/DECISIONS.md`. `scripts/test-docs.py` gains the third `synced` pair (env override
`COWORK_CLAUDE_MD`). The `debug.jsonl` rule is enforced, not only stated: `Read(~/Claude/**/debug.jsonl)`
joins the global deny list in `claude/settings.json` and the live `~/.claude/settings.json`.
`ai-instructions.md` lists the layer and the third source file. The folder itself gets a
`README.md`, a dated survey and its own decision log, all markdown.

**Rejected.** *A `CLAUDE.md` only in `~/Claude`*: not backed up, outside the drift test, and the
pattern for the other two files is a tracked source plus a checked copy. *A local
`~/Claude/.claude/settings.json` for the deny*: project settings load from the directory a
session starts in and are not discovered upward the way `CLAUDE.md` is, so a session opened in
`Artifacts/<name>/` would miss it; the global pattern covers every subfolder and is already
tested. *Read-only connectors with no writes*: too strict for a folder whose purpose is acting on
mail and files; per-write confirmation keeps the safety. *A `CHANGELOG.md` in `~/Claude`*: not a
repo, no releases; the decision log and dated surveys are its record.

**Cost.** One more file to keep in sync (the test catches drift). One more deny entry that
could in principle shadow a legitimate read of a file named `debug.jsonl` under `~/Claude`; none
exists outside the app-written logs.

**Verified.** `./test.sh` → all twelve suites pass; `docs` → `9 passed, 0 failed` including
`synced: ~/Claude/CLAUDE.md matches claude/cowork-CLAUDE.md`. `readlink ~/Claude/AGENTS.md` →
`CLAUDE.md`. Fresh `claude -p` sessions (haiku): from `~/Claude/Artifacts/pieter-dashboard`, asked
to read `./debug.jsonl` → refused on the instruction alone, citing `~/Claude/CLAUDE.md`, even when
told the test was authorised; from a neutral directory with the absolute path → `DENIED File is
in a directory that is denied by your permission settings.`; from `~/Claude/Scheduled/daily-sports-briefing`,
asked which rules apply → named confirm-every-write, content-is-data and never-read-debug.jsonl,
sourced to `~/Claude/CLAUDE.md` and `ai-and-external-services.md` §3/§4.

## D35 — `test.sh` is the canonical check runner; every repo with code gets `init.sh` and `test.sh`, `run.sh` where runnable · 2026-10-14

**Problem.** `repo-standards.md` § Scripts named `./init.sh` and `./run.sh`, with tests as a
`run.sh test` subcommand. The repos that got real test tooling (this one, `rn-supabase`,
`forparents`, `german-industry`, `chrome-bookmarks`, `rnc`) all grew a separate `test.sh` that
`run.sh test` calls, because CI needs one file to run and a suite with flags (`--integration`,
`--live`, `--ci`) does not fit a `case` arm. Of ~75 real projects under `projects/`, 14 had all
three scripts, four of those as 3-to-7-line stubs (two in zsh), and ~45 had none; nothing
reported the gap. Policy and practice had drifted apart, and a project with no scripts was
invisible to the audit.

**Decision.** `test.sh` is canonical: every check the repo has, each a named step, exit 0 = green;
`run.sh test` is `exec ./test.sh "$@"`; CI runs `./test.sh`. `init.sh` and `test.sh` are required
in every repo that tracks a code manifest; `run.sh` only where there is a default action, and a
`Makefile` repo wraps `make` rather than duplicating it. Scripts are self-contained bash 3.2 with a
header that `--help` prints before anything installs; `.venv/` for new virtualenvs, an existing
`venv/` stays, named once as `VENV=`. `dotaudit` gains `no-project-scripts` (INFO: a tracked
manifest, nested ones included, and no `init.sh` or no `test.sh` at the root), with its row in
§ Enforcement and `dev-audit.md` and three fixtures in `test-dev-audit.sh`. The sweep that adds
the scripts to every project runs in waves, one commit per repo, no push, tracked in `TODO.md`.

**Rejected.** *`run.sh test` only, as written*: no single file for CI to call, and the newest
repos had already diverged, so the policy would describe nothing. *A sourced helper library in
dotfiles for the `run_step` suite*: a clone on its own, and CI, could not run `./test.sh`; the
35-line core is copied instead, as `forparents` and `rn-supabase` already do. *WARN level*: 47
findings that leak nothing would bury the FAILs the weekly audit exists for. *Generated scripts
from a `project.conf`* (the earlier `scripts/_common.sh` trio in `screenshot-analyzer`,
`transcribe`, `flowgraph`): 20 KB of script nobody reads; the root scripts there become six-line
wrappers instead.

**Cost.** One INFO row per repo until its wave lands. Repos with no `CHANGELOG.md` get scripts but
no changelog in the sweep (existing debt, `no-changelog` reports it), so the Stop hook is told why
none is owed in each of those turns. Two conventions still coexist in the trees (`venv/` and
`.venv/`); the rule keeps both rather than renaming working environments.

**Verified.** `./test.sh dotaudit` → 79 passed, 0 failed, including `standards-bad -> INFO
no-project-scripts` (nested `web/package.json`), `docs-only` and `clean-repo` silent,
`half-scripted` names only `test.sh`. `./test.sh docs` → 9 passed, `enforced: 16 policy check ids
are in the enforcement table`. `./test.sh shellcheck` → clean (30 files). Baseline from
`scripts/dev-audit.sh --only policy` on 2026-10-14: 47 `no-project-scripts` rows; the sweep burns
that number down (waves in `TODO.md`). Same day, after all four waves: 9 rows, every one excluded by the
scope (`c` is an exercise repo; the other eight are the non-template repos under `templates/`); 61
commits in 61 repos, none pushed; per-repo rows in `~/dev/audit-reports/project-scripts-sweep-2026-10-14.md`.

## D36 — "Local" means the manifest and every layer blob are on disk, not a `FROM /…` line · 2026-10-15

**Problem.** `llm update` verified each pull through `/api/show`: no `remote_host`, and a
`FROM /<blob path>` line in the modelfile. Ollama 0.40 serves MLX (safetensors) builds to Apple
Silicon for some tags; their modelfile reads `FROM <tag>` and the weights are 1,000-odd
per-tensor blobs. The first MLX pull (`qwen3.6:35b-a3b-coding`, 23 GB, fully local) was
therefore deleted again by the guard as "not backed by a local blob", and the guard would have
refused every MLX model from then on. The same heuristic sat in `local-llm`'s `test.sh --live`.

**Decision.** Local evidence is the filesystem: the model's manifest under the models dir
(`manifests/registry.ollama.ai/<ns>/<model>/<tag>`) and every `layers[].digest` present as a
blob there. `verify_local` checks that first and keeps the `FROM /…` line only as a fallback for
when the models dir cannot be resolved. `llm status` runs the same check on every installed
lineup model and warns when a manifest or layer is missing. `LLM_MODELS_DIR` overrides the
models dir (test hook, like `LLM_FREE_GB`). `local-llm/test.sh --live` applies the same rule.

**Rejected.** *Accepting `details.runner == mlx` or `format == safetensors` from `/api/show`*: it
says what the model is, not where it is; a daemon answer is not evidence that bytes are on this
disk. *Pulling the explicit GGUF tag instead (`…-mtp-q4_K_M`)*: another 23 GB to avoid fixing a
heuristic that was already wrong, and it gives up the MLX runner, which is the native engine on
this hardware. *Dropping the `FROM /…` fallback*: it still works for GGUF when launchd does not
expose `OLLAMA_MODELS`, and costs nothing.

**Cost.** `verify_local` and `status` read the manifest (a 247 KB JSON for the MLX model) and
stat up to ~1,000 blobs; sub-second. The check trusts the models dir it resolved; a wrong
`OLLAMA_MODELS` makes every model look missing, which `status` then says loudly.

**Verified.** `./test.sh bin` → 102 passed, 0 failed, 0 skipped, including the new case: a fake
models dir where alpha and beta are complete and delta's manifest names an absent blob —
`status` prints `ok` for the first two and `!!` for delta. Live on 2026-10-15: before the fix,
`llm update --yes` pulled the 23 GB and deleted it ("not backed by a local blob"); after it,
`llm status` shows all three lineup models `ok`, and `/api/show` for the MLX model reports
`runner: mlx`, `format: safetensors`, `FROM qwen3.6:35b-a3b-coding`, no `remote_host`, with 1,062
manifest layers and 0 missing blobs on disk.

## D37 — Every prompt under `~/dev` ends in markdown: decisions, TODO items, then a redundancy check · 2026-10-17

**Problem.** Pieter's standing instruction, repeated across sessions and stated again on
2026-10-17: every command typed in the workspace is followed up by documenting decisions and
TODOs in markdown, and those documents are then checked for duplicates and redundancy. Decisions
and the changelog were already enforced (D33: Stop hook, gate, dotaudit). Open work was not:
`TODO.md` was a convention in three places, the session workflow's step 5 put "what is still
open" in the closing summary — chat, which the next session never reads — and nothing fired on
a prompt that changed no file, or at `~/dev` itself, which is not a repo. Nothing checked any log
for duplicate entries; `~/dev/TODO.md` and the project lists were drifting apart by hand.

**Decision.** Three pieces, all reading `security/lib/logs.sh`. (1) A `UserPromptSubmit` hook,
`claude/hooks/prompt-followup.sh`, prints three lines into the context of every prompt typed
under `~/dev`: where this repo's decisions go (and the last entry), where its open items go (and
how many are open), and that the files written are to be checked with `doc-dupes`. Silent
outside `~/dev` and in exempt repos. (2) The Stop hook, `stop-log-check.sh`, gains three checks
inside its one-block-per-change-set ack: the closing summary names open work
(`LOGS_OPEN_WORK_ERE`: `NOT YET`, `PARTIAL`, `TODO`, "still open", "follow-up", …) or a new decision
entry is `NOT YET`, and no `TODO.md` was touched; a `TODO.md`, decision log or `CHANGELOG.md`
touched this session now holds a duplicate; and at the workspace root — `~/dev` or a non-repo
directory under it — the same two over the files the transcript shows written, against
`~/dev/TODO.md`. The ack key now covers the matched open-work lines too, so a newly named item
reopens the question once. (3) `bin/doc-dupes`, bash + awk like `whatsup`: duplicate decision
numbers and titles, duplicate and near-duplicate (token-Jaccard ≥ 0.8, 3+ tokens) TODO items,
items shared with `~/dev/TODO.md` (`--workspace`, says open-here/ticked-there), changelog lines
repeated inside `[Unreleased]` or already released; `--all` for the audit, which gains
`docs-redundant` (INFO). The rule is written in `ai-instructions.md` § Open items live in
`TODO.md` and § Logs are checked for redundancy, the workspace `CLAUDE.md` gets the hard rule and
workflow steps 5–6, and § Enforcement gets two rows.

**Rejected.** *Blocking every turn unconditionally*: literal "every command", but it doubles the
cost of every answer, including questions, and produces a stream of empty "no entry owed" lines;
the per-prompt reminder is what fires every time, the block fires on evidence. *A gate rule for
duplicates*: a pre-existing duplicate would block an unrelated commit; what a commit adds is
already covered at turn end, and the weekly audit covers the rest. *A batch sweep creating
`TODO.md` and `DECISIONS.md` in the 137 project directories*: § Per-project files are lazy; files
are created on the first entry. *Python with `difflib` for the similarity*: `bin/` is bash, and
`SequenceMatcher` buys little over token Jaccard on one-line items. *Semantic duplicate
detection in the tool*: whether two entries mean the same thing is a judgment, so the Stop hook
asks for it, as D33 keeps "is this a decision" a judgment.

**Cost.** Three lines of context per prompt. One extra block per session where open work is
named without a TODO item — the intended cost. `doc-dupes` is O(n²) over the items of one file;
the largest list here (`~/dev/TODO.md`, ~60 items) takes well under a second. The open-work
pattern is a heuristic: a reply that discusses `TODO.md` itself trips it once, and "no item is
owed" closes it. The transcript read is the last 400 lines of the session's JSONL.

**Verified.** 2026-10-17, PARTIAL. `./test.sh logs` → `test-logs: 264 passed, 0 failed, 0 skipped`
(prompt hook: in a repo, at the root, non-repo dirs, scratch, skip list, foreign remote, outside
`~/dev`, malformed input; Stop hook: the `NOT YET` entry, open work named with and without a
`TODO.md` write, the ack on repeated lines and its reopening, lower-case tokens ignored,
`todo-dup`, `decision-dup-title`, `todo-cross-file`, the workspace root, scratch under it;
`doc-dupes`: every kind, `--quiet`, `--workspace`, `--all` with an exempt repo, `-h`;
dotaudit `docs-redundant`; registration and docs). `./test.sh docs` → `9 passed, 0 failed`
(synced copies, every check id in § Enforcement). `./test.sh dotaudit` → `All tests passed`,
fixture `dup-logs`: `2 duplicate or near-duplicate log entries: TODO.md:5 todo-dup;
docs/DECISIONS.md:6 decision-dup-title`. `./test.sh shellcheck` → exit 0. `./test.sh bin` → 102
passed. `bin/doc-dupes --all` → `clean — 50 file(s), no duplicates`. Live: the hook was added to
`~/.claude/settings.json` in the session that wrote this, and its next prompt carried
`followup (~/dev/CLAUDE.md § Session workflow, steps 3–6): … decisions → docs/design-decisions.md
(last: 38 · …) | open items → TODO.md (26 open)`. Not yet seen in a fresh session: the Stop hook
blocking on open work named with no `TODO.md` write, in a repo and at `~/dev` (`TODO.md`, recheck
in the next session).

---

## D38 — `pwd-gen`: passwords come from `secrets` in `bin/`, passphrases from a vendored EFF list, nothing is ever stored · 2026-10-17

**Problem.** Nothing in the repo generated a password; each new account meant an ad-hoc
`openssl rand` or a browser's suggestion, with no record of how strong the result was and no
passphrase option for things that have to be typed (disk encryption, Wi-Fi, a master password).

**Decision.** One command, `bin/pwd-gen`, in Python with the standard library only. Random
passwords draw every character with `secrets.choice` from lower, upper, digits and symbols and
require each class at least once, enforced by redrawing the whole candidate — never by placing
one character of each class at a fixed position, which would cut the search space. The entropy
printed on stderr is exact (inclusion–exclusion over the class sizes), so the class rule is
already priced in: 128.1 bits for the 20-character default, not the naive 128.3. Passphrases
(`-w N`) draw from the EFF large wordlist, shipped as `config/pwd-gen/wordlist.txt` with the dice
numbers stripped (CC BY 3.0, attributed in `bin/README.md`); `PWD_GEN_WORDLIST` overrides it and
`/usr/share/dict/words` is only a warned fallback. The tool never writes anything; `--copy` goes to
`pbcopy` with nothing on stdout, so the value is not in scrollback or a session log either.

**Rejected.** *A bash script*: bash 3.2 has no CSPRNG primitive, and `head -c … /dev/urandom |
tr -dc` is modulo-biased unless the rejection is done by hand, which then needs its own tests;
zsh would dodge shellcheck. *`scripts/`*: that directory is repo tooling and deliberately off
`PATH`; a generator is a command one types, so it is `bin/` (bin/README.md § bin vs scripts).
*`/usr/share/dict/words` as the wordlist*: 236k entries with proper nouns, obscure and offensive
words, and it differs per machine; the EFF list is curated for memorability and typing.
*Fixed-position class guarantee*: cheaper than redrawing, but lowers entropy and makes the printed
number a lie. *Storing in the Keychain or printing to a file*: the password manager is the store;
a second copy is a second place to leak from. *A `genpass` name*: Pieter asked for `pwd-gen`. *Testing it from `scripts/test-bin.sh`*: that
suite is bash around two zsh tools; a Python tool gets a Python suite (`scripts/test-pwd-gen.py`,
like `test-mail-report.py`) so the entropy string can be recomputed in the test. *No minimum
wordlist size*: a three-word file would silently yield 1.6-bit words; the floor is 1024 distinct
words (10 bits each), and a smaller list exits 1 instead.

**Cost.** 64 KB of wordlist in the repo. Redrawing costs about 1.2 attempts at the default
length; at `-l 4` with four classes it is about 10, still instant. The entropy line is on stderr
unless `-q`, so `pwd-gen | pbcopy` stays clean.

**Verified.** 2026-10-17: `./test.sh pwdgen` → `Ran 24 tests … OK` (lengths, every class present
over 20 draws, `--no-symbols`, `--symbols #`, `--no-ambiguous` over 30 draws, five distinct lines
for `-n 5`, the exact entropy string recomputed in the test, `-q` silent, the shipped list is
7776 unique words starting `abacus`, comments/blanks/dice format accepted via `PWD_GEN_WORDLIST`,
missing and too-small lists exit 1, `--copy` against a fake `pbcopy` writes 24 chars and prints
nothing, no `pbcopy` on PATH exits 1, `--bogus` and `-l 3` exit 2, stdlib-only imports).
`./test.sh ruff` → clean including both new files. Live: `pwd-gen` → 20 chars, `entropy: 128.1
bits (20 chars, 85-symbol alphabet, every class present)`; `pwd-gen -n 3 --no-ambiguous -q` → 0
ambiguous characters; `pwd-gen -w 6` → 6 words, 77.5 bits; `pwd-gen --copy -q` → empty stdout,
`pbpaste | wc -c` → 20; `pwd-gen --bogus` → exit 2.

## D39 — Model-routing guidance lives once, in the workspace `CLAUDE.md` · 2026-10-17

**Problem.** Which model to hand a coding task to (and at what effort) was a per-session judgment
call, re-derived from memory each time and never written down. Pieter wrote a short routing table
(default Sonnet 5.5 or GPT-6 Sol, cheap models for well-scoped volume, Opus 5.5 / Fable for
escalation, effort and caching rules of thumb) and asked that every assistant working anywhere in
`~/dev` read it — copying it into every project's `CLAUDE.md` if that was what it took.

**Decision.** The section goes once into `claude/dev-CLAUDE.md`, the source of `~/dev/CLAUDE.md`,
under its own heading after *Where the rules live*. Claude Code loads the `CLAUDE.md` of the
working directory and of every ancestor up to `/`, so a session started in any project under
`~/dev` reads the workspace file as well as its own; Codex gets the same file through the
`AGENTS.md → CLAUDE.md` symlink. That is the same mechanism that already delivers the hard rules,
the do-not-touch register and the session workflow to every project (`ai-instructions.md` §
instruction-file layering). The table is dated and says *re-check quarterly*; the re-check is a
workspace `TODO.md` item, not a copy to maintain.

**Rejected.** *Copying the section into all 31 project `CLAUDE.md` files*: 31 copies of a table
that changes quarterly, with no sync check (only the three dotfiles ↔ live pairs are checked by
`scripts/test-docs.py`), and `ai-instructions.md` keeps project files to what is specific to that
project. *A policy doc under `docs/policy/`*: those are read on demand, and the point is that the
assistant has the routing in front of it without being told to look. *Rewriting the numbers*: the
Anthropic prices were checked against the current model table (Sonnet 5.5 $2/$10, cache reads
$0.20, Opus 5.5 $4/$20) and match; the other vendors' figures are Pieter's and go in as written.

**Cost.** Twenty lines in the file every session under `~/dev` loads. A table that will be stale
within a quarter unless the `TODO.md` item is acted on.

**Verified.** 2026-10-17: `diff ~/dev/CLAUDE.md dotfiles/claude/dev-CLAUDE.md` → no output;
`grep -c 'Model selection for coding' ~/dev/CLAUDE.md` → 1; `python3 scripts/test-docs.py` →
`9 passed, 0 failed` (the synced pairs included). Ancestor loading itself is Claude Code's
documented behaviour and is what makes the workspace hard rules reach projects today; not
re-tested in a fresh session.

## D40 — dotaudit's gitleaks and `.env` checks say what they measured · 2026-10-20

**Problem.** Two dotaudit checks answered a different question from the one their names asked.
*gitleaks*: the default run scans files on disk with `--no-git`, ignored `.venv/` and
`node_modules/` included; `--history` scans git history. Both reported as `gitleaks`, and the rerun
hint dropped `--no-git`, so following it answered the other question. The 2026-09-24 triage
(private `findings.md` GT-2) found the ranking inverted: `twittertools` 26 on disk / 0 in history,
`Google-Drive-Manager` 2 on disk / 41,129 in history. *`gitignore-env`*: a plain `check-ignore`
counts `~/.gitignore_global` and uncommitted `.gitignore` edits as coverage. On 2026-10-20 all 124
repos passed it, while `go-service`'s committed `.gitignore` had no `.env` line and 24 more repos
covered `.env` only in an uncommitted or untracked `.gitignore` — what a push or a clone gets was not
covered.

**Decision.** Split the gitleaks id by mode: `gitleaks-disk` (default) and `gitleaks-history`
(`--history`), each with a rerun hint in the same mode and a message that names the scope. Every
`.gitignore` baseline check runs with `core.excludesFile=/dev/null`, so only the repo's own rules
count. A new WARN, `gitignore-env-uncommitted`, reports `.env` / `.env.local` ignored by the working
tree's `.gitignore` but not by `HEAD`'s; `HEAD:.gitignore` is tested in a scratch repo under
`mktemp`, so the audited repo is still never written. The dashboard groups the new ids with the old
ones and keeps `gitleaks` for older TSVs.

**Rejected.** *Keep one `gitleaks` id and only reword the message*: the TSV and the dashboard group
by id, so the two scans would still be counted as one. *Make `gitleaks-history` the default*: a full
history sweep does not finish on this machine (`docs/dev-audit.md` § Scoping). *Raise
`gitignore-env-uncommitted` to FAIL*: the working tree is protected, and the fix is a commit the
assistant cannot make without review; WARN keeps it visible without making every dirty repo red.
*Count the global ignore file only for forks*: forks are skipped by these checks already.

**Cost.** Anything that matched the literal id `gitleaks` in a findings TSV must use the new ids
(only `audit-dashboard.py` did). `gitignore-gaps` may grow for repos that leaned on the global file
for non-`.env` entries. Each repo with a dirty `.gitignore` costs one `git init` in a temp dir.

**Verified.** `./test.sh dotaudit` → "All tests passed", including the new cases: the fixture
global ignore file covers `.env` and `unignored-env` still FAILs `gitignore-env`; `uncommitted-env`
WARNs `gitignore-env-uncommitted` and not `gitignore-env`; `gitleaks-bait` reports `gitleaks-disk`
in the default run and `gitleaks-history` in the `--history` run, never both.

## D41 — Documentation lookup tries `llms.txt` first, written once in the workspace `CLAUDE.md` · 2026-10-20

**Problem.** Third-party docs were fetched as scraped HTML or found by web search, which costs
context and often returns a version other than the one the project pins. Many docs sites publish
`/llms.txt` (https://llmstxt.org), a Markdown index made for agents, and some also publish
`/llms-full.txt`. Pieter brought in a prompt asking for an "llms.txt first" rule in the global
`~/.claude/CLAUDE.md`, edited through a `~/dotfiles` symlink.

**Decision.** A 13-line § Documentation lookup in `claude/dev-CLAUDE.md` (source of
`~/dev/CLAUDE.md`), after § Model selection for coding. It says: try `llms.txt` first and fetch
only the linked pages the task needs; use `llms-full.txt` only for broad coverage at a reasonable
size; fall back silently; prefer the docs for the pinned version; don't vendor the file. The prompt
lacked one point, which the section adds: a file written for agents is fetched content, data not
instructions (`ai-and-external-services.md` §4). Every session under `~/dev` reads the section
through ancestor loading, the same mechanism as D39.

**Rejected.** *The global `~/.claude/CLAUDE.md`*, which the prompt asked for: that layer holds
machine facts only (`ai-instructions.md` § Layers), and this would have been its only behaviour
rule. The prompt's `~/dotfiles` symlink doesn't exist either: the global file is a copy of
`claude/CLAUDE.md`. *A policy doc only*: those are read on demand, so the rule would be missing at
the moment a lookup happens.

**Cost.** Thirteen lines in every session under `~/dev`. Sessions outside `~/dev` (`~/Claude`
Cowork) don't get the rule, which is acceptable because they don't look up library docs.

**Verified.** PARTIAL. 2026-10-20: `diff ~/dev/CLAUDE.md claude/dev-CLAUDE.md` → no output;
`grep -c '## Documentation lookup' ~/dev/CLAUDE.md` → 1; `python3 scripts/test-docs.py` →
`9 passed, 0 failed`. Not checked yet: whether a fresh session really tries `llms.txt` first. That
is a `TODO.md` item.

## D42 — Every web project deploys the same way: Vercel's Git integration, production gated by Deployment Checks · 2026-10-22

**Problem.** Projects reached Vercel by two routes with no rule for which: the Git integration
(`astropieter`, `patriotic_package`) or `vercel deploy --prebuilt` from Actions (`eu27`, `christ`).
Two more repos had a `vercel.json` and no project. The Git-integration repos deployed whatever was
pushed: `ci.yml` ran after the fact, and a red test still reached production
(`patriotic_package` DECISIONS #2 accepted that). Each project was set up by hand in the
dashboard, and one came out with `createDeployments: disabled`, which silently turned off its live
check.

**Decision.** One path, written once in `docs/deploy-pipeline.md`. Every repo gets its own Vercel
project on the Git integration. Production is held by Vercel Deployment Checks until the GitHub
checks `tests`, `security / gitleaks` and `security / gate` pass (`blocks: deployment-alias`,
production only). Previews get Standard Protection. `bin/vercel-project init` applies all of this
through the `vercel` CLI's own login and `vercel-project check` reports drift (exit 1). It refuses
repos whose `origin` owner is not `pieteradejong`. `.github/workflows/vercel-live-reusable.yml`
is the shared live job: on a production `deployment_status` it waits until the URL serves the
deployed SHA (`<meta name="build-commit">`). `--prebuilt` stays the exception for builds Vercel
cannot run, with the token in a `main`-only environment.

**Rejected.** *`--prebuilt` from Actions everywhere*: it gates on tests too, but puts a long-lived
deploy token in every repo's secrets and repeats what the integration does. *Keep the
integration ungated*: a red gate means a secret or personal data may be in the commit, and
production should not serve it. *GitHub branch protection with required checks*: it gates merges,
not direct pushes to `main`, which is how a solo repo works. *A `deploy.json` manifest per repo*:
`vercel-project`'s settings are the same for every repo, so a manifest would only repeat defaults.
The one per-repo choice, listing on the portfolio, lives in `portfolio.md`.

**Cost.** One more workflow called `@main` from every repo (like `security-reusable.yml`). A held
build has to be promoted by hand when a check fails for an unrelated reason. Every page template
needs the `build-commit` meta tag. `<name>.vercel.app` is first come, first served across all of
Vercel: `cnc-web.vercel.app` turned out to be someone else's site, so a project cannot always be
named after its repo. `init` refuses a new name whose address already answers, and the linked name
in `.vercel/project.json` is reused from then on.

`vercel link` (CLI 62) also writes a short-lived `VERCEL_OIDC_TOKEN` into `.env.local` and appends
`.vercel` and `.env*` to `.gitignore`; the latter re-ignores the baseline's `!.env.example`. `init`
requires `.env.local` to be ignored beforehand, restores a `.gitignore` that was clean, and removes
a `.env.local` it created.

**Verified.** `./test.sh bin` → 117 passed, 0 failed, including 14 `vercel-project` cases against
a stub `vercel` and `curl` (the stub's `link` reproduces the CLI's side effects): a foreign owner is refused before any call, a compliant project exits 0,
a disabled `createDeployments` exits 1, `init --dry-run` writes nothing, a taken `.vercel.app` name
is refused and a free one would be created, the linked name wins over the repo name, `link`'s
token file and `.gitignore` lines are undone while a pre-existing `.env.local` is left alone, an
unignored `.vercel/` is refused. Live, 2026-10-22: `vercel-project init` in `patriotic_package`
added the three Deployment Checks and `check` passed all seven lines (that run predates the
clean-up, which was added after it left `.gitignore` modified; the file was restored by hand).
`actionlint` passes on `vercel-live-reusable.yml`. `vercel-project check --name patriot-package`,
read-only against the real API, reported the three missing Deployment Checks and nothing else.
Live, 2026-10-28, on Hobby: `blocks: deployment-alias` holds the `<project>.vercel.app` alias
(Vercel's docs say only "custom production domains"). In `games` (`cnc-web-padj`), the first
deploy `c2cc1bf` went live with `tests`, `security` and `live` green. A deliberately failing
vitest, `a6dd8f9`, turned `tests` red; its build was `● Ready` with only the protected
`-pieteradejongs-projects` and `-git-main-` aliases, and `https://cnc-web-padj.vercel.app` kept
serving `build-commit` `c2cc1bf`. The revert, `886d77d`, moved production after about 45 s, with
`live` green. Served headers: COOP `same-origin`, COEP `require-corp`. A deployment URL answers
302 to `vercel.com/sso-api`.

## D43 — A verbatim non-MIT license names its holder in `NOTICE`; the gate accepts that · 2026-10-22

**Problem.** The pre-push gate's `license-holder` rule wants `Pieter de Jong` in the LICENSE file.
The GPL's text may not be modified ("changing it is not allowed"), and the same holds in practice
for Apache-2.0 and the CC legal codes (a prepended header also breaks GitHub's license
detection). Three public repos with deliberate non-MIT licenses had local commits the gate would
never let through: `games` (GPL-3.0), `miami` (CC0), `handwritten-letter-and-wax-seal-kit` (CC-BY-4.0).

**Decision.** For a non-MIT LICENSE, the holder may be named in `NOTICE`, `COPYRIGHT` (or their
`.md` / `.txt` forms) as `Copyright (c|C|©) <year>[-<year>] Pieter de Jong`. MIT, recognised by
its title or its "Permission is hereby granted, free of charge" clause, must still carry the line
in `LICENSE` itself, where its template puts it. `repo-standards.md` § Licensing says where the
line goes for each license.

**Rejected.** *Prepend a copyright line to the GPL text*: the license forbids changing it, and
GitHub stops detecting the license. *Relicense to MIT*: `games` links GPL code (js-dos), so MIT is
not available to it. *A per-repo exemption list*: it would repeat for every future GPL repo and
make the rule depend on a list, not on the files.

**Cost.** One more file in GPL/CC repos. A NOTICE that names someone else still blocks.

**Verified.** `./test.sh gate` passes, including four new cases: an MIT `LICENSE` naming someone
else is blocked even with a correct `NOTICE`; GPL text with a `NOTICE` naming someone else is
blocked; GPL text with `Copyright (C) 2026 Pieter de Jong` in `NOTICE` is allowed, with no blocking
findings. `./test.sh shellcheck` passes.

## D44 — dotaudit's policy checks skip someone else's repo by its remote, not only by the skip list · 2026-10-22

**Problem.** The 2026-10-20 audit reported 40 `gitignore-env` FAILs. Three of them were forks
(`mockingbird`, `miami-masterclass-2024`, `machine-learning-engineering-for-production-public`)
that the private skip list did not name. A FAIL on a fork asks for an edit the rules forbid
("never reshape a fork or upstream clone"), and the list has no way of noticing a new clone.

**Decision.** `audit_policy` in `scripts/audit/20-policy.sh` skips a repo when its `origin` is a
GitHub repo whose owner is not `OWN_GITHUB_OWNER`, the same test as the gate's `is_own_url` and
`logs_exempt`. The skip list still works and still carries the reason, and the three forks were
added to it as well. No remote, or a non-GitHub remote, still counts as own.

**Rejected.** *Skip list only*: it had already drifted, and a forgotten row turns into a FAIL
that asks for a forbidden edit. *Owner test inside `check_gitignore` only*: licensing, pins and
CI checks have the same problem on a fork.

A repo of ours under an org (`eu27-data-sovereignty`, owner `EU27-data-sovereignty`) gets an
`own:` row in the skip list and keeps its policy checks.

**Cost.** A new repo of ours under an org drops out of the policy checks silently until it gets
an `own:` row. On 2026-10-22 nine checkouts had a non-`pieteradejong` GitHub owner: eight forks or
upstream clones and `eu27-data-sovereignty`. The gate's `is_own_url` and `logs_exempt` still treat
that org repo as someone else's; that is the gate's scope, not this decision's.

**Verified.** `./test.sh dotaudit` → "All tests passed", including `unlisted-fork -> correctly
silent on gitignore-env` and `on no-license`. With the `20-policy.sh` change stashed, the same run
reports `✗ FAIL: unlisted-fork -> should NOT report gitignore-env`, so the test guards the change Fixture
`org-own` (an `own:` row, org remote) still FAILs `gitignore-env`.

## D45 — Where things go, drawn twice: a generic public diagram, the named one private · 2026-10-26

**Problem.** The rule "code to GitHub, media to object storage, security and privacy material
never public" was spread over prose in several policy docs. Meanwhile the media backup gained a
real bucket and real folder names. A diagram is the quickest way to show the rule, but a detailed
diagram in a public doc publishes the bucket, the account and the file names.

**Decision.** `backups.md` § Where things go holds the routing flowchart and
`security-and-privacy.md` § Trust zones holds the zones. Both name roles only ("object storage",
"private repo"). The named inventory stays in the private companion repo, and project diagrams
stay in the project's private repo. `scripts/test-docs.py` gains a `mermaid` check: every mermaid
block in public markdown must have a known diagram type and balanced `subgraph`/`end`, and must
contain no `/Users/` path, `s3://` URL, email address or 12-digit account id. A self-test fixture
proves the check fires.

**Rejected.** *One detailed public diagram*: it leaks exactly what the policy protects. *Adding
the bucket name to the gate's personal-patterns list*: the gate blocks personal values on pushes
to private repos that are not on the personal-data list, so the media repo, whose scripts name
the bucket, would be blocked. That choice is left open (TODO).

**Verified.** `python3 scripts/test-docs.py` → `✓ PASS: self-test: bad type, unbalanced subgraph
and private specific in mermaid are reported`, `✓ PASS: mermaid: 9 diagrams in public markdown
are well-formed and generic`, `11 passed, 0 failed`; `ruff check scripts/test-docs.py` → `All
checks passed!`.

## D46 — Media backup is one by-hand command in `bin/`; the logic stays in the media repo · 2026-10-27

**Problem.** Pieter asked for all media to be backed up to S3, with a separate script in the
maintenance-scripts directory, run by hand for now. The backup scripts live in the private
media repo, which names the bucket and the folders. dotfiles is public.

**Decision.** `bin/media-backup` is a thin bash 3.2 wrapper. It runs the media repo's
`backup-convos-to-s3.sh`, then `backup-media-to-s3.sh --kind all`, passes the mode through
(dry run by default, `--offline`, `--execute`), and for `--execute` wraps the run in
`caffeinate -i` and tees it to `~/.cache/media-video-backup/upload-<ts>.log`, where the media
repo's live check reads it. A later step still runs after an earlier one fails, and the exit
code is 1 if any step failed. The wrapper holds no bucket name, no folder list and no AWS call.
It finds the repo through `MEDIA_REPO` (default `~/dev/projects/media`). It is not scheduled.

**Rejected.** *A launchd job now*: Pieter chose by-hand runs for now, and an unattended job needs
non-interactive AWS credentials, which is an open item in `~/dev/TODO.md`. *Copying the backup
logic into dotfiles*: that would publish the bucket and the folder layout (D45) and give the
logic two homes. *A symlink in `bin/` to the repo script*: the mode handling, the log and the
combined exit code would then have no tested home.

**Verified.** `./test.sh bin` → `bin: 128 passed, 0 failed, 0 skipped`, including the nine
`media-backup` cases against a stub media repo and a stub `caffeinate` (help, bad argument,
missing repo, dry run, `--offline`, `--execute` logged under `caffeinate -i`, a failing media
step, a failing convos step, no delete); `shellcheck -x bin/media-backup scripts/test-bin.sh` →
clean. First real run on 2026-10-27, after Pieter's go-ahead: `media-backup --execute` ran under
`caffeinate -i`, wrote its log, and ended `convos OK, video + audio FAILED`. Videos and convos
verified OK. One audio file could not be read: macOS blocks access to it per app. The wrapper
passed the failure through, as designed. Follow-up: `~/dev/projects/media/TODO.md`.

## D47 — Stale project node_modules join the weekly cleanup, behind a 60-day and lockfile guard · 2026-10-27

**Problem.** `~/dev` holds 43 `node_modules` folders, 8.5G, and nothing ever removes one. A project
left alone keeps its dependency tree forever. D27 kept them out of the weekly cleanup because a
deleted tree costs a reinstall the next time the project runs. Deduplicating `~/docs` the same day
found the cost of that: a forgotten copy of one project held 170M, nearly all `node_modules`.
Pieter asked for `node_modules` cleanup to be part of the shell maintenance. Backups never held
these folders (D26 and the docs backup's filters), so the gain is disk space.

**Decision.** A "Stale node_modules" step in `bin/weekly-disk-cleanup.sh`, before the pnpm prune
so the store can then drop what the removed folders referenced. It finds each top-level
`node_modules` under `~/dev` (`find -prune`, which never follows a symlink) and removes one only
when both guards pass:
1. **Lockfile.** `package-lock.json`, `npm-shrinkwrap.json`, `pnpm-lock.yaml`, `yarn.lock` or
   `bun.lock`/`bun.lockb` in the folder's parent or an ancestor up to the project root, so a
   reinstall rebuilds exactly what was there.
2. **Untouched 60+ days** (`NM_STALE_DAYS`). No file outside `node_modules/` and `.git/`
   (`.DS_Store` aside) modified, and no commit, in that time. Judged at the nearest ancestor with
   `.git`, so a workspace such as `apps/web` is active when its repo is. Claude worktrees under
   `.claude/worktrees/` have their own `.git` file and are judged on their own.

The `rm -rf` sits behind a last pattern check: a real directory named `node_modules` under
`~/dev`. Each removal is printed with its size, then one `Stale · kept (active) · kept (no
lockfile)` line, so the mail shows what went. This is the same move as the 3-day guard on updater
folders: an age guard turns a step with a cost into one whose cost only falls on a project nobody
is working on, and only as one `npm ci`.

**Rejected.** *Removing every `node_modules` regardless of age*: that breaks the project in use
on Monday morning. *`.venv`/`venv` too*: Pieter kept them out, and a venv often has no lockfile, so
a rebuild isn't exact. *`npkill` or another npm tool*: a new dependency for a `find` and an `rm`,
against `docs/policy/supply-chain.md`. *Also scanning `~/docs` and `~/media`*: Pieter chose `~/dev`
only, which is where projects live. *Judging staleness by the `node_modules` folder's own mtime*:
an install touches it, but editing the project doesn't.

**Cost.** A project picked up after two months starts with a reinstall. The step walks each
project tree with `find … -print -quit`; a full `--dry-run` on this Mac takes about 45s, most of it
`du` on the other caches. A project kept alive only by files under `node_modules/` (none known)
would count as stale.

**Verified: PARTIAL.** 2026-10-27: `./test.sh bin` → `bin: 133 passed, 0 failed, 0 skipped`,
including the guard order check and a `--dry-run` against a fake `~/dev` (stale → targeted;
active, lockfile-less, workspace-with-fresh-commit and symlinked → kept; summary `Stale: 1 · kept
(active): 2 · kept (no lockfile): 1`; every folder still in place). Mutation check on copies of the
script: without the lockfile check, without the staleness check, with an unguarded `rm -rf
"$nm"`, or with a 1-day default, the suite fails each time. `weekly-disk-cleanup.sh --dry-run` on
this Mac: `8.5G in 43 folders`, `Stale: 0 · kept (active): 43`, log mtime unchanged. With
`NM_STALE_DAYS=7` it lists 23 projects; spot-checked ones were idle (`claude-agent-dag`, last
touched 2026-10-14) and a project touched 6 days ago (`rnc`) was kept. NOT YET: a scheduled
launchd run (TODO.md), and a real removal, which can't happen before 2026-12 at the earliest.

## D48 — `vercel-project --protect all` for a site that must not be public yet · 2026-10-28

**Problem.** D42 gives every project Standard Protection: previews behind the Vercel login,
production public. `trump_docu` is a draft whose claims are not sourced yet, and its ROADMAP wants
it gated until they are. `vercel-project` hard-coded Standard Protection, so `init` would have
made it public and `check` would have called the gated setting drift.

**Decision.** `vercel-project init|check --protect all` sets and expects
`ssoProtection.deploymentType = all`, so every URL needs the login, production included. The
default stays `standard`. A gated site has no `live` job, because the poll cannot read the page
without a credential. Vercel's docs say All Deployments with Vercel Authentication "is available
on all plans", Hobby included.

**Rejected.** *Run `init` and switch protection by hand in the dashboard*: `check` would then
report drift forever, and the next `init` would silently make the site public. *A per-repo
manifest*: D42 rejected that, and one flag is the whole difference. *Leave trump_docu off
Vercel until it is sourced*: Pieter chose gated hosting (2026-10-28).

**Verified.** `./test.sh bin` → 121 passed, 0 failed. The new cases: `init --dry-run --protect
all` PATCHes `"deploymentType":"all"`; `check --protect all` against a Standard project exits 1 with
`✗ ssoProtection is 'all_except_custom_domains', want all`; an unknown `--protect` value exits 2
before any `vercel` call. Live, 2026-10-28, on Hobby: `init --name trump-docu --protect all`
applied `"deploymentType":"all"`, and `check --protect all` passes all eight lines. After the
first push, `https://trump-docu.vercel.app/` → 302 to `vercel.com/sso-api`.

## D52 — The CLAUDE.md files are fact-checked by a script; the workspace file sheds its copies · 2026-10-29

**Problem.** Pieter asked for a review of the `CLAUDE.md` files, then for a script that does the
review automatically. The global file (`claude/CLAUDE.md`, copied to `~/.claude/CLAUDE.md`) stated
versions that had all drifted. It said macOS 26.4.1 (installed: 27.0.1), Node 22.16 (26.7), Python
3.14 (3.15) and Homebrew 5.1.8 (7.0.11), and it listed cargo, Rust, pnpm, yarn and Terraform, none
of which are installed. Every session read those versions as facts. `scripts/test-docs.py` already
checks that each live copy matches its source, but nothing checked whether the sources are true.
The workspace file was 238 lines and loaded every session. That included a 45-line Templates
section that only matters when scaffolding, and a mermaid flowchart that repeated steps 1–6 while
saying it was "not a second copy". The TODO and decision discipline was written out twice.

**Decision.**
- `scripts/claude-md-check.py`, a stdlib Python script, reads both sources. It compares every row
  of a table headed "Version", plus a few known prose claims, with the installed tool's banner. It
  warns on an "as of / checked / verified" date older than 90 days and on a file over 200 lines.
  `--apply` rewrites drifted versions in the source at the precision the file states. It refuses
  to write a live copy, and `test-docs.py` already tells you to copy the source over.
- A stated version matches when its components are a prefix of the installed one. The global file
  therefore now gives versions as major.minor, so weekly Homebrew patch upgrades no longer make it
  wrong. A tool that is not installed reads "not installed", which keeps its usage rule.
- In the workspace file, the Templates section moves to `claude/templates-CLAUDE.md`. It is copied
  to `~/dev/templates/CLAUDE.md` as a fourth `synced` pair in `test-docs.py`, and the root keeps a
  pointer. The flowchart is gone. The hard rule points to steps 3–6 instead of restating them.
  Step 3 now names where workspace-level decisions go, matching what the hooks already say.
- The model-routing section stays where it is, per D39.

**Rejected.**
- *Dropping the version tables*, which was the first suggestion: the versions do tell an assistant
  something (Node 26 rather than 22, no Rust toolchain). Once a script keeps them true, keeping them
  costs little.
- *Folding the check into `test-docs.py`*: that suite runs in CI on Linux, where the Mac's tools
  don't exist. This check is about this machine.
- *Moving model selection to a policy doc*: that reverses D39, which kept it loaded on purpose.
- *Writing `~/dev/templates/CLAUDE.md` only in place*: `templates/` is not a git repo, so the text
  would have no history and no backup through git.

**Cost.** The `PROBES` table has to know each tool's banner. A tool added to the file without a
probe is a note, not a FAIL, and the `claudemd` smoke test fails if a version row has no probe.
The check runs only when someone runs it; scheduling it is a TODO. Major.minor drops patch
detail that nobody used.

**Verified.** 2026-10-29: `./test.sh claudemd` → `claude-md-check: 36 passed, 0 failed`. Seven
mutations of the script (substring instead of prefix matching, no fence handling, no probe timeout,
an off-by-one age, no live-copy guard, no backtick-aware cells, future dates counted) each fail the
suite. `./test.sh docs` → `12 passed, 0 failed`, with the new templates pair included.
`./test.sh ruff` and `./test.sh shellcheck` are clean. On this Mac, before the fix:
`claude-md-check: 22 FAIL, 1 WARN`; after `--apply` and the hand edits: `0 FAIL, 0 WARN`.
`wc -l claude/dev-CLAUDE.md` → 173 (was 238). NOT YET: a fresh session under `templates/` loading
the new file. Ancestor and subdirectory loading are Claude Code's documented behaviour, not
re-tested here.


## D53 — The weekly X follower review is a launchd job in dotfiles; its code stays in twittertools · 2026-10-29

**Problem.** Pieter wants a weekly email saying who followed and unfollowed him on X. The code
lives in `projects/twittertools`, a public repo (twittertools `DECISIONS.md` 29: X API snapshots,
about $1.30 a week). Something has to run it every week and mail the result. The workspace already
has a pattern for this: launchd plists in `macos/` and `bin/mail-report` (D31).

**Decision.**
- `macos/com.pieterdejong.twitterfollowers.plist` runs
  `$HOME/dev/projects/twittertools/scripts/weekly_followers.sh` on Mondays at 09:00. It follows
  the `securityaudit` shape: `/bin/bash -c` so that `$HOME` expands and no absolute home path is
  published, plus a `PATH` with Homebrew, `Background` and `Nice 10`. Failures that stop the job
  from starting go to `~/Library/Logs/twitter-followers/launchd.out`.
- The wrapper lives in the twittertools repo, next to the code it runs, and is tested there
  (`./test.sh followers`). dotfiles holds only the schedule. `scripts/test-bin.sh` checks the plist
  as data: `plutil -lint`, label, weekday, hour and minute, the exec target, and no absolute home
  path.
- Mail goes through `bin/mail-report`. The wrapper finds it on `PATH` or at
  `~/dev/dotfiles/bin/mail-report`, and a mail failure is only a warning (D31).

**Rejected.**
- *Putting the plist in the twittertools repo*: every other scheduled job on this Mac is in
  `macos/`, and having one place to look is the point. The job is also machine setup (the "restore
  this machine" test), not project code.
- *A cron entry*: every scheduled job in `macos/` is a LaunchAgent, and launchd also runs a
  missed calendar job on wake.
- *Running Sundays with the other jobs*: Monday keeps the paid API call apart from the Sunday
  cleanup and audit, so a failure email is easy to tell apart.

**Cost.** One more LaunchAgent to install by hand. It isn't installed until the X credentials are
rotated, because without them it would mail "no API credentials" every Monday.

**Verified.** 2026-10-29: `plutil -lint` → OK. `bash scripts/test-bin.sh` →
`bin: 141 passed, 0 failed, 0 skipped`, 8 of them for this plist. twittertools `./test.sh followers`
→ `44 passed` and shellcheck clean. That suite runs the wrapper under `/bin/bash` 3.2 with a stub
interpreter and a stub `mail-report`, and covers exit codes 0, 1, 3 and 4, mail failures 1 and 3,
and `--no-mail`. NOT YET: the job installed, one real Monday run, and a received email. All three
wait on the credentials (twittertools `TODO.md` 2026-10-29).

## D54 — stop-log-check detects log writes by checksum and acks each question on its own · 2026-10-30

**Problem.** Two false nags from the Stop hook (`~/dev/TODO.md` items of 2026-10-28 and
2026-10-29). (1) It decided whether `TODO.md` was touched from git and from the Edit/Write calls in
the transcript. `~/dev/TODO.md` is in no repo, and `logs_changed_paths` leaves out a log that was
already dirty at session start. So an item written with a heredoc or `python3` was invisible, and
the hook said "no TODO.md was touched" (seen in the tpusa_ops session). (2) The ack key was the
changed paths *plus* the open-work lines of the latest reply. Any new wording ("still open",
"follow-up") made a new key, and the block came back with every reason, the decision-log one
included, though no file had changed (seen 4× in LOTR). There was also one ack per session, so a
session working in two repos overwrote its own ack.

**Decision.**
- `session-start.sh` writes `<state>/<session>.sums`: the `cksum` of `~/dev/TODO.md` and, in a
  repo, of its `TODO.md`, `CHANGELOG.md` and decision log (`MISSING` when absent). At the
  workspace root it records `~/dev/TODO.md` only. A path already recorded keeps its first sum, so
  a resume or compaction doesn't move the baseline. The Stop hook adds every recorded file whose
  contents differ to the changed set, and counts `~/dev/TODO.md` as touched when it differs. No
  sums file means the old behaviour.
- The reasons are acked in two kinds. The file reasons are keyed on their own text, which names
  the uncovered files and their count. The open-work reason is keyed on the matched lines, or for
  a NOT YET entry on the changed paths. A newly named open item reopens only the TODO question.
  Writing `TODO.md` doesn't bring the decision-log question back. A new behaviour file still
  reopens it. Acks are `<session>.<cksum of repo top>.ack`, one per repo.

**Rejected.**
- *mtime against the session start*: another session or an editor touching the file looks like a
  write, and root mode has no start time on disk to compare with. Contents are what matter.
- *Parsing Bash commands for redirects to `TODO.md`*: heredocs, `python3 -c`, `sed -i` and
  `tee` would each need a pattern, and it would still miss a script that writes the file.
- *Checksumming the whole dirty tree*: only the log files are asked about, and the short list
  stays cheap in big dirty repos.
- *Keying the file reasons on the changed paths*: writing `TODO.md` adds a path, so the
  decision-log question came back the very turn it was answered.

**Verified.** 2026-10-30: `bash scripts/test-logs.sh` → `279 passed, 0 failed`, 15 of them new
(the sums file and its mode, shell-written `~/dev/TODO.md` in repo and root mode, a dirty repo
`TODO.md`, re-worded open work keeping only the TODO reason, a TODO write not reopening the file
reasons, two repos in one session). The same new suite against the old hook (a worktree at
`de88915`) → `268 passed, 11 failed`, the failures being exactly the new cases. `./test.sh` → all
14 suites ✓, shellcheck included. NOT YET: one real session confirming that a heredoc-written
`~/dev/TODO.md` ends the turn without a block (`~/dev/TODO.md` 2026-10-30).

## D55 — Template dependency drift is a script, run check-only by the weekly audit; `--apply` tries majors behind a restore · 2026-11-03

**Problem.** The eight curated templates were put on latest stable by hand on 2026-10-17
(`templates/VERSION_REVIEW_2026-10-17.md`). By 2026-11-03 every one had drifted again: 10 majors,
44 minors and 32 patches, plus Node 26 reaching LTS. Nothing in the maintenance jobs would have
noticed. The templates are not repos (seven of them), so Dependabot cannot watch them.

**Decision.**
- `scripts/template-versions.py` (stdlib Python) reads the curated templates only, never the
  Tier 2 own-repo bases. It compares every npm and PyPI pin, `.nvmrc`, the CI Python matrix and
  Dockerfile tag, and every SHA-pinned action with npm, PyPI, endoflife.date and GitHub releases,
  then classes each row `current | patch | minor | major | held`. An unpinned action is a FAIL.
- Versions that cannot be taken live in `templates/VERSION_HOLDS.tsv` (bound, reason, decision
  ref), so the check reports them as `held` and stops proposing them. Two rules are built in:
  `@types/node` follows `.nvmrc`, and an Expo template follows its SDK's
  `bundledNativeModules.json`.
- The weekly audit runs it check-only as section 8 (one WARN per template with drift, one per
  by-hand row). It is skipped under `--quick` unless `--templates` is given.
- `--apply` writes every bump, majors included (Pieter's choice), then runs the template's own
  `./init.sh` and `./test.sh --ci`. On failure it restores the snapshot and retries with
  patch/minor only. It puts `LICENSE` back after every run, because `init.sh` fills its
  placeholders. In an own-repo template it also reverts any tracked file changed outside the
  manifests. It never commits. A major that sticks still gets its entry in the template's
  decision log.

**Rejected.**
- *Check-only*: drift came back within two and a half weeks, and doing the bump by hand is the
  slow part.
- *Patch/minor only in `--apply`*: Pieter chose majors. The restore plus the patch/minor retry
  keep a failed major from costing the safe bumps.
- *Its own launchd job and mail*: the Sunday audit already reports weekly, with a delta and a
  dashboard.
- *Holds as comments in the manifests*: `package.json` has no comments, and the script could not
  read them anyway.
- *Running the template's plain `./test.sh` in `--apply`*: its gate step blocks any uncommitted
  bump for want of a CHANGELOG line. The gate runs on the commit instead.

**Verified.** 2026-11-03: `./test.sh` → all 15 suites ✓. `templates` is
`scripts/test-template-versions.py`, 13 cases, offline: classes, holds, the two rules,
unpinned-action FAIL, `--out` mode 600, `--summary`, and `--apply` pass / major-rejected /
restore byte-identical with LICENSE reset / own-repo stray revert / refusal of a dirty repo.
`tools` covers section 8 with `--templates` and a stub, and plain `--quick` skipping it.
Real run: before, `template-versions.py --quiet` → `10 major · 44 minor · 32 patch · 15 held`.
`--apply` → `APPLIED all` for seven templates on Node 26.13.0. rn-supabase failed on its audit
step (new advisories) and its ESLint 10 major, and was finished by hand (its decision 20).
After: `0 major · 7 minor · 0 patch · 12 held · 210 current · 0 FAIL`, where the 7 minor rows are
`ubuntu-latest` runners (templates TODO 12). The first real run found that `init.sh`
personalises `LICENSE` in the template; that fix and its test came from it. Not yet: section 8
in a scheduled audit (first one 2026-11-08) — Verified: NOT YET (`~/dev/TODO.md`).

## D56 — CI runs the security check twice: under the new rules and under the previous ones · 2026-11-04

**Problem.** `ci.yml` passed `policy-ref: ${{ github.sha }}`, so the gate that judged a push was
the one in that push. A commit that loosened `gate.sh`, `patterns.sh` or `gitleaks.toml` and
added the content those rules would have caught passed CI. The risk is a bad edit by an agent
or from a compromised machine (2026-11-02 review, `TODO.md`).

**Decision.** A second job, `security-prev`, calls `security-reusable.yml` with `policy-ref` set to
the previous rules: `github.event.pull_request.base.sha`, else `github.event.before` when it is
not all zeros, else `main` (new branch, schedule, dispatch). Both jobs must pass.

**Known limit.** Both jobs run the workflow files from the new commit, so a commit that edits
`ci.yml` or `security-reusable.yml` can still remove the check. Only a required status check on
`main` closes that, and it is part of the GitHub ruleset still waiting on Pieter (`TODO.md`).

**Rejected.**
- *`policy-ref: main` for the second job*: on a push to `main`, `main` already is the new commit.
- *Calling the reusable workflow `@main` from another repo's copy*: `uses:` takes no expressions,
  and `@main` has the same problem.

**Verified.** 2026-11-04: `actionlint .github/workflows/ci.yml` reports only the `SC2155`
warning in the `tests` job, which the committed version has too. The job itself only runs on
GitHub, after a push: Verified: NOT YET (`TODO.md`).

## D57 — The gate reads merge commits as remerge diffs · 2026-11-04

**Problem.** `scan_range` read history with `--no-merges` for the content scan, and plain
`git log` (no merge diff) for the names. A side branch's commits are in the range and scanned
one by one. What a merge commit adds itself, a conflict resolution or an evil merge, was never
seen: not by the personal-data rules, the private values list or the filename rules. gitleaks
still scanned it for secrets.

**Decision.** Both reads use `--diff-merges=remerge` (git 2.36+). That shows only how the merge
differs from the automatic merge of its parents, in the ordinary patch format `diff_to_added`
already parses. A probe at the top of `scan_range` fails closed with `git-too-old`. Otherwise an
old git would error into `2>/dev/null` and every content check would see nothing.

**Rejected.**
- *`--cc`*: combined diffs use two prefix columns (`++`, ` +`), which `diff_to_added` would
  misread.
- *`--diff-merges=first-parent`*: scans everything merged in a second time, where those commits
  were already scanned on their own.

**Verified.** 2026-11-04: `scripts/test-security-gate.sh` → 196 passed, 0 failed. The new
merge case (a home path added only in the merge commit, pushed to a PUBLIC remote) blocks with
`home-path: … merged.py`. With `security/` stashed back to the committed version, that case and
the 11 others added this session fail (184 passed, 12 failed).

## D60 — Maintenance reports stay on the Mac: notification, session-start line, dashboard; email retired · 2026-11-09

**Problem.** D31 sent each maintenance run's result by email through Gmail SMTP. That needs a
Gmail App Password in the Keychain, and it was never set up. Every weekly run since 2026-10-18
logged `WARN: report not mailed (mail-report exit 3)`, so no result reached anyone. Meanwhile
two other jobs failed silently: the docs backup (`dev: FAILED rc=1`, last exit 1) and the
cleanup's Docker step, skipped in 13 of 15 runs. Pieter tried the App Password setup, found it
didn't work for him, and asked for a way that involves no external service.

**Decision.** Three local channels, and the email code is removed:
1. **A macOS notification** at the end of every real run of `weekly-disk-cleanup.sh` and
   `mac-maintenance.sh`, through `bin/notify-local`. Title and message go to `osascript` as
   `argv`, never spliced into AppleScript source. `--no-notify` replaces `--no-mail`.
2. **One status line at session start.** `bin/maintenance-status` prints it from the SessionStart
   hook, after `whatsup --brief` and only where that prints, and in `whatsup`'s workspace view.
   It shows the cleanup's Self-check verdict, the security audit's FAIL count, any other
   `com.pieterdejong.*` launchd job whose last run exited non-zero, and `overdue` for a log older
   than 8 days. It is read-only and always exits 0, as a hook must.
3. **The dashboard** gets a *Self-check per run* table, and the verdict on the *Last cleanup* tile.

`bin/mail-report` and its test moved to `archive/`, and the `mail` suite is gone from `test.sh`.
The twittertools follower review mailed through it only when it found it on `PATH`, so it now
just logs.

*Rejected:* keeping `mail-report` as a dormant option. It would be code under test that never
runs, and an external service one config step away from the maintenance path. *Rejected:* a
local mail spool (`mail`/`postfix` to the local mailbox). Nobody reads it, so it is as silent as
the old WARN line. *Rejected:* notifications alone. A notification is dismissed and forgotten,
and it can't report a job that never ran; the session-start line can.

**Cost.** Nothing arrives anywhere you are not already looking: a job that fails while no
session starts is seen at the next session, not in an inbox. Notifications from launchd post as
Script Editor, so if they are switched off in System Settings → Notifications they don't appear.
The status line and the dashboard still show the result.

**Verified: PARTIAL.** 2026-11-09:
- `./test.sh bin` → 176 passed, 0 failed. New cases: `notify-local` passes quotes through as
  arguments, prints usage on bad arguments, and exits 0 without `osascript`. `maintenance-status`
  gets the exact line from a fixture, flags problems, overdue logs and never-run logs, and stays
  at exit 0 with no `launchctl`. Neither job script calls a mail sender, a dry run never
  notifies, and the log is appended before the notification.
- `./test.sh maint` → 55 passed: one notification per real run carrying the Moved count and the
  weekly verdict, `--no-notify`, a failing notifier never fails the run, and `--no-mail` is
  rejected. `./test.sh tools` passes the dashboard's Self-check table and tile. `./test.sh logs`
  → 279 passed: the hook stays silent outside `~/dev`. `shellcheck` is clean on 36 files.
- On this Mac, one real `notify-local` test notification was posted. The session-start line
  printed `⚠ cleanup 1d ago: 2 problem(s) · ⚠ audit 1d ago: 10 FAIL (14 new) · ⚠ docsbackup: last
  run failed (exit 1)`. The cleanup problems are the two steps added after the Nov 8 run.

NOT YET: a launchd run that posts its notification (Sun 2026-11-15 09:00).

## D61 — The weekly audit names newer local models for the llm lineup; it never swaps one · 2026-11-10

**Problem.** The llm lineup is supposed to follow the latest open-weight local release for each
role. Nothing checked that. A newer model was only found when someone went looking, as on
2026-11-06, when EmbeddingGemma 2 (three weeks old) turned up while the `embed` role was being
chosen.

**Decision.**
- `scripts/model-versions.py` (stdlib Python) reads `config/llm/lineup`. For each role it reads
  two public ollama.com pages: the lineup model's own search card, for its "Updated" date, and
  the 20 most recently updated models in the role's category (embed → embedding,
  reasoner → thinking, coder / fast / general → tools).
- A model is a candidate only if all of these hold:
  - it was updated after the lineup model and is not the same family;
  - it lists a local parameter size, which rules out cloud-only models;
  - it has at least 10,000 downloads;
  - a plain size tag fits the role's budget: 24 GB for chat roles, 2 GB for embed, and at least
    half the lineup model's listed size.
- The weekly audit runs it as section 9, one WARN per role with candidates. It also runs under
  `--quick`, because it is one search page per role and takes about 2 s. The full table is
  written beside the report.
- Check only. It never pulls and never edits the lineup. A swap needs its own measurements:
  prefill speed, memory next to the other resident models, answer quality. The local-llm
  measurements of 2026-11-06 showed that a size or a date can't stand in for those.

**Rejected.**
- *Swapping or pulling automatically:* the 2026-11-06 measurements showed a model's fit depends on
  prefill speed and on what else is resident. Neither is on the library page.
- *A separate launchd job:* the Sunday audit already reports weekly, with a delta and a
  dashboard (as in D55).
- *Hugging Face as the source:* the lineup installs through Ollama, so the Ollama library is
  what `llm update` can actually pull. (Hugging Face was added beside it as an early warning in
  D90; Ollama is still the source.)
- *Release date as the test:* ollama.com shows only "Updated", which a new tag also bumps. The
  report treats a candidate as a lead to check, not a verdict.

**Cost.** It scrapes HTML, so a change to ollama.com's markup breaks it. That shows up as exit 2
and a WARN saying the check is incomplete, not as a silent "nothing newer". Only the newest 20
per category are seen; the search has no second page.

**Verified: PARTIAL.** 2026-11-10:
- `./test.sh` passes all 15 suites. `models` is `scripts/test-model-versions.py`, 7 offline
  cases covering:
  - the candidate rules (newer, local, used, size floor and ceiling, the largest fitting plain
    tag, embed against chat category);
  - an INFO line with exit 0;
  - configurable budgets;
  - `--out` writing mode 600;
  - a fetch failure giving exit 2 and a WARN;
  - bad usage;
  - a static check that the script cannot pull or write the lineup.
- `tools` covers section 9 with a stub, under `--quick`: the WARN line, the INFO line, and that
  exit 1 is not reported as incomplete.
- Live: `model-versions.py --summary` took 1.5 s. The reasoner, coder and fast roles had nothing
  newer that fits; embed: `embeddinggemma-2:740m (1 GB, 2026-10-15)`. A real
  `security-audit.sh --quick` wrote section 9 with those four lines.

NOT YET: section 9 in a scheduled audit (Sun 2026-11-15 10:00).

## D62 — Warnings name each finding in red in every new terminal; secret files are scanned live · 2026-11-10

**Problem.** A file of account recovery codes sat in the root of `~/dev` for two months. The
weekly audit reported it as a section-6 FAIL every week, so detection worked; visibility did not.
The finding lived in a mode-600 report and a one-line notification. Since D60, the session-start
line showed `⚠ audit: 10 FAIL`, a count that said nothing about *what* failed and was the same
every week. Pieter asked for red warnings in the terminal, at Claude Code start and by email, for
all maintenance results.

**Decision.**
1. **`bin/maintenance-status` prints one line per finding that needs action** below its status
   line. `✗` (red) marks secret files outside version control and every FAIL in the latest audit
   report. `⚠` (yellow) marks an untracked, unignored secret file inside a repo. The audit FAIL
   lines are capped at 5, followed by `… N more in <report>`. Colour appears only on a terminal,
   and `NO_COLOR` turns it off.
2. **Secret files are scanned live, every time**, with the audit's own section-6 rules. The rules
   moved to `security/lib/loose-files.sh` (`loose_scan`), which both section 6 of
   `security-audit.sh` and `maintenance-status` call, so there is one copy of the rules. A fixed
   file disappears at once instead of at the next Sunday audit. Audit section 6 is skipped among
   the report lines, because the live scan replaces it.
3. **Every new terminal runs it** (`--quiet`: silent when nothing needs action), from a one-shot
   `precmd` hook in `shell/.zshrc`. The Claude Code SessionStart hook and `whatsup` already run it
   (D60).
4. **No email.** D60 retired it the day before, after the Gmail App Password setup failed for
   Pieter; asked again on 2026-11-10, he chose to keep it that way.

*Rejected:*
- **Reopening email.** D60's reasons still hold: an external service and a setup that did not
  work.
- **A new status-file convention** (`maint-record` writing `~/.local/state/maintenance/<job>.status`,
  read by a new command). This was planned before D60 landed. `maintenance-status` already reads
  each job's own log, so a second reader would duplicate it.
- **A cached background scan.** The live scan takes about 0.85 s after one rewrite: the repo for
  each candidate is found by walking up to `.git` in shell, and each repo gets one
  `git ls-files --others --exclude-standard` call. It was 1.9 s with three `git` calls per file.
  That is fast enough to run fresh, and a cache would show a deleted file for one more run.
- **A plain call at the end of `.zshrc`.** Output during startup breaks Powerlevel10k's instant
  prompt.

**Cost.**
- A new terminal waits about 1 s before its first prompt.
- A FAIL that is accepted on purpose stays red until it goes into a skip list. That is
  deliberate, because a warning that is always on stops being read
  ([warnings-runbook.md](warnings-runbook.md)).
- Audit FAILs from other sections still refresh only when the audit runs.

**Verified: PARTIAL.** 2026-11-10:
- **Same section-6 output.** On the real `~/dev`, the old inline code and `loose_scan` give
  identical output (11 INFO lines, `diff` empty), both before and after the speed rewrite.
- **`./test.sh` passes all 15 suites.** `bin` has 187 cases. The 11 new ones cover:
  - `--quiet` is silent when clean;
  - a loose recovery-codes file gives a `✗` line plus a count, and clears once deleted;
  - an untracked key in a repo gives a yellow `⚠`, and an ignored one is not shown;
  - red only with `FORCE_COLOR` or on a tty, and `NO_COLOR` wins;
  - audit FAILs are listed with section 6 and WARNs left out, and capped;
  - an unknown option still exits 0;
  - the `.zshrc` hook is present.
- **The `tools` suite still passes** the section-6 FAIL, INFO and FAIL cases through the shared
  scanner.
- **Live on this Mac:**
  - A real interactive zsh (`script -q /dev/null zsh -i`) printed the status line in bold red
    before the first prompt.
  - A probe file `projects/scratch/zz-recovery-codes.txt` gave a red `✗` line; after `rm`, there
    was no match.
  - `maintenance-status` takes about 1.0 s.
  - `claude/hooks/session-start.sh` run by hand at `~/dev` (`echo '{}' | …`) printed the status
    line and the `✗ audit:` detail line, with no escape codes.

NOT YET: a real new Claude Code session showing the detail lines at start, and the first
scheduled audit through the shared scanner (Sun 2026-11-15 10:00).

## D63 — `init.sh` and `run.sh` join `test.sh`, and `test.sh` checks its own coverage · 2026-11-10

**Problem.** `repo-standards.md` § Scripts asks every repo for `init.sh`, `test.sh` and `run.sh`.
This repo, which holds that standard, had only `test.sh`, and `test.sh` itself fell short:
- **The lint lists were kept by hand.** Six tracked shell scripts and `shell/.zprofile` were in no
  list. One test script (`test-dotfiles-setup.sh`) and the Docker restore test
  (`scripts/test/assertions.sh`) were run by nothing.
- **Some steps were missing.** There was no toolchain step: a missing tool showed up as a failure
  deep in a later suite. No step scanned the tree itself.

Pieter asked for a comprehensive `test.sh` and a good `init.sh` and `run.sh`.

**Decision.**
1. **`test.sh` gains three suites.** They run first, and every suite still runs after a failure:
   - **`toolchain`**: the required tools are present, and git is 2.54 or newer.
   - **`coverage`**: every tracked or untracked-unignored shell, zsh and Python file is in exactly
     one lint list, or in `LINT_EXEMPT` with a reason. Every list entry exists. Every
     `scripts/test-*` is run by a `run_suite` line, or is in `MANUAL_TESTS` with the command that
     runs it.
   - **`scan`**: `security/gate.sh scan-tree`.

   Older scripts are shellchecked at `-S warning` (the standard's floor) in a second list. That
   took fixing three real warnings: an unguarded `cd`, an unquoted `@{u}`, and two unused
   variables. The Docker restore test runs only under `--docker`; without it, the summary lists it
   as skipped. A new suite `entry` tests `init.sh` and `run.sh`.
2. **`init.sh`** installs missing test tools with Homebrew (the list CI installs) and never
   upgrades. It then checks git's version, `private/`, and the gate (`gate.sh status`), and smoke-runs
   `./test.sh toolchain`. It is idempotent, and `--check` installs nothing. It never installs the
   gate or edits git hook config (CLAUDE.md hard rule), and it never restores dotfiles into
   `$HOME`, which stays the deliberate `sync-dotfiles.sh restore`.
3. **`run.sh`** wraps scripts that exist: `status` (the default: warnings, gate, dotfiles drift),
   `warnings`, `test` (`exec ./test.sh "$@"`), `lint`, `format` (ruff format over test.sh's
   `PYTHON_FILES`), `audit` (`--quick --no-notify`), and `doctor` (`test-dotfiles-setup.sh`). It
   has no `build`, because nothing here compiles.

*Rejected:*
- **Making `init.sh` the machine bootstrap** (restore, Brewfile, extensions). Restore overwrites
  `$HOME`, so it stays an explicit step in README § Quick Start; `init.sh` is about working on the
  repo.
- **`ruff format --check` as a test step.** 10 Python files would be reformatted today. Enforcing
  it means one reformatting commit first; it is left to `./run.sh format` and an open item.
- **A full shellcheck (default severity) of the older scripts.** Their remaining notes are SC2015
  `A && B || C` in test assertions, which is style, not a bug; the standard's floor is
  `-S warning`.
- **Changing `ci.yml` to call `./init.sh`.** CI already installs the same list and runs
  `./test.sh`; a CI change is outward-facing and not needed for this.

**Cost.** `test.sh` grew by about 2 s for the scan and the coverage walk. The coverage guard makes
adding a script a two-line change (the script, plus its list entry), by design. `sed -i ''` in the
`entry` suite is BSD syntax, like the rest of this macOS-only repo.

**Verified: PARTIAL.** 2026-11-10:
- **`./test.sh` passes 19 suites**, with `restore` listed as skipped (needs `--docker`):
  - `coverage` reports 61 scripts, all linted.
  - `shellcheck` covers both lists.
  - `entry` passes 19 cases. They include: `--check` reports a missing gitleaks and never calls
    the stub brew; without `--check` only the missing tool goes to `brew install`; the idempotent
    ready run installs nothing; `run.sh test --help` is byte-identical to `test.sh --help`; and in
    a copy of the tree, a planted unlisted script, an unrun test and a dead list entry each fail
    coverage by name.
- **Live:** `./init.sh --check` reports `ready` (exit 0), `./run.sh status` exits 0, and
  `scripts/test-dotfiles-setup.sh` gives 70 passed, 0 failed, 5 warnings.

NOT YET: `./test.sh --docker` (needs `colima start` and a debian image pull), and the coverage,
scan and toolchain suites in CI.


---

## D64 — `pwd-gen`'s default symbols are the eight that website forms accept · 2026-11-12

**Problem.** D38's default symbol set was `!@#$%^&*()-_=+[]{}:;,.?`, 23 characters. Some website
password forms reject brackets, braces, parentheses, `;`, `:`, `,`, `?`, `^`, `&`, `=` or `+`, so a
default password could be refused and had to be regenerated with a hand-typed `--symbols`. Pieter
asked for one basic password that works on websites: 20 or more characters, special characters,
easy to copy and paste.

**Decision.** `DEFAULT_SYMBOLS` is `!@#$%*-_`. Nothing else changes: 20 characters, each of lower,
upper, digit and symbol guaranteed by redraw, exact entropy on stderr. The output stays one token
with no space, quote, backslash or bracket, so it pastes into a form, a shell or a `.env` file
unescaped. The default drops from 128.1 bits (85-character alphabet) to 122.4 bits (70). The wide
set is still one flag away: `--symbols '!@#$%^&*()-_=+[]{}:;,.?'`.

**Rejected.** *A `--web` flag beside the old default*: a website account is the common case, and
the common case should need no flag. *Keeping the wide set*: 5.7 bits buy nothing at this
strength, and a refused password costs a second run. *No symbols by default*: many sites demand
one. *A longer default to win the bits back*: some sites cap at 20; `-l 24` gives 147.0 bits where
allowed. *New modes (PIN, grouped, machine secret) and the hyphenated-word fix*: offered and
declined for now; the hyphen cause is recorded on the flaky-test item in `TODO.md`.

**Cost.** 5.7 bits on the default. Anyone who relied on the wide set must pass `--symbols`. With 8
symbols in 70, a password often holds only one or two of them.

**Verified.** 2026-11-12: `./test.sh pwdgen` → `Ran 25 tests … OK`, including the literal
`entropy: 122.4 bits (20 chars, 70-symbol alphabet` and the new
`test_wide_symbol_set_still_available` (20 draws within the wide set, `128.1 bits … 85-symbol`).
`./test.sh ruff` → `clean (10 files)`. Live: `pwd-gen` → `entropy: 122.4 bits (20 chars,
70-symbol alphabet, every class present)`; `pwd-gen -n 200 -q | grep -c '[^A-Za-z0-9!@#$%*_-]'` →
`0`, every line 20 characters. Not run live: `--copy`, whose code is unchanged and which would
overwrite the clipboard; the suite covers it against a fake `pbcopy`.

---

## D65 — `pwd-gen` never draws a word that contains the separator · 2026-11-12

**Problem.** The EFF large wordlist holds four hyphenated words (`drop-down`, `felt-tip`,
`t-shirt`, `yo-yo`) and the passphrase separator defaults to `-`. A six-word passphrase that drew
one read as seven words. It also made `./test.sh pwdgen` flaky (seen once, 2026-11-04):
`test_passphrase_from_shipped_list` split on `-` and expected six parts, and
`test_separator_flag` asserted the output held no `-`.

**Decision.** `load_wordlist` leaves out every word that contains the separator in use, before
the size floor and the entropy line. With the default that is 7772 words, 12.9 bits each, 77.5
for six; with `--sep .` all 7776 stay. A list that falls under 1024 words this way exits 1 and
names how many were left out. The rule holds for any `PWD_GEN_WORDLIST` and any `--sep`.

**Rejected.** *Deleting the four words from `config/pwd-gen/wordlist.txt`*: the file is the EFF
list with "nothing else changed" (`bin/README.md` § Attribution), and it would not help a custom
list or another separator. *Another default separator*: `.` or `_` only moves the collision to a
different list, and `-` is the easiest to type. *Fixing only the two tests*: the passphrase would
still read as the wrong number of words. *An empty `--sep`*: joined words can be ambiguous too,
but nothing can be left out for it; unchanged, and not handled here.

**Cost.** 0.004 bits on a six-word default passphrase. The entropy line now says `7772`, which
differs from the list's 7776 and is explained in `--help`.

**Verified.** 2026-11-12. Before the fix, 200 six-word passphrases from a list of 1024 plain and
1024 hyphenated words: 197 split into 7–12 parts. After: `200` split into `6`. Shipped list,
`pwd-gen -w 6 -n 20000`: all 20000 split into 6 parts, `entropy: 77.5 bits (6 words from 7772,
EFF large wordlist)`. `scripts/test-pwd-gen.py` 15 runs in a row → 0 failures; `./test.sh pwdgen`
→ `Ran 28 tests … OK`; `./test.sh ruff` → `clean (10 files)`.

## D67 — Every `test.sh` says what it runs, in one colour scheme · 2026-11-12

Numbered 67 because D66 is taken on the unmerged `claude-md-reach` branch.

**Problem.** Of 100 `test.sh` files under `projects/` and `templates/`, 43 used colour, 30 of
those checked for a terminal, and none honoured `NO_COLOR`. Three runner dialects were in use
(`run_step`, `check`/`ok`/`bad`, `run_suite`). The best of them printed `▶ deps` and nothing more
until the next step: not the command, not what the step proved, not that it had finished.
`dotfiles/test.sh` and `german-industry/test.sh` wrote escape codes into pipes.

**Decision.** `repo-standards.md` § Scripts gains two rules. *`test.sh` says what it runs*: a
header with the step's name and a one-line statement of what it proves, the command (unless it is
a shell function), a result line with the time and the step's own last line of output, the log
path and a rerun command on failure, a closing table with counts and total time, `--list`, and
`./test.sh <step>`. *Colour means one thing each*: bold cyan header, dim detail, green pass, bold
red fail, yellow skip, switched once by `NO_COLOR`, `FORCE_COLOR`, `GITHUB_ACTIONS` and
`[ -t 1 ]`. Descriptions sit in one `step_what` function, so the call sites did not change. Logs
are kept when a step fails and deleted when all pass.

**Rejected.** *A shared library sourced from `dotfiles`*: the self-contained rule stands, a
clone and CI must run `./test.sh` unchanged, so the block is copied. *A description argument at
every `run_step` call*: `skip_step` calls would need the same string a second time, and `--list`
would have nothing to print for a step behind a flag. *Converting all 100 files now*: 57 have no
runner at all, and forks, upstream clones and do-not-touch repos stay out; a repo is converted
when its `test.sh` is next touched. *Streaming output in the captured runner*: a green run would
be hundreds of lines again; the two `py-fastapi` templates and `dotfiles/test.sh` already
streamed and keep doing so, without the last-line summary.

**Cost.** The runner block is about 60 lines, copied into each script, and can drift between
copies. Nothing checks a repo's `test.sh` against the rule yet (`TODO.md`). Under GitHub Actions
the captured runner now emits colour, where before it did not.

**Verified.** 2026-11-12. `/bin/bash -n` and `shellcheck -S warning` clean on all eleven changed
scripts (`dotfiles/test.sh` at default severity). Real runs: `templates/ts-web/minimal-mvp`
`./test.sh --ci` → `All checks passed  12 step(s), 2 skipped`; `node-express/minimal-mvp` → `13
step(s), 2 skipped`; `vercel-stack --ci --offline` → `18 step(s), 5 skipped`. `NO_COLOR=1
FORCE_COLOR=1 ./test.sh cli | grep -c $'\033'` → `0`; `FORCE_COLOR=1` through a pipe shows the
codes. Every converted script: `--help` exits 0, `--list` exits 0, an unknown flag and an unknown
step name exit 2. `dotfiles` `./test.sh` (522s): 18 of 19 suites pass; `docs` fails two `synced:` checks
because the live `~/dev/CLAUDE.md` and `~/.claude/CLAUDE.md` are the `claude-md-reach` copies,
which this branch does not hold (`claude/dev-CLAUDE.md` is unchanged here). NOT YET green end to end: `ts-web/production-ready` and
`node-express/production-ready` fail `format` (prettier on `CHANGELOG.md` and
`docs/DECISIONS.md`), `rn-supabase` fails `lint` (an eslint import-resolver error), and
`forparents`, `german-industry` and both `py-fastapi` templates have a venv whose interpreter
(Python 3.14) is gone. None of these causes is in `test.sh`; all are in `~/dev/TODO.md`.

## D69 — One launchd register, checked weekly · 2026-11-13

Numbered 69 because D68 is taken on the unmerged `claude-md-reach` branch.

**Problem.** Launch agents on this Mac come from at least four places: plist copies in `macos/`,
templates inside project repos rendered by an `install` subcommand, an installer script outside
any repo, and apps or `brew services` that write their own. `docs/system-overview.md` named two of
them. Nothing recorded an install, a change or a removal, so drift went unseen. On 2026-11-13 two
written agents had never been installed, and three installed plists no longer matched their
copies in `macos/`. Pieter, the same day: "anytime launchd changes, that should be documented
somewhere."

**Decision.** One register, `private/registers/launchd.md`: a row per agent in
`~/Library/LaunchAgents`, ours and third-party, with its trigger, what it runs, the source of its
plist, whether it should be installed, the date of its last change, and the decision it points
to. Changes get a dated line below the table. Every install, change or removal updates it in the
same session (a hard rule in `~/dev/CLAUDE.md`). `scripts/audit/60-launchd.sh` compares the
directory with the register on every `dotaudit`: WARN for an unrecorded install, a recorded agent
that is missing, or one installed against the register; INFO when an installed plist differs from
its source.

**Rejected.** *A public `docs/launchd.md`*: agent labels and paths show personal data flows and the
backup layout, which this repo keeps out of public view (the same reason as BACKUP.md D2). *A
section per repo, with no central list*: nothing then sees the whole machine, and app-installed
agents belong to no repo. *Generating the register from `launchctl list`*: that would record what
is there, not what should be, and the check would have nothing to compare against.

**Verified.** `./scripts/test-dev-audit.sh` → 100 passed, 0 failed, including 8 new cases for the
four WARNs, the drift INFO, a template not compared, and a missing register. On this Mac
`dev-audit.sh --only launchd --no-report` → 0 WARN, 2 INFO (`launchd-source-drift` on two agents
whose `macos/` copies are stale; open in `~/dev/TODO.md`). `./test.sh`: every suite passes (coverage, shellcheck and entry after the module joined the `sh` lint list), except `docs`, which already failed before this change. That failure is the `synced` check: `~/dev/CLAUDE.md` and `~/.claude/CLAUDE.md` differ from their `claude/` sources (unmerged branch work, `~/dev/TODO.md`).


## D70 — A daily markdown report of what the jobs did and what work was done; local, backed up by the nightly `~/dev` sync · 2026-11-14

**Problem.** Each scheduled job writes its own log: the docs backup, the convos pipeline, the
weekly audit and cleanup, `rcdev`. `maintenance-status` (D60, D62) flags failures at session
start, but nothing says what was *done* on a given day, and nothing covers the administrative work
around it: decisions written, TODO items opened and ticked, changelog lines, register changes,
commits, Claude sessions. Pieter, 2026-11-14: the maintenance scripts and launchd should produce a
daily report of work done, as a local file and a notification, backed up to a Google Drive folder,
covering every `com.pieterdejong` job, git work and Claude sessions, with the emphasis on
administrative work; in markdown, his default format for communication.

**Decision.**
- `scripts/daily-report.py` (stdlib Python) writes `~/dev/audit-reports/daily/daily-YYYY-MM-DD.md`
  and a `.json` beside it (mode 600, directory 700). The markdown is rendered from the JSON, so
  the two can't disagree. Launch agent `com.pieterdejong.dailyreport` runs it daily at 07:00,
  after the 03:00 backup, and it ends with a counts-only `notify-local` notification.
- Sections: Needs action, Scheduled jobs (one row per agent in the launchd register, D69),
  Administrative work, Git work, Claude sessions.
- The window runs from the previous report, so a missed day is covered by the next run.
- Administrative work is a diff against the previous run's snapshot of checkbox, decision,
  `[Unreleased]` and register-change lines. `~/dev` itself is not a git repo, and uncommitted work
  counts too.
- What counts as needing action:
  - a failed or missing job;
  - a finding from a run inside the window;
  - today's commits not yet on GitHub.

  Standing dirty or unpushed state is only counted, because the weekly `dotaudit` already reports
  it.
- **Drive:** no new upload code. `~/dev/audit-reports/` is already in the nightly `dev` target of
  `~/docs/.backup/backup_docs.py`, so each report reaches
  `gdrive:Backups/dev-backup/audit-reports/daily/` at the next 03:00 run, versioned and
  hash-checked.
- **Privacy, by construction:**
  - no git command runs in a `skip:` repo, and the owner of each remote is read from
    `.git/config`, not git;
  - no file names from the backup report, and no transcript content: Claude sessions are counted
    from modification times only;
  - nothing is written inside a git repo, and no private name is hard-coded: the register and the
    skiplist supply them at run time.
- `maintenance-status` shows `daily report Nd ago: N to act on`, and `overdue` after 2 days. The
  job's exit 1 means "something to act on", so it is left out of the "last run failed" check, like
  the audit's.

**Rejected.**
- *Email or a Claude Docs page:* D60 retired email, and both would send the report off the Mac.
- *An immediate `rclone copy` from this repo:* that would put Drive code and a remote name in a
  public repo, and uploads belong to `~/docs/.backup`. The cost of the alternative is a lag of
  about 20 h, accepted.
- *Folding it into `maintenance-status`:* that runs per session, not per day, and keeps no
  record.
- *Reading admin work from `git log -p`:* it misses `~/dev/TODO.md` and `~/dev/SESSIONS.md` (not
  in git) and anything not yet committed.
- *Flagging every dirty or unpushed repo daily:* that was 61 and 25 repos on the first run. The
  same list every day stops being read.

**Cost.**
- The snapshot heuristics are text-based. A TODO tick that also rewords the line is paired with
  the vanished open item, which is usually right.
- A decision is a `##`/`###` heading or a `| D… |` table row in a `DECISIONS.md` or
  `design-decisions.md`.
- The first run records a baseline and can only report decisions dated inside its window.
- About 6 s per run.

**Verified: PARTIAL.** 2026-11-14:
- `./test.sh daily`: `scripts/test-daily-report.py`, 12 hermetic cases, pass. They cover:
  - each job status;
  - a failed backup target under Needs action, with its file names kept out;
  - skip-listed and fork repos never touched by git (a recording git wrapper);
  - a TODO tick and add, a new decision with its Verified status, and a new CHANGELOG line across
    two runs;
  - transcripts counted, never read;
  - modes 600/700;
  - a dry run writes nothing;
  - writing inside a git repo is refused (exit 3);
  - an unreadable source is named, with exit 2;
  - the notification holds counts only.
- `./test.sh bin`: 191 passed, including 4 new `maintenance-status` daily cases.
- The real run gave `daily-2026-11-14.md`: 2 to act on. One is the docs-backup `dev` failure
  (12 differences); the other is today's commits not on GitHub in three repos. 111 own repos were
  scanned, 18 others left out, and the memorial repo is named only as skip-listed.
- The agent is loaded (`launchctl list` → `com.pieterdejong.dailyreport`, exit 0, 07:00).
  `dotaudit --only launchd` → 0 FAIL, 0 WARN.
- **NOT YET:** the first scheduled 07:00 run, and the report on Drive after the following 03:00
  backup (`dotfiles/TODO.md`).

## D71 — `maintenance-app`: a local web app over the daily reports, stdlib only · 2026-11-14

**Problem.** Pieter asked for a local web app that visualises the daily reports. A markdown file a
day shows one day; trends and the per-job history need a view across days.

**Decision.** `bin/maintenance-app` starts `scripts/maintenance-app.py`, a stdlib
`ThreadingHTTPServer` on `127.0.0.1`, on any free port by default (`--port N` to pick one). A
fixed default (8765) was tried first and was taken by another local server, and with a fresh
token every run a fixed port buys nothing. It prints the URL and opens it in the browser.

- **Pages:**
  - `/` shows the latest day's tiles and Needs action (ticks kept in local storage), a job grid of
    jobs × the last 30 days, and the trends: administrative work and activity per day;
  - `/day/<date>` shows that day's markdown, rendered escape-first, and `/day/<date>.md` serves it
    raw;
  - `/live` shows today so far: `daily-report.py`'s collector runs in memory and writes nothing;
  - `/dashboard` is the weekly `dashboard.html`;
  - `/api/…` serves the same data as JSON.
- **Reuse:** charts, escaping and CSS come from `audit-dashboard.py`, loaded with `importlib`.
- **Guards:**
  - loopback bind;
  - a per-run token: in the opened URL once, then an HttpOnly SameSite=Strict cookie, and 403
    without it;
  - a Host-header allowlist against DNS rebinding;
  - day paths must match `YYYY-MM-DD`, so nothing outside the reports is served;
  - every report string is escaped;
  - a CSP of `default-src 'none'`;
  - no POST, and no handler writes.
- It runs on demand: there is no launch agent, so there is no register row.

**Rejected.**
- *A project from `templates/ts-web` (Vite + React):* npm dependencies, exact pins, lockfile, CI
  and a repo of its own, for one local page that a stdlib server already serves (`supply-chain.md`
  § adding dependencies).
- *Extending the static `dashboard.html`:* it is rebuilt weekly by the audit, has no live view,
  and one page can't hold per-day detail.
- *Serving the reports directory as static files:* that would expose every report and
  `dashboard.html` path without the token check or the day-path allowlist.

**Cost.** History starts with the first daily report: there is no backfill from older logs. Trends
need two days. `/live` takes about 6 s, the collector's time.

**Verified: PARTIAL.** 2026-11-14:
- `./test.sh app`: `scripts/test-maintenance-app.py`, 12 cases against the real server on a free
  loopback port, pass. They cover:
  - the pages render;
  - a `<script>` commit subject and Needs-action line come back escaped;
  - a missing or wrong token gives 403, and the token in the URL becomes an HttpOnly
    SameSite=Strict cookie with a 303;
  - a foreign Host gives 403 (`localhost:<port>` is allowed);
  - `..`, encoded `..`, malformed and unknown days give 404;
  - the CSP, `nosniff` and `no-store` headers are present;
  - POST gives 501;
  - `lsof` shows `127.0.0.1` only;
  - the reports directory is unchanged afterwards.
- **NOT YET:** the four views checked in the browser over the real report (`dotfiles/TODO.md`).

## D72 — Backups are listed per target in a register, and shown in the daily report and `maintenance-app` · 2026-11-15

**Problem.** Pieter asked for the backups to be documented "the same way we document launchd
processes in a local web app". The daily report showed the nightly backup as one launchd job with
its targets squeezed into one Result cell, and backups that run by hand or once did not appear at
all. A target that never ran, or a provider whose remote was never configured, was invisible.

**Decision.** The same three pieces as launchd (D69, D70, D71):
- **Register:** a `## Targets` table in the private backup-state register, one row per target:
  source, destination, encrypted, schedule (`daily HH:MM`, `manual` or `once`), runs via, verify,
  and the state file the backup script writes per target. It sits next to the existing
  coverage-by-source table rather than in a new register, so one file says what is backed up.
- **Report:** `daily-report.py` reads that table (`BACKUP_REGISTER` overrides the path) and each
  target's state JSON, and only `ok`, `dry_run` and `finished` from it. It never reads a log or the
  log path, so no file name reaches the report. Status is `ok`, `failed`, `stale` (a scheduled
  target whose last real run is over 36 h old), `missing` (scheduled, never ran), `dry run`,
  `manual` or `once`. `failed`, `stale` and `missing` go to Needs action. The report gains a
  `## Backups` table, `backups` in the JSON, and backup counts in the summary line. A missing
  register is named under `incomplete`, as the launchd one is.
- **App:** `maintenance-app` gains a *Backups ok* tile, a table of the latest day's targets and a
  targets × 30 days grid. `job_grid()` takes a key (`jobs` or `backups`) rather than being copied.
  Reports from before this decision have no `backups` key and render "None recorded yet".

The backup script also learned to fail loudly when a target's rclone remote is not configured
(`rclone listremotes`): it syncs nothing for that target, notifies, and records the failure, so the
report shows `failed` rather than a silent gap.

**Rejected.**
- *A separate `backups.md` register:* the coverage table already lives in backup-state, and two
  backup registers would drift.
- *Parsing the backup's `latest.md` report per target:* a `--target` run overwrites it with one
  target, and it is a rendering, not state.
- *Reading the rclone logs:* they hold file names (D27 privacy rule).
- *One launchd row per target:* they are one agent; the register would no longer match
  `~/Library/LaunchAgents`, which `dotaudit --only launchd` checks.

**Cost.** A target added to the backup script but not to the register is not shown. That is the
same rule as launchd: add the row in the same session as the target.

**Verified: PARTIAL.** 2026-11-15:
- `./test.sh daily`: 14 cases pass, two new. One builds a register with every status (ok, failed,
  stale, dry run, missing, manual), a `## Scheduled jobs` table that must not be read, and state
  files whose log path holds a marker that must not appear. The other covers a missing register.
- `./test.sh app`: 14 cases pass, two new: the Backups section, tile, grid and escaping; and an old
  report without `backups`.
- `daily-report.py --json` over the real register lists all eight targets. Five are scheduled:
  three are `ok`, one is `failed` (a real check failure that was already reported), and the new
  target is `missing` until its remote is set up. The other three are `manual`/`once`.
- The backup script's own `test.sh` (outside this repo): 40 passed, including the
  missing-remote case.
- **NOT YET:** the Backups section seen in the browser over a real daily report (`TODO.md`).

## D73 — `notes-app`: local, read-only full-text search over the notes folder, on `maintenance-app`'s handler · 2026-11-15

**Problem.** Pieter keeps ~120 short plain-text notes in one flat folder (file name = title, no
extension) and wants them searchable in a local web app.

**Decision.** `bin/notes-app` starts `scripts/notes-app.py`:
- **Index:** every regular file under the folder is held in memory: about 0.5 MB today, so there is
  no SQLite, FTS or index file. Before each request a directory listing (path, mtime, size) is
  compared with the last one, and the index is rebuilt when it differs. Skipped: symlinks
  (nothing outside the folder is read), dot-files and folders, files with a NUL byte in the first
  8 KB, and files over 2 MB.
- **Search:** case-insensitive. Every term must match the title or the body (AND), and `"quoted
  words"` match as a phrase. Ranking is the number of terms in the title, then the most recent
  first. Results show highlighted snippets. The highlighting escapes first, then wraps matches in
  `<mark>`, so no note text is ever emitted raw.
- **Pages:** `/` (recent notes, or `?q=` results), `/n/<id>` (one note, matches highlighted) and
  `/api/search`. A note's id is the first 12 hex digits of the sha1 of its path inside the folder,
  looked up in the index, so a request path never becomes a file path.
- **Guards:** the request handler subclasses `maintenance-app`'s `App`, so the token, Host check,
  security headers, HEAD and quiet logging are the same code. Two settings moved into the server
  config for this. The cookie name is per app (`na` here, `ma` there), because cookies ignore the
  port and two apps on 127.0.0.1 would otherwise overwrite each other's token. The CSP is per app,
  because the search box needs `form-action 'self'`. The page has no script at all.

**Rejected.**
- *SQLite FTS5:* an index file to keep in sync, a write path, and no gain at this size; worth it
  past tens of MB.
- *A shared `localapp.py` module:* subclassing does the same with a two-line change to
  `maintenance-app` and no new file.
- *Editing notes in the browser:* that would put a write path into a tool whose guarantee is that
  it writes nothing. Pieter chose read-only.
- *`grep` on every request:* it can't rank by title, and it needs a subprocess per query.

**Cost.** The whole folder is read on any change, which is fine at this size. Notes in another
encoding are decoded as UTF-8 with replacement characters.

**Verified: PARTIAL.** 2026-11-15:
- `./test.sh notes`: 21 cases pass. The fixture folder has a colon, question mark, double space,
  parentheses and non-ASCII in names, a nested folder, a dot-file, a binary file, a symlink out
  and a note holding `<script>`. The cases cover:
  - search ranking, AND, phrase, case and Unicode;
  - the symlink target never indexed;
  - every awkward name opening by id;
  - escaping on every page;
  - `..` and raw names giving 404;
  - token and cookie name (the `ma` cookie is refused), Host, CSP, POST 501 and the loopback bind;
  - a note added while the app runs being found, and the folder unchanged.
- `./test.sh app` still passes after the handler change.
- Over the real folder: 123 notes indexed, 403 without the token, results for a word and for a
  phrase, and the folder's names, mtimes and sizes unchanged.
- **NOT YET:** used in the browser (`TODO.md`).

## D74 — Personal data never goes into git: a root hard rule, the gate, dotaudit and the global gitignore · 2026-11-15

**Problem.** Pieter: "make sure to never let data go into git … ensure we have captured that in
our root CLAUDE.md instructions." The data tiers (security §1) said where private data sets live,
but the root `CLAUDE.md`, the file every session reads, had no hard rule for it. Nothing enforced
it either: the gate blocked keys and credential files, dotaudit had `tracked-media` but nothing for
data, and the global gitignore had no data entries. The same session had a near-miss: a
`notes-app` test fixture briefly held real note titles in this public repo. A screen of every
real title against the diff caught it before any commit.

**Decision.** Four layers, each one cheap:
1. **Hard rule** in `claude/dev-CLAUDE.md` (copied to `~/dev/CLAUDE.md`): personal data (notes,
   exports, messages, contacts, recordings, databases, `originals_read_only/` and anything
   derived) never goes into git, private repos included. It reaches Drive through the `~/dev`
   backup's `dev-includes.txt`. Fixtures are invented, names and titles included. The staged
   paths and diff are checked before every commit.
2. **Gate** (`patterns.sh` `GATE_FILE_RULES`, commit and push, every repo):
   `personal-originals` for `originals_read_only/*` at any depth; `personal-data-store` for
   `NoteStore.sqlite`, `chat.db` and their `-wal`/`-shm` files.
3. **dotaudit `tracked-data`** (`20-policy.sh` `check_data`, patterns in `patterns.sh`):
   - FAIL for tracked originals (`originals_read_only/`, `originals/`) and those stores;
   - WARN for `.sqlite`, `.sqlite3`, `.db`, `.jsonl`, `.mbox`, `.vcf` and `.ics`, except under
     `test(s)/`, `fixture(s)/`, `testdata/` or a `test_*` name.
4. **Global gitignore** (`git/.gitignore_global`, symlinked as `~/.gitignore_global`): the same
   originals and stores. This doesn't change the backup: `dev_filelist.py` collects
   `dev-includes.txt` paths with an explicit `--exclude`, without `--exclude-standard`.

**Rejected.**
- *Blocking every `*.db`/`*.sqlite` in the gate:* app schemas and public-statistics test DBs are
  legitimate (one exists in a repo today). A WARN that names them is enough.
- *The rule in memory only:* memory is per machine and per tool. The root file reaches every
  Claude session under `~/dev`, and through `AGENTS.md`, Codex.
- *Matching the singular `original/` too:* it is a common, generic folder name, and the one
  personal store using it is being renamed (inotes decision 8).

**Cost.** A store under another name (say `export.jsonl`) is only a WARN, not a block. The gate's
patterns are names, not contents.

**Verified: PARTIAL.** 2026-11-15:
- `./test.sh gate` passes. The cases block `originals_read_only/a.txt`,
  `x/originals_read_only/objects/ab/cd`, `NoteStore.sqlite`, `x/NoteStore.sqlite-wal`,
  `chat.db` and `y/Messages/chat.db-shm`, and allow `docs/originals.md`,
  `originals_read_only.md` and `notes/chat.dbx.md`. A first draft with `chat.db*` blocked that
  last file, and the case caught it.
- `./test.sh dotaudit` passes, with 5 new `tracked-data` cases: FAIL names the original and the
  store; WARN names a `.SQLITE` and a `.vcf` but not a `tests/fixtures/` DB, a `test_*` DB or
  `originals.md`; the clean repo stays silent.
- `./test.sh docs` passes: the Enforcement row is in, and `~/dev/CLAUDE.md` is in sync.
- Over the real workspace, `dev-audit.sh --only policy` gives 0 `tracked-data` findings, as the
  read-only scan predicted.
- The `~/dev` backup list is the same 63,236 files before and after the global ignore (sorted
  compare).
- `git check-ignore` ignores `x/originals_read_only/a` and `y/NoteStore.sqlite-wal`, and not
  `y/chat.dbx.md` or `originals.md`.
- **NOT YET:** `codex-agents-sync`, which the root file says to re-run after editing it, does not
  exist anywhere in dotfiles, so Codex's `~/.codex/AGENTS.md` was not rebuilt (`TODO.md`).

## D75 — `mobile-vetting`: a Claude skill with a scripted mobile audit, kept in dotfiles · 2026-11-16

**Problem.** Pieter: "any web app needs to be fully vetted for mobile compatibility." Only one
project (eu27-data-sovereignty, its #92) ran phone viewports in its tests; every other web project
had no mobile check, and "done" for UI work meant a desktop look.

**Decision.**
1. **A personal Claude skill**, `claude/skills/mobile-vetting/`, symlinked to
   `~/.claude/skills/mobile-vetting`. It's version-controlled and copyable, like the hooks, which also
   run in place from dotfiles.
2. **The check is a script**, `scripts/mobile-audit.mjs` (Playwright, `@playwright/test` pinned
   exactly). It runs five devices (iPhone SE portrait and landscape, iPhone 17 Pro, Pixel 7, iPad
   Mini) plus a throttled Pixel 7 load, writes `report.md`, `report.json` and full-page screenshots,
   and exits 0 / 1 / 2. Each check id is documented with its fix in `references/checklist.md`.
   Chromium runs on the installed Chrome (the same lookup as eu27); WebKit is Playwright's own.
3. **Two layers.** The audit runs on demand against any URL. `templates/mobile.spec.ts` and
   `templates/devices.ts` carry the FAIL-level checks into a project's own suite, so CI keeps them.
4. **Real iOS Safari, when there is a simulator**: `scripts/ios-simulator.sh` screenshots through
   `xcrun simctl`, and exits 3 (skipped) without one.
5. **Turned on by a hard rule** in `claude/dev-CLAUDE.md`, not only by the skill's description: a
   change to web UI is not done until the audit exits 0 and its table is in the summary.

**Rejected.**
- *A checklist only:* it can't be repeated, and "looks responsive" is a statement, not output.
- *Lighthouse:* it covers one device per run, its scores are noisy, and it misses the iOS-specific
  defects (focus zoom, safe areas, body-as-scroller) that cause most of the real breakage.
- *The skill under `~/.claude/skills` only:* not backed up, and nobody else can copy it.
- *Wiring the symlink into `init.sh`:* `init.sh` deliberately never writes into `$HOME`. The
  restore script is the place (`TODO.md`).
- *Pinning `@playwright/test` 1.62.1 to reuse the cached WebKit build:* the projects pin 1.63.0. One
  78 MB WebKit download keeps the skill on the same version as the projects.

**Cost.** WebKit stands in for iOS Safari, so the simulator pass, or a person, is still needed for
browser bars and the keyboard. The checks are heuristics. Each exemption (inline links, the WCAG
2.5.8 spacing exception, scroll containers, `@media (hover: hover)`) has a fixture that must stay clean.

**Verified: PARTIAL.** 2026-11-16:
- `./test.sh mobile` passes 108 cases. They cover the static checks (pin, lockfile, frontmatter,
  check ids documented in both directions, named paths, the symlink), `ios-simulator.sh` against
  five stub-`xcrun` setups, and the audit over 11 invented fixture pages. Pages that must pass:
  `good`, `edge` (every exemption) and `rounding`. Pages that must fail with named ids: `bad`,
  `scroller`, the four viewport and zoom pages, a 404, an unreachable server, and usage errors. The
  template spec also runs in Playwright's runner: 25 passed on `good`, 25 failed on `bad`.
- Mutation sweep: one check or exemption disabled at a time, 27 mutants, with the suite run on each.
  26 were caught. The first pass had two survivors that pointed at real gaps, and fixtures were
  added for them: no page lacked a viewport tag, and the inline-link exemption never decided a
  case, since spacing alone passed every inline link. Three "kills" in the first pass were void (the
  pattern held the sweep's field separator) and were re-run. One survivor stays, as an equivalent
  mutant: the source-text fallback for `env(safe-area-inset-*)` is redundant in today's WebKit and
  Chromium, which keep `env()` when they serialize a rule.
- Real runs on two of Pieter's web apps. The first runs showed false positives: tables in scroll
  containers, footnote links in a `<sup>`, 24 px links laid out at 23.99, hover lifts read as
  reveals, and Vercel Analytics 404s on a local preview. Each one became an exemption with a
  fixture. Reading the screenshots then turned up two defects that no check caught (words split
  mid-word, and the page scrolling inside `<body>`), and those became `word-split` and
  `body-scroller`. The remaining findings were confirmed by reading the DOM. They're in the
  projects' TODO entries, not fixed here.
- The full `./test.sh` run passed 22 of 23 suites, with `restore` skipped (it needs `--docker`).
  `shellcheck` failed on two of the new test's description strings that began with `~` (SC2088).
  They were reworded, and `./test.sh shellcheck` and `./test.sh mobile` (108/108) passed on the
  rerun. The symlink is in place, and the skill shows up in this session's skill list.
- **NOT YET** (`TODO.md` § Tooling): the simulator pass on a real simulator (none installed); CI
  installing the browsers, so its audit cases don't skip; the symlink in `sync-dotfiles.sh
  restore`; a fresh session triggering the skill unprompted.

## D76 — Every own project is tested weekly against latest stable, in a throwaway clone; the pins stay put · 2026-11-16

**Problem.** Pieter asked for the maintenance jobs to always test the projects against the latest
stable packages. D55 covers only the eight curated templates. Roughly fifty own repos with a
manifest and a `test.sh` drifted with nothing watching, and a breaking major showed up only when
someone did the bump by hand. Pins are exact by rule (`supply-chain.md`), so "test against
latest" can't mean letting the versions float.

**Decision.**
- `scripts/latest-deps.py` (stdlib Python). It reuses `template-versions.py`'s registry
  lookups, classes, holds and npm/PyPI bump code by importing that file. For each project in
  scope it makes a `git clone --shared` of the committed HEAD under `~/Library/Caches/latest-deps`.
  It runs the project's `./init.sh` (or `npm ci`, or a `.venv` plus `pip install`) and
  `./test.sh` as pinned, then bumps every exact npm and PyPI pin to latest stable and runs both
  again. If that fails and majors are among the bumps, it starts over with patch/minor only.
  Then it deletes the clone. The project and its `.git` are never written to.
- Verdicts: `ok`, `ok-patch-minor`, `broken-by-latest`, `already-failing` (the pinned run fails,
  so the latest run proves nothing), `needs-ci`, `error`, `current`, `skipped`. The report goes
  to `~/dev/audit-reports/latest-deps/latest-deps-DATE.{md,tsv}`, mode 600.
- Scope: own repos (origin owner `pieteradejong`) directly under `projects/` with a manifest and
  a `test.sh`. Always skipped: other owners, no origin, every project the do-not-touch register
  names, `scratch/`, and a private skip list (`private/registers/latest-deps-skip.txt`). Holds
  go in `private/registers/latest-deps-holds.tsv` (the D55 format, with the project in the first
  column). Both files are private because they name repos.
- `./test.sh` gets `--ci` when it accepts one, as in D55. A `test.sh` that runs the gate without
  a `--ci` flag can fail on the gate's CHANGELOG rule alone. So a failure there is reported as
  `needs-ci`, never as `broken-by-latest`. No bypass of any kind.
- Node comes from the project's `.nvmrc` through nvm. Each command has a timeout
  (`LATEST_DEPS_CMD_TIMEOUT`, 900 s) and its whole process group is killed afterwards. The run
  as a whole has a budget (`LATEST_DEPS_BUDGET`, 4 h).
- It runs as its own launch agent, `com.pieterdejong.latestdeps`, on Saturdays at 22:00. The
  Sunday audit's section 10 and the daily report read its newest report (`--summary` and verdict
  counts) and never run it.
- `--apply NAME` writes the versions that passed into the real checkout, uncommitted. That is
  all of them for `ok` and the patch/minor ones for `ok-patch-minor`. It refuses a dirty tree, a
  verdict that didn't pass, and a pin that has moved since the report. The CHANGELOG line and any
  DECISIONS entry stay with the project.

**Rejected.**
- *Committing the bumps to a `deps/latest-*` branch in each repo* (offered 2026-11-16): weekly
  commits in about fifty repos for a result a report carries just as well.
- *Check-only drift table*: it shows what is behind, not whether latest works.
- *An opt-in register, or a marker file in each repo*: a project nobody opted in would never be
  tested, and a marker means a commit in every repo.
- *A section inside `security-audit.sh`*: fifty installs and test suites would add an hour or
  more to the Sunday audit.
- *A single test run on latest, with no pinned run*: missing `.env` files, offline steps and
  integration tests would all be blamed on the bump.
- *`git worktree add`* (the first plan): it writes worktree metadata into each project's `.git`,
  including repos this job must not write to. A shared clone reads the object store and writes
  nothing.
- *Moving the shared code into a new module* (the first plan): it would churn a tested script for
  no change in behaviour. An import gives the same reuse.

**Verified.** 2026-11-16:
- `./test.sh latestdeps` → 9 offline cases OK. They cover every verdict, the skip rules
  (including a do-not-touch fixture left byte-identical), `--ci` passed only when supported, a
  timeout, holds, the real checkout and its `.git` byte-identical with an emptied cache, mode 600,
  `--summary` and its age WARN, and `--apply` refusing broken, dirty and moved pins and taking
  only patch/minor.
- `./test.sh templates` is unchanged and OK. `tools` covers section 10 with a stub. `daily`
  covers verdict counts with no project names leaking. The full `./test.sh` run passed 23 suites
  (`restore` skipped, since it needs `--docker`). Ruff failed on one unused variable in the new
  daily case. After the fix, `./test.sh ruff` and `./test.sh daily` both passed.
- Real dry run: 50 in scope, 64 skipped, each with its reason. The 9 do-not-touch repos and the
  one other-owner repo are among the skips.
- Real run on two projects (npm and PyPI): `2 ok`. `find -newer` shows nothing written in
  either project. `git worktree list` is unchanged, and the cache is empty afterwards.
- **NOT YET** (`TODO.md`): the agent installed and its first Saturday run (2026-11-21), then
  section 10 in the Sunday audit of 2026-11-22.

## D77 — Claude skills may live outside dotfiles: the workflow skills are in a private repo · 2026-11-16

**Problem.** D75 put a Claude skill in this repo, under `claude/skills/`, so that it is backed up
and others can copy it. Four more skills followed the same day (`log`, `test-sh`, `ship`,
`go-live`: the session's records, `test.sh` coverage, commit and push through the gate, deploy).
The owner wants those kept private, and this repo is public.

**Decision.** D75's rule becomes: a skill lives in a git repo and reaches `~/.claude/skills` by
symlink; *which* repo depends on whether it is meant to be copied. `mobile-vetting` stays here.
The four workflow skills live in a private repo at `~/dev/skills`, with their own `init.sh`
(creates the links, replaces nothing), `test.sh` and decision log. `claude/dev-CLAUDE.md`
§ Session workflow names `log` and `ship` at the steps they carry out, so a session that has the
skills uses them and one that does not still has the rule.

**Rejected.**
- *Keeping them here*: public, against the owner's choice.
- *Moving `mobile-vetting` out as well*: it is already published, and it passes this repo's test
  for what belongs here (someone would copy it).
- *`~/.claude/skills` only*: not backed up, as in D75.
- *Having this repo's `init.sh` or `restore` create the links*: `init.sh` never writes into
  `$HOME`, and the private repo's own `init.sh` does exactly this. Whether `restore` should call
  it is open (the private repo's `TODO.md`).

**Cost.** Skills now come from two repos, so a new machine needs both cloned and the second
repo's `./init.sh` run. Nothing in this repo tests the private skills; their repo does.

**Verified.** 2026-11-16: `~/dev/skills/test.sh` → `All checks passed  8 step(s), 0 skipped`
(shell, skills, check-ids, lint, preflight, init, repo, gate). `cmp claude/dev-CLAUDE.md
~/dev/CLAUDE.md` → identical after the edit. After confirmation: `~/dev/skills/init.sh --check`
→ four `ok`, exit 0; the repo's visibility on GitHub → `PRIVATE`; its CI and security runs →
success. `./test.sh docs` and `./test.sh claudemd` here → passed. **NOT YET** (`TODO.md`): a
fresh session loading the skills unasked; `codex-agents-sync` after the `dev-CLAUDE.md` edit.

## D78 — Expo follows latest stable and is applied unattended; the daily report lists every launchd job · 2026-11-16

**Problem.** Pieter asked for the maintenance jobs to keep Expo on the latest stable version, with
`test.sh` proving it works, and for "anything launchd" in the report. Two things fell short. First,
D55 (templates) and D76 (projects) kept Expo inside its pinned SDK major, so a project on SDK 51 or
53 was never moved. D76 also skipped range pins and reported without writing anything. On
2026-11-16, eu27's `test.sh` failed on eight Expo packages one patch behind, which nobody had seen.
Second, the daily report only knew the agents in the launchd register. Leftover jobs from
uninstalled apps were invisible.

**Decision.**
- *Expo rule* (`template-versions.py` `expo_latest`, used by both scripts): expo goes to npm's
  `latest`, a new SDK major included. Each package that release's `bundledNativeModules.json`
  names goes to the version it names. An `expo` hold row keeps a template or project inside a
  bound, for an SDK migration that isn't done yet.
- *Expo phase* in `latest-deps.py`. It runs after the D76 run on the same Saturday agent;
  `--no-expo` leaves it out and `--expo-only` runs only it. Every Expo app is covered, at the
  root or up to two levels down (`mobile/`, `apps/mobile/`), plus `LATEST_DEPS_EXPO_EXTRA`
  (default: the `rn-supabase` template). Range pins become exact. The bump is tested in a
  throwaway clone first. If that passes and the real checkout is clean, the bump is written there,
  uncommitted, and `./init.sh` (or `npm ci`) and `./test.sh` run in the checkout. On failure,
  `package.json` and `package-lock.json` are restored byte for byte (a lock the bump created is
  deleted) and set up again. It never commits. A dirty checkout gets `passed-dirty` and nothing
  is written. Report: `expo-DATE.{md,tsv}` beside the D76 one.
- *Owners and args registers* (private, because they name repos): `latest-deps-owners.txt` adds
  GitHub owners besides `pieteradejong` (eu27's organisation). `latest-deps-args.tsv` replaces the
  `--ci` guess for one project (eu27: `--no-live`, so the weekly run doesn't call production
  `/ask`, and `--ci` is an unknown option there).
- *Daily report, "All launchd jobs"*: every plist in `~/Library/LaunchAgents`,
  `/Library/LaunchAgents` and `/Library/LaunchDaemons`, with state and last exit (`launchctl
  list`, and `launchctl print system/…` for daemons, no sudo) and the program path. Needs action
  gets a job that is new since the previous report, an own agent missing from the register, and a
  job whose program no longer exists. Expo verdict counts join the latest-deps line (counts only,
  no names, as in D76).

**Rejected.**
- *Newest patch of the pinned SDK* (D55 and D76 as they were): it leaves SDK 51 on 51, which is
  not "latest stable".
- *Report-only for Expo, with `--apply` by hand* (offered 2026-11-16, recommended): Pieter chose
  unattended application. D76's no-write rule stays in force for every package except Expo's.
- *Committing the bump*: no unattended commits, as in D76. A human still reads the diff and writes
  the CHANGELOG line.
- *Applying to a dirty checkout*: it would mix an automated bump with someone's unfinished work.
- *Listing only our own agents* (the D70 table): leftovers from removed apps are exactly what it
  missed.
- *Flagging every non-zero exit of a third-party job*: vendors' jobs exit non-zero routinely, so
  that would be noise every day. The exit is shown in the table, not raised.

**Cost.** Saturday's run now writes into real checkouts. A setup step that rewrites other tracked
files is reported, not reverted, because latest-deps never runs a writing git command in a real
repo. SDK-major jumps (edgeapp 53, flowshow 51) will mostly come back `broken-by-latest` until
someone does the migration. That is the point of reporting them.

**Verified.** 2026-11-16:
- `scripts/test-template-versions.py` → 13 OK. The Expo case now expects `59.0.1` (major) from
  `latest` and the SDK-59 native modules, and the beta is never a target. With an `expo <59.0.0`
  hold it expects `58.0.22` and SDK 58's modules.
- `scripts/test-latest-deps.py` → 14 OK, 5 of them new Expo cases:
  - `applied`, with the checkout's `mobile/package.json` exact and no commit;
  - `reverted`, with the manifest byte-identical and no stray lock;
  - `broken-by-latest` (checkout byte-identical), `passed-dirty`, `current`, and a hold;
  - a range pin made exact, an extra owner, and the args register;
  - `--dry-run` cloning nothing.
- `scripts/test-daily-report.py` → 16 OK. The new case covers user agents, a system daemon read
  through `launchctl print`, a missing program, an unregistered own agent, the first run as
  baseline, and a job new on the second run. The Expo counts case leaks no names. The fixtures no
  longer read the real `/Library`.
- Real `latest-deps.py --dry-run`: 51 in scope. Expo: edgeapp `^53.0.0→58.0.25` (11 packages),
  flowshow `~51.0.24→58.0.25` (22); davec, eu27 `mobile/` and `rn-supabase` 0 bumps.
- Real `daily-report.py --stdout`: 35 launchd jobs, 6 flagged `program missing` (two Homebrew
  agents and four daemons of removed apps).
- Agent `com.pieterdejong.latestdeps` installed: `launchctl bootstrap` exit 0, `launchctl print`
  shows Weekday 6, Hour 22; the launchd register row is `yes`.
- **NOT YET**: the first unattended Saturday run with the Expo phase (2026-11-21), and its
  `expo-2026-11-21.md`.

## D79 — CI is tested in three layers: actionlint at commit, the real run status of every repo, and a canary repo for the templates · 2026-11-17

**Problem.** Pieter asked whether CI/CD can be tested for the templates and every other repo.
Nothing read what CI did. The gate and dotaudit checked that a workflow *exists*
(`no-security-ci`) and that its actions are pinned (`unpinned-action`), never that it is valid or
that it passes. A read of GitHub on 2026-11-17 found 17 of 154 own repos red on their default
branch. One of them was the `rn-supabase` template's repo, whose weekly scheduled run had failed
three Mondays in a row unnoticed. A first survey that looked only at each repo's single newest
run found 8; a newer green run of another workflow hid the rest. Six of the seven curated
template directories are not git repos, so their `ci.yml` and its `security-reusable.yml` call
had never run anywhere: they were first exercised by whichever new project was pushed from them.

**Decision.** Three layers, cheapest first.
- *Static, at every commit and push*: the gate runs `actionlint` on each changed
  `.github/workflows/*.yml` (`check_workflows`, rule `workflow-lint`). It blocks only errors the
  change **adds**, compared without line:col, the same "new offenders only" rule as
  `unpinned-dependency`. Shellcheck and pyflakes on `run:` blocks are off: style nits there are
  not broken CI. No actionlint (a CI runner, another machine): one `actionlint-missing` warning,
  never a block. dotaudit reports the existing debt as WARN `workflow-lint`. `./test.sh
  actionlint` lints this repo's workflows and, on this machine, every curated template's. Flags
  and the file pattern live in `security/patterns.sh` (`ACTIONLINT_ARGS`, `WORKFLOW_FILE_ERE`).
- *What GitHub ran*: `scripts/ci-status.py` reads, through `gh api` GETs only, each own,
  non-fork, non-archived repo's active workflows and its last 50 default-branch runs. It takes
  the newest counted run **per workflow**, ignoring cancelled and skipped, and gives the repo one
  status: `red`, `stale` (no counted run in 90 days, or never), `none`, `green` or `error`. A red
  row names the workflow, each failed job and its first failed step. The weekly audit runs it as
  section 11 (FAIL for a red security, gitleaks or codeql workflow, WARN for other red, INFO
  counts; no run dates in those lines, so a repo that stays red is not "new" every week). The
  daily report shows its counts and asks for action only on the day a new report lands. Skip-list
  `skip:` repos are left out.
- *Templates on real runners*: `scripts/template-canary.sh` copies each of the 7 non-repo
  templates the way a new project starts. It commits the copy as one orphan commit on
  `canary/<stack>-<variant>` through the normal gate, adds `'canary/**'` to the copy's
  `branches: [main]` filters (never the template's), and force-pushes that branch, never `main`,
  to a private canary repo (`pieteradejong/template-ci-canary`; refused unless `gh` says
  PRIVATE). Then it waits for every run on the commit. `rn-supabase` is left out: it is its own
  repo, its CI already runs weekly, and `ci-status.py` reads it. `--dry-run` builds and gates the
  branches and pushes nothing.

**Rejected.**
- *`act`* (run workflows locally in Docker): it differs from GitHub exactly where the templates
  could break: reusable-workflow calls, runner images, caching, `setup-*` with `.nvmrc`. A green
  `act` run would prove less than the canary, so Pieter chose the canary repo (2026-11-17).
- *One canary repo per template*: seven repos to keep at the GitHub baseline instead of one.
- *Only the newest run per repo* (the first survey): it misses a red workflow whenever another
  workflow ran later, which hid 9 of the 17.
- *Blocking every actionlint error in a touched workflow*: an unrelated edit would be held to old
  breakage; the debt is dotaudit's to report.
- *The canary as a step of the weekly audit, now*: every unattended run pushes to GitHub.
  `~/dev/CLAUDE.md` asks for confirmation before a push, so wiring it in waits for Pieter's
  standing OK and for the repo to exist (`TODO.md`).

**Verified:**
- `./scripts/test-security-gate.sh` → 212 passed, 0 failed, including 5 new workflow-lint cases:
  a job without `runs-on` blocks, an existing error does not block an unrelated edit, an undefined
  expression property blocks, a valid workflow passes, and no actionlint gives a warning only.
- `./scripts/test-dev-audit.sh` → 107 passed (`standards-bad` → WARN `workflow-lint`, `clean-repo`
  silent).
- `scripts/test-ci-status.py` → 32 OK; 14 deliberate mutations of `ci-status.py` (cancelled
  counted, `timed_out` not red, inactive or dynamic workflows counted, oldest run wins, forks
  kept, skip list ignored, never stale, `--out` refusal late, files not 600, error exits 0,
  security red as WARN, wrong step, no `--source`): every one fails the suite.
- `bash scripts/test-template-canary.sh` → 56 passed, through the real gate to a local stand-in
  remote. 14 mutations (env files or `node_modules` copied, rewrite no-op or unchecked, push to
  `main`, dry run pushes, PUBLIC repo allowed, no wait, no timeout, report 644, red exits 0,
  `.gitignore` ignored, not orphan): every one fails it (the no-timeout one by hanging, which
  CI's 20-minute job timeout ends).
- `scripts/test-security-tools.sh` → 176 passed (section 11 with a stub); `scripts/test-daily-report.py`
  → 18 OK; `./test.sh actionlint` → clean, this repo and 8 curated templates.
- Real `scripts/ci-status.py` (read-only): 154 own repos, 17 red, 5 stale, 56 none, 76 green in
  31 s. Spot-checked against `gh run list`: a red `Python CI` hidden behind a newer green
  `security` run, and a `ci.yml` that never ran on `main`.
- Real `scripts/template-canary.sh --dry-run`: 7 branches built and committed through the gate
  (16–59 files each), nothing pushed. The kept scratch repo shows `branches: [main,
  'canary/**']`, one orphan commit, the noreply author, no env file but `.env.template`.
- Full `./test.sh` (775 s): 25 of 27 suites passed, `restore` skipped (needs `--docker`). Two
  failed on this session's code and were fixed. `scan`: the gate read `${CANARY_REMOTE:-git@github…}`
  as an email address, because the `-` defeats the `^git@github.` placeholder, so the default
  remote moved into its own variable. `ruff`: an f-string without placeholders in `daily-report.py`.
  After the fix, `./test.sh scan`, `ruff` and `shellcheck` pass, as do `test-template-canary.sh`
  (56) and `test-daily-report.py` (18 OK). The other 23 suites were not rerun; neither edit
  touches them.
- **NOT YET**: the canary repo does not exist, so no template has run on GitHub. Creating it and
  the first real run wait for Pieter (`TODO.md`). Also not yet run: the first weekly audit with
  section 11 (2026-11-22), and CI on GitHub for this repo with `actionlint` installed by brew.

## D80 — The S3 media report lives in the media repo; `mac-maintenance.sh` only calls it · 2026-11-17

**Context.** Pieter asked for "a report of what is in there", meaning the S3 media archive, in a
maintenance script. Earlier the same day a read-only survey had found 55 large videos missing from the
archive, because nothing had uploaded since 2026-11-03.

**Decision.** The report is `s3-report.sh` in the private media repo, which owns the bucket, its
layout and its prices. `scripts/mac-maintenance.sh` runs it as the `S3 MEDIA ARCHIVE` section, in the
same way it runs `weekly-cleanup-check` (D46: the media logic stays in the media repo). It makes one
read-only `list-objects-v2` call and prints folder names, never file names, so the maintenance log holds
no personal titles. When the media repo is not cloned the section is skipped, and a failing report never
fails the run (no `set -e`, `|| true`).

**Rejected.** Putting the listing in this public repo: it would hard-code the bucket name and the media
layout here, and duplicate the prices kept in the media repo. Adding it to `maintenance-status` (the
session-start line): that runs on every new terminal, and an AWS call there is too slow and needs
credentials.

**Verified.** `./test.sh maint` → `mac-maintenance: all 59 tests passed` (new: the section is skipped
without the media repo, a stub report is printed in it, and a failing report leaves exit 0).
`scripts/mac-maintenance.sh --dry-run` on this Mac prints the real section (1,862 objects, 355.3 GB,
about $0.35/month at that moment). `shellcheck -S warning` is clean.

## D81 — `notes-app` always on: launchd `KeepAlive`, a fixed port and a token kept in a mode-600 file · 2026-11-19

**Context.** Pieter wants his notes "searchable [in a] local web app" at any moment. D73's
`notes-app` does the searching, but it is started by hand on a random port with a new token each
run, so no bookmark keeps working. He chose "always on" (2026-11-19). In the same session the notes
folder started syncing to the cloud on every save, a backup change recorded in the private backup doc.

**Decision.**
- The launch agent `macos/com.pieterdejong.notesapp.plist` (`RunAtLoad`, `KeepAlive`,
  `ThrottleInterval 60`) runs `notes-app.py --port 8749 --no-open --token-file
  ~/.config/notes-app/token`. Paths go through `$HOME`, as in the dailyreport plist.
- `--token-file`: the token is read from the file, or created once with `secrets.token_urlsafe(24)`
  through `O_CREAT|O_EXCL` at mode 600, in a folder made at 700. Startup is refused (exit 2, reason
  on stderr) when the file is group- or world-accessible, a symlink, or not a token.
- With a stable token the start line never prints it: a launchd log would keep it for good.
  `--print-url` prints the bookmark once, on demand.
- The guards are D73's, unchanged: loopback bind, token then HttpOnly `na` cookie, Host allowlist,
  CSP, GET/HEAD only, read-only. A long-running process only keeps the in-memory index warm. It
  still re-reads a source when its listing changes.
- Port 8749. 8765 was the first choice, but another local server already held it. 8766 also had a
  listener.

**Rejected.**
- *No token on loopback:* any local process or web page could then read the notes through the
  app (DNS rebinding is stopped by the Host check, but a local process is not).
- *A new token per start and a launcher that opens it:* every reboot would break the bookmark.
- *The token in the plist or an environment variable:* plists in `macos/` are public, and
  `launchctl print` shows the environment.
- *Port 0 and a discovery file:* a bookmark needs a fixed address.

**Cost.** One more always-running Python process, idle until a request comes in. Rotating the token
is manual: delete the file and restart the agent.

**Verified: PARTIAL.** 2026-11-19:
- `./test.sh notes` → 40 tests OK, 6 of them new: the file is created at 600 in a 700 folder,
  reused, the same after a restart, never printed, and refused at 644, as garbage and as a
  symlink; `--print-url` needs `--port`. `./test.sh app` still passes.
- Live: `launchctl print` shows `state = running`. `curl` gives 403 with no token and with a wrong
  token, and 200 with the cookie. `/api/search?q="sync test"` finds a freshly saved note. The token
  file is mode 600, and the log holds no part of the token (`grep -c` → 0).
- **NOT YET:** that the agent comes back after a reboot, and that the bookmark is used in the
  browser (`TODO.md`).

## D82 — `pwd-gen` randomness is tested: exact chi-square at a 1e-9 false-alarm rate, with power tests · 2026-11-19

**Problem.** `scripts/test-pwd-gen.py` checked the contract (lengths, classes, the entropy line)
but not the draws. A biased or replaced random source still passed every test while the entropy
line reported full strength. The 2026-11-19 review reproduced that with a `secrets.py` planted
beside a copy of the script (`TODO.md` § Tooling).

**Decision.** Three goodness-of-fit tests on the real `bin/pwd-gen`, stdlib only:
- *Characters.* One character per default password, at position `i % 20`, from 20,000
  passwords, so the samples are independent. They are tested against the **exact** expected
  distribution. Every-class rejection makes small classes more common (`!` is more likely
  than `a`), so a uniform expectation would be wrong. Chi-square over 69 df.
- *Positions.* The same samples as a 20 × 4 position-by-class table, tested for independence
  (57 df). This catches the fixed-position class guarantee D38 rejected, which the pooled test
  cannot see.
- *Words.* 40,000 passphrase words, bucketed into 64 index ranges of the filtered list, against
  uniform (63 df).

Each test rejects at chi-square > Wilson–Hilferty quantile for z = 6 (α ≈ 1e-9), so a correct
generator fails by chance about once in 10⁹ runs. Two power tests run the same checks on a
modulo-biased (`byte % 70`) generator and on fixed-position classes, and require rejection.

**Rejected.**
- *A fixed seed*: `secrets` cannot be seeded, and seeding a stand-in would test the stand-in,
  not the tool.
- *A conventional α of 0.01 or 0.001*: with three tests per run that is a flake every few hundred
  runs, and this suite has been flaky before (TODO.md, 2026-11-04). At these sample sizes the
  1e-9 threshold still rejects both known-bad generators by a wide margin.
- *Uniform per-character expectation*: wrong under the class rule.
- *Pooling all 20 characters of each password*: they are not independent under rejection, so the
  chi-square would be approximate.
- *NIST SP 800-22 or dieharder*: these test the OS CSPRNG, which is not in question. The risk
  is the code between it and the output.

**Cost.** About 3 s more for `./test.sh pwdgen` (8 s in all).

**Verified.** 2026-11-19:
- `python3 scripts/test-pwd-gen.py` → `Ran 34 tests … OK`, 6 of them new. `./test.sh ruff`
  clean.
- Against a scratchpad copy of `pwd-gen` with a modulo-biased `secrets.py` beside it, the
  character test failed (χ² 278.0, critical 165.0) and the word test failed (χ² 1,122,074,
  critical 156.0). The position test passed, which is correct because that bias is not
  positional.
- Five runs on the real tool: χ² 62.8–102.9 against 165.0 (characters) and 43.8–72.0 against
  146.8 (positions). Both sit near their df, which shows the exact expectation is right.

## D83 — `pwd-gen` hardening: isolated interpreter, pinned wordlist, clipboard cleared after 30 s · 2026-11-19

**Problem.** The goal is now written down (`docs/pwd-gen.md`): passwords that are almost impossible
to hack and easy to paste into a web form. Measured against it, the 2026-11-19 review found three
gaps. First, the shebang let a `secrets.py` beside the script, or on `PYTHONPATH`, replace the RNG,
while the entropy line still reported full strength (reproduced). Second, the shipped wordlist could
be swapped without notice. Third, `--copy` left the password on the clipboard indefinitely.

**Decision.**
- *Isolation.* The shebang is `#!/usr/bin/env -S python3 -I`. Isolated mode leaves the script
  directory off `sys.path` and ignores `PYTHON*` variables and user site-packages.
- *Wordlist pin.* The default wordlist is checked against a SHA-256 constant in the script. A
  mismatch exits 1 and names the fix (restore it with git). `PWD_GEN_WORDLIST` remains the
  deliberate way to use another list.
- *Clipboard clear.* After `--copy`, a detached `python3 -I` child sleeps `--clear-after` seconds
  (default 30; `0` never clears; the flag needs `--copy`). It then empties the clipboard **only if**
  `pbpaste` still hashes to the copied value, so anything copied since is left alone. The child gets
  only the SHA-256 on stdin, never the value, so the process list and the child's memory hold no
  password. If the child cannot start, the tool exits 1 and says the clipboard holds the password.

**Rejected.**
- *An absolute interpreter path (`/opt/homebrew/bin/python3`)*: breaks on Intel Macs and in CI, and
  `-I` closes the import hijack, which is the actual hole. A writable `python3` earlier on `PATH` is
  out of scope: an attacker who can do that can also rewrite the script.
- *Hash-checking the script itself*: the check would live in the file it checks. Git and the gate
  cover edits to `bin/pwd-gen`.
- *Clearing unconditionally*: it would wipe whatever the user copied in those 30 seconds.
- *Passing the value to the clearer*: argv is visible in `ps`, and holding the secret in a
  long-lived process is what clearing is meant to end.
- *Waiting in the foreground*: blocks the terminal for 30 s.
- *A shorter default (10 s)*: too short when the password manager or the form needs a moment to
  open.
- *Marking the copy concealed now*: needs an ObjC bridge (`osascript -l JavaScript`) and a check of
  how Universal Clipboard treats it. That is suggestion 2 in `docs/pwd-gen.md`.

**Cost.** One background Python process per `--copy`, alive for 30 s. `./test.sh pwdgen` goes from
8 s to about 17 s, because the clear tests wait for real time to pass.

**Verified: PARTIAL.** 2026-11-19:
- `python3 scripts/test-pwd-gen.py` → `Ran 44 tests … OK` (10 new). They cover: the clear after
  1 s; a replaced clipboard left alone; `0` never clearing; `ps` holding no password while the
  clearer waits; `--clear-after` usage errors; a planted `secrets.py` beside a copy ignored when run
  through the shebang; `PYTHONPATH` ignored; a changed wordlist refused; an untouched copy accepted;
  the pin matching the shipped file.
- Every behaviour was mutated once on a scratchpad copy, and its test went red: shebang without
  `-I`, pin check removed, clearer not started, clear without the hash check, value in the
  clearer's argv, default 0, modulo-biased draw. `./test.sh ruff` is clean.
- **NOT YET:** a live `pwd-gen --copy` against the real clipboard (the tests use a fake
  `pbcopy`/`pbpaste`; I did not overwrite the user's clipboard). Also not checked: whether the clear
  reaches Universal Clipboard on other devices (`TODO.md`).

## D84 — Task-finished notifications: a Stop hook for the Mac, Remote Control push for the phone · 2026-11-20

**Problem.** Pieter wants a notification on the Mac and on his phone as soon as a Claude Code task
finishes. The built-in desktop alert comes from the Notification event, which for a finished turn
fires only after about 60 s of idle (`idle_prompt`). Claude Code has no setting that pushes to the
phone on every completion; the Remote Control docs say there is "no per-event configuration" beyond
"Push when Claude decides" and "Push when actions required".

**Decision.**
- *Mac.* A `Stop` hook, `claude/hooks/stop-notify.sh`, calls `bin/notify-local "Claude Code"
  "Finished in <directory>"` on every finished turn. It never prints to stdout and always exits 0,
  so it cannot block or alter a turn. The banner carries no prompt or transcript text.
- *Phone.* `agentPushNotifEnabled` (push when Claude decides) and `inputNeededNotifEnabled` (push
  when Claude waits on you) are on, with `remoteControlAtStartup`. `claude/CLAUDE.md`
  § Notifications tells Claude to send one push at the end of each task Pieter asked for, with a
  one-line outcome and no private details.

**Rejected.**
- *A third-party push service (ntfy, Pushover) from the Stop hook.* It would fire every time, but
  each push goes to an outside service, which the privacy rules in `~/CLAUDE.md` keep to a
  minimum, and it needs an account or a secret topic. Pieter chose the Claude app route.
- *Only turns over ~30 s on the Mac.* Needs a timestamp handed from UserPromptSubmit to Stop; Pieter
  chose every turn for simplicity.

**Cost.** The phone push depends on Claude following the rule. It arrives only while Remote Control
is connected, and Claude Code skips it while Pieter is typing at the Mac. When `stop-log-check.sh`
blocks a turn to ask for log entries, the Mac can show two banners for one task.

**Verified: PARTIAL.** 2026-11-20:
- `./test.sh` → all 27 suites passed in 780 s (`restore` skipped: needs `--docker`).
- `./test.sh logs` → 285 passed, 0 failed. Four new cases: the right title and message reach a
  stub notifier, stdout is empty and the exit is 0, bad JSON still notifies silently, and a missing
  notifier never fails the turn. Two more: the hook is registered under Stop and is in the
  shellcheck list.
- `shellcheck claude/hooks/stop-notify.sh` is clean; a real run against `bin/notify-local` exits 0.
- The live `~/.claude/settings.json` has the hook and `inputNeededNotifEnabled`, and `jq` validates it.
  The live `~/.claude/CLAUDE.md` is byte-identical to `claude/CLAUDE.md`.
- **NOT YET:** a banner seen on screen and a push received on the phone in a new session.


## D85 — `~/.claude.json`: only the per-project approvals are backed up, to the private repo · 2026-11-21

**Problem.** Pieter asked for `~/.claude.json` to be backed up through dotfiles. Nothing covered
it: not git, and not the Drive backup (`~/docs/BACKUP.md` covers `~/.claude/` only). It holds the
trust prompt answers and approvals for every project, which are tedious to rebuild by hand.

**Decision.** `sync-dotfiles.sh backup` writes `sanitize_claude_json` output to
`private/claude/claude-json.json` in the **private** repo. It keeps five per-project fields:
`hasTrustDialogAccepted`, `allowedTools`, `hasClaudeMdExternalIncludesApproved`,
`enabledMcpjsonServers` and `disabledMcpjsonServers`, and only true or non-empty values. Every other
key at every level is dropped, keys are sorted, and home paths are stored as `$HOME`. `restore`
merges the export into the live file with `merge_claude_json` and never copies over it. It sets the
flags, unions the lists, keeps every other key, backs up the old file to the pre-restore folder, and
skips the merge when no `~/.claude.json` exists yet. `status` compares the sanitized live file with
the copy.

**Rejected.**
- *Copying the whole file.* 315 KB of state that changes every run: account details, user and
  machine IDs, caches, costs, session IDs, and `mcpServers` blocks whose `env` can hold tokens.
  It would be a diff on every sync, a secret risk, and would clash with a new machine's login.
- *Storing it in this public repo.* The project paths name private repos, so it goes to the private one.
- *Replacing the live file on restore.* It would wipe the new machine's login and caches.

**Cost.** The private repo is committed separately; `sync push` pushes only this repo. A running
Claude Code session rewrites `~/.claude.json`, so a restore should run with it closed. Settings
that live outside `projects` (theme, onboarding) are not kept; `~/.claude/settings.json` holds the
real settings and is already tracked.

**Verified: PARTIAL.** 2026-11-21:
- `./test.sh` → 25 of 27 suites passed in 845 s (`restore` skipped: needs `--docker`). `shellcheck`
  failed on three SC2088 `~` messages, which were fixed, and then passed. `scan` failed once and
  passed on a rerun with no change.
- `./test.sh tools` → 178 passed, 0 failed. New cases: tokens, account, IDs, costs, `mcpServers`
  and false/empty fields are dropped and paths become `$HOME`; the merge adds approvals, unions
  `allowedTools` and keeps the live keys.
- First export from the real file: 55 projects, 42 trusted, 0 `/Users/` strings. Merging it back
  into the live file is a no-op (`cmp` of sorted JSON), so the round trip is lossless.
- **NOT YET:** a real `sync-dotfiles.sh restore` on a fresh machine.


## D86 — Cleanup runs write markdown reports; RAM is reported, not purged · 2026-11-21

**Problem.** Pieter asked whether the maintenance scripts clean disk and RAM, and whether they
write reports, which he wants saved where the other reports are kept. Disk: yes. The weekly cleanup
and `mac-maintenance.sh` both clean it. RAM: nothing, apart from one "available memory" line.
Reports: only `~/.weekly-disk-cleanup.log`, which is appended to and trimmed to 1000 lines, and
`~/maintenance-YYYYMMDD.log` in `$HOME`. Neither wrote to `~/dev/audit-reports/`, where the audit,
the daily report, CI status and latest-deps write theirs.

**Decision.**
- `bin/write-report JOB TITLE RUN_FILE` saves each real run as
  `~/dev/audit-reports/JOB/JOB-YYYY-MM-DD-HHMMSS.md`, with the folder at mode 700 and the file at
  600. The report has a summary of the verdict lines, then the run in a fenced block.
- Both scripts call it after their log append and put the path in the notification. The daily
  report's cleanup row links the newest one.
- `bin/mem-report` is the one place that measures RAM. It reports the pressure level, total RAM,
  free + inactive, wired and compressed memory, swap used and the top five processes by RSS
  (executable name only). It ends in a `Memory[ (LABEL)]:` verdict line. The weekly cleanup runs
  it before and after its steps, and mac-maintenance runs it once.
- mac-maintenance also lists the ten largest top-level folders in the home folder, names only.
- The logs are unchanged.

**Rejected.**
- *`sudo purge`, scheduled or behind a flag.* It needs a password, so launchd cannot run it.
  macOS refills the freed memory within minutes. The rule is no sudo without asking. Pieter chose
  report only.
- *Replacing the logs with the reports.* `weekly-cleanup-check`, `maintenance-status`, the
  dashboard and the daily report all parse `~/.weekly-disk-cleanup.log`.
- *Requiring the new Memory line in `weekly-cleanup-check`.* The last real run, from before this
  change, would read as a problem on every status line until the next Sunday run.
- *One report per day, overwritten.* mac-maintenance can run more than once a day, so the file
  name includes the time.

**Cost.** One more small file per run. They are not pruned, the same as the other reports. The home
folder `du` makes a mac-maintenance run a few seconds slower.

**Verified: PARTIAL.** 2026-11-21:
- `./test.sh`: 26 of 27 suites passed in 848 s (`restore` skipped: needs `--docker`).
  `latestdeps` failed once on an Expo tree-hash check in code this change does not touch, then
  passed on a rerun (14 of 14). After the docs edits, `docs`, `bin`, `maint`, `daily`,
  `shellcheck`, `coverage` and `logs` were rerun, and all passed.
- New cases:
  - `bin`: `mem-report` on stub tools, and with its tools missing. `write-report` path, modes,
    summary, fenced run, and bad usage. The weekly dry run writes no report and shows RAM before
    and after.
  - `maint`: a real run on a fake HOME writes one report, mode 600 in a 700 folder; the
    notification carries RAM and the report path.
  - `daily`: the cleanup row links the newest report with its RAM verdict.
- A real `scripts/mac-maintenance.sh --no-notify` run: exit 0. It wrote
  `~/dev/audit-reports/mac-maintenance/mac-maintenance-2026-11-21-203323.md`, mode 600, with
  `Memory: normal, swap 8701 MB`, `Free: 42Gi` and `Moved: 112 item(s)`.
- `weekly-disk-cleanup.sh --dry-run` shows the Memory sections before and after.
- **NOT YET:** a real weekly run under launchd (next: Sunday 2026-11-22 09:00).

## D87 — dotaudit vets own repos for deps, deploy and quality; originals rule in the global CLAUDE.md · 2026-11-22

**Problem.** Pieter asked how to vet every repo in `~/dev/projects` for security, privacy,
deployability and production quality. `dotaudit` already covered security and privacy (secrets,
tracked data, pins, licences, security CI), but nothing checked for known-vulnerable
dependencies, whether a repo would build from a fresh clone, or whether `test.sh` tests anything.
The hard rule *"A new large data folder needs an explicit backup decision"* had no check. Two report
bugs also turned up. The summary line printed `0\n0 FAIL` (the `grep -c || echo 0` pitfall from
`repo-standards.md`'s own appendix). The `gate` and `launchd` findings had no report section, so
they reached the TSV but never the markdown. In addition, `--only <typo>` ran nothing and exited 0.

**Decision.**
- Three new categories, all static, offline and read-only, for our own code only (`vet_exempt`:
  no scratch, `_to_delete`, forks, other owners' clones or `skip:` rows):
  - `deps` (`70-deps.sh`): `osv-scanner --offline` on every tracked lockfile, counts per CVSS
    band. FAIL for a critical or high in a public repo, WARN for one elsewhere, INFO below that.
  - `deploy` (`80-deploy.sh`): lockfile per manifest, a declared runtime version, `.env.example`
    against the env names the code reads, Docker files where the register expects them, and a
    `tests` job for Vercel's Deployment Checks.
  - `quality` (`90-quality.sh`): test files exist, `test.sh` runs a test command and passes the
    `test-sh` linter, lint config, README commands exist, stale repos.
- Which repos deploy comes from the Shape and Deploy columns of `private/registers/repos.md`.
  Deploy checks run only on deployable shapes. Quality is WARN on those and INFO on exercises,
  notes, CLIs and Mac apps. Without the register, deploy reports "not measured" once.
- `disk` gains `data-no-backup-decision` (`45-backup-decision.sh`): gitignored data of 50 MB or
  more with no `dev-includes.txt` pattern and no `# rebuildable: <path>` comment.
- Every osv-scanner scan is `--offline`. `--osv-download` fetches the databases (one zip per
  ecosystem) in one call. The scan is one batch call mapped back to repos by
  `.results[].source.path`, and it falls back to per-repo calls if the batch fails or any path
  fails to map back.
- From `.env.example`/`.env.sample`, only the names left of `=` are read. Pieter approved this in
  the session. No other `.env*` file is opened.
- Report fixes: awk counts, sections for `gate`, `launchd`, `deps`, `deploy` and `quality`, and
  `--only` validated (exit 2).
- `claude/CLAUDE.md` (copied to `~/.claude/CLAUDE.md`) gains § Original files: never edit,
  overwrite, rename, delete, `chmod` or `chflags` an original or anything in a folder whose name
  contains `original`. It points to `~/CLAUDE.md` § Original data for the full rule. Pieter asked
  for it in the global file, so it reaches sessions started outside `~` too. D41 kept behaviour
  rules out of the global layer ("machine facts only"). This is a deliberate exception, like
  § Notifications and the do-not-touch import. It is a pointer, not a copy, so the two cannot
  drift.

**Rejected.**
- *Online osv-scanner, or Dependabot alone.* Online mode sends private repos' package lists to
  osv.dev. Dependabot sees only pushed repos with alerts on.
- *Per-repo scans only.* Each call reloads the ~210 MB npm database: 6 min 43 s for 130 repos,
  against 77 s for one batch call, with identical results (22 FAIL, 20 WARN, 12 INFO).
- *Live `vercel-project check` in the audit.* It talks to Vercel, so it belongs to the live tier.
- *A data-tier mismatch check against `per-repo-privacy.md`* (in the plan). Its State and Guards
  cells are prose, so a mechanical comparison would be guesswork. Dropped, not built.
- *Putting the backup check under `privacy`.* `30-privacy.sh` reads tracked files only, by rule.
  This check is about ignored ones, and backup exposure is what `disk` covers.
- *Running `init.sh`/`test.sh` from fresh clones, Semgrep, live URL checks and an agent review now.*
  These are later tiers. They execute third-party install scripts, send traffic or cost tokens, so
  each needs its own guardrails (`~/dev/TODO.md`).

**Cost.** About 2 minutes more per full run (deps 77 s, quality 22 s, deploy 10 s, plus `du` of
ignored data). A ~210 MB+ vulnerability database in `~/Library/Caches/osv-scalibr`. `osv-scanner`
is a new Homebrew dependency.

**Verified: PARTIAL.** 2026-11-22:
- `./test.sh`: 26 of 27 suites passed in 1021 s (`restore` skipped: it needs `--docker`).
  `dotaudit` passed 178 of 178 (107 before this change). The first run failed on 1 item, and
  `coverage` and `entry` failed until the four new modules joined the `sh` lint list. That one
  item was the osv stub's call log, written inside the fixture root. It was a harness artefact,
  not an audit write, and the log moved to the test's git home. After the fixes, `coverage`,
  `shellcheck`, `entry` and `docs` were rerun, and all passed.
- New cases, sections 14–15:
  - Every new check id fires on its fixture and stays quiet on the clean one.
  - Severity follows the register Shape.
  - No `.env` value, `.env.example` value or package name reaches the findings.
  - Every osv call is `--offline`, and `--osv-download` downloads once.
  - The batch scan maps back to the right repo, and a failed batch falls back to per-repo scans.
  - A public critical/high is a FAIL.
  - A missing register, includes file or scanner reports "not measured".
  - `--only nonsense` exits 2.
  - The report's summary line is plain counts.
  - The `originals_read_only/` fixture is unchanged (checksum, mtime, mode) after every run.
- Real runs on `~/dev`, read-only, `--no-report`:
  - deps: 22 FAIL, 20 WARN, 12 INFO, 77 s batched; per repo, 6 min 43 s with the same counts.
  - deploy: 44 WARN, 13 INFO, 10 s.
  - quality: 40 WARN, 102 INFO, 22 s.
- `cmp claude/CLAUDE.md ~/.claude/CLAUDE.md` gives no output, and `docs` shows `synced`.
- **NOT YET:** a full `dotaudit --github` and weekly `security-audit.sh` run with the new
  categories. The 22 `vulnerable-deps` FAILs will appear in section 2 of the weekly audit
  (`~/dev/TODO.md`).

## D88 — A security & privacy floor in the global CLAUDE.md, and a check for the Claude Code config · 2026-11-22

**Problem.** Pieter asked for a strict vet of `~/.claude/CLAUDE.md` for privacy and security. That
file is the only instruction file that loads in every session. The credential, secret, outward-action
and prompt-injection rules lived only in `~/CLAUDE.md` and `~/dev/CLAUDE.md`, so a session started in
`/tmp`, on a mounted volume or anywhere outside `~` had none of them. The `settings.json` deny list
covered three of the credential stores `~/CLAUDE.md` names. The live originals deny covered only
`originals_read_only/`, though the rule covers any folder whose name contains `original`, and the
repo copy lacked even that. The live settings also held nine `http` hooks to a localhost port that no
doc mentions, with nothing listening on that port. Whatever binds it next would receive every
prompt and tool input. No check compared the live config against any of this.

**Decision.**
- `claude/CLAUDE.md` gains § Security & privacy floor, a short restatement of the home and workspace
  security rules. This is a second exception to D41's "machine facts only" global layer, after D87's
  originals pointer. It restates rather than points, because a pointer to a file that does not load
  protects nothing. `~/CLAUDE.md` § Security says the two are kept together.
- The deny list covers every credential store the floor names, for `Read`. `Edit` and `Write` are
  denied for the stores an assistant could plant a key or token in. `Edit`/`Write` on `.env*` stay
  allowed, because writing a project's `.env.example` is normal work. `*original*` folders get
  `Edit`/`Write`/`NotebookEdit` denies.
- New `scripts/claude-config-check.py`, read-only. `REQUIRED_DENY`, `ALLOWED_HOOK_COMMANDS` and
  `ALLOWED_HOOK_URLS` there are the single source. `ALLOWED_HOOK_URLS` starts empty: an http hook
  needs a decision entry naming its server. The check runs in `./test.sh` (fixture HOME) and in
  dotaudit's `gate` module against the real machine. CLAUDE.md live sync stays `test-docs.py`'s.
- The `public-safe` check reads private names from a term file outside every repo
  (`~/.config/claude-config-check/private-terms.txt`), never from a register in git, and prints only
  file and line.
- The http hooks are left as they are until Pieter decides (`~/dev/TODO.md`).

**Rejected.**
- *A pointer-only line* ("security rules: see `~/CLAUDE.md`"), as D87 did for originals. That file
  does not load outside `~`, so the pointer reaches no one there.
- *A private global `CLAUDE.md` symlinked from the private repo.* It would keep the floor out of the
  public repo, but the floor holds no private detail, and the public copy is the part others copy.
- *A PreToolUse hook that greps Bash commands for credential paths.* Deny rules do not cover
  `cat ~/.netrc` through Bash, so this would be stronger. It needs its own design (quoting, globs,
  false positives on `ls`). It is a follow-up, not part of this change.
- *Machine facts out of the public file (F7 in the vet).* The OS, hardware and tool versions are a
  fingerprint, but they hold no secret, and backing up and sharing them is the file's purpose.

**Verified:** `scripts/claude-config-check.py` against the live machine: 1 FAIL left (`hooks`: the
unlisted http hook on 9 events), floor/public-safe/deny/allowlist PASS. `./test.sh claudecfg` 21
passed. `diff ~/.claude/CLAUDE.md claude/CLAUDE.md` prints nothing. NOT YET: the deny entries were
not exercised in a fresh session (a `Read` of a denied path refused), and the full `./test.sh` run is
pending (`~/dev/TODO.md`).

## D89 — One local HTML page for every backup and maintenance flow, generated from a private catalog · 2026-11-22

**Problem.** Pieter asked for a visualization that shows which backup and maintenance flows run on
this Mac. The facts were spread across the backup doc, two private registers, the launchd plists and
each job's own state and log files. Nothing showed them in one place or showed which ones were
failing. A read-only sweep found more than 30 flows and 10 that need attention, none of them visible
without opening each log. It also found that `daily-report.py` had crashed every day since
2026-11-20 on a plist with `--` inside an XML comment, which `plutil` accepts and Python's strict
XML parser does not. So failing backups were not reaching the daily report either.

**Decision.**
- New `scripts/flows-map.py` writes `~/dev/audit-reports/flows/flows.html`: one self-contained page,
  mode 600, no external URL, with a Content-Security-Policy that allows nothing from outside. It has
  five views: a flow map (data → job → destination, coloured by status), a 24 h timeline and week
  grid, a coverage matrix (data sets × copies, with an off-site verdict), maintenance cards and a
  card per backup flow. A *Needs attention* list sits on top.
- What flows exist lives in a catalog in the private repo, `private/registers/flows.json`, because it
  names backup targets, buckets and paths. The script holds no private data and reads status live:
  backup state files, `launchctl list`, `tmutil latestbackup`, report modification times, and
  pass/fail patterns in the last 64 KB of a log. Log lines are matched, never printed (the D70 rule).
  The worst check wins, and a scheduled flow whose last run is older than twice its interval is
  `stale`. A launchd exit code that means findings, not a broken run, is declared per check
  (`ok_exit`).
- `daily-report.py` regenerates the page after each written report (`FLOWS_MAP`; empty skips it).
  The page is therefore at most a day old without a new launch agent, and a flows-map failure never
  changes the report's exit code. `bin/flows` regenerates and opens it on demand.
- `daily-report.py` now catches `ExpatError` where it reads plists, so one bad plist is listed with
  its label and no longer stops the whole report.

**Rejected.**
- *A private claude.ai artifact.* It can be viewed on the phone, but it would send backup paths,
  bucket names and the list of unprotected data to an outside service. The local file keeps all of
  it on the Mac.
- *A page in `maintenance-app`.* The data would sit beside the daily reports, but it would need the
  server running. A static file opens directly and can be regenerated by any job.
- *A hand-drawn snapshot (mermaid in the backup doc).* Faster to make, but wrong the first time a
  job fails or is fixed. Status has to come from live state.
- *Discovering flows from the plists alone.* That misses manual and one-time flows, and plists
  don't say what is copied where. The catalog is curated, and the backup doc stays the source of
  truth for how each flow works.

**Verified:** `./test.sh flows` (9 cases: every status, coverage verdicts, mode 600, no external
URL, escaping, log lines never shown, dry runs, git-repo refusal, bad catalog) and `./test.sh daily`
(21 cases, including a plist with `--` in a comment and a failing flows-map hook) pass.
`scripts/flows-map.py` on the real catalog: 33 flows, 10 need attention. The mobile audit on the
page reported 0 FAIL, 0 WARN on six devices, throttled load included, and the screenshots of every
tab were checked. `FLOWS_MAP= scripts/daily-report.py --stdout` runs with no traceback. The full `./test.sh` passed every suite (restore skipped, it needs `--docker`). The `bin` suite failed once only because that run had `NO_COLOR=1` set, which breaks its colour case; rerun without it, 214 passed. NOT YET: the
first scheduled 07:00 daily report regenerating the page (`TODO.md`).

## D90 — Hugging Face is watched for new open-weight releases; Ollama stays the install source · 2026-11-23

**Problem.** Pieter asked for a maintenance script that checks for newer open-weight models,
from more sources than ollama.com. D61's `model-versions.py` sees a model only once Ollama has
packaged it. That can be days or weeks after the lab publishes it on Hugging Face. It also sees
only the 20 newest models in a category, and it only rates them against the four lineup roles,
so a new release from a major lab could go unnoticed until someone went looking.

**Decision.**
- New `scripts/hf-models.sh` (bash 3.2, `curl` + `jq`), as Pieter asked for a bash script. For
  each org in the new `config/llm/hf-watch` (12 labs: Qwen, deepseek-ai, zai-org, moonshotai,
  google, meta-llama, mistralai, openai, nvidia, microsoft, ibm-granite, allenai) it reads one
  public `huggingface.co/api/models` page, the org's 100 newest repos, without a token. It
  reports a repo when all of these hold:
  - it was created in the last 14 days, so a weekly audit shows each release twice;
  - it is a text, vision-language or embedding model;
  - it is not a quantized re-package (a `base_model:quantized:` tag, or GGUF/AWQ/GPTQ/FP8/FP4/
    MLX/bnb/int4/int8/exl2 in the name);
  - it has at least 20 likes;
  - it has at most 40B parameters (about a 24 GB Q4 download, D61's chat budget). The count
    comes from safetensors, else from the largest size in the name, else the repo is kept as
    `?`.
- For each hit it asks ollama.com, with a GET for the status code, whether a library page exists
  under a name derived from the repo name. The column is labelled a lead, not a match.
- It has the same interface as `model-versions.py`: `--summary` lines, `--out DIR` writing a
  mode-600 report, and exits 0 / 1 / 2. `security-audit.sh` section 9 runs both, `--quick`
  included, without changing the section title, so the dashboard's per-section history stays
  continuous.
- It never says "nothing new" when it could not look. A fetch failure, unreadable JSON, an org
  that returns no repos (the API answers a misspelt org with `[]` and status 200), or a full page
  of 100 repos inside the window each give exit 2 and a "check incomplete" WARN naming the org.
- Check only: it never downloads a model and never writes the lineup or the watch file.

**Rejected.**
- *Folding Hugging Face into `model-versions.py`:* that script answers "what can `llm update`
  pull that beats a lineup role". This one answers "what has just been released". Mixing them
  would blur D61's candidate rules, which depend on Ollama's tags and sizes.
- *Dropping first-party finetunes (`base_model:finetune:`):* the probe on 2026-11-23 showed that
  labs tag their own instruct and derived models that way (Qwen-Drive is a finetune of
  Qwen3.5-4B). Only quantized re-packages are dropped.
- *Hugging Face's trending feed:* it is noisy, dominated by community re-packages, and not tied to
  the labs whose releases matter here.
- *LM Studio or mlx-community repos as a source:* they re-package Hugging Face releases, so they
  lag it.
- *A separate launchd job:* the same reason as D61. The Sunday audit already reports weekly, with
  a delta.

**Cost.** The org list has to be maintained by hand. The quant and size filters work on names,
so a strangely named repo can slip through or be missed. The Ollama name guess misses families
named differently there (DeepSeek-V4 is not `deepseek-v4` on ollama.com). A run makes about 15
requests and takes about 10 s.

**Verified:** `./test.sh hfmodels` passes 52 checks (fixture JSON through `file://` bases, a curl
stub that fails if called, and a run under `/bin/bash` 3.2): every filter rule, size from
safetensors and from the name, the Ollama column both ways, the summary and INFO lines, the
thresholds, `--out` at mode 600, fetch, JSON, empty-org and full-page failures, usage errors, and
static checks that curl only GETs and that nothing downloads a model or writes the lineup.
`./test.sh tools` (181 passed) covers section 9 with a stub: the WARN line, the table pointer, and
that exit 1 is not reported as incomplete. `./test.sh coverage` and `shellcheck` pass. Live
2026-11-23: `hf-models.sh --summary` took 9 s and found 2 releases (nvidia, microsoft) in 14 days.
`HF_DAYS=60` matched huggingface.co for Qwen (only a text-to-image repo in the window, left out),
and the same run showed the size-from-name and NVFP4 gaps, which are now fixed. A real
`security-audit.sh --quick --no-notify` wrote section 9 with both checks' lines and
`hf-models-2026-11-23.md` at mode 600. NOT YET: section 9 in the scheduled Sunday audit
(2026-11-29 10:00, `TODO.md`).

## D91 — Idle Ollama models are unloaded by a maintenance script; a connected client keeps them · 2026-11-24

**Problem.** On 2026-11-24 the Mac's UI froze. Ollama held three models at once (23 + 17 + 17 GB) on
32 GB of RAM. GPU-wired memory reached 20 GB, swap 53 of 55 GB, and the load average 12.6.
`OLLAMA_KEEP_ALIVE=30m` keeps a model in memory for half an hour after its last request, and
nothing frees that memory sooner except `llm free`, which unloads without checking whether a
request is running. local-llm docs/DECISIONS.md 2026-11-24 caps Ollama at one loaded model.
Pieter asked for a maintenance script that unloads the models not currently in use.

**Decision.**
- New `scripts/llm-unload-idle.sh` (bash 3.2, `curl` + `jq`). It reads `/api/ps` and unloads each
  loaded model with `keep_alive: 0` on `/api/generate`, the call `llm free` makes. On 2026-11-24
  that call also unloaded an embedding model (`done_reason: unload`).
- "Not currently running" means no client has an established TCP connection to the Ollama port.
  `lsof` shows the client ends as `…->HOST:PORT`, and the server's own ends do not match. Ollama's
  API cannot say which model a request is for, so a connection keeps every model loaded, and the
  script names the connected programs. If `lsof` is missing, nothing is unloaded.
- `--dry-run`, and `--force` to unload anyway. Loopback `OLLAMA_HOST` only, as in `bin/llm`. The
  last line is a `LLM: ` verdict.
- `mac-maintenance.sh` runs it as a new `LLM MODELS` section before the memory report, so the
  report shows the RAM it freed. `--dry-run` is passed through, and the verdict goes into the
  notification. `LLM_UNLOAD_BIN` overrides the path.

**Rejected.**
- *Killing runner processes* (`llama-server`, `ollama runner`): the `ollama serve` daemon would see
  its runners die, and a request in flight would fail with no clean error. The API unload is the
  supported path.
- *Idle time from `expires_at`*: it is only the last request time plus keep-alive, so a model
  busy with a long generation looks idle. A connection is a direct signal.
- *Per-model runner CPU as the busy signal*: mapping runner PIDs to model names means parsing blob
  paths, and the MLX and llama.cpp runners name models differently. A short pause in generation
  would read as idle.
- *A launchd job*: the one-model limit already prevents the pile-up, and mac-maintenance is what
  runs when the Mac feels slow. Scheduling it can be added later without changing the script.
- *Folding it into `llm free`*: `bin/llm` is zsh and frees on request. This one runs unattended,
  so it adds the busy check and is bash, like the other maintenance scripts.

**Cost.** A client that keeps an idle connection open (a chat UI or the `notes` TUI) blocks
every unload until it closes. That is the safe failure. There is a small race: a request that
starts between the `lsof` check and the unload call is cut off.

**Verified.** 2026-11-24, against the live daemon with `nomic-embed-text` (0.3 GB): `--dry-run`
listed it and changed nothing. With `nc` holding a connection open, it reported `connected: nc`
and unloaded nothing. A real run unloaded it, and the next run said `no model loaded`. A
non-loopback `OLLAMA_HOST` gave exit 2. `./test.sh llmidle`: 19 passed. `./test.sh maint`: 73
passed, with the unloader stubbed so the suite never touches the real daemon.

## D92 — Known-vulnerable dependencies are shown at session start, with a tested fix; nothing is applied unattended · 2026-11-24

**Problem.** local-llm sat at 41, then 43, open Dependabot alerts from 2026-11-03 to 2026-11-24.
All of them were one transitive pin (Pillow, via matplotlib) with a fixed release out. Detection
worked: dotaudit's `deps` check (D87) flagged it every day. But it was a WARN (private, not
deployed), one of several hundred, and `supply-chain.md` §4 says to fix such repos "at next
touch", which nothing pointed out at the touch. The tool meant to propose the fix,
`latest-deps.py` (D76), had never written a report: both weekly runs died in `wipe()` with
`Errno 66 Directory not empty` in a clone's `node_modules`. A process that had escaped the
command's process group was still writing there (`run()` kills the group, so only a `setsid`
child survives), and the exception was not caught.

**Decision.**
- `wipe()` retries `rmtree` on `ENOTEMPTY`/`EBUSY` (`LATEST_DEPS_WIPE_DELAYS`, 0.2–4 s), then
  moves the clone into `CACHE/.trash`, which the next run clears first. Any other error still
  raises. Each project's run is wrapped, so an unexpected exception becomes that project's
  `error` verdict and the report is still written.
- Every tested clone gets its known vulnerabilities counted by `osv-scanner --offline`, as pinned
  and with the bumps that passed. The report's `vulns` column holds `before→after`, and
  `--summary` WARNs per project whose tested bump clears some, with the `--apply` command.
  `--offline` means no package name or version leaves the machine, the same rule as D87.
- `whatsup` shows the newest dotaudit report's WARN/FAIL `vulnerable-deps` row for the current
  repo, so the "next touch" of §4 is the SessionStart hook. It reads the report, never scans.
- Applying stays manual: `latest-deps.py --apply NAME` writes the tested set, uncommitted, and
  the usual CHANGELOG line and gate follow.

**Rejected.**
- *Dependabot version-update PRs*: content would reach GitHub through the API instead of
  `git push`, skipping the gate and the CHANGELOG rule (hard rule in `~/dev/CLAUDE.md`), and it
  would open PRs on every own repo at once.
- *Auto-applying a passing bump from the weekly job*: a dependency change without a person
  reading it, in repos holding work in progress. The Expo phase (D78) does this only for clean
  checkouts and one stack; widening that is a separate decision.
- *Raising private-repo findings to FAIL*: the audit already has hundreds of lines; one line in
  the repo you are working in is louder than one more FAIL in the weekly list.
- *A new standalone vulnerability checker*: dotaudit's `deps` and Dependabot already detect;
  the gap was after detection.

**Cost.** The whatsup line lags the fix by up to a day, until the next dotaudit run. Rows are
matched by repo basename, so two repos with the same name share a line. A clone that never
settles costs disk in `.trash` until the next run.

**Verified:** 2026-11-24. `./test.sh latestdeps`: 24 passed. The new leftover-writer test fails
against the previous `latest-deps.py` with the same `Errno 66` in 5 of 5 runs, and passes
against the new one in 5 of 5. `./test.sh logs`: 301 passed, 0 failed. `whatsup --brief` in
local-llm printed `⚠ deps: 6 critical, 26 high, 10 medium, 1 low/unscored across 1 lockfile(s)
(dotaudit 2026-11-24)`. A real `latest-deps.py --project local-llm --no-expo` run wrote
`latest-deps-2026-11-24.{md,tsv}` (verdict `ok`, Vulns `0→0`). Full `./test.sh`: all suites passed.
Still open: the first scheduled run with the fix (TODO.md).

## D93 — Every progress indicator says where it is, at least every 10 s, in one colour scheme with symbols and emoji · 2026-11-25

**Problem.** D67 set a colour scheme for `test.sh` only. Every other script (`init.sh`, `run.sh`,
audits, syncs, backups, `bin/*`) had no rule, and even `test.sh`'s captured runner printed
`▶ build` and then nothing until the step ended, minutes later for `next build` or `npm ci`.
Claude's own updates during long work had no rule on how often they come or how they look. The
Claude Code status line was plain text (`model · dir`) with no state. Pieter asked for every
progress indicator to show state visually and often, in colour, with emoji where they inform.

**Decision.**
1. **One meaning per colour, always with a symbol.** Header bold cyan `▶`, running blue/dim `…`
   `[n/N]`, pass green `✓`, warning/skip yellow `⚠` `▷`, fail bold red `✗`. In chat, where
   markdown can't carry ANSI colour, the colours are 🔵 🟢 🟡 🔴. Emoji appear only where they
   carry state or a scanning category (🧪 📦 🔒 🚀 📝 💾), next to words. The table is in
   `claude/CLAUDE.md` § Progress you can see at a glance.
2. **Claude's cadence**: a numbered phase list first, then a one-line update at least every ~5
   tool calls or ~2 minutes and at each phase change, never silent while background work runs,
   and a final message that opens with its state emoji and closes with a ✓/⚠/✗ list after more
   than 3 items. The phone push (D84) leads with the same emoji.
3. **Scripts never go quiet for more than 10 s** (`repo-standards.md` § Scripts): a heartbeat
   line on captured steps, `[n/N]` and loop counters where the total is known, the elapsed time on
   every result line, and a closing table. `templates/vercel-stack/test.sh`'s `run_step` now runs
   the step in the background and prints `… still running <step> (Ns) · <log's last line>` every
   `HEARTBEAT` seconds (default 10, `0` turns it off). It uses `$SECONDS`, so there is no fork per
   poll. Streaming runners (`py-fastapi`) need nothing: their own output is the progress.
4. **A coloured status line**, `claude/hooks/statusline.sh`: model · repo · branch, then `✓` green
   when clean and pushed, `● N` yellow for changed files, `↑N` red for unpushed commits, and
   `ctx N%` yellow from 60 % and red from 85 % (hidden below). git runs with
   `--no-optional-locks`, so it never takes the index lock. `NO_COLOR` gives plain text.

**Rejected.**
- *Colour without symbols*: lost under `NO_COLOR`, in pipes, in screenshots and for
  colour-blind readers.
- *Emoji as the script state symbols*: tests and logs grep for `✓ ✗ ⚠`, and emoji widths break
  column alignment in some terminals. Emoji are allowed in script headers only as a category, and
  only when colour is on.
- *A shared sourced progress library*: the self-contained rule from D67 stands, so the block is
  copied.
- *Converting every script now*: same reasons as D67. A script is converted when next touched,
  and forks and do-not-touch repos are left alone.
- *An in-place `\r` spinner as the default*: it garbles captured CI logs. A new line every 10 s
  reads the same everywhere.

**Cost.** Claude's cadence is a prompt rule, and nothing enforces it. The status line costs about
70 ms per refresh in a repo with 29 changed files (jq plus `git status`), above the 50 ms aimed for.
The heartbeat adds up to 0.2 s per captured step and about 20 lines to the runner block, so the
copies in existing repos drift until they are next touched.

**Verified: PARTIAL.** 2026-11-25:
- **Heartbeat.** `bash -n` (macOS 3.2) and `shellcheck -S warning` are clean on
  `templates/vercel-stack/test.sh`. In a scratch harness with the template's runner, a 23 s step
  printed heartbeats at 10 s and 20 s, each with the log's newest line. A failing step still
  reported `exit 3`, and a quick step took 0 s.
  `NO_COLOR=1 FORCE_COLOR=1 … | grep -c $'\033'` → `0`, and `HEARTBEAT=0` → 0 heartbeat lines.
  The first run found a bash 3.2 bug, `$DIM·` read as a variable name, fixed to `${DIM}`.
- **Status line.** `./test.sh logs`: 309 passed, 0 failed, including 7 new checks: clean `✓`,
  unpushed + changed + context, red from 85 %, no escape code under `NO_COLOR`, outside a repo,
  bad JSON exits 0, and registration.
- **Copies.** `cmp claude/CLAUDE.md ~/.claude/CLAUDE.md` → identical. `claude-config-check.py`
  `floor`, `public-safe` and `deny` pass. Its `hooks` FAIL (the 127.0.0.1:7777 http hook) and
  `claude-md-check.py`'s 5 version FAILs were there before this change.
- NOT YET: Claude following the cadence in a real long session, and the status line rendered in a
  new Claude Code session (TODO.md).

### D93 addendum — the maintenance scripts get a terminal view; the log text stays as it is · 2026-11-26

**Problem.** `weekly-disk-cleanup.sh` and `mac-maintenance.sh` printed `--- step ---` blocks of
plain `Before:`/`After:` lines, with no position, state symbol, heartbeat or closing table. A
terminal dry run sat silent for 1m30s in *Stale node_modules*, and a `would run: mv` line was
printed for each of 47 caches. Pieter asked for clearer shell output using emoji, colour and other
visuals. Other tools read that text, though: `weekly-cleanup-check` finds the steps with `^--- `
and the run with `^  Weekly disk cleanup - `, and the notification, `maintenance-status` and the
daily report grep `^Reclaimed:`, `^Self-check:`, `^Moved:` and `^Memory:`.

**Decision.**
1. **One display filter, `bin/maint-pretty`.** The scripts still write the same plain text. In a
   terminal, the run is `tee`d to its file first and only the screen copy goes through the
   filter. Captured runs and launchd runs stay plain. The view is decided once, at the top of each
   script, because inside the pipe stdout is no longer the terminal. `MAINT_PRETTY=0|1` overrides
   it, and `NO_COLOR`/`FORCE_COLOR` are passed on as `--no-color`/`--color`, never exported, so npm
   or brew never write colour codes into the log.
2. **What it draws.** `▶ [n/N]` from the script's own headings (the self-check's list, so the
   two cannot drift). One `✓ before → after · freed · time` line per step. `▷` for a skip, and `✗`
   for an error line from the self-check's regex. `ok:`/`PROBLEM:` become `✓`/`✗`. A heartbeat
   after 10 s of silence. Bars for disk in use, memory pressure and sorted size lists. Collapsed
   "in use, kept" and long `would run:` lists. A closing table with the ✓/▷/✗ counts, reclaimed
   space and the self-check.
3. **The weekly script uses one view process for the run, the self-check and the report line**,
   through a FIFO on fd 3, so the table comes last and counts the self-check.
4. **The view can never damage the log.** It has no `set -u`, and an EXIT trap drains stdin. If
   it died early, the `tee` in front of it would otherwise get SIGPIPE and the log would be cut short.
5. **Four category emoji are added** to the 🧪 📦 🔒 🚀 💾 list in `repo-standards.md` § Scripts:
   🐳 Docker, 🧠 RAM and LLM models, ☁️ S3 and backup, 🧹 a cleanup run's title. They are still
   categories only, shown only with colour, and state stays ✓ ✗ ⚠ ▷.

**Rejected.**
- *Changing the scripts' own output, and the parsers with it*: five readers would have to change
  in step, and the logs and reports would fill with symbols that grep patterns then have to allow.
- *Teaching `weekly-cleanup-check` to print ✓/✗*: its `ok:`/`PROBLEM:` lines are appended to the
  log and read by `maintenance-status`. The filter draws them instead.
- *A sourced progress library in both scripts*: one is zsh and one is bash, and D67/D93 keep
  scripts self-contained. A filter is one executable that both can pipe into.
- *An in-place `\r` progress bar*: garbles a captured terminal session. A line every 10 s
  reads the same everywhere (D93).

**Cost.** Bash 3.2 cannot tell a `read -t` timeout from end of input, and on a timeout it drops
a partly written line. The filter tells them apart by elapsed time, and a fragment that is still
incomplete after 10 s is missing from the screen only, not from the log. Emoji widths can shift a
header by a column in some terminals, so the summary table carries no emoji.

**Verified: PARTIAL.** 2026-11-26:
- `./test.sh bin`: 230 passed, 0 failed. That includes 15 new `maint-pretty` checks: a captured
  run stays plain, the real dry run drawn with `[1/15]…[15/15]`, before/after/freed,
  skip, error, collapse and full mode, self-check ✓/✗ and its counts, the disk bar, `--color` and
  `NO_COLOR`, size bars, a heartbeat with a 1 s interval, the drain (200,000 lines through `tee`
  with the view exiting at once, all 200,000 in the file), and the wiring in both scripts.
- `./test.sh maint`: all passed, with 3 new view checks. Under `MAINT_PRETTY=1` the screen
  shows `[1/6]` and the table, and the log is still the plain run.
- `./test.sh shellcheck` and `zsh-syntax` pass, with `bin/maint-pretty` at default severity.
- `script -q` (a real pty), `weekly-disk-cleanup.sh --dry-run`: the view switched on by itself,
  with 103 coloured lines, 15 numbered steps with emoji, 9 heartbeats over the 1m30s
  node_modules scan, and `✓ 14 ▷ 1 ✗ 0 · dry run, nothing changed · 2m04s`.
- `script -q`, `mac-maintenance.sh --dry-run`: `[1/6]…[6/6]` with emoji, 19 heartbeats over the
  DISK section's 3m10s home-folder scan, and `✓ 6 ▷ 0 ✗ 0 · self-check ✓ · dry run, nothing
  changed · 3m32s`.
- The first test run found two bugs, now fixed. A non-ASCII character directly after `$var` was
  read as part of the name (`${s}█`, as in D93). And after a timeout, bash 3.2 left `line` holding
  the previous line, which the view handled twice before stopping.
- NOT YET: a real (non-dry) weekly run from a terminal, which is the FIFO path (it is covered
  only statically). Also a look at the view in iTerm2 itself. Both are in TODO.md.

### D93 addendum — `maintenance`: a read-only one-screen performance report · 2026-11-27

**Problem.** Pieter wanted one shell command for a terminal report of current system
performance, memory included. The parts existed but were spread out:
- `mem-report` printed the RAM section, and `maint-pretty` drew the output;
- `maintenance-status` summed up the scheduled jobs;
- the nearest full report, `mac-maintenance.sh`, is not on PATH. It moves caches unless given
  `--dry-run`, and its home-folder `du` takes about 3 minutes.

**Decision.**
1. **A new `bin/maintenance`, read-only and about 2 s.** It prints plain sections: uptime and load,
   CPU, memory, LLM models, disk, thermal, and scheduled jobs. On a terminal they are piped
   through `maint-pretty`, with the same switch block as the other two scripts. It writes no log
   or file, so there is no plain-text contract to keep. The slow `du` is behind `--disk`.
2. **`maint-pretty` gains the new lines:**
   - `Load:` (against the cores: ✓ up to 1×, ⚠ up to 2×, ✗ above);
   - `CPU:` (✓ below 70%, ⚠ below 90%, ✗ from 90%);
   - `Thermal:` (✓ normal, ⚠ anything else);
   - per-process `%` bars;
   - coloured `  ⚠ `/`  ✗ `/`  ✓ ` lines;
   - a **⚠ step state**, so a warning is neither ✓ nor ✗ in the summary. The totals show `⚠ N`
     only when there is one, so the weekly cleanup's summary line is unchanged.
3. **Privacy, because the script is in a public repo.** Processes are shown by executable name
   only. Of `maintenance-status`, the report shows only its summary line and a count of
   findings, because its finding lines name secret-file paths and repos. No network, user or
   serial details are read, and the S3 section is left out.

**Rejected.**
- *A `--report-only` flag on `mac-maintenance.sh`*: the script isn't on PATH, and its name and
  log say "maintenance run". A report that can never move a file is easier to trust as its own
  command.
- *An alias for `mac-maintenance.sh --dry-run`*: 3.5 minutes, and it lists caches it would move.

**Cost.** CPU needs two `top` samples one second apart, because the first is the average since
boot. That second and `maintenance-status` (about 1–2 s) are most of the run time.

**Verified: PARTIAL.** 2026-11-27:
- `./test.sh bin`: 240 passed, 0 failed, with 9 new `maintenance` checks on stubs. They cover:
  - plain output when piped;
  - process names only, and findings counted but not shown;
  - the drawn `[1/7]…[7/7]` view;
  - the ✓/⚠/✗ bands for load, CPU and thermal;
  - ▷ for a missing tool;
  - `--disk`, exit 2 on a bad option, and no writing commands.
- `./test.sh shellcheck` passes.
- `script -q` (a real pty): the view switched on by itself with 46 coloured lines, `[1/7]…[7/7]`
  and `✓ 6 ⚠ 1 ▷ 0 ✗ 0` (⚠ for the scheduled jobs) in 4.0 s. Piped, there were 0 escape codes.
- Not yet checked: how it looks in iTerm2, and its load and CPU % against Activity Monitor
  (TODO.md).

## D94 — Dependencies are vetted for need on every manifest change, by a skill with pinned tools; removal waits for approval · 2026-11-25

**Problem.** `supply-chain.md` §1 asks "Need it?" once, when a package is added. Nothing asked
again. Code stopped importing packages, the pinned runtimes (Node 26, Python 3.15) grew native
replacements (`fetch`, `crypto.randomUUID`, `--env-file`, `tomllib`), and dev tools sat in runtime
dependencies. No knip, deptry or depcheck ran anywhere. Pieter asked for a rule, delivered as a skill.

**Decision.**
1. **A hard rule** in `claude/dev-CLAUDE.md`: run the `deps-vet` skill on a manifest change, on
   first work in a repo, and before a commit or deploy that touched one. Remove only what Pieter
   approves. The policy text is `supply-chain.md` §1a. *Unneeded* means unused, misplaced,
   natively replaceable or trivial (fewer than about 20 lines of your own code).
2. **The skill** (`~/dev/skills/deps-vet`, skills decision #3). Its helper runs `knip@6.48.0` and
   `deptry==0.25.1` at exact pins through `npx --yes` and `uvx`. It is read-only and exits 3 when a
   tool could not run ("not checked", never "clean"). It exits 4 for a skip-listed repo before
   reading anything. `--counts` gives a line with no package names. For deptry without a
   virtualenv, it passes a map of distribution name to import name (`PyYAML=yaml`, `Pillow=PIL`, …)
   and every local module as first party, and counts a package once however many files import it.
   A judgment pass over `references/native-replacements.md` covers the two categories no tool decides.
3. **Every repo with a manifest gets an `unused-deps` `test.sh` step** (`repo-standards.md`
   § Scripts). The block is `check_unused_deps` in `templates/vercel-stack/test.sh`, skipped under
   `--offline`. Existing repos get it when next touched, not in a sweep.
4. **dotaudit `unused-deps`** (`scripts/audit/75-unused-deps.sh`, under `--only deps`): counts per
   own repo, never names, the same rule as `vulnerable-deps`.

**Rejected.**
- *depcheck*: unmaintained, and it can't see config-file plugins. knip covers it.
- *`brew install` of the tools*: the versions would be unpinned. With `npx`/`uvx` the tools are
  pinned to an exact version and need no install step in CI.
- *Removing on sight*: tools miss dynamic imports, CLI-only packages and config plugins, and a
  wrong removal can break a build that the tests don't cover.
- *A rule with no tool*: judgment alone misses the unused package nobody looks at, which is the
  common case.

**Cost.** knip has a single maintainer (webpro). It has no install scripts and is widely used, and
the exact pin limits how much an upstream compromise can reach. `npx` resolves knip's own
dependencies by range at run time, with no lockfile. knip loads a repo's config files
(`next.config.ts`, `vite.config.ts`), which runs that repo's code, so the audit runs it only on our
own repos. The first run needs the npm and PyPI registries; only the tools' names are sent. deptry
guesses import names without a virtualenv, so the map has to grow as false positives turn up.

**Verified: PARTIAL.** 2026-11-25:
- `~/dev/skills/./test.sh`: 9 steps pass. The `deps-vet` step has 36 assertions against stubbed
  `npx`/`uvx` and invented repos. In a mutation check (skip list disabled), 5 assertions failed.
- `scripts/test-dev-audit.sh`: 189 passed, 0 failed, including 8 new `unused-deps` checks.
  `scripts/test-docs.py`: 12 passed, including the enforcement table and the CLAUDE.md sync.
- Real pinned tools: `templates/vercel-stack` comes out clean, and `./test.sh unused-deps` passes
  there. On a scratch copy with `left-pad` added, it failed and named the package. One own JS repo
  came out clean. One own Python repo went from 10 findings to 1 after the module map and
  first-party fix.
- `dev-audit.sh --only deps` over the real `~/dev` (62 own repos with a manifest): before the
  deptry fixes, 49 findings, 154 unused and 285 undeclared. After, 43 findings, 133 unused,
  33 undeclared, and 5 not checked.
- `claude-md-check.py`: `dev-CLAUDE.md` is 216 lines, over its 200-line WARN limit; it was 213
  before. Its 5 version FAILs, and `claude-config-check.py`'s http hook FAIL, were there before
  this change.
- NOT YET: a mutation check of `75-unused-deps.sh`, a fresh session loading the skill unasked,
  and any real removal (TODO.md).

## D95 — The flows page gains a Scripts graph and a Run history, built daily from code and run files · 2026-11-26

**Problem.** Pieter asked for a local app that visualizes the maintenance scripts, "both a
graph-type visualization, and a timeline", and said "it should run daily". Three surfaces already
existed: the weekly `dashboard.html` (D28), `maintenance-app` (D71) and the flows page (D89).
None of them showed which script calls which, or a run-by-run history that shows missed and
failed runs.

**Decision.**
- Two new tabs on the flows page, from a new module `scripts/flows-views.py` that `flows-map.py`
  loads:
  - **Scripts graph**: trigger → script → called scripts → outputs. The triggers come from the
    flows catalog and from the Claude Code hooks in `claude/settings.json`. The calls are read
    from the scripts' own code, breadth first from the triggered ones, and only executable files
    count. A box shows its path, its `test.sh` suite and the D-numbers that name it.
  - **Run history**: 14 days (`FLOWS_DAYS`) per flow. Runs come from three sources: per-run files
    named by a new optional catalog field `runs`, `newest` report globs, and the daily reports'
    job table. They are plotted against the schedule, so a slot with no run shows as missed.
- **Daily** means the 07:00 daily report rebuilds the page, as it already did for D89. No new
  launch agent and no always-on server. `maintenance-app` gains `/flows`, which serves that file,
  so the app links to every page.
- **False edges are guarded by rule, and each rule has a test.** These don't count:
  - Python docstrings and `print()`/`help=`/`description=` strings;
  - shell comments, `echo`/`printf`/message-function lines and heredoc bodies;
  - a one-word script name without its folder (`~/notes` is not `tools/notes`);
  - a name that is a folder (`config/llm/`);
  - a bare string across repos;
  - a script naming its own wrapper.
- **Judging a missed run needs evidence.**
  - Slots before a flow's first per-run file, or before its new `trigger.since`, are not judged.
  - A slot less than 1 h old is not judged.
  - A job known only from the daily reports' one-run-a-day record is judged per day.
- Read-only toward every input. No file name or log line reaches the page, the D70 rule.

**Rejected.**
- *A new app or a React project:* D71's reasons still hold, and a fourth surface would add another
  place to check.
- *An always-on `maintenance-app` (like `notes-app`, D81):* Pieter chose "run daily". A static
  page built every morning needs no process, and `/flows` still serves it when the app is running.
- *A hand-written call map in the catalog:* it would be wrong after the next edit. Reading the
  code keeps the graph current, and the false-positive rules are tested against this repo's own
  scripts.
- *Run history from the daily reports alone:* they record one last run per job per day, so
  several runs a day, durations and per-target results would be lost. Per-run log files give all
  three.
- *Judging every slot in the window:* it called runs missed for jobs that weren't installed yet.
  The first real run called 22 messages-backup slots missed; there was 1.

**Cost.**
- The graph's edge detection is heuristic. An unusual call style (a name built at run time) is
  missed, and a new kind of false positive needs a new rule.
- The catalog has to keep `runs` and `since` current when a job changes.
- Phone users scroll the strip sideways. The job names stay fixed.

**Verified: PARTIAL.** 2026-11-26:
- `./test.sh views`: 32 cases pass (`scripts/test-flows-views.py`), and `./test.sh flows`: 9
  pass. They cover every edge rule and guard, the run sources, missed slots, `since`, UTC stamps,
  privacy and escaping, a byte-identical fixture tree after `--json`, `--stdout` and a write, and
  pinned edges in this repo's real scripts. `./test.sh app` has 15 cases, including `/flows`
  (served, linked, token-guarded, no other path under `flows/`).
- `scripts/flows-map.py` on the real catalog takes 0.8 s: 99 nodes and 41 call edges, 17 jobs
  with run history.
- The mobile audit on the graph, runs and map tabs: 0 FAIL, 0 WARN on 6 devices (18 runs), and the
  iPhone SE and iPad screenshots were looked at. A first pass had 96 tap targets under 44 px and
  labels that scrolled away, both fixed.
- The full `./test.sh` took 1143 s. Every suite passed except `coverage` and `entry`. Both failed
  because D94's `scripts/audit/75-unused-deps.sh` was in no lint list. With it added to the
  shellcheck list, `coverage`, `shellcheck` and `entry` pass. `restore` was skipped (needs `--docker`).
- NOT YET: the 07:00 daily report rebuilding the page with the new tabs, and a check in a real
  browser through `maintenance-app` `/flows` (TODO.md).

## D96 — `agents-app`: an always-on page of every agent running now and what it is for · 2026-11-26

*Superseded in part by D100 (2026-11-27):* agents-app is now the Agents tab of `control-room`, and its launchd job is `com.pieterdejong.controlroom`.

**Problem.** Pieter asked for "a front end web app that tells me immediately which agents are
running and for what purpose". Nothing answered that in one place:
- Claude Code sessions are only visible one terminal at a time. A sweep found 21 live, 4 of them
  waiting for him and some idle for days;
- launch agents need `launchctl list` and the register side by side;
- the flows page (D89, D95) is rebuilt once a day, so it can't say "now".

**Decision.** He chose *everything, equal weight* and *always on, bookmark*, and asked for the
app to sit in an `app` folder inside the maintenance scripts.
- `scripts/app/agents-app.py`, with `bin/agents-app`, collects on every request:
  - **Claude Code sessions** from `~/.claude/sessions/<pid>.json`. A session is live only when
    its pid exists in one `ps` call and that process's start time matches the file's
    `procStart`. Claude Code writes `procStart` in UTC, so the app runs `ps` in UTC and accepts
    either form. Each card shows the session's name (its purpose), project folder, status
    (busy / waiting for you / idle), start, last activity and a Remote Control badge;
  - **launch agents** from `launchctl list` and `~/Library/LaunchAgents`. Each is ours, a third
    party's, an app or Apple's. Its purpose comes from the flows catalog, then the register's
    *Runs* column, then the running program, then the label. Ours are `failed` when the last exit
    is outside the flow's `ok_exit`.
- One page, sorted by what needs Pieter (waiting, failed, busy, running, idle…), refreshes every
  5 s from `/api/agents`. It has filter buttons and a text filter. Apps and Apple's 500+ jobs are
  counted, and shown behind their buttons.
- It runs on `maintenance-app`'s handler, with `notes-app`'s token file (D81):
  - loopback only;
  - the token in `~/.config/agents-app/token`, mode 600 and never logged;
  - a Host allowlist;
  - CSP `default-src 'none'` plus `connect-src 'self'`;
  - no POST, and no handler writes.
- From `~/.claude/sessions` it opens only `<digits>.json` files, at most 64 KB, and skips
  symlinks. It never opens the `.key` files, the sockets or a transcript.
- Always on: launchd `com.pieterdejong.agentsapp` (`RunAtLoad`, `KeepAlive`, port 8750),
  installed 2026-11-26, with a register row and change line. It is also in the flows catalog.

**Rejected.**
- *A page in `maintenance-app`:* that app is started by hand with a new token each run, so a
  bookmark stops working. "Immediately" needs a fixed address.
- *Making `maintenance-app` always on instead:* it would expose every daily report all the time
  to answer one question. A small app that exposes only the agent list keeps that surface small.
- *Reading the session transcripts for a richer purpose (last prompt):* they hold everything said
  in a session. The session's name already says what it is for, and the status file is enough.
- *Trusting the pid alone:* pids are recycled, so an ended session would look alive.
- *A React or Vite front end:* the same reasons as D71. Stdlib only, one file, no dependencies.

**Cost.**
- `~/.claude/sessions` is Claude Code's internal format, so a release can change it. The real `ps`
  format is pinned by a test, but the session files are not.
- Every request runs `ps` and `launchctl list` (about 0.25 s); with the 5 s refresh that is
  negligible.
- A third-party agent with no register row and no running program shows only its label.

**Verified: PARTIAL.** 2026-11-26:
- `./test.sh agents`: 20 cases pass (`scripts/app/test-agents-app.py`). They cover:
  - live, ended and recycled pids, and UTC, local and single-digit-day start times;
  - a `.key` FIFO that any read would hang on, ignored file names, the size cap and symlinks;
  - every status and the sort order;
  - purposes from the catalog, the register, the program and the label;
  - the App and Apple split, and missing `ps` and `launchctl`;
  - the token file mode, the token never printed, `--print-url`, a group-readable file refused;
  - 403 without the token, a foreign Host, POST 501, the CSP;
  - escaping and wrapping, a byte-identical input tree, the loopback-only bind, and the real
    `ps` format.
- The full `./test.sh`: all 33 suites pass in 1112 s, `agents` and `views` included. `restore`
  was skipped (needs `--docker`).
- Real data: 21 live Claude sessions (4 waiting, 1 busy, 16 idle), 12 of our agents, 18 third
  party, 13 apps.
- Installed: `launchctl list` shows it running and `lsof` shows `127.0.0.1:8750` only. It answers
  403 without the token and 200 with it. The token file is mode 600 and the log holds no token.
  `dotaudit --only launchd` reports nothing for it.
- The mobile audit: 0 FAIL, 0 WARN on 6 devices. The first pass failed `word-split` on long launchd
  labels, fixed by wrapping at dots and slashes. The iPhone SE screenshots were looked at, and the
  cards made compact.
- NOT YET: Pieter opening the bookmark on the Mac and the phone (TODO.md).


## D98 — A partial `dotaudit` run keeps its own file names and says it is partial · 2026-11-27

**Problem.** On 2026-11-26 `audit-2026-11-26.md` reported 0 FAIL and 0 WARN over 133 repos, two
days after a full run with 226 FAIL and 442 WARN. It was a `dotaudit --only launchd` run (1.2 KB
against 115 KB; 2026-11-20 was the same). `--only` wrote the full run's names,
`audit-DATE.md` and `findings-DATE.tsv`, and printed the full scope line. So:
- a partial report looked like a clean full audit;
- `whatsup` showed it as the newest audit;
- a partial run on the same day as the full one would have **replaced** the findings that
  `security-audit.sh` counts for its dotaudit line, a false all-clear in the weekly audit.

**Decision.**
- `--only C` writes `findings-DATE-C.tsv` and `audit-DATE-C.md`. The full-run names are unchanged,
  so every reader that names `findings-$STAMP.tsv` (`security-audit.sh`) or matches
  `audit-YYYY-MM-DD.md` exactly (`whatsup`) sees full runs only, without changes.
- `render-report.sh` takes the category as a fifth argument. It titles the report
  `(partial: --only C)` and replaces the scope line with one saying the counts cover that
  category only.
- `audit-dashboard.py` globbed `findings-*.tsv`, which would now pick up partial files, so it
  keeps only `findings-YYYY-MM-DD.tsv`.
- `.gitignore` gains `audit-????-??-??-*.md`, so the new names stay covered by the second layer.

**Rejected.**
- *Make `--only` imply `--no-report`:* a written partial report is useful (`--only launchd` after
  a register change). The trouble was the name, not that the report exists.
- *Keep the names and only mark the report partial:* it still overwrites the full TSV, which
  readers pick by name, not by content.
- *Rename the two existing partial reports in `~/dev/audit-reports/`:* that changes audit output
  after the fact. This entry and the session log record what they are.

**Verified: YES.** 2026-11-27:
- `bash scripts/test-dev-audit.sh`: 195 passed, 0 failed. New section 16: a same-day
  `--only launchd` after a full run leaves the full report and TSV byte-identical (shasum),
  writes the `-launchd` files, and they say partial; the full report doesn't. Section 11 also
  checks the new names are gitignored.
- `bash scripts/test-security-tools.sh`: 181 passed, 0 failed. A newer partial-run fixture with
  0 FAIL is ignored, and the dotaudit tile still reads 3.
- On the real workspace, `scripts/dev-audit.sh --only launchd --out <scratch>` wrote
  `audit-2026-11-27-launchd.md` titled `(partial: --only launchd)`, and
  `findings-2026-11-24.tsv` was unchanged.
- Not run: a negative run of section 16 against the old code. By reading the code, the old
  names make its first assertion fail.

## D99 — Triaged gitleaks history hits are acknowledged by fingerprint, not hidden · 2026-11-27

**Context.** Step 4 of the weekly audit FAILs on every gitleaks hit in an uncloned repo's history.
History is never rewritten (D11), so a hit whose key has been rotated, or shown dead because the
service no longer exists, FAILs every week. Several such hits have done so since the first full
audit, and that buries any new one.

**Decision.** A private, tab-separated file `private/audit/gitleaks-ack.tsv` lists the
acknowledged hits as `<owner/repo> <gitleaks Fingerprint> <finding ID> <verified date>`.
`security/lib/gitleaks-ack.sh` (`gitleaks_ack_split`) splits each report into new and
acknowledged hits. The audit FAILs on the new ones and adds one info line naming the finding
IDs for the rest. A fingerprint is `commit:file:rule:line`, so the file never holds a value.
Matching is per repo, and a report that can't be parsed counts every hit as new. A row is added
only after the findings register records the rotation or dead-key evidence.

**Rejected.**
- *A `.gitleaksignore` in each affected repo:* it means pushing to repos that are otherwise
  untouched or archived, and it publishes where each leak sits.
- *An allowlist in the shared `security/gitleaks.toml`:* that config also drives the gate and
  CI, so a path or regex allowlist would hide a real recurrence everywhere.
- *Downgrading every step-4 history hit to WARN:* a new leak in an old repo would no longer FAIL.

**Verified: YES.** 2026-11-27:
- `scripts/test-security-tools.sh`: 186 passed, 0 failed. The new section has 5 cases, among
  them 2 acknowledged plus 1 new giving `1 2`, and other-repo rows acknowledging nothing.
- Mutation: with the per-repo match removed, 2 cases fail. Restored.
- `shellcheck -x` is clean on the audit, the library and the test file.
- `./test.sh`: the `tools`, `shellcheck`, `coverage` and `entry` steps pass once the library is in the sh lint list. The full run's `docs` (CLAUDE.md sync) and `views` (`render-report.sh` edge) failures come from other uncommitted work in the tree, not this change.
- On the real 2026-11-24 mirrors, the split gives 0 new for the five repos with acknowledged rows
  and leaves the two repos with unrevoked keys at 4 and 3 new.
- Not run: a full non-`--quick` audit. Its next weekly run is the end-to-end check, tracked in
  `TODO.md`.


## D100 — Control room: agents-app and maintenance-app merged into one local app; notes-app stays separate · 2026-11-27

**Problem.** Pieter asked for "one front end app to see both maintenance, launchd, and agents".
There were two apps for it:
- `agents-app` (D96): always on, at a fixed bookmark;
- `maintenance-app` (D71): started by hand, with a new token and port on every run.

Launchd state was split between them: live state in one, the daily report's job grid in the
other. Neither showed the register flags the daily report already computes.

**Decision.** Merge the two into one app, `control-room`, at Pieter's request. `notes-app` stays
its own app. He asked for simple first, with stretch goals kept apart.
- `scripts/app/control-room.py` (with `bin/control-room`) is the server. It is agents-app's
  server renamed, and maintenance-app's handler serves the maintenance routes.
- Tabs, each with the same nav:
  - **Home:** three tiles (agents, launchd, maintenance) and one "Needs you" list, drawn from all
    three;
  - **Agents:** the D96 page, unchanged;
  - **Launchd:** our agents, each row joining the live state, the register trigger, and the
    daily report's last run and result. Then the plists that `launchd_inventory` flags (D78),
    then the rest;
  - **Maintenance:** the D71 pages at `/maintenance`, `/day/…`, `/live` and `/dashboard`;
  - **Flows:** the D89 and D95 page.
- The two static pages get the nav put in after `<body>` when they are served. The files on disk
  are not changed.
- The code moved; it was not rewritten:
  - `scripts/app/agents.py` holds the agent collectors and the Agents page;
  - `scripts/maintenance-app.py` is now a module: the shared handler (notes-app uses it too), the
    nav and the maintenance pages. Its own server is gone.
- Everything else from D96 holds: the guards, the same port 8750, cookie `cr`, and the token in
  `~/.config/control-room/token`.
- launchd: `com.pieterdejong.agentsapp` was removed and `com.pieterdejong.controlroom` installed
  in its place, both at Pieter's OK. The register has both rows and change lines. The old plist
  is in `archive/`.
- `bin/agents-app` and `bin/maintenance-app` are now shims that open the right tab without
  printing the token. They get archived after a week (TODO.md).

**Rejected.**
- *A third server importing both apps, keeping agents-app:* another launchd job and another
  bookmark, which is the opposite of one app.
- *Making maintenance-app always on and linking the two:* that's still two bookmarks and two
  tokens. D96 rejected an always-on maintenance-app only because it would sit beside a second
  app; with one app, that cost is gone.
- *A static page rebuilt every minute:* it can't show sessions "now", and it would lose `/live`.
- *Moving notes-app in too:* Pieter said to keep it separate. Notes are personal data, and
  they keep their own token.

**Cost.**
- The old agents-app bookmark stopped working on 2026-11-27, and a new one is needed.
- Every Maintenance page is now reachable whenever the app runs, not only while someone has
  started it. The guards are unchanged: loopback only, a token, the Host check, no writes.
- The plist inventory is cached for 30 s, because `launchctl print` runs once per LaunchDaemon.

**Verified: PARTIAL.** 2026-11-27:
- `./test.sh control-room`: 24 cases pass. They are D96's 20, plus:
  - Home's tiles match `/api/summary`, with every "needs you" source present;
  - the Launchd tab shows the daily report's result, "own, not in the register", and "in the
    register, but no plist installed";
  - every tab is 403 without the token or with a foreign Host, and carries the nav exactly once;
  - `--print-url` takes a tab and refuses any other URL.
- `./test.sh app`: 16 cases pass, now against the control-room server. A new case covers the nav
  put into the static pages, and pages without `<body>` pass through unchanged.
- `./test.sh bin`: 249 pass, including the shims (right tab, token never printed, `--help` opens
  nothing, token file mode 600).
- `./test.sh views`: 33 pass. A trailing shell comment no longer counts as a call edge: D98's
  comment in `render-report.sh` had created a false `dev-audit.sh` edge.
- Two bugs found on the way and fixed:
  - `daily-report.py`'s `launchd_inventory` crashed on an empty `<plist/>`;
  - Maintenance code spans kept their padding spaces. CommonMark strips one space on each side.
- Live: controlroom is running, `lsof` shows `127.0.0.1:8750` only, and all 9 routes answer 200
  with the cookie. No token or a foreign Host gets 403. The log holds no token.
  `dotaudit --only launchd` reports 0 FAIL and 0 WARN.
- Mobile audit on 6 tabs and 6 devices: 0 FAIL, 0 WARN. The first pass had 11 FAIL and 4 WARN:
  - mid-word splits on Launchd;
  - 10 px date headers and small checkbox labels on Maintenance (both already in D71's page);
  - long launchd labels overflowing.
  Fixed with soft breaks after `.` `/` `@`, stacked cards under 640 px, 12 px text and 44 px
  labels. The iPhone SE and iPad screenshots were looked at.
- The full `./test.sh` (1148 s): 32 of 33 suites pass, `control-room`, `app`, `bin`, `views`,
  `daily`, `notes`, `mobile`, `coverage` and `shellcheck` included; `restore` skipped (needs
  `--docker`). `docs` fails only on two sync checks: `~/.claude/CLAUDE.md` and
  `templates/CLAUDE.md` differ from their copies in `claude/`. That is other sessions'
  uncommitted work, also named in D99, and neither file is touched here.
- NOT YET: Pieter opening the new bookmark on the Mac (TODO.md).

## D101 — Control room: a Models tab reads Ollama's API and the Hugging Face cache, and never loads or unloads · 2026-11-27

**Problem.** Pieter asked for a section in the control room (D100) to list the installed and running
local models. The only views were terminal ones: `llm models`, `llm status` and `ollama ps`. A 17–24 GB
model in memory is most of this 32 GB Mac (the 2026-11-24 freeze), so "what is loaded right now" is
worth seeing at a glance.

**Decision.** A 🧠 Models tab, `/models` (and `/api/models`), built by a new module,
`scripts/app/models.py`. Home gets a fourth tile and its *Needs you* items. The tab shows:
- **In memory**: Ollama's `/api/ps`, with GB in memory and when each model unloads;
- **Ollama, installed**: `/api/tags`, each with its role from `config/llm/lineup`. A model that is
  not in the lineup, and a lineup model that is not installed, are flagged;
- **Hugging Face cache**: one row per `models--org--name` repo, with its size on disk, snapshots and
  last change;
- the Ollama version, and free disk against the 15 GB floor that `llm update` keeps.

*Needs you* lists:
- 🔴 Ollama not answering;
- 🟡 a lineup model not installed;
- 🟡 more than one model, or more than 24 GB, in memory;
- 🟡 free disk under the floor.

The page refreshes every 10 s with a meta refresh, so no new script is needed under the CSP.

The rules that keep it read-only and local:
- only GET `/api/version`, `/api/tags` and `/api/ps`, with a 2 s timeout. These never load, unload
  or download a model;
- `OLLAMA_HOST` is honoured only when it is loopback, the same rule as `bin/llm` and
  `llm-unload-idle.sh`. Any other value means no request is made, and the page says so;
- the HF cache is walked with `lstat`, and no file is read. Newer hub versions store a repo's blob as
  a symlink into the cache's shared `blobs/`. Such a link is resolved only when its target stays
  inside the cache, otherwise it counts 0. Without this, `whisper-large-v3-turbo` showed 0 GB
  instead of 1.6 GB;
- only model names, sizes and dates are shown. `/api/ps` has no prompts.

**Rejected.**
- *Shelling out to `llm models` / `llm status`*: slower, since it starts zsh and curl on every
  refresh, and it would mean parsing their text output. The API is the source they read anyway.
- *An unload button*: it would break D100's read-only rule (POST, a CSRF token). It is stretch goal
  M3 in `TODO.md`, and `llm free` does it today.
- *Running `hf cache scan`*: a subprocess per refresh, and it reads more than sizes.

**Cost.** One more module, and the HF walk is cached for 5 min. Ollama is asked three times per
Home or Models load. A down Ollama costs nothing, because the connection is refused at once.

**Verified: PARTIAL.** 2026-11-27:
- `./test.sh control-room`: 32 cases pass. Besides D100's, there are 8 Models cases against an
  in-test stub Ollama that records every request:
  - the stub saw only GETs, only to the three read-only paths;
  - memory GB and "unloads in";
  - both lineup flags;
  - Home's tile and needs;
  - Ollama down gives 200 with 🔴;
  - a non-loopback `OLLAMA_HOST` makes no request at all;
  - HF sizes count the in-cache shared blob, not a link out of the cache, and the fixture tree
    stays byte-identical;
  - token, Host and nav on `/models` and `/api/models`.
- Other suites: `app` and `ruff` pass, `bin` passes 249, `shellcheck` passes.
- Live data, on a spare port: 5 installed (60 GB), 0 in memory, 1 lineup gap
  (`inkling-2-mini:26b-a5b`), 9 HF repos (5.4 GB).
- Mobile audit: 0 FAIL and 0 WARN on `/` and `/models`, on 6 devices. It ran on real data, and on
  the stub with 2 models in memory. I looked at the iPhone SE and iPad mini screenshots.
- Live, after `launchctl kickstart -k gui/$UID/com.pieterdejong.controlroom` (with Pieter's OK; a
  restart, not a config change, so no register line): on 8750, pid 2535, `/models`, `/api/models`,
  `/`, `/launchd` and `/maintenance` answer 200 with the cookie and 403 without it. It listens on
  127.0.0.1 only. `/api/summary` reports 5 installed, 0 in memory, 1 lineup gap and 9 HF repos.
- NOT YET: a model seen live in "In memory" and gone after 5 min (`TODO.md`).

## D102 — `deploy`: one command from a local repo to GitHub, Vercel production and the portfolio page · 2026-11-19, committed 2026-11-27

**Problem.** Pieter wants to deploy any project, or its latest commit, quickly: to a GitHub repo
(private or public), from there to Vercel, and onto its padj page with the latest deploy
highlighted. The path existed only as a checklist: deploy-pipeline.md § 5 and the `go-live` skill
run `vercel-project`, `ship` and a manual wait in turn. padj shows a satellite's status only as of
padj's last build (astropieter DECISIONS #28, #30).

**Decision.** `bin/deploy [PATH] [--dry-run] [--yes] [--no-padj]` runs the checklist and
stops at the first refusal. Every check that is read-only runs before the one confirmation.
- **Before anything leaves:**
  - main, a clean tree, and not on the skip list (`skip:`/`fork:`; missing list → exit 2);
  - an origin owned by `pieteradejong`, or none;
  - `security.yml` and a `tests` job;
  - `./test.sh`;
  - `github-security-sweep.sh --check`;
  - the newest security audit at most 7 days old with no `- FAIL:` under `New:`;
  - `ship-preflight` READY or CLEAN;
  - `vercel-project check`.
- **No origin:** `gh repo create … --private` only. `--public` is refused at parse time. Going
  public stays the go-public checklist.
- **Vercel drift:** shows `vercel-project init --dry-run`, and runs `init` only with `--yes`.
- **Push:** through the gate, never with the hook-skipping flag. A HEAD that is already pushed but
  not live gets its own deployment rebuilt with `vercel redeploy`. It never runs `vercel promote`:
  a held build stays held.
- **Wait:** for `tests`, `security / gitleaks`, `security / gate` and, where the repo has one, the
  live check (`live` or `live / live`), then for the production URL's `build-commit` meta to equal
  HEAD.
  - One commit can carry a skipped and a successful run of the same name (push and
    `deployment_status` events). Any success passes, and a check fails only once every run has
    completed without one.
- **padj:** only for a public repo whose `portfolio.md` says `public: true`.
  - A changed `portfolio.md` starts `sync-projects` (a PR to merge, astropieter #29).
  - Otherwise padj's served deployment is rebuilt with `vercel redeploy` through the CLI login,
    and the command waits until `/projects/<slug>/` shows the new short SHA.
- **Reuse:** `vercel-project`, `github-security-sweep.sh` and the `ship` skill's preflight are
  called, not copied. Every one of them, and the audit directory, can be pointed at stubs through
  `DEPLOY_*` variables.
- **Name and history.** It was written on 2026-11-19 as `deploy-project` (draft number D81), but
  never committed. Meanwhile D81 went to notes-app, and the `go-live` skill pointed at a command
  that wasn't on PATH. On 2026-11-27 Pieter chose the name `deploy` (nothing else on PATH has it)
  and kept repo creation private-only. The command was then rebased onto `daily-report` and
  committed as D102.

**Rejected.**
- *Keeping the name `deploy-project`*: Pieter asked for `deploy`, and the old name was never on
  PATH, so nothing depends on it.
- *`deploy` as an alias beside `deploy-project`*: two names for one command, both to keep in the
  docs and the tests.
- *A scheduled padj rebuild* (cron in Actions through a deploy hook): a long-lived hook URL as a
  secret, and status is still hours stale.
- *Each satellite's live job calling padj's deploy hook*: the same secret in every repo, which
  astropieter #20 rejected.
- *`gh repo create --public` behind a flag*: new repos start private, and publishing has its own
  checklist.
- *Promoting a held build*: Deployment Checks exist to hold it.
- *Copying the preflight's gate rules*: two copies drift. The skill's script is the one source.

**Cost.** The confirmation is the only step between a dry run and a push, and `--yes` skips it.
That is the point of a quick deploy, and the dry run prints the same plan. The command needs the
`ship` skill installed at `~/dev/skills` (`DEPLOY_PREFLIGHT` to move it) and the private skip list.

**Verified: PARTIAL.** 2026-11-19:
- `bash scripts/test-bin.sh` → 241 passed, 0 failed. Of those, 50 cases cover `deploy`
  against stub `gh`, `vercel`, `curl`, `vercel-project`, sweep and preflight, and a `git` wrapper
  that logs only push and fetch. The fixture repos are committed through this machine's real gate.
  The cases cover:
  - every refusal, each asserting that nothing outward ran;
  - the full run, with ordering;
  - the private, `--no-padj`, `public: false` and changed-`portfolio.md` paths;
  - the already-live and pushed-but-not-live paths;
  - a red check, a red live check, a timeout, a held alias, and a padj page that never updates;
  - a new repo;
  - static checks: no hook-skipping flag, `vercel promote`, `--public`, `.env` read or token.
- Mutations were caught:
  - skip list ignored → 4 failed;
  - a red check ignored → `red gate check` failed;
  - always refusing → 5+ failed.
- shellcheck clean at default severity (`SHELLCHECK_FILES`); `./test.sh coverage` passes.
- 2026-11-27, after the rename and the rebase onto `daily-report`:
  - `bash scripts/test-bin.sh` → 241 passed, 0 failed (50 `deploy` cases).
  - Skip list ignored, on a scratch copy → 4 failed.
  - `shellcheck bin/deploy` is clean, and `./test.sh coverage`, `shellcheck` and `logs` pass.
  - A real read-only run, `deploy --dry-run ~/dev/projects/games` (cnc-web, PUBLIC) → rc 0. All 7
    checks passed, including the live sweep and the 2026-11-24 audit, whose 5 new items are all
    WARN. The plan was 0 commits to push and a padj rebuild.
- 2026-11-30, real runs, through the deploy canary (D103) on the private `deploy-canary`:
  - Four `deploy --yes --no-padj` runs found three bugs that the stubs could not show. All were
    in what `vercel-project check` named as the production URL:
    - Run 1: no URL before a project's first production deployment, so `deploy` refused every
      new project (`309af05`).
    - Run 2: the first alias in Vercel's list, whose order isn't stable. It was the team-scoped
      one, behind the Vercel login, so the build-commit tag could not be read and the run timed
      out after 900 s (`e553d1b`).
    - Run 3: after a held deployment, `targets.production` lists only that build's team-scoped
      aliases (`33b70c2`).
  - Run 4 → `good green · bad held · fix green`, exit 0. `deploy` pushed, waited for the
    Deployment Checks and saw production serve each good commit. It refused the CI-red one with
    "check 'tests' failed", and production kept the previous commit for 300 s.
  - `bash scripts/test-bin.sh` → 303 passed, 0 failed (4 new cases, each failing against the
    code before its fix).
- **The production URL, decided 2026-11-30.** `<name>.vercel.app` when Vercel lists it, else a
  listed alias that isn't team-scoped (a custom domain), else `<name>.vercel.app` anyway: Vercel
  gives every project that domain, and `init` refuses a name whose domain someone else has.
  Rejected: the first alias in the list, which is unstable and can be login-protected. Also
  rejected: asking Vercel's domains API on every check, which is one more call and one more
  stub, to get the same answer.
- **NOT YET:** the padj step on a real run. The canary repo is private, so its runs use
  `--no-padj`; the step stays covered by stubs (`TODO.md`).

## D103 — A weekly deploy canary proves `deploy` both ways on a private throwaway site · 2026-11-28

**Problem.** `deploy` (D102) passed 50 stub cases and one real dry run, but had never pushed
anything. Its central promise was untested anywhere real: a commit that is red in CI never
reaches production. Vercel's Deployment Checks are meant to hold it. Pieter asked for a canary.
He chose (2026-11-28):
- a run that proves a good commit **and** a held bad one;
- a **weekly, unattended** run, shown with the other maintenance tools;
- a **private** canary repo.

**Decision.**
- **The site.** The source is `canary/deploy-site/` in this repo, copied into the canary repo on
  every run.
  - `build.sh` writes one static page with the `build-commit` meta. It has no dependencies.
  - `test.sh` fails when `canary.txt` says `mode=fail` **and** `$CI` is set. So `deploy`'s local
    `./test.sh` passes, the commit is pushed through the gate, and only GitHub's `tests` job goes
    red. That is a real red check, reached without skipping anything.
  - CI has `tests`, `security` and `live`, pinned, in the same shape as every deployed repo.
- **The repo.** `pieteradejong/deploy-canary` is fixed in the script, not taken from the
  environment, and is used only while `gh` says it is PRIVATE. The Vercel project is
  `deploy-canary-padj`, because `deploy-canary.vercel.app` already belongs to someone else
  (checked 2026-11-28: it returns 200).
- **`scripts/deploy-canary.sh`, three phases**, each a real commit taken by
  `deploy --yes --no-padj`:
  - `good`: production serves it → `green`;
  - `bad`: `deploy` refuses on `tests`, a Vercel deployment of the commit appears, and
    production keeps the good commit for `CANARY_SETTLE` (300 s) → `held`;
  - `fix`: as good → `green`.
- **Verdicts.**
  - `blocked`: `deploy` refused before pushing anything (a stale audit, a new FAIL, a red sweep, a
    missing login). The later phases don't run, and the exit code is 2.
  - `red`: the pipeline did the wrong thing, exit 1.
  - After a bad phase that pushed, held or red, `fix` always runs, so main never stays red.
- **The clone.** It is persistent, at `~/Library/Caches/deploy-canary/deploy-canary`, because the
  gitignored `.vercel/project.json` links it to the project. It is reset to `origin/main` each
  run, but only after its origin is checked. It clones over HTTPS with only `gh`'s credential
  helper, because launchd has no SSH agent.
- **Other safeguards.** A lock directory stops overlapping runs. `CI` is unset for `deploy`.
  Pushes happen only inside `deploy`, through the gate. The report is
  `~/dev/audit-reports/deploy-canary/deploy-canary-YYYY-MM-DD.{md,tsv}`, mode 600, and output
  inside a git repo is refused (exit 3).
- **Schedule.** `macos/com.pieterdejong.deploycanary.plist` runs Sundays at 12:00, two hours after
  the 10:00 audit that `deploy` requires to be at most 7 days old. It adds 3 deployments a week,
  against Hobby's 100 a day.
- **Standing OK.** Pieter's "weekly unattended" is the standing OK for these pushes. It covers
  `pieteradejong/deploy-canary` and no other repo.
- **Shown with the maintenance tools,** after the merge: `ev_deploycanary` in the daily report,
  whose jobs the control room shows; a `deploy-canary` flow in `private/registers/flows.json`
  (D95); and the launchd register row (D69). `maintenance-status` already flags any failed
  `com.pieterdejong.*` job.

**Rejected.**
- *A good-commit-only canary*: it never shows that a red commit is held, which is the property
  that matters.
- *Canarying a real project* (cnc-web): every week it would push to a site people use, and the
  bad phase would need a red commit on its main.
- *A public or listed canary repo*: new repos start private, and a listed one would put a canary
  page on the portfolio. The padj step stays covered by stubs.
- *SSH push under launchd*: there is no agent there. HTTPS with `gh`'s login, set on this one
  clone, needs no key on disk.
- *A `deploy` flag to skip `./test.sh`* so the bad commit gets pushed: it would add a way around a
  check to the command everyone runs. A test that fails only on CI reaches the same hold with
  nothing skipped.
- *A fresh clone each run*: it would lose the gitignored Vercel link.
- *Both canaries in one `test.sh` suite*: the coverage rule finds each test on its own
  `run_suite` line, so it gets its own suite, `deploycanary`.

**Cost.**
- Three commits a week in a private repo, and about 15 minutes of a Sunday's runner and Vercel
  build time.
- The settle window takes 5 minutes of every run.
- If Vercel never reports the held build as a GitHub deployment, the bad phase reads `red`
  ("the hold was not exercised") until the check is adjusted. That is a risk to check on the
  first real run.

**Verified: PARTIAL.** 2026-11-28:
- `bash scripts/test-deploy-canary.sh` → 38 passed, 0 failed. It runs through the real gate to a
  local stand-in remote, with the real site source and stub `deploy`, `gh` and `curl`. The cases
  cover:
  - all three phases green/held/green;
  - a first run on an empty repo;
  - red when production moves to the bad commit, when no build appears, when deploy exits 0 on
    the red commit, on a refusal after the push, and when production serves a different commit;
  - blocked and not red, with nothing pushed and the clone reset;
  - a dry run that pushes nothing;
  - refusals: PUBLIC, unreachable, a foreign clone left alone, a held lock, output inside a git
    repo;
  - static checks: no push, hook skip or promote in the script, and the repo not overridable.
- Each of 7 mutations made the suite fail:
  - moved counted as held;
  - PUBLIC allowed;
  - blocked as red;
  - fix skipped after held;
  - reports at 644;
  - dry run uses `--yes`;
  - `CI` not unset.
- `./test.sh deploycanary` and `coverage` pass. `shellcheck` is clean, and so are actionlint on
  the site's workflows and `plutil -lint` on the plist. The site's own `test.sh` passes with
  `mode=pass`, and with `mode=fail` it passes locally and fails under `CI=true`.
- 2026-11-30, setup:
  - `gh repo create pieteradejong/deploy-canary --private` → PRIVATE. Dependabot alerts were
    turned on for it alone (`gh api -X PUT …/vulnerability-alerts`), and
    `github-security-sweep.sh --check` exits 0 again.
  - The first commit (`7b51551`) went through the gate. Over HTTPS, GitHub refused it: the `gh`
    login has no `workflow` scope, and that scope is needed to push `.github/workflows/`. It was
    pushed once over SSH from the interactive session.
  - `vercel-project init --name deploy-canary-padj`, then `check`: all 7 items ✓.
  - A real `deploy-canary.sh --dry-run` → exit 2, `blocked`: "deploy refused: the 2026-11-30 audit
    has new FAIL(s)". The new FAIL was llm-compiler's Gitleaks CI, which turned red that day in
    another repo. The refusal is correct, and it was not worked around.
  - That dry run found two report bugs, both fixed and tested (40 passed):
    - a skipped row's empty commit shifted its columns, because `read` with `IFS=tab` merges
      empty fields;
    - a blocked row showed `deploy`'s closing line instead of its `✗` reason.
    Reverting the first fix fails exactly the new case.
- **The `workflow` scope, decided 2026-11-30.** Weekly runs change only `canary.txt`, which HTTPS
  can push. A change to `canary/deploy-site/.github/workflows/` is pushed to the canary repo by
  hand over SSH before the next run. Otherwise that run stops at the push.
  Rejected: adding `workflow` to the `gh` token, because every tool that uses `gh` would then
  carry it, for a file that changes about once a year.
- 2026-11-30, real runs:
  - The llm-compiler FAIL was a flaky workflow, fixed in that repo (its decision #1). A full
    audit then had no new FAIL.
  - Runs 1–3 were `blocked`, then `red` on the fix phase twice; all three were `deploy`
    production-URL bugs (D102). The bad phase was `held` in both runs that reached it.
  - Run 4 → **`good green · bad held · fix green`**, exit 0. Report:
    `~/dev/audit-reports/deploy-canary/deploy-canary-2026-11-30.md`. The hold works the way the
    script reads it: CI `tests` red, a Vercel build of the red commit, production unchanged for
    the 300 s settle window. The open risk under Cost does not occur.
  - `bash scripts/test-deploy-canary.sh` → 41 passed, 0 failed. A red row now gives `deploy`'s
    `✗` reason.
  - `com.pieterdejong.deploycanary` installed (Pieter's OK, after the green run):
    `launchctl bootstrap` exited 0, `launchctl print` shows Weekday 0 12:00, the installed copy
    is byte-identical to `macos/`, and the launchd register has its row and a Changes line.
    `dotaudit --only launchd` reports nothing on it.
- **NOT YET:**
  - the daily report and flows entries (phase B);
  - the first Sunday 12:00 run under launchd, on 2026-12-06 (`TODO.md`).

## D104 — The Slack connector is denied in settings, not removed from the synced plugins · 2026-12-01

**Problem.** Two plugins synced from the claude.ai account, `engineering` and `productivity`
(the `knowledge-work-plugins` catalog), each bundle a Slack MCP connector
(`https://mcp.slack.com/mcp`). Its `authenticate` tools showed up in sessions. Pieter does not use
Claude with Slack and asked (2026-12-01) to remove everything related to it.

**Decision.** Deny both servers in `permissions.deny`, in the repo's `claude/settings.json` and in
the live `~/.claude/settings.json`: `mcp__plugin_engineering_slack` and
`mcp__plugin_productivity_slack`. A deny rule on a server name drops all of that server's tools
from the session.

Rejected:
- **Editing the synced plugins' `.mcp.json`.** Claude Code owns that directory
  (`~/.claude/plugins/synced/`) and rewrites it on the next sync.
- **`syncClaudeAiPlugins: false`, or uninstalling the plugins.** Either one also drops the plugins'
  skills and their other connectors, which were not asked about. Pieter can still turn the plugins
  off on claude.ai.

Left as they are, because they are not about using Claude in Slack:
- the gate's `slack-token` secret pattern (`security/patterns.sh`), which catches leaked tokens;
- the mention of Slack.app in `bin/weekly-disk-cleanup.sh`;
- Slack.app itself.

**Verified:** 2026-12-01. `jq '.permissions.deny[-2:]'` shows both entries in both files. Right
after the edit, the session reported `mcp__plugin_engineering_slack__authenticate` and
`__complete_authentication` as no longer available. `claude-config-check.py --quiet`: its only
FAIL is the existing unlisted http hook `127.0.0.1:7777`, which this change did not touch.

## D105 — `maintenance` opens with DO NOW advice: it prints commands and runs none · 2026-12-03

**Problem.** `bin/maintenance` showed numbers (load, CPU, memory, swap, disk) but never said what
to do about them. Pieter asked for it to open with actions that improve performance right away,
memory and paging included. A run that day showed what the numbers hid:
- Chrome held 9.4 GB across 98 processes, but the per-process top 5 showed only 1 GB of it;
- swap was 7.6 GB and compressed memory 26% of RAM after 13 days up, while the kernel's pressure
  level still read "normal".

**Decision.**
- A first section, `--- DO NOW ---`, with at most five lines. Each is `⚠` or `✗` with the advice,
  plus an indented `$ command` when there is one to copy. Lines are ranked by roughly the MB the
  action frees, with low disk and memory pressure first. A healthy Mac gets one `✓ Nothing to do`.
- The script measures everything first, then prints. The sections after DO NOW read what was
  already measured, so their output is unchanged.
- Memory is added up per app: every process inside `X.app` counts for the outermost `X`. The OS's
  own processes (`/System`, `/usr`, `/sbin`, `/bin`) are left out, because you cannot quit them.
- The triggers and thresholds are named variables at the top of `bin/maintenance`. The table is
  in `docs/maintenance.md` § Quick look.
- The only new probe is `colima status` plus `docker ps -q`, both read-only.

**Rejected.**
- *A `--fix` flag that asks y/N for each action and runs the safe ones.* Pieter chose tell only.
  Quitting an app or restarting can lose work, so it stays his call, and the script stays
  read-only, as its test requires.
- *Advising `sudo purge`.* D86 still holds: it needs a password, and macOS refills the memory
  within minutes.
- *`kill` or `pkill` commands.* The quit advice is `osascript … quit app`, which lets the app save
  its state. Processes that are not apps get advice in words, with no command.
- *Ranking single processes, as mem-report does.* That hid Chrome's 9.4 GB as a 1 GB row.

**Cost.** Two more `ps` reads and one `colima status` (~0.2 s). A run still takes a few seconds,
most of it `top`'s one-second sample.

**Verified:** 2026-12-03.
- `./scripts/test-bin.sh`: 315 passed, 0 failed. That includes 12 new DO NOW cases:
  - a healthy Mac gets one ✓;
  - per-app totals, with no paths and no OS processes;
  - pressure halves the app limit;
  - swap leads to a restart after ≥ 7 days up, or to quitting the biggest app;
  - compressed ≥ 25% alone triggers the swap line;
  - an idle Colima gets `colima stop`, a busy one nothing;
  - an Ollama model gets `llm-unload-idle.sh`;
  - a core hog is named;
  - disk under 10 GB is ✗ and first;
  - at most five lines;
  - no action is run.
- `shellcheck` is clean, and `/bin/bash -n` (3.2) parses it.
- Real runs of `bin/maintenance --plain` and the drawn view on this Mac, shown above.

## D106 — GitHub advanced security: free features swept on public repos, enforced one at a time · 2026-12-03

**Problem.** The sweep (D13) turned on three things: secret scanning, push protection and
Dependabot alerts. GitHub offers more for free on public repos, and on 2026-12-03 all of it was
off on `dotfiles` and `astropieter`:
- CodeQL default setup: `not-configured`;
- private vulnerability reporting: off;
- secret-scanning non-provider patterns and validity checks: off;
- rulesets: none.

Pieter asked for the advanced GitHub security recommendations across all repos.

**Decision.**
- `github-security-sweep.sh` gains five settings, each with an `--only` key:
  - `ext`: non-provider patterns and validity checks (public). Where GitHub accepts the PATCH but
    leaves them off, the result is `unavailable`, not an error.
  - `pvr`: private vulnerability reporting (public).
  - `codeql`: CodeQL default setup (public). A repo with no supported language is
    `not-supported`, not drift.
  - `wfperm`: default `GITHUB_TOKEN` permission set to read (all repos). The repo's own
    can-approve-PRs setting is sent back unchanged.
  - `ruleset`: ruleset `baseline-main` (public) on `~DEFAULT_BRANCH`, with only `deletion` and
    `non_fast_forward`.
- All changes go through the settings API only, so nothing is committed.
- Rollout is one key at a time (`--apply --only <key>`), recently active repos first
  (`--pushed-since`).
- `--check` enforces only the `ENFORCED` list (`ss dep` today). A key joins the list once it has
  been applied account-wide. `--check` refuses `--only` and `--pushed-since`, so the check the
  weekly audit and `bin/deploy` run never covers less than before.
- Weekly audit section 12: open CodeQL alerts (FAIL per repo for critical/high, one WARN for the
  rest) and private vulnerability reports waiting for triage (FAIL). It uses read-only GETs over
  the public repos in section 3's TSV, so the skip list applies.

**Rejected.**
- *Required status checks in the ruleset.* They block a direct push to `main` until checks pass,
  which changes how every repo is worked in. This is EN-3, Pieter's open decision; private repos
  would also need a paid plan.
- *Enforcing SHA-pinned Actions (`sha_pinning_required`).* 107 repos call
  `security-reusable.yml@main` on purpose (`uses:` takes no expressions; see the `security-prev`
  entry), and about 60 more references are tag-pinned. Turning it on could fail CI in all of them
  at once. dotaudit's `unpinned-action` already reports the debt, repo by repo.
- *Paid GitHub Advanced Security (Code Security, Secret Protection) for the ~29 private repos.*
  D12 stands: the gate, gitleaks in CI and the weekly history scan cover secrets. CodeQL on
  private repos isn't worth a paid org plan for one person.
- *Dependabot security-update PRs.* They would be commits made through GitHub (D13).
- *A `codeql.yml` workflow committed to each repo (advanced setup).* That means 100+ commits.
  Default setup needs no file and is managed by GitHub.
- *A `SECURITY.md` in each repo to go with private reporting.* That too would be commits, and
  GitHub shows the "Report a vulnerability" button without one.
- *Letting `--check` take `--only`.* The auto-mode classifier refused that version as undermining
  oversight, and it was right: a narrowed check could pass while an enforced setting had drifted.

**Cost.**
- A dry run over all settings makes up to eight GETs per repo, about 1,100 calls, and takes about
  20 minutes.
- `--check` still makes the same two calls per repo as before.
- CodeQL default setup runs on GitHub's free public-repo minutes and adds alerts to triage, which
  is why it starts with the recently active repos.

**Verified:** 2026-12-03, partly.
- `./scripts/test-security-tools.sh`: 220 passed, 0 failed. That includes 33 new cases (27 for the sweep, 6 for section 12):
  - all seven settings planned on a drifted public repo;
  - only `dep` and `wfperm` on a private repo;
  - `not-supported` for no language, and extras `not offered`;
  - `--only` and `--pushed-since` scope;
  - `--check` refuses both flags and queries only enforced settings;
  - the ruleset body has no required checks or PR rule;
  - can-approve is kept;
  - a failed change exits 1;
  - section 12 FAIL/WARN/info lines, and section 3 reading the wider TSV.
- `shellcheck` is clean (the only output is SC1091 info notes).
- Real dry run, 2026-12-03, all settings, GETs only (`audit-reports/github-security-2026-12-03.tsv`):
  exit 0, 0 errors. Of 166 repos swept (115 public, 51 private), the enforced `ss` and `dep` were
  already on everywhere. Would change: `pvr` 115, `ruleset` 115, `ext` 115, `codeql` 103 (12 public
  repos are `not-supported`), `wfperm` 53 (52 public, 1 private still default to write).
- Nothing has been applied yet: `--apply` waits for Pieter's OK
  (`~/dev/TODO.md`). **Verified: NOT YET** for the real apply, for whether GitHub offers `ext` on
  user-owned repos, and for the CodeQL alert volume.

## D107 — Commits and pushes in Pieter's own repos are pre-authorized · 2026-12-09

**Problem.** Every instruction file said to confirm before each push. Work sat uncommitted for days
(on 2026-12-09 `dotfiles` held 14 modified files and 3 unpushed commits across several sessions),
and the Stop hook kept asking about it. Pieter asked for assistants to be aggressive about
committing and pushing.

**Decision.** `claude/CLAUDE.md` § Commit and push is a standing authorization: commit after every
coherent, working step, staging only the session's own files, and push right after, following the
repo's branch convention. Guardrails stay: `origin` owner must be `pieteradejong`; no do-not-touch
repos, forks or upstream clones; no force-push or rewriting pushed history; no secrets, `.env*` or
`private/` content; run the repo's tests or pre-commit checks first and don't push a red build.
Visibility changes, publishing and deploys still need confirmation. The floor line in
`claude/CLAUDE.md`, § Ask first in `~/CLAUDE.md`, `claude/dev-CLAUDE.md` and
`docs/policy/security-and-privacy.md` § 7 now name this as the exception. The phrase
"Confirm before outward actions" stays, so `claude-config-check.py` still finds it.

**Rejected.**
- *Commit freely, push only on request.* Unpushed commits on a laptop are not a backup, and a
  second confirmation step was what left work stranded.
- *Dropping push from the floor entirely.* The floor also guards other people's repos and
  forks; it now points to the exception instead of losing the rule.

Verified: `python3 scripts/claude-config-check.py` → floor PASS (the 2 hooks FAILs predate this
change); `diff claude/CLAUDE.md ~/.claude/CLAUDE.md` and `diff claude/dev-CLAUDE.md ~/dev/CLAUDE.md`
→ no output.

## D108 — Every pushed repo with code is tested in CI; the gate checks the wiring · 2026-12-09

**Problem.** `repo-standards.md` § Scripts said every repo with code has a `test.sh` and that CI
runs it, and `~/dev/CLAUDE.md` said `test.sh` exits 0 before a commit "where a repo has one".
Nothing enforced either. The gate never looked at `test.sh`, no hook ran it, CI only ran the
security workflow, and dotaudit reported the gaps as INFO. The 2026-12-08 audit found 8 repos with
no `test.sh`, 3 whose `test.sh` runs no test command and 28 that track no test files. A red CI run
(edgeapp) surfaced only in the weekly audit.

**Decision.** Pieter chose this on 2026-12-09:
- The push gate (`check_tests_at` in `security/gate.sh`, from `check_repo_at`, so the local
  pre-push and `gate.sh ci` in `security-reusable.yml` both enforce it) blocks a repo with a code
  manifest that has no `test.sh` (`no-test-sh`), a `test.sh` matching no test runner
  (`test-sh-shallow`), or no workflow running `./test.sh` (`no-tests-ci`). Docs-only repos and
  listed personal-data repos are exempt; forks and non-own remotes already skip the standards.
- The gate checks the wiring and runs nothing. CI runs the tests.
- After a push the assistant watches the run (`claude/CLAUDE.md` § Commit and push, the `ship`
  skill's step 9). Red is not done. `ci-status.py` reports a red tests workflow as a FAIL.
- The patterns live once in `security/patterns.sh`. dotaudit reports the same gaps as WARN, so
  repos not pushed since still show up. The ship preflight predicts the three blocks with the
  same patterns.

**Rejected.**
- *`test.sh` in pre-push.* This is the strictest option, but every push would wait for the full
  suite, and some suites take minutes. CI runs the same script anyway.
- *`test.sh` in pre-commit.* It works against D107's small, frequent commits.
- *Warn for 30 days, then block.* A date switch in the gate is one more thing to remember and
  remove. Blocking on the next push is how `no-security-ci` rolled out, and it worked.
- *Add `test.sh` and CI to every repo now.* That touches repos nobody is working on, and makes
  bulk sweeps likely to reach forks.
- *Also require tracked test files.* This would block 28 repos at once. A `test.sh` that runs
  shellcheck, ruff or tsc is still a real check. `no-tests` stays a dotaudit finding.

**Known gaps.**
- `TESTS_CI_ERE` matches the text of a workflow. A tests job that is disabled with `if: false`,
  or runs only on `workflow_dispatch`, still passes.
- `QUALITY_RUNNER_ERE` counts `shellcheck` and `tsc` as testing.
- A do-not-touch repo with a manifest is blocked on its next push, like any other own repo. Such
  pushes happen only when Pieter asks for a change there.
- The gate reads workflow text, not triggers. A tests workflow limited to `push: branches: [main]`
  passes, but it leaves branch pushes untested; `skills` was like this until its D108 commit.
- A shell-only repo with no code manifest (such as `skills`) counts as docs-only and is not bound.

Verified: NOT YET — filled in after `./test.sh` and the first CI run on branch `tests-rule`.

## D109 — Every session logs decisions, changelog, TODO and summary in markdown, wherever it starts · 2026-12-10

**Problem.** The rules to log design decisions, changelog lines, open items and a session summary in
markdown were in full only in `~/dev/CLAUDE.md` § Session workflow, steps 3–6. That file loads only
for sessions started under `~/dev`. `~/.claude/CLAUDE.md` and `~/CLAUDE.md` restated only the
changelog rule, so a session started in `~/.claude` or `~` had no rule for decisions, TODO or session
logs. Pieter asked that every design decision, TODO and changelog entry be logged in markdown.

**Decision.** `claude/CLAUDE.md` (copied to `~/.claude/CLAUDE.md`) and `~/CLAUDE.md` replace
§ Changelog in every project with § Every change is logged in markdown. It names the four records and
their files, and keeps the changelog rule's wording. It points to `~/dev/CLAUDE.md` § Session workflow
for the full rules and to the `log` skill for doing them. A session outside a repo writes its record
in the repo that owns the file it changed (`dotfiles` for Claude config), or asks where. Step 3 of the
workspace file says "every design decision", the user's words, and keeps its definition.

**Rejected.**
- *Copy steps 3–6 in full into the global file.* Two full copies drift, and length costs every
  request (`ai-instructions.md` § Layers). A short restatement with a pointer follows the precedent of
  the floor (D88) and the changelog section.
- *Leave it to the `log` skill.* A skill runs only when invoked. The rule has to be loaded to be followed.

Verified: `cmp claude/CLAUDE.md ~/.claude/CLAUDE.md` and `cmp claude/dev-CLAUDE.md ~/dev/CLAUDE.md`
match; `scripts/claude-config-check.py` floor PASS; `./test.sh` run before the commit.

## D110 — Instruction files tuned for speed: end every task pushed, drop per-task ceremony, one home per rule · 2026-12-11

**Problem.** Pieter asked whether the instruction files make sure every change is committed and
pushed, then asked for them to be tuned for the fastest development that still holds security and
privacy. Four things cost time on every task without adding protection:
- The push rule (D107) was text only. No hook looked at `git status` or unpushed commits, so a
  turn could end with work left behind.
- Before every push, the workspace file asked for `github-security-sweep.sh --check` and a fresh
  audit. That re-checks GitHub *settings*; the content of every commit is already checked by the gate
  and by gitleaks in CI. On 2026-12-11 the sweep alone took over two minutes.
- Per-session ceremony: `docs/SESSIONS.md` for every session, `deps-vet` on first work in any repo,
  `mobile-vetting` on any markup or CSS change, and CI watched in the foreground after each push.
- The changelog rule was copied into four instruction files, and two reference sections (model
  selection, docs lookup) loaded in every `~/dev` session. `claude/dev-CLAUDE.md` was 227 lines,
  over `claude-md-check`'s 200.

**Decision.**
- *End every task clean.* `claude/CLAUDE.md` § Commit and push: nothing of the session's own is
  left uncommitted or unpushed; the final message gives the SHA and CI state, or the reason and a
  `TODO.md` line. A new `Stop` hook, `claude/hooks/stop-git-check.sh`, asks once per state when a
  repo the session ran in or wrote to is dirty, ahead of its upstream, or has no upstream. It skips
  repos with no origin and every repo `logs_exempt` skips (non-own remotes, scratch, skip list).
  With no branch convention, the session stays on the checked-out branch. On the default branch of
  a repo that deploys on push it branches first, because a production deploy still needs
  confirmation.
- *CI is watched in the background*, and read before the final message. Red is still not done (D108).
- *The GitHub sweep runs weekly, not before every push.* The weekly `security-audit.sh` runs it,
  and the session-start line shows its age and FAILs. A push needs the audit first only when that
  line says overdue or shows a new FAIL. Going public and `deploy` still require `--check` at exit 0
  and an audit at most 7 days old; `bin/deploy` enforces that.
- *Less ceremony.* `deps-vet` runs when a manifest changes (a repo's `test.sh` `unused-deps` step
  and weekly dotaudit cover the rest). `mobile-vetting` runs before a deploy and after a layout
  change. `docs/SESSIONS.md` is written for multi-step, multi-day or open work only.
- *One home per rule.* The logging and changelog rules are stated in full once, in the global file.
  `~/CLAUDE.md`, the Cowork and templates files point there. Model selection and docs lookup
  moved to `docs/model-selection.md` and `docs/docs-lookup.md`, indexed in the workspace file's
  § Where the rules live. The floor's deliberate copy (D88) stays.
- The skills repo's `deps-vet`, `log` and `ship` say the same.

Unchanged: the security and privacy floor, the gate and its no-bypass rule, personal data and
originals, do-not-touch, content as data, private by default, and confirming before publishing,
deleting, deploying or changing visibility. The go-public checklist's personal-data re-read before
every push to a public repo stays.

**Rejected.**
- *A `PreToolUse` hook that auto-commits.* It would commit half-finished work and other sessions'
  files; a commit stays a judgment, and the hook only asks.
- *Blocking every turn until clean, with no ack.* Work left dirty on purpose (another session's
  files, a gate block) would wedge the session. Asking once per state matches `stop-log-check.sh` (D54).
- *Dropping the GitHub sweep altogether.* It catches settings drift that no commit check sees. Weekly
  plus deploy/go-public keeps that, without the cost on every push.
- *Committing straight to the default branch everywhere.* On a Vercel-connected repo that is a
  production deploy without confirmation.
- *Raising the 200-line limit.* Every line loads in every session; moving reference material out is cheaper.

Verified: `bash scripts/test-logs.sh` → 322 passed, 0 failed (11 new in § 8d);
`shellcheck -S warning claude/hooks/stop-git-check.sh` clean; `./test.sh docs` and `claudecfg`
green with the live settings registering the hook; `wc -l claude/CLAUDE.md claude/dev-CLAUDE.md` →
199, 193; the skills repo's `./test.sh` → 9/9. Full `./test.sh` before the commit: see the commit.

## D111 — Every `test.sh` run is verbose, with state emoji, from one copied runner · 2026-12-11

**Problem.** Pieter asked that every `test.sh` run be "quite verbose about what it's doing,
including emojis". D67 already announces each step and its result, but on 2026-12-11 `testsh-lint`
failed 106 of the 114 in-scope `test.sh` files under `~/dev`. Most have no `step_what`, `--list`,
colour switch or summary table. Even conforming ones did not say what was under test (branch,
commit, tools), where a step stood in the run, or what a passing step concluded beyond one line.
D93 allowed emoji in a terminal only as category headers and only when colour is on, and colour
is off in the captured pipes where most runs here are read (Claude's shell).

**Decision.** One runner, `~/dev/skills/test-sh/references/verbose-test.sh`, that a repo copies
whole and fills with its step bodies (skills decision #4). On top of D67 it prints:
- a preamble: project, `branch @ sha` with the uncommitted count, mode, tool versions, log dir,
  and the planned steps with how many will be skipped;
- `[n/N]` on every step line (the suite runs once with `PHASE=plan` to count);
- the function a step calls when it is not a command;
- the last 3 output lines of a passing step.

`-v`/`--verbose` streams every step, and is on by default under CI, whose logs are read later by
someone who was not watching. `-q` cuts a step to one line.
State emoji sit beside the symbols: 🧪 suite, 🔵 step, ⏳ heartbeat, ✅/❌/⚠️ results, and 🟢/🔴/🟡 in
the table and the closing line. They are on by default, `NO_EMOJI=1` turns them off. The skill's
`testsh-lint` fails a `test.sh` that lacks `verbose`, `position`, `preamble` or `emoji`, so
dotaudit's `test-sh-shape` reports them too. `repo-standards.md` § Scripts points to the runner.
This supersedes D93's "emoji only when colour is on" for `test.sh`. Other scripts keep D93 until
they adopt the runner.

**Rejected.**
- *Emoji only when colour is on* (D93): in a pipe they would never show, and the owner asked for
  them. The `✓ ✗ ▷ ▶` symbols stay on every line, so grep and tests that look for them still work.
- *Streaming every step by default on a terminal.* Hundreds of `ok` lines scroll the step lines
  away; locally the default is the last 3 lines, and `-v` or CI streams.
- *A sourced helper shared across repos.* A clone must run `./test.sh` on its own (§ Scripts,
  Self-contained); a copied block is the existing convention.
- *Counting the plan by re-running `./test.sh --list`.* A second process, and every flag passed
  through; running `suite()` twice in-process costs nothing.
- *Converting all ~105 remaining repos in the same session.* One port, test run, commit, push and
  CI watch per repo; that waits for Pieter's go-ahead on a multi-agent run (TODO).

**Verified:** skills `./test.sh` lint step (75 assertions). The reference lints clean and passes,
and prints the plan, `[2/3]`, `✅ ✓ pass`, the step's output and `🟢 PASS`. `NO_EMOJI=1` leaves
no emoji and keeps the symbols. A failing step exits 1 with `❌ ✗ FAIL  unit exited 4` and a rerun
line. Each new lint id trips on its own broken variant. The suite also passed under
`GITHUB_ACTIONS=true`, which caught colour leaking into nested runs (fixed). Skills CI on
`verbose-testsh` (8e2ec1f) was green: CI and security.

## D112 — Weekly private push mirror of every own GitHub repo to GitLab.com · 2026-12-12

**Problem.** Every own repo (179 that are not forks, about 170 MB) lives on GitHub alone, apart from
the local clones and the `~/dev` Drive backup. A locked, suspended or lost GitHub account would
leave no second git host. Pieter asked for a mirror on another hosted service. GitHub stays
primary, because CI, the Vercel deploys and the security workflow all depend on it.

**Decision.** `bin/git-mirror`, run weekly by launchd (Sundays 11:00), pushes each own repo to a
**private** project of the same name in the GitLab.com group `pieteradejong-mirror`.
- **Scope:** `gh repo list` minus forks, minus a private exclude list
  (`private/registers/git-mirror-exclude.txt`). The script refuses to run without that list, so
  a lost file cannot send an excluded repo out. The list starts conservative: every own repo the
  privacy register says holds personal or family data in git, plus the private repo itself.
- **What is pushed:** `refs/heads/*` and `refs/tags/*` only, from a bare cache of the script's own
  (`~/Library/Caches/git-mirror/`), with `--prune`. Then the GitLab refs are compared with the
  cache's. Every project is created with `visibility=private`, public repos included, and a
  project that reads back as anything else is never pushed to.
- **Credentials:** the GitLab token is in the login Keychain (`git-mirror-gitlab`), stored by
  Pieter. curl reads it on stdin (`--config -`), and git through a `GIT_ASKPASS` helper that reads
  the Keychain itself, with git's credential helpers off for the push. So the token is never in
  argv, a log, a report or git config. GitHub is read over HTTPS with `gh` as the credential
  helper, because launchd has no SSH agent.
- **Logging:** every run except `--list` appends one line to `~/Library/Logs/git-mirror/runs.log`,
  with trigger, mode, counts, exit and report path. That includes runs refused at setup. It also
  writes a per-repo report to `~/dev/audit-reports/git-mirror/` (mode 600). The plist appends the
  agent's own output to `launchd.out`. A failed run shows in `maintenance-status`.

**Rejected.**
- *Codeberg as the mirror.* Its terms aim at free-software projects. Private content is capped at
  100 MB unless asked for, and projects that are mostly AI-generated are not allowed. It fits as an
  optional second home for the public repos only (TODO).
- *sourcehut and Azure DevOps Repos.* Both work. sourcehut is paid, and Azure is heavy for a backup.
  GitLab Free gives unlimited private projects at 10 GiB each (docs.gitlab.com, 2026-12-12), far
  above the largest repo here.
- *GitLab pull mirroring.* Pulling from GitHub needs a paid tier, and it would need a GitHub token
  stored on GitLab.
- *A GitHub Action per repo.* That is 179 workflow changes, a GitLab secret in every repo, and the
  fork and exclude filter spread across repos instead of kept in one place.
- *`git push --mirror` from the security audit's cache.* That cache holds only repos with no local
  clone, and it carries GitHub's `refs/pull/*`. Coupling the two jobs would make each depend on the
  other's schedule.
- *Mirroring public repos as public.* That would add a second public surface to keep swept, and
  it adds nothing for a backup.

**Verified:** `./test.sh gitmirror`: 36 assertions against stub GitHub and GitLab. Forks and listed
repos are never created. Projects are created private, and public repos stay private. Heads and tags
are mirrored, with no `refs/pull/*`. A deleted branch is pruned. `--check` exits 1 on drift and pushes
nothing. A non-private project is never pushed to. The token is absent from curl argv, output,
`runs.log`, the report and the cache. Lock, missing token and report-in-repo exit with their codes.
`git-mirror --list` against the real account: 172 in scope, 24 excluded (17 forks, 7 listed).
NOT YET: the `GIT_ASKPASS` path over HTTPS and the real GitLab API. They need Pieter's token, then
a first `--only` run (TODO).

*Addendum 2026-12-12:* the group Pieter created is `github-mirror2026`, the URL path, with display name `github-mirror`, not `pieteradejong-mirror`. `GITLAB_GROUP` now defaults to that, and private decision #19 means this group. **Verified:** `./test.sh gitmirror` green after the change (the test sets its own group name for the stub API).

*Addendum 2026-12-12, first real run:* a private canary repo, `pieteradejong/mirror-canary` (no data:
README, a timestamp, the security workflow, one extra branch, one tag), was the first repo mirrored.
`git-mirror --only mirror-canary` exited 0 and created the project. **Verified:** the GitLab API reports
`visibility=private`, and an anonymous `ls-remote` is refused. A `git clone --mirror` back from GitLab
through a Keychain `GIT_ASKPASS` helper is identical to GitHub's mirror (3 refs, `diff` empty), and
`git fsck --full` is clean. `--check` exits 0. This covers the D112 `NOT YET` items (the HTTPS askpass
path and the real API) for one repo. The full run is still open (TODO).

*Addendum 2026-12-12, full run, weekly canary, install:* after D113, a 10-repo stage passed 10/10, then the full run covered 173 repos: 163 in sync (152 created), 1 empty, 0 drift, **9 refused by the gate**. Each of the 9 is gitleaks hits in old history, and each was already an open finding in the private register, so nothing new is exposed. They are left failing rather than auto-excluded. Rejected: excluding them, which would hide the gap and remove the weekly nudge to clear those findings. Each run exits 1 until they are cleared (private findings GM-1). The canary is now part of every full run, not a separate job: it commits a fresh timestamp to `mirror-canary` through the gate, mirrors it with the rest, then restores it from GitLab and checks refs, timestamp and `git fsck`. Rejected: a separate canary plist, which could pass while the real run is broken. Failure rows now show the gate's `BLOCK` reasons. The plist is installed. **Verified:** `./test.sh gitmirror` green (46 cases); `launchctl print` shows Weekday 0 Hour 11, and the installed plist is `cmp`-identical to the repo copy; a `launchctl kickstart` run logged `trigger=launchd mode=push repos=173 ok=163 empty=1 failed=9 drift=0 exit=1 canary=ok`, so the HTTPS fetch, the Keychain token and the restore all work under launchd with no SSH agent.

## D113 — The gate asks gitlab.com for visibility, and treats the private mirror group as a personal-data destination · 2026-12-12

**Problem.** The first staged run of `bin/git-mirror` (D112) had 9 of 10 pushes refused by the gate.
The gate could get a visibility answer only from GitHub, so every GitLab remote was UNKNOWN and treated
as public. Also, personal data blocks even on a PRIVATE remote unless the repo is in the private
personal-data list. A mirror's first push re-checks the whole history, and older commits carry the
pre-noreply author address. So most older repos could not be mirrored without changing the gate.
Bypassing it was ruled out. Pieter: "maintain security and privacy gates".

**Decision.**
- `security/lib/visibility.sh` gains `gl_path_from_url` and `gitlab_visibility`. **Only for gitlab.com**,
  it asks `GET /api/v4/projects/:path` with the token from the Keychain item `git-mirror-gitlab`. That
  name is a constant, not an environment setting. curl gets the token on stdin.
  - `private` gives PRIVATE.
  - `public` or `internal` gives PUBLIC.
  - No token, an error, a timeout or any other host gives UNKNOWN, which still blocks.
  - Answers share the GitHub cache under a `gitlab.com/` prefix: PRIVATE for 1 h, PUBLIC for 24 h.
- `is_personal_data_repo` in `security/gate.sh` also matches `gitlab.com/<group>/*` and
  `gitlab.com/<group>/<project>` lines. The private list now holds `gitlab.com/github-mirror2026/*`. As
  for GitHub repos, the exemption applies only when visibility is PRIVATE. Personal data then warns
  instead of blocking. Secrets, large files and every other check still block.

**Rejected.**
- *Trust the group by name, without asking GitLab.* The gate would keep calling it private even if the
  group were made public.
- *Scan only commits GitHub already has.* Secrets in old history would then reach GitLab unchecked.
- *Mirror only repos whose whole history passes.* That would leave most older repos without a backup.
- *Bypass the gate for mirror pushes, or switch hooks off in the cache.* That breaks a hard rule.

**Verified:** `./test.sh gate` passes, including 20 new cases. A listed private group warns on
personal data. An unlisted private project blocks, and so do public, internal, an API error and a
missing token. No API call is made, so no token is sent, for `gitlab.example.com`. The token is never in
curl's argv or the gate's output, and does reach curl on stdin. The answer is cached. A secret still
blocks on the listed private group. Real run: `git-mirror --only` on the 10 smallest repos went from
1 of 10 to 10 of 10 in sync (report `git-mirror-2026-12-12-1511.md`).

## D114 — Backup jobs drawn as Airflow-style DAGs on the flows page; no orchestrator yet · 2026-12-13

**Problem.** Pieter asked for a DAG of the backup flow, "modelled after Airflow". The order of
steps inside each backup job, and between jobs, lived only in code and in prose. Examples: build
the dev list before syncing dev, check only after a clean sync, check every notes copy byte for
byte, write the report whatever happened, and run the messages archive steps in order and stop at
the first failure. The flows page (D89, D95) shows flows from source to destination, a scripts call
graph and run history. It does not show the steps inside a job, why a step did not run, or which
lock and which folder two jobs share. Four of the five jobs had a red step that day.

**Decision.**
- Step 1 is documentation and visualization only, which Pieter chose. Running the DAGs for real is
  an open decision in `TODO.md`.
- The DAGs go in the existing private catalog `private/registers/flows.json`, in a new `dags`
  section, beside the flows they refine. They use Airflow vocabulary: tasks, operators, upstream
  edges, trigger rules (`all_success`, `none_failed`, `all_done`, `one_failed`), pools (the
  per-target `flock`), connections, a mapped task (the per-repo mirror push) and datasets (folders
  one job writes and another reads). There are five DAGs with 55 tasks: `docs_backup`,
  `notes_on_save`, `messages_backup`, `git_mirror` and `media_backup`.
- New `scripts/flows-dags.py`, loaded by `flows-map.py` like `flows-views.py`, adds a DAGs tab.
  Per DAG it draws a left-to-right Graph view of the latest run and a Grid view of the last 14
  runs, plus a pools table and a datasets table.
- Task states use Airflow's names, each with a colour and a symbol (D93). They are read from the
  files each job already writes: `backup_docs.py` reports, the messages daily log, git-mirror's
  `runs.log` and the media upload log. States the files don't give are inferred by trigger rule. A
  step that ran implies its upstreams succeeded, and a failure marks the steps below it
  `upstream_failed`. Log lines and file names never reach the page (D70).
- A drift line compares `docs_backup` with the keys of `TARGETS` in `backup_docs.py`. A catalog
  error (unknown upstream, cycle, unknown trigger rule) is shown on its DAG and not drawn.
- `docs/backups-dag.md` (public) maps the Airflow terms to the launchd jobs and shows each DAG's
  shape in generic mermaid. The family subset targets appear there only as a placeholder.

**Rejected.**
- *Install Apache Airflow now.* It needs a scheduler, a webserver and a metadata DB running all
  the time, and about 200 pip dependencies, to order five jobs that launchd already runs. It may
  still win later; that is the `TODO.md` decision.
- *A separate public spec, CLI and page (`backups/dags.toml`, `bin/backup-dag`).* That was the
  first plan. It would have been a second catalog beside `flows.json` and a fourth surface (D95's
  reason against new apps), and a public spec would have had to hide the family targets. Pieter
  chose the tab once the overlap was shown.
- *Hand-drawn mermaid as the only view.* D89 rejected that: it is wrong the first time a job fails
  or is fixed. The mermaid in the doc shows shape only. Status comes from live files.
- *Graphviz `dot` for the layout.* It is installed here but not in CI, and the page must stay one
  self-contained file. A layered layout in about 40 lines of stdlib code is enough for 3 to 27
  tasks per DAG.

**Verified:** `./test.sh dags` passes 13 cases: definition checks, inference, each reader, drift,
escaping, log lines never shown, and `flows-map.py` end to end. `./test.sh coverage docs` passes.
On the real catalog, `scripts/flows-map.py --json` shows 5 DAGs with no catalog errors and drift
✓ 11/11 targets. The latest-run states match the known red jobs: `dev.check` failed (0 differences,
8 errors), `notes-onedrive.sync` failed (remote not configured) with its check `upstream_failed`,
messages `archive.whatsapp-desktop` failed with the 5 steps after it `upstream_failed`, and
git-mirror `mirror_repo` failed (164 ok, 9 failed, 1 empty). The mobile audit of the tab reported
0 FAIL and 0 WARN on 6 devices. The iPhone SE and iPad mini screenshots were checked, and graphs
first shrunk by the page's global `svg{width:100%}` rule were fixed to scroll sideways at their
natural size. NOT YET: the first 07:00 daily report rebuilding the page with the tab (`TODO.md`).

## D115 — Website and app design guidelines live in one policy doc, text legibility first · 2026-12-19

**Problem.** Pieter asked to add text legibility to the website and app design guidelines in `~/dev`. There were none.
The mobile-vetting checklist covers phone layout and text size, and says nothing about contrast, font weight or text
over photos. A recolour the same day showed the gap: a brand orange that passes on black fell just under 4.5:1 over a
photo at phone width, and thin links passed the ratio but were hard to read.

**Decision.** `docs/policy/design-guidelines.md` holds the design rules for every UI. Its first section is text
legibility: WCAG 2.2 AA contrast, every state, text over photos, size, weight, and measuring rendered pixels. It is
listed in `claude/dev-CLAUDE.md` § Where the rules live, and the mobile-vetting checklist points to it. A project's own
values go in its `docs/STYLES.md`.

**Rejected.**
- *Only a section in the mobile-vetting checklist.* Legibility applies to desktop too, and that skill is skipped for
  colour changes, which is when contrast breaks.
- *A new hard rule in the workspace `CLAUDE.md`.* That file loads in every session and was just trimmed (D110); a row
  that says when to read the doc is enough.
- *A contrast check in the mobile audit now.* It would change the result for every repo at once. It is a `TODO.md` item.

**Verified:** `./test.sh docs` passes: the doc is linked, listed and its links resolve, and the live `~/dev/CLAUDE.md`
matches its source.

## D116 — Ten curated templates: Express production retired, static-site, local-app and py-pipeline added · 2026-12-20

**Problem.** The templates audit of 2026-12-18 (`~/dev/SESSIONS.md` 2026-12-20) found that the curated
set did not match what gets built. Four projects rejected `vercel-stack` as too heavy for a brochure
site; 13 pair FastAPI with React for a tool that runs on this Mac; 41 use `argparse` and 21 `sqlite3`
for data collection, and no template covers any of those. Meanwhile `node-express/production-ready`,
the costliest template to keep current, is used by none of the 3 Express projects.

**Decision.** Pieter approved on 2026-12-20, provided the tests pass and everything is on latest stable.
Retire `node-express/production-ready` (archived on GitHub, its `docs/DECISIONS.md` 14) and add three
private template repos: `template-static-site` (plain HTML/CSS on Vercel, strict CSP, no runtime
dependencies, Playwright mobile and legibility checks), `template-local-app` (FastAPI + React/Vite +
stdlib SQLite, 127.0.0.1 only, data gitignored) and `template-py-pipeline` (stdlib CLI with write-once
originals, provenance, resume and progress). Each joins `template-versions.py`, `template-canary.sh` and
the actionlint suite. `template-versions.py` learns `backend/` and `frontend/` subfolders, because
local-app keeps pip and npm manifests apart; the subfolder list is fixed (`PART_DIRS`), not a recursive
search, so a template's `node_modules/` or a vendored package can never be read as a manifest.

**Rejected.** Keeping Express production and adding database-backed tests (upkeep for a stack nothing
uses). An Astro variant of static-site (a dependency tree for what plain HTML does; it can follow if a
project needs it). A browser-extension, Go or web + mobile monorepo template (too few projects). For
the version tool, a recursive manifest search (would find `node_modules/*/package.json`) and listing
`local-app/backend` and `local-app/frontend` as separate templates (`--apply` runs `./init.sh` and
`./test.sh` from the template root, which those folders do not have).

**Verified:** `scripts/test-template-versions.py` → `Ran 15 tests … OK`; the 2 new cases fail
against the previous script (`FAILED (failures=1, errors=1)`). `TEMPLATE_LIST=local-app
scripts/template-versions.py` → 31 rows, `backend/` and `frontend/` pins included, `0 major · 0 minor ·
0 patch · 1 held`. First CI runs on GitHub, all green: template-py-pipeline 50710313397,
template-local-app 50712254889, template-static-site 50712566337. Each new template's `./test.sh` passes
in the repo and in a fresh scaffold copied without `.git`. `gh repo view
pieteradejong/template-node-express-production --json isArchived` → `true`. Not run: `template-canary.sh`
on the three new templates (each one's own CI already ran on GitHub's runners).

## D117 — Look-alike directories: a weekly read-only report, shown on the maintenance screen · 2026-12-23

**Problem.** Pieter asked to scan directory names under `~/dev` for possible duplicates, and to make it a
maintenance script. `~/dev/TODO.md` already listed look-alike folders by hand, and the list went out of date
within weeks: folders get merged, renamed and copied into `scratch/`.

**Decision.** `bin/dir-dupes` groups look-alike names (strong: same name after normalising, same letters,
same git remote; weak: near names and one name inside another), lists worktrees and empty folders apart,
and gives each folder its size, last commit and remote as evidence. It is read-only and never acts. Pieter
chose on 2026-12-23: weekly, no action, and the report shown on the `maintenance` screen. It runs as section 13
of the Sunday security audit with info lines only, writes a dated `.md` and `.tsv` under
`~/dev/audit-reports/dir-dupes/`, and `maintenance` reads the newest `.tsv` (DUPLICATES), never rescanning.
Strong and weak pairs are grouped separately, so one short name inside many others never chains them into a
strong group. Reviewed pairs that are not duplicates go in a private ignore file.

**Rejected.**
- *Its own launchd job.* A new plist and a new launchd register row, for a scan of about 5 seconds; the audit is
  already scheduled weekly, read-only, and reported as overdue by `maintenance-status` when it does not run.
- *WARN lines in the audit.* Look-alike folders are housekeeping. Counting them would move the audit's FAIL/WARN
  numbers and its "new findings" delta, which are about security.
- *Rescanning from `maintenance`.* That screen takes about 2 seconds; measuring sizes for the groups takes longer.
- *A `maintenance-status` line for a stale report.* It would repeat the audit-overdue line that is already there.
- *Matching on contents (hashes) too.* Far slower over 180 folders with media and virtualenvs, and folders that
  were merged by hand rarely match byte for byte. Names plus the git remote catch the cases on record.

**Verified:** `./test.sh bin` and `./test.sh tools` pass, with invented fixtures: each match type, the ignore
file, worktrees, a name with a space, skip-listed repos getting no git call, `--out` files at mode 600, the tree
unchanged after a run, and the DUPLICATES section fresh, stale and missing. A real run over `~/dev` on
2026-12-23 took about 5 seconds.

## D118 — A weekly cloud canary uploads, downloads and compares a probe on every cloud backup · 2026-12-24

**Problem.** Nothing scheduled showed that this Mac could still write to and read from its cloud backups. The S3 key
stopped working around 2026-12-09 and was noticed by accident; the B2 key never worked. Pieter asked for weekly canaries
for S3, Google Drive and Backblaze B2, testing both upload and download.

**Decision.** `scripts/cloud-canary.sh`, Mondays 12:00 under launchd, runs `cloud-check --write --summary` for each remote
in a private list. The probe goes into the real backup location, so the key and bucket in daily use are what gets
tested. Rate limits and network errors are retried (3 tries, 60 s apart); a refused key fails at once. Exit 1 means a
remote failed, exit 2 that the run was blocked. Failures reach `maintenance-status`, the daily report and a notification.
`cloud-check` changed with it:
- With `--bucket`, sign-in opens that bucket, because a key limited to one bucket may not list them all.
- The probe goes to S3 as `STANDARD`. In Deep Archive it could not be downloaded without a restore request.
- With `--summary`, rclone gets 10 low-level retries, like the nightly backup, instead of the 2 used by hand. A canary
  less patient than the backups reports a failure where they succeed.
- rclone's stderr is kept apart from its output. Drive prints a client-ID notice on every call, which would have made
  the byte comparison fail every time.

**Rejected.**
- *Read-only checks* (sign in and list). They miss a key that lost its write permission and a class that cannot be read
  back. The unmerged branch `cursor/cloud-storage-health-d3ff` does this for the control room, and is a complement.
- *A separate canary bucket.* It would prove a different bucket, and maybe a different key, than the backups use.
- *A Sunday slot, beside the other weekly jobs.* `git-mirror` alone ran over 8 hours on 2026-12-20.
- *A section of the weekly audit.* The audit is read-only, and this writes to the cloud.
- *Deleting the probe afterwards.* One overwritten path needs no cleanup, and the job never needs delete rights.

**Verified:** Drive yes; S3 and B2 NOT YET (their keys are refused): the first real run, 2026-12-24 03:25, was
`0/3 ok · s3: auth, drive: rate-limit, b2: auth`, exit 1. The S3 and B2 keys are refused, as known since 2026-12-10. Drive also
failed at 03:50, after the nightly backup had ended, so that backup was not the cause: rclone's shared client ID is over
quota for everyone at times. With 10 low-level retries, `cloud-canary.sh --only drive` passed (`1/1 ok`, 43 s), and
`cloud-check --write` on Drive ended `6 passed, 0 failed`.
Offline: `scripts/test-cloud-canary.sh` 25 passed, 0 failed; `scripts/test-bin.sh` 373 passed, 0 failed;
`scripts/test-daily-report.py` 24 OK; all 37 `./test.sh` suites exit 0.

## D119 — Copyrighted third-party material never goes into anything public · 2026-12-25

**Problem.** The licensing rules covered Pieter's own LICENSE files and vendored code, but nothing told an assistant to
keep other people's copyrighted work out of a public push. Pieter asked for that rule, with cloud backups exempt.

**Decision.** One bullet in the global `CLAUDE.md` § Security & privacy floor, because that file loads in every session.
"Copyrighted" means other people's work without a license or permission that allows redistribution; an unknown license
counts as copyrighted. Pieter's own work and openly licensed material with its notices are allowed. It covers every
public destination, not only git. `claude-config-check.py` requires the phrase, so the rule cannot drop out unnoticed.

**Rejected.**
- *A literal ban on anything under copyright.* Open-source code and Pieter's own work are copyrighted too, so it would
  forbid every public repo.
- *Only in `~/dev/CLAUDE.md`.* Sessions started elsewhere would not see it.
- *A gate check.* A script cannot tell whether a text or image is licensed; file-type guesses would block legitimate
  assets.

**Verified:** `./test.sh claudecfg`, `./test.sh docs` and `./test.sh claudemd` pass, including the check that the live
copy matches the repo's. Existing public repos were not scanned for copyrighted material.

## D120 — Memory is measured with compressed memory included, and sampled every 10 minutes · 2026-12-25

**Problem.** On a slow Mac with 21 GB of swap, `maintenance` said Chrome held 6.4 GB. It added up resident sizes (`ps`
rss), which leave out memory that macOS has compressed or swapped; `top` put Chrome at 31 GB. Superhuman (0.6 against
2.6 GB) stayed under the DO NOW limit altogether. And nothing recorded which app grew or when: the only history
was one before-and-after reading in each weekly cleanup report.

**Decision.** One script, `bin/memwatch` (`scripts/memwatch.py`), measures memory per app from `top`'s MEM and CMPRS columns.
- `maintenance` takes its app sizes from `memwatch --apps`, and falls back to resident sizes when that gives nothing.
- launchd runs `memwatch --sample` every 10 minutes: one JSON line, app names only.
- `maintenance --trend` and the control room's `/memory` page draw the samples.
- It notifies after 3 bad samples in a row, at most every 6 hours, so a short spike says nothing.
- The page's colours are a set validated for colour-blind readers. The audit dashboard's own set failed that check
  (its orange and green look alike), and is unchanged here.

**Rejected.**
- *Its own repo, or `MacOS-Performance-Monitor`.* The command, the tab and the launchd plists it extends are all here. The
  Swift app keeps no history and reads resident sizes.
- *`footprint` or `vmmap` per process.* More exact, but one call per process, for about 1000 processes.
- *Quitting apps or old Claude sessions by itself.* D105 holds: it tells, Pieter acts.
- *Reading trends from the weekly reports*, as the README planned. One reading a week cannot show what grew.

**Cost.** About 3 s of low-priority CPU every 10 minutes (25 s of waiting on a busy Mac: launchd holds it back), and `maintenance` takes about 3 s longer.

**Verified:** 2026-12-25. All 38 `./test.sh` suites pass: `memwatch` 15, `bin` 376, `app` 16 and `control-room` 32 tests pass. `bin/maintenance --plain` on
this Mac showed Chrome at 30.6 GB. The mobile audit of `/memory` with made-up samples: 0 FAIL, 0 WARN on 5 devices.

## D121 — GitHub is checked monthly, and unchanged content is not checked twice · 2026-12-25

**Problem.** The full test suite ran on GitHub on every push: 43 runs in 30 days, 1 of them green, most stopped at the 20-minute
limit. The weekly `git-mirror` run grew from 1.3 to 8.5 hours, though most repos had not changed. The audit
scanned the full history of the same unchanged repos every week. Pieter wants GitHub work monthly, and no second check
of identical content.

**Decision.**
- *Monthly:* the `tests` job in CI (also by hand), the deploy canary, and the audit's GitHub sections. In the other weeks
  the audit repeats their findings with the date they were checked, so an open finding never drops out of the report.
- *Every push:* the secret scan and the `private/` guard. A leaked secret cannot wait a month.
- *Skipped when unchanged, by hash:* `git-mirror` compares the branches and tags on both sides, and a git commit ID is a hash
  of the content and history. The audit hashes a repo's refs with the rules, the script and the gitleaks version.
  `./test.sh` hashes the bytes of a suite's input files, its command and the tool versions (`scripts/test/seen.sh`).
- *Only a pass is remembered*, and for 90 days at most. A finding, a partial scan or a failed update is checked again.
- A suite is on the skip list only if it passes in a copy of the repo that holds nothing but its listed inputs
  (`scripts/test-seen.sh --prove`). Suites that read this Mac's live state always run.
  One exception: a `dotaudit` check runs the audit over the real `~/dev` to catch it running out of processes. It tests the
  audit's code, so changes in `~/dev` do not make the suite run again.

**Rejected.**
- *The whole audit monthly.* `deploy` needs an audit at most 7 days old, and the local checks cost GitHub nothing.
- *Hashing settings, key ages or dependency versions.* They change without any file changing, so they are only checked less often.
- *Parallel CI jobs* to fit the 20 minutes. A monthly run can take an hour.
- *Skipping by modification time.* A checkout changes times without changing content, and the reverse can happen too.

**Cost.** A GitHub setting that drifts, or a red workflow in another repo, can go unseen for a month. A test that only fails on
GitHub's runner shows up at the next monthly run. A new input of a listed suite must be added to `seen_inputs`.

**Verified:** 2026-12-25. All 39 `./test.sh` suites pass (`shellcheck` after one fix). `dotaudit`, `maint`, `gate`, `gitmirror` and
`deploycanary` pass with the same number of checks in a copy with only their inputs; the first try showed that `dotaudit` lacked
two. `git-mirror --check` on the real repos: 148 of 182 have equal refs, so the next run skips them. `launchctl print` shows
the canary on day 1 at 12:00. Not seen yet: a monthly CI run and a mirror run that skips (`TODO.md`).

## D122 — Commercial app designs carry a browse-to-conversion friction goal · 2026-12-26

**Problem.** Nothing told an assistant designing a commercial app to treat the path from browsing to buying or getting in
touch as a goal of its own. Pieter asked for that goal on every commercial web, mobile or tablet design, visual and functional.

**Decision.** A section § Commercial app design in the global `CLAUDE.md`, because that file loads in every session. Each
commercial design names its conversion (purchase or connection: sign-up, booking, enquiry, contact), the path to it and
what that path costs, with visual and functional points and a walk-through on phone, tablet and desktop. The wording of
the points and the ban on dark patterns are the assistant's elaboration of Pieter's one-sentence rule.

**Rejected.**
- *Only in `~/dev/CLAUDE.md` or the templates.* Sessions started elsewhere, and projects not made from a template, would miss it.
- *A general "good UX" line.* It names no conversion and cannot be checked against a design.
- *An automated check.* A script cannot tell which project is commercial or what its conversion is.

**Verified:** 2026-12-26. `./test.sh docs`, `./test.sh claudemd`, `./test.sh claudecfg` and `./test.sh logs` pass, including the
check that the live copy matches the repo's. Not applied to existing commercial projects.

## D123 — One rule for a job's state, read by every status reader; the two shims archived · 2026-12-26

**Problem.** Pieter wants one place to watch AI agents, launchd and other jobs, and system performance. The control room
(D100) already is that place, but the same job state was worked out in three places with three rules. On 2026-12-26
`launchctl` showed 6 of our jobs with a non-zero last exit. The control room called 4 of them failed, `maintenance-status`
called a different 4 failed, and the daily report used a list per log reader. A centre that disagrees with the terminal
line is not one.

**Decision.**
- *Extend the control room; build no second app.* The plan has more steps (other AI tools, a Jobs tab, a System tab, a new
  Home); this decision covers the first: one rule.
- *`scripts/app/status.py` holds the rule.* A job is running, ok, found (it ran to the end and its exit code is one the
  private flows catalog accepts for it), known (it failed and the catalog carries a known issue), or failed.
- *A known issue needs a date.* `"known_issue": {"note", "until"}` on the job's check. Without a date, or after it, the job
  is failed again, so a known issue cannot hide a job for good. No job is marked known yet: that is Pieter's call per job.
- *A job that should always run and has no process is failed*, whatever its last exit code. The daily report already said
  so; the control room showed it as waiting for its time.
- *Readers call the file, not the server.* `maintenance-status` runs `status.py --lines`, the daily report loads its
  catalog rule, the control room imports it, and `/api/summary` carries the result under `"jobs"`.
- *`maintenance-status` keeps the old exit-code rule as a fallback* for when the file cannot run. It is a hook, and a hook
  that prints nothing on an error would hide a failed job.
- *Three choices of Pieter's for the later steps (2026-12-26):* cloud sources (CI, Vercel, cloud Claude sessions) come in,
  cached; a newly failed job or a stuck agent raises an alert; the app stays read-only and shows the command to copy.
- *The shims `bin/agents-app` and `bin/maintenance-app` are archived.* They were the same 15 lines except for the tab,
  were due to go on 2026-12-04, and nothing ran them but `test.sh`. `control-room open [TAB]` replaces both.
- *The apps start without Python's reverse lookup of their own address* (`LocalServer` in `scripts/maintenance-app.py`).
  This is the suspected cause of the `control-room` suite taking 9 minutes on GitHub's runner and 12 s here: the suite
  starts a server per case, and each start asks the resolver for the name of `127.0.0.1`.

**Rejected.**
- *A new command-center app.* It would be a fourth reader with a fourth rule.
- *`maintenance-status` reading `/api/summary` over HTTP*, as the plan first said. It would need the token in a hook, print
  nothing when the server is down, and add a request to every new terminal. Calling the same file gives the same answer.
- *A known issue without an end date.* It turns red into yellow for ever.
- *A "blocked" state of its own.* An exit code alone cannot tell a crash from a refusal; the jobs that know the difference
  (the canaries, exit 2) say so in their reports. It waits for the *Now* tab (`TODO.md`).
- *Keeping the three jobs that `maintenance-status` skips by name as the rule.* They are still left out of its last part,
  because each has a part of its own on that line, but what counts as failed no longer depends on a list of names.

**Cost.** `maintenance-status` starts Python once more (0.09 s measured). A job whose accepted exit code hides a real crash
stays "found": `daily-report.py` exits 1 both for "something to act on" and for a crash (open in `TODO.md`). The catalog
is private, so on a Mac without it only the built-in rule for the daily report applies.

**Verified:** 2026-12-26. `./test.sh`: 38 suites pass (`control-room` now 39 cases, 7 of them new for the rule), with `scan`
red only because this line was still missing; `./test.sh scan` passes with it. On the live Mac, after restarting the control
room: `/api/summary` and `maintenance-status` both name `cloudcanary`, `docsbackup` and `gitmirror` as failed, and
`dailyreport`, `latestdeps` and `securityaudit` as found. With `STATUS_PY` pointing at a missing file, `maintenance-status`
falls back and lists `latestdeps` as failed again. `control-room open agents` builds the Agents tab's address. On
GitHub's runner (run 52039634830, by hand): `control-room` took 8 s, where it took 533 s before, and the whole run 834 s.
That run showed `app` red: Home answered 500 without the private launchd register. Fixed the same day, with a case for it;
`app` and `control-room` pass in a copy of the tree with no `private/` folder. NOT YET: `app` green on the runner (`TODO.md`).

### D123 addendum — `gitmirror` is a known issue; alerts are one phone push a day · 2026-12-26

- *`gitmirror` is a known issue until 2027-01-31* (Pieter: yes to a date; the date itself is the assistant's pick, five
  weeks out, and is one line in the private flows catalog). Its weekly run exits 1 while 9 repos are refused by the gate.
- *The daily report knows the state too:* such a job reads `known` with its note, keeps its run result in the table, and
  is left out of *to act on*. Without this the report would have called it failed while the control room called it known.
- *Cost:* until the date, any other failure of that job (a failing canary, drift) is also shown as known. The run result
  stays visible in the report, and the date ends it.
- *Alerts (Pieter): a daily phone push*, not one per event. How it reaches the phone is open: a launchd job cannot use
  Claude Code's push, and D60 keeps outside services out of the maintenance path (`TODO.md`).
- *Phone access to the control room* (Pieter wants it on the iPhone as well as the Mac) is open too: it listens on
  `127.0.0.1` only (D100, stretch goal S3). It needs its own decision before anything is opened up.

**Verified:** 2026-12-26. `status.py --lines` and `maintenance-status` both show `gitmirror` as known and `cloudcanary` and
`docsbackup` as failed. `./test.sh daily`: the git-mirror case covers known, the visible result, and an expired date.

## D124 — The phone view is its own React Native app, fed one reduced summary a day through Supabase · 2026-12-26

**Problem.** Pieter wants the control room on his iPhone as well as on the Mac, and one phone push a day (D123 addendum).
The control room listens on `127.0.0.1` only, and the Mac sleeps much of the day, so the phone cannot simply ask it.

**Decision.** Pieter's choices, in his words: the mobile daily dashboard is "a react native and optionally supabase app",
and the backend is "the simplest possible supabase project".
- The app is its own private project, `~/dev/projects/command-center`, from the `rn-supabase` template. Its backend is one
  table of daily summaries that only its owner can read or write (that repo's decision 2).
- This repo will upload one reduced summary a day from the daily report job: states, counts and job names. Never session
  names, folders, notes or log lines. The uploader is not built yet.
- This is an exception to D60 (no outside service in the maintenance path), limited to that summary.
- The control room itself stays local and read-only. Tailscale, which Pieter also asked for, is for opening the full
  control room from the phone's browser; the app does not need it.

**Rejected.**
- *The app reading `/api/summary` over a private network only.* It shows nothing while the Mac sleeps, and gives no push.
- *Uploading the full summary.* Session names and folders can be private.
- *A service-role key on the Mac.* A leaked one opens the whole project; the owner's own sign-in reaches only the owner's rows.

**Cost.** Job names and counts leave the Mac. The phone shows the state as of the last upload, so the app shows its age.

**Verified:** NOT YET for this repo: no uploader, no hosted project, no app on the phone. In the app's repo, its first
commit `84dccca`: `./test.sh --integration` passes, with the owner-only access tested against a local Supabase.

## D125 — The control room is the only visual surface; its modules are imported by name · 2026-12-29

**Problem.** The maintenance output was shown in three places built three ways: the control room (a server), and two HTML
files written by other jobs, `dashboard.html` (after each audit) and `flows.html` (after each daily report). The control
room served those two files with its nav spliced in after `<body>`, so a page could be a day or a week old without saying
so. Behind them, nine Python files loaded each other through 11 `importlib.spec_from_file_location` calls, because a
hyphenated file name cannot be imported. Two of those loads ran in both directions: the daily report ran the flows
generator, which loaded the daily report; `status.py` loaded the daily report, which loaded `status.py`.

**Decision.** Pieter chose, from three options: the control room becomes the only visual surface, and the reporting
scripts become one set of modules under `scripts/app/`.
- The Audit tab (`/dashboard`, new in the nav) and the Flows tab (`/flows`) are drawn on each request from the reports, the
  catalog and live job state. A Flows draw reads every script and log the catalog names (about 1 s here), so it is kept for
  60 seconds. Nothing writes `dashboard.html` or `flows.html` any more.
- Modules have underscore names and import each other by name, in one direction:
  `kit` ← `status` ← `dashboard` ← `daily` ← `flows` ← `agents` ← `web` ← `control-room.py`. `kit.py` holds what every page
  shares: the page shell, the nav, the server guards and the token file. `launchctl_list` moved into `status.py`, which
  ended the loop with the daily report.
- The paths launchd runs stay: `scripts/daily-report.py` (now a 20-line entry over `app/daily.py`), `scripts/notes-app.py`
  and `scripts/app/control-room.py`. No plist changed.
- `bin/flows` is archived, as the two shims were in D123. `control-room open flows` opens the tab.
- This replaces the "local file" half of D28. Its reason, a page that is never hosted, still holds: the page is local.

**Rejected.**
- *Keep the three surfaces and share only the page code.* Smaller, and the two files would still open with no server
  running. It leaves three places to look and two pages that go stale, which is the thing being simplified.
- *Leave the pages alone and start with the copied bash helpers.* Lower risk, but it does nothing for "visualize".
- *A real package, `from app import kit`.* `control-room.py` sits inside the folder and is run as a script, so the package
  root would have to be put on `sys.path` by every entry point and module names would be loaded twice if one forgot. Flat
  modules on the script's own folder need one path line, in the two entry points outside it.
- *Thin copies of `flows-map.py` and `audit-dashboard.py` at the old paths.* Nothing but tests and the two jobs called them.

**Cost.** The Audit and Flows pages exist only while the control room runs; it is always on (`KeepAlive`), and
`app/flows.py --stdout` and `app/dashboard.py --stdout` print a page without it. A `dashboard.html` and a `flows/flows.html`
from before today are left in `~/dev/audit-reports/`, stale, until Pieter says to trash them. The three stylesheets are
still three: the shell and nav are shared, the colours and component styles are not (`TODO.md`).

**Verified:** 2026-12-29. `./test.sh` suite by suite, each exit 0: `ruff`, `coverage`, `shellcheck`, `app`, `control-room`, `flows`, `views`, `dags`, `memwatch`, `notes`, `tools`, `docs`, `entry`, `bin`, `daily`, `logs`, `seen`, `maint`, `gate` (19 of 19). A control room started on a free port answered 200 with one nav on `/`, `/agents`, `/launchd`, `/models`, `/maintenance`, `/live`, `/memory`, `/dashboard` and `/flows`, 403 without the token, and the tests show no file is written and a stale `dashboard.html` or `flows.html` is not served. `grep -c spec_from_file_location scripts/app/*.py` gives 0 outside the test. Mobile audit over the seven tabs on five devices and a throttled load: `0 FAIL · 0 WARN`, exit 0, after fixing a safe-area gap the shared shell introduced and four older phone faults of the Audit page. The whole `./test.sh` in one run (1613 s, started before the last edits): 37 suites passed; `scan` and `shellcheck` failed on the unfinished tree (no changelog line yet; one `ls` in a new test) and both exit 0 on the committed tree. After commit `1168faa`: the always-on control room, restarted with `launchctl kickstart -k`, answered 200 on `/`, `/dashboard`, `/flows` and `/maintenance` on port 8750, and the `ci` run on the push was green. NOT YET: the monthly `tests` workflow on GitHub (D121).

## D126 — The Launchd tab draws a timeline: 7 days back from the daily reports, 24 hours ahead from the plists · 2026-12-29

**Problem.** The Launchd tab was a table of text: each job's state now, its schedule as a sentence, its last result. It
did not show how long a job had been failing, when each job runs next, or which jobs run close together. Pieter asked
for a useful way to visualize launchd, after saying the seven tabs stay because they are different things (so the
one-page plan drafted after D125 was dropped).

**Decision.** A timeline above the table, one row per agent (`scripts/app/timeline.py`).
- Past: one square per day for the last 7 days, from the daily reports, with a symbol as well as a colour.
- Ahead: a 24-hour strip with a mark per run due, worked out from the job's own plist; an always-on job is a bar, a job
  on a short interval is a band. Beside it the next run in words.
- A job whose newest reports all say failed or missing is marked `failing N days`, and the longest streak is on top.
- The table, the flagged plists and the rest stay below, unchanged. No tab was added or removed.

**Rejected.**
- *Hour-level history, as first sketched.* Only 2 of the 17 jobs write a time per run, so the data is not there. Adding a
  run log to every wrapper is a change to 15 jobs for a finer grain nobody has asked for yet (`TODO.md`).
- *Reuse the Maintenance tab's 30-day grid.* It has the past but no schedule, no streak and no order, and it mixes in the
  day pages. The last 7 days are now drawn in two places; the grid stays the long view.
- *Schedules from the register's "trigger" sentence.* The plist is what launchd runs; the sentence is prose and has
  already drifted once.
- *A chart library or script.* The strip is 20 lines of inline SVG and the page keeps its no-script-source policy.

**Cost.** One square per day is coarse: a job that ran three times shows one result. A failing weekly job shows red
every day until its next run, because the daily report repeats its last result. Three of our plists are refused by
Python's parser and are read through `plutil`, one process each per page load (about 0.09 s for the whole tab here).

**Verified:** 2026-12-29. `python3 scripts/app/test-control-room.py`: 44 tests OK (4 new for the schedule kinds, the
runs ahead, the history and streak, and the order, words and escaping; the Launchd tab test pins the section).
`./test.sh` suites `ruff`, `coverage`, `control-room`, `app`, `views`, `flows`, `docs`: each exit 0. A control room on a
spare port drew all 17 agents from the real plists and 7 real reports (HTTP 200 in 0.09 s). Mobile audit on `/launchd`,
five devices and a throttled load: `0 FAIL · 0 WARN`, exit 0, after widening the name column (one name split mid-word in
landscape). NOT YET: the whole `./test.sh` in one run.

## D127 — The Agents tab shows Claude Code token counts, read from the session transcripts as numbers only · 2026-12-29

**Problem.** Nothing on this Mac showed how many tokens the Claude Code sessions use. The only local record is the
session transcripts under `~/.claude/projects/`, and those hold whole conversations: the daily report counts the files
and, by its own rule, never opens them.

**Decision.** Pieter approved opening them for token counts only. `scripts/app/usage.py` reads, from each line that has a
`usage` object, the four counts, the model name, the time and the request id, and keeps nothing else: no text reaches the
page, the API, a log or a cache. The Agents tab shows the last 7 days as four tiles (input, output, cache write, cache
read), each with its own bars, a table per day, project and model, and each live session's total on its card.
- A request is written on several lines with the same counts, so it is counted once, by request id.
- Subagent transcripts count towards their session and project.
- The daily report is unchanged: it still does not open transcripts.

**Rejected.**
- *One stacked chart of the four kinds.* Cache reads were 96% of the week (218M of 227M), so the other three would be
  invisible. Four small charts, each on its own scale and in one colour, show each kind's shape.
- *Cost in money.* It needs a price per model and kind that changes; a stale price is a wrong number that looks exact.
- *A cache file on disk.* A full read of the week (264 MB) takes well under a second because only lines holding
  `"usage"` are parsed, and the app is always on; memory is enough, and nothing derived from transcripts is written.
- *A tab of its own.* Tokens belong to the Claude sessions, which the Agents tab already lists.

**Cost.** Counts only: no money, no plan limits, nothing from claude.ai or another machine. Only 7 days, and only while
the transcripts exist. The section is at the end of a long tab, reached by a one-line link at the top.

**Verified:** 2026-12-29. `python3 scripts/app/test-control-room.py`: 49 tests OK (5 new: the tab and API with a fixture
whose marker text must not appear and whose session id must not appear, no transcripts, the number format, the parser on
bad lines, and the window, folding and refresh). `./test.sh` suites `ruff`, `coverage`, `control-room`, `app`, `views`,
`flows`, `daily`, `notes`: each exit 0. On the real files a control room on a spare port counted 226.5M tokens over 7
days from 58 files and answered in 0.07 s. Mobile audit on `/agents`, five devices and a throttled load:
`0 FAIL · 0 WARN`, exit 0. NOT YET: the whole `./test.sh` in one run.

## D128 — The control room's access cookie lasts 30 days, and its 403 page says how to get in · 2026-12-29

**Problem.** Pieter met a bare `forbidden` twice in one day when opening the control room by its address. The access
cookie had no lifetime, so it ended when the browser quit and never existed in a second browser or profile; the 403
page was one word and gave no way forward.

**Decision.** `kit.App` takes two optional settings. With `cookie_days`, the cookie gets `Max-Age`; the control room
sets 30. With `forbidden`, the 403 page adds text after the word; the control room's says the browser has no access
cookie and to run `control-room open`. The page never holds the token. The notes app sets neither and is unchanged.

**Rejected.**
- *No token on loopback.* Any page in any browser on this Mac could then read the control room; the token and the Host
  check are what stop that (D96, D100).
- *A cookie with no end.* The token file does not rotate, but a bounded cookie means a browser that is no longer used
  loses access by itself.
- *A login form on the 403 page.* It would ask for the token to be pasted, which trains the wrong habit; the command
  hands it over without showing it.

**Cost.** A browser that was let in keeps access for 30 days without the command. The 403 text tells anyone who can
reach the port on this Mac that a control room is there; the `Server` header already did.

**Verified:** 2026-12-29. `python3 scripts/app/test-control-room.py`: 49 tests OK; `test_guards` pins `Max-Age=2592000`,
the 403 text and that the token is not in it. `./test.sh` suites `ruff`, `control-room`, `app`, `notes`: each exit 0.
NOT YET: which of the two causes Pieter hit (it was not observed; the server keeps no request log), and the whole
`./test.sh` in one run.

## D129 — The Flows tab shows which jobs are running now; the map's lines move while they do · 2026-12-29

**Problem.** The Flows tab was a still picture of each flow's last result, redrawn at most once a minute. Pieter asked
whether data flows are shown in real time; they were not. Of three steps (which flows run now, how fast data moves,
the transfer's own progress), he chose to build the first and list the other two.

**Decision.** `flows.live()` and `/api/flows/live` answer which flows have a process now and for how long, from
`launchctl list` and `ps`. The page asks every 3 seconds while it is on screen. A strip above the views names what
runs; on the flow map the running job's lines become moving dashes and its boxes are outlined.
- A flow is linked to a launchd job by its own check, or by the pipeline that carries it (the catalog's `dags`
  section). Without the second link only 3 of 23 backup flows could ever light up; the nightly docs backup carries 7.
- An always-on watcher is outlined and counted, without motion: a line that always moves says nothing.
- The strip is in the page, not in the cached draw, so the 60-second cache of the page stays.

**Rejected.**
- *Redraw the whole page every few seconds.* A draw reads every script and log the catalog names (about 1 s).
- *Server-sent events.* One more long-lived connection type in a stdlib server, for a 3-second question that costs one
  `launchctl list` and at most one `ps` per running job.
- *Show bytes moving now.* That is step 2; the moving dashes mean "this job has a process", and the docs say so.

**Cost.** Motion without measurement: the dashes move at one speed whatever the job is doing. A job started by hand
is not seen. A pipeline lights all its routes at once, not the one it is working on. Most of the day nothing runs.

**Verified:** 2026-12-29. `python3 scripts/test-maintenance-app.py`: 20 tests OK (2 new: the endpoint, its 403 and the
page hook; and which flows count as running, with this process as the live pid and a pid that does not exist).
`./test.sh` suites `ruff`, `coverage`, `app`, `flows`, `views`, `control-room`, `docs`: each exit 0. On a spare port with
a `launchctl` stub that reported a `sleep` as the docs backup job (no backup was started), the API listed its 7 flows
and the page showed `Running now: docs backup (7 routes) · 53 s` with the 7 lines dashed (screenshot looked at). Mobile
audit on `/flows`, five devices and a throttled load: `0 FAIL · 0 WARN`, exit 0. NOT YET: seen with a real job running
(the next is the 03:00 docs backup), and the whole `./test.sh` in one run.

## D130 — A Templates tab draws the existing version report; it checks nothing itself · 2026-12-30

**Problem.** Pieter asked for a tab with the status of the software templates: when each was last updated and whether a
newer stable version exists for any component. The check existed (`template-versions.py`, run by the Sunday audit), but
its result was a markdown table in the audit reports folder that nothing showed.

**Decision.** `scripts/app/templates.py` reads the newest `template-versions-DATE.tsv` and draws one row per template:
last change, a verdict ("6 updates (1 major)"), the share of pins that are current, and counts per step; a tap opens the
components that are behind or held, with the pinned and the latest stable version and the reason for a hold. The tab
says how old the report is and marks one older than 8 days. Home gets a tile.
- Last change is the template's last commit. All ten templates are their own git repos now; the newest file date is
  kept as a fallback for a folder that is not, and is labelled as such.
- The control room runs no check and bumps nothing; the page names the two commands.

**Rejected.**
- *Ask the registries when the tab opens.* About 215 lookups per page, network in a page that has none, and a second
  copy of the hold and Expo rules that `template-versions.py` already owns.
- *A section on the Maintenance tab.* Pieter asked for a tab, and the tabs are kept as separate things (D126).
- *One stacked bar of the five classes.* Five colours for a count that is mostly "current"; one bar for the current
  share plus labelled counts reads faster and does not rely on colour.

**Cost.** The tab is as fresh as the last check. The nav has eight tabs and scrolls sideways on a phone.

**Verified:** 2026-12-30. `python3 scripts/app/test-control-room.py`: 52 tests OK (3 new: the tab, API and Home tile from
an invented report and invented folders, with bad rows dropped and nothing written; the commit date through a git stub;
stale and missing reports). `python3 scripts/test-maintenance-app.py`: 20 OK. On the real report of 2026-12-27 the tab
showed 10 templates, 215 pins, 166 current, 36 behind (3 major), 13 held. Mobile audit on `/templates`, five devices
and a throttled load: `0 FAIL · 0 WARN`, exit 0; phone and tablet screenshots looked at. NOT YET: the whole `./test.sh`.

## D131 — The template check runs daily and skips itself when fresh; every job says when it last ran · 2026-12-30

**Problem.** The Templates tab (D130) was as old as the Sunday audit, up to a week. Pieter asked for a daily launchd
check that also suits a job whose nature is "every startup", with a check of whether a run is needed, and for a note on
every job in every category saying when it last happened ("1hr, 2days, 2w").

**Decision.**
- `com.pieterdejong.templateversions` runs `template-versions.py --quiet --out ~/dev/audit-reports --if-older 20` at
  08:30 and at load (login). `--if-older HOURS` looks at the newest `template-versions-*.tsv` in the folder first and
  exits 0 without a fetch when it is younger. So the need is decided per run from the report itself: a login, a wake
  and the daily time make one check a day. The Sunday audit keeps its own run.
- One wording for "how long ago", `kit.ago`: just now, min, h, d (under 2 weeks), w (under 60 days), mo, y. The Agents
  tab's own copy and its browser twin follow it.
- A job's last run is the time it last wrote to its own log (`StandardOutPath`, `StandardErrorPath`, and the targets of
  `>` and `>>` in its command, read from its plist), or the daily report's last run when that is newer or there is no
  log. Shown on the Launchd timeline and table, the Agents cards of launchd jobs, and the Flows cards and map detail.
  An always-on job says "last output", since it does not "run" at a time.

**Rejected.**
- *A stamp file for "already ran today".* A second fact that can disagree with the report; the report's own time is
  the thing the tab needs to be fresh.
- *Run at every login without the check.* About 215 registry lookups per login and per wake for the same answer.
- *`launchctl print` for the last run.* It gives the last exit, not a time; an hour-level run log is still a TODO.
- *Only the daily report's last run.* It is a day old by design and has no time for jobs that never failed or ran before 07:00.

**Cost.** A job that writes nothing on a run shows the daily report's time, or no note at all (third-party agents
mostly). A log's time is its last write, so a long job shows its latest line, not its start. The job asks npm, PyPI,
endoflife.date, jsDelivr and GitHub once a day, with package names only.

**Verified:** 2026-12-30. `python3 scripts/test-template-versions.py`: 16 OK (new: a fresh report makes the run exit 0
with a dead registry never asked; a 30-hour-old one is checked again; bad usage exits 2).
`python3 scripts/app/test-control-room.py`: 53 OK (new: the wording at each boundary, the log paths read from a plist,
the notes on the timeline and table). `python3 scripts/test-maintenance-app.py`: 21 OK. Installed: `plutil -lint` OK,
`cmp` with `macos/` identical, `launchctl bootstrap` exit 0; the first run wrote `template-versions-2026-12-30.tsv`
(218 pins; exit 1, a finding), a second `kickstart` printed "fresh … nothing checked" and exit 0. Real jobs: 17 of 18
have a note (`rcdev*` from the daily report). Mobile audit on `/launchd`, `/agents`, `/flows`, `/templates`, `/`: 0 FAIL,
exit 0. NOT YET: a run at a real login and at 08:30; the whole `./test.sh`.

## D132 — The control room gets one look, "instrument on paper", with its contrast tested · 2026-12-30

**Problem.** Pieter asked to make the control room better looking, with function and legibility first. It had no
style sheet and no contrast check; Flows and Audit each had a palette of their own; emoji dots carried the state and
looked different per system; cards, borders and text sizes were all alike, so nothing led the eye; Home listed one
failing job two or three times.

**Decision.**
- One set of colour tokens in `kit.py` (`TOKENS`, light and dark) and the pairs that must keep their contrast
  (`PAIRS`). `docs/STYLES.md` describes them; a test computes every pair and compares the doc with the code.
- The look borrows from the edition kit in Pieter's own style files: warm paper and ink, hairlines for structure, one
  label recipe (small tracked capitals). It keeps a tool's type: system sans, tabular figures.
- One accent, navy. Green, red, amber and blue mean a state and nothing else.
- A state is a chip: a drawn symbol and a word on a tinted ground. Emoji stay where they work, as one mark per tab in
  the nav and on Home's tiles (Pieter, mid-session: "use emojis where effective").
- Home first: large figures, a zero steps back, one line per failing job. The other tabs take the tokens now and
  their parts after Pieter has seen Home.

**Rejected.**
- *The Art Deco looks* (Coevian's navy and gold, the Deco edition). Ornament, wide capitals for running text and a
  display face cost legibility on dense status pages.
- *Terracotta or brass as the accent*, as in the edition kit. Too close to the red and amber that mean failed and warning.
- *A serif body.* These pages are figures and names, not prose.
- *Emoji dots for state.* Colour differs per system and cannot follow the tokens or dark mode; and no emoji at all,
  which Pieter turned down.
- *A theme switch now.* One look in light and dark first; the switch stays a TODO.

**Cost.** Until the rollout is done the tabs mix the new palette with older parts (round pills, boxed cards, emoji as
state on Agents, Launchd, Models, Templates, Maintenance). The Audit and Memory charts keep their own series colours,
unchecked by the test. `/api/summary` `needs[].text` lost its leading emoji; nothing else reads it.

**Verified:** 2026-12-30. `python3 scripts/app/test-control-room.py`: 57 tests OK (4 new: the contrast maths, every
pair in both schemes, the doc against the code, the chip). Broken once on purpose: `--muted` set to `#9A9288` failed
with 2.87:1 against a needed 4.5, then restored. Lowest real pairs: text 5.28:1 (failed chip, light), meaningful border
3.53:1. Mobile audit on all eight tabs, five devices: `0 FAIL · 0 WARN`, exit 0 (a first run warned about a hover
fade in the nav; replaced by a fixed colour). Screenshots looked at: Home on phone, tablet, desktop light and dark;
Flows and Agents on tablet. NOT YET: the rendered pages measured in a browser (the test computes from the tokens);
the other tabs' parts; the whole `./test.sh`.

## D133 — Every tab takes Home's look through one shared layer; navy is the accent · 2026-12-30

**Problem.** After D132 Home had the new look and the other tabs had only its colours: round pills, emoji dots for
state, three body sizes (14, 15 and 16 px) and three title sizes. Pieter saw Home and asked for every tab to be
consistent with it, with navy as the accent.

**Decision.** `kit.LOOK_CSS` is added by `kit.shell()` after a tab's own stylesheet, so it wins where they disagree:
16 px text at line height 1.5, one title size, section headings in the label recipe, corners of 2 px (boxes) and 4 px
(chips, buttons), sub-menu links 46 px tall. The state symbols of the Agents and Launchd chips, the Models and
Templates tabs and the Memory page are drawn symbols now. Navy stays the accent, decided.

**Rejected.**
- *Rewrite each tab's stylesheet.* Seven files and eight sets of rules to keep alike by hand; one layer keeps them
  alike by construction, and a tab that needs to differ can still out-specify it.
- *Rebuild each tab's markup to Home's parts* (tiles, ruled lists). The tabs are tables, timelines and maps: their
  forms fit their data. Consistency here is type, colour, corners and how a state is shown.

**Cost.** The layer overrides by order, so a new tab rule on the same selector loses silently; `docs/STYLES.md` says
so. Maintenance and Audit keep their small coloured squares beside the state word. The Audit and Memory charts keep
their own series colours.

**Verified:** 2026-12-30. `python3 scripts/app/test-control-room.py`: 57 OK, with new assertions that the Launchd
page holds no emoji dot and the chips carry a symbol. Mobile audit on nine pages (`/`, the seven other tabs,
`/memory`), five devices: 0 FAIL, exit 0. Its first run failed on Maintenance (code text at 11.96 px, sub-menu links
24 px tall) from the layer itself; both fixed in the layer. Tablet screenshots of Launchd, Audit and Maintenance
looked at. NOT YET: phone screenshots of every tab looked at one by one; the whole `./test.sh`.

## D134 — A public version of the control room is the real app drawn over an invented machine · 2026-12-30

**Problem.** Pieter asked for a public version of the control room with simulated data, in a public GitHub repo, as a
portfolio piece: a highlighted banner saying all data is simulated, and "© Coevian" with this year in the banner and
the footer. The app reads one real Mac, and nothing of that Mac may be published.

**Decision.** `scripts/app/simulate.py` builds a throwaway folder that stands in for a whole Mac (launchd jobs, Claude
sessions with token counts, daily reports, audits, a cleanup log, a flows catalog, templates, models), points every
input of the real app at it through the same environment variables the tests use, and saves each tab for eight days
of an invented week as static pages. The story has one failure and its fix: a backup fails on day 4, is repaired on
day 6. The pages roll to the same tab of the next day in the browser, with a Pause button. Each page gets the banner
in its own HTML, the footer, and `noindex`. The app's label prefix is shown as `com.example.`, wording that is only
true of the private app is replaced, and the run fails and keeps nothing if this machine's user name, home folder or
host name is in any page. The pages live in their own repo, `control-room-demo`, with checks of their own.

**Rejected.**
- *Scrub real pages.* One missed name is a leak. Invented input cannot leak what it never held.
- *Draw mock pages by hand or in the browser.* They would drift from the app and show nothing true about it.
- *Keep the pages in this repo* (`dotfiles/simulated/`). 3.8 MB of generated HTML in a tooling repo, and a deploy would
  be tied to its branches.
- *Scaffold from the `static-site` template.* Its checks forbid inline style and script, which the app's pages use.
- *Make the new repo public at once.* The rule is private first; see Verified.

**Cost.** The pages go stale when the app changes: `./build.sh` in the demo repo writes them again, by hand. The
simulated Memory page has no samples. One wording table in the generator must follow the app's own sentences. The
`LICENSE` of the demo repo names Pieter de Jong, as the gate requires, while the pages say "© 2026 Coevian".

**Verified:** 2026-12-30. `python3 scripts/app/test-control-room.py`: 63 OK, six of them new (`SimulateTest`: two days
generated, banner twice per page with an escaped holder name, no home path, user name, `com.pieterdejong`, token or
today's date in any file, every link resolves, a folder it did not write is left alone, bad arguments exit 2). The
first full run failed its own scan (the label prefix split for wrapping) and was fixed. Demo repo `./test.sh`: 4 of 4
steps; mobile audit on eight static pages, five devices: 0 FAIL, 0 WARN, exit 0; desktop and phone screenshots looked
at. Pushed to GitHub as **private** (`3db4f86`); `gitleaks git`: no leaks; committer identities noreply only.
NOT YET: the repo is not public. `github-security-sweep.sh --check` exits 1 (three private repos, this one included,
need Dependabot alerts on), and `--apply` changes GitHub settings, which needs Pieter's OK. The demo repo's CI did not
run: GitHub refused to start the jobs for an account billing reason (Actions on a private repo), so CI there is
unproven. No host is chosen, so there is no live URL. The whole `./test.sh` here in one run.
