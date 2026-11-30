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
  what `llm update` can actually pull.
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
- **NOT YET:** a real `deploy --yes`, which pushes or rebuilds production and so waits for Pieter
  (`TODO.md`).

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
- **NOT YET:**
  - the first real run, which is blocked until the llm-compiler FAIL is fixed or reported and the
    audit's "new" list is clear (it also settles D102's NOT YET);
  - installing the plist;
  - the daily report, flows and register entries after the merge;
  - the first Sunday run (`TODO.md`).
