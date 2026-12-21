# CLAUDE.md — `~/dev/templates`

Copied from `~/dev/dotfiles/claude/templates-CLAUDE.md`; edit there, then copy here
(`scripts/test-docs.py` checks the pair). Workspace rules: `~/dev/CLAUDE.md`.

Eight curated stacks, ten templates. py-fastapi and ts-web have `minimal-mvp` and `production-ready`
variants; the others are single layouts (`templates/DEPENDENCY_MATRIX.md`). Pick by shape: a page with
no backend → static-site; a personal tool with a UI on your own machine → local-app; a script that
collects data → py-pipeline; an API → py-fastapi; a hosted web app with auth → vercel-stack.

| Stack | Dir | Variants | Description |
|---|---|---|---|
| Python FastAPI | `templates/py-fastapi/` | minimal-mvp, production-ready | REST API, Pydantic; optional PostgreSQL/Redis/JWT |
| TypeScript React | `templates/ts-web/` | minimal-mvp, production-ready | Vite + React; optional Tailwind/React Query/Vitest |
| Node.js Express | `templates/node-express/` | minimal-mvp | Express + TypeScript API (production-ready retired 2026-12-20) |
| React Native + Supabase | `templates/rn-supabase/` | single | Expo + Supabase auth and database |
| Next.js on Vercel | `templates/vercel-stack/` | single | Next.js App Router + Supabase auth/Postgres |
| Static site | `templates/static-site/` | single | Plain HTML/CSS on Vercel, strict CSP, no runtime deps; Playwright mobile and legibility checks |
| Local app | `templates/local-app/` | single | FastAPI + React/Vite + stdlib SQLite on 127.0.0.1, one `./run.sh`; data in gitignored `data/` |
| Python pipeline | `templates/py-pipeline/` | single | Stdlib CLI: fetch → parse → SQLite/JSONL, write-once originals, provenance, resume, progress |

```bash
cd templates/<stack>/<variant>   # or templates/rn-supabase
./init.sh        # venv or node_modules; .env from template
./run.sh         # dev server (default)
./run.sh build   # production build
./run.sh test    # tests (production-ready variants)
./run.sh lint    # linters
./run.sh format  # auto-format
```

Production-ready variants add `./run.sh prod`, `./run.sh debug`, `./run.sh type-check`.

Dev servers: py-fastapi `http://localhost:8000` (docs at `/docs`) · ts-web `http://localhost:5173` ·
node-express `http://localhost:3000` · vercel-stack `http://localhost:3000` (don't run with
node-express) · rn-supabase: Expo QR code, `w` for web · static-site `http://127.0.0.1:8000` (preview that
applies `vercel.json`) · local-app `http://127.0.0.1:5173` (API on 8000, proxied under `/api`) ·
py-pipeline has no server: `./run.sh all`, `./run.sh status`.

- **py-fastapi/production-ready** needs a running Docker daemon — `colima start` first (PostgreSQL + Redis); `./run.sh` runs `alembic upgrade head`.
- **rn-supabase** needs Node 26 (`.nvmrc`), the Supabase CLI and a running Docker daemon (`colima start`); `./init.sh` starts local Supabase at `http://localhost:54321`. Every check: `./test.sh` (`--integration` for the live Supabase round-trip, `--scaffold` for the new-app test). Releases: its `docs/RELEASE.md`.
- Every template's `./test.sh` names each step, what it proves and the command it runs; `./test.sh --list`
  prints the steps without running them and `./test.sh <step>` runs one (`repo-standards.md` § Scripts).
- Every template ships `.github/workflows/ci.yml`. The gate and `dotfiles/./test.sh actionlint` lint it.
  `~/dev/dotfiles/scripts/template-canary.sh` runs it on GitHub's runners in the private
  `template-ci-canary` repo (`--dry-run` pushes nothing). Run it after changing a template (D79).
- **Version drift:** `~/dev/dotfiles/scripts/template-versions.py` (check; `--apply` bumps behind each
  template's own tests, majors included). Held versions and why: `templates/VERSION_HOLDS.tsv`. The weekly
  security audit runs the check (section 8), which also WARNs on a template repo with uncommitted or
  unpushed work. Run `--apply` under the `.nvmrc` Node (`docs/maintenance.md`). py-fastapi/production-ready
  with a native Postgres on 5432: prefix `POSTGRES_PORT=55432 DATABASE_URL=postgresql+asyncpg://postgres:postgres@localhost:55432/fastapi_app`.
- **Every curated template is its own private GitHub template repo** (`templates/DECISIONS.md` W5):
  `template-py-fastapi-{minimal,production}`, `template-ts-web-{minimal,production}`,
  `template-node-express-minimal`, `template-vercel-stack`, `rn-supabase-template`,
  `template-static-site`, `template-local-app`, `template-py-pipeline`. Start a
  project with `gh repo create <name> --private --template pieteradejong/<repo>` (or "Use this
  template"), or copy the directory **without `.git`**. Don't change dependency versions until
  `./init.sh` succeeds. For rn-supabase use `templates/rn-supabase/scripts/scaffold.sh <app-dir>`: it copies
  without `.git`, `node_modules`, env files or local Supabase state, and its `init.sh` refuses a plain
  copy that keeps `.git`. A change to a template is committed and pushed in its own repo (the `ship` skill).
- **local-app** keeps its manifests in `backend/` (pip, `backend/.venv`) and `frontend/` (npm);
  `template-versions.py` reads both. Servers bind 127.0.0.1 only and the API refuses foreign origins.
- **Retired:** `node-express/production-ready` (2026-12-20, its `docs/DECISIONS.md` 14). The GitHub repo
  `template-node-express-production` is archived; don't scaffold from it and leave it out of sweeps.
- **Not templates:** `general/`, `py-django/`, `py-flask/`, `py-fullstack/`, `ts-server/`,
  `rn-supabase-legacy/` and the `base-app` / `base-api` / `framework-base` subdirs are separate
  repos with their own remotes, several with uncommitted work. Don't scaffold from them and don't
  include them in sweeps over `templates/`. Per-directory state: `templates/INVENTORY.md`.
  `templates/` itself is not a git repo, so its shared `*.md` files are disk-only; each curated template is one.

## Records

Changelog, decisions, TODO and session summaries follow `~/.claude/CLAUDE.md` § Every
change is logged in markdown, which loads in every session; it is not restated here (D110).
