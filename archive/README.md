# archive

Retired material, kept so it can be found without digging through git history. Nothing here is
loaded, sourced, scheduled or linked from an active doc, and nothing here is maintained. To bring
something back, copy it out and treat it as new work.

Add a row when something is retired: what, when, why, and what replaced it.

| What | Retired | Why | Replaced by |
|---|---|---|---|
| Branch `document-practices` (tag `archive/document-practices-2026-09-27`, in this repo and in `private/`) | 2026-09-30 | A documentation pass that expanded the policy docs, added decisions D25–D31 and a doc-coverage test. Judged overengineering against the two goals in the README. | Its concrete fixes were kept: the npm/Docker credential scrub, `sanitize_copy` keeping old copies, snapshot outputs out of `docs/`, the `.zshrc.secret` name. `git show archive/document-practices-2026-09-27` to read the rest |
| `bin/mail-report` and `scripts/test-mail-report.py` (now `archive/mail-report`, `archive/test-mail-report.py`) | 2026-11-09 | Mailed the maintenance reports over Gmail SMTP. It was never configured on this Mac, so every run since 2026-10-18 logged `report not mailed (exit 3)`, and Pieter wants no external service in the maintenance path (D60). | A local macOS notification (`bin/notify-local`), a status line at session start (`bin/maintenance-status`), and the dashboard Self-check table |
| `macos/com.pieterdejong.agentsapp.plist` (now `archive/com.pieterdejong.agentsapp.plist`) | 2026-11-27 | agents-app (D96) and maintenance-app (D71) were merged into one app at Pieter's request; the agent was booted out and its installed copy moved to the Trash (D100). | `macos/com.pieterdejong.controlroom.plist`, the same port 8750 |
| `bin/agents-app` and `bin/maintenance-app` (now `archive/agents-app`, `archive/maintenance-app`) | 2026-12-26 | One-week shims from the merge into the control room (D100), due to go on 2026-12-04. They were the same 15-line script except for the tab, and nothing but `test.sh` ran them (D123). | `control-room open [TAB]`: `control-room open agents`, `control-room open maintenance` |
| `bin/flows` (now `archive/flows`) | 2026-12-29 | It wrote `flows.html` and opened the file. The control room now draws the Flows tab on request and no file is written, so the command had nothing left to generate (D125). | `control-room open flows` |
