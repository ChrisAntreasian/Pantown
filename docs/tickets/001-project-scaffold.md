---
id: 001
title: Project scaffold — git repo, SvelteKit+TS PWA skeleton, Supabase local setup, CI, AGENTS.md
status: done
created: 2026-12-09
depends-on: []
user-gated: false
---

# Project scaffold — The Faucet

## Brief
`C:/Users/chris/Sites/inkcity` contains only design docs (`README.md`, `docs/design/`).
This ticket turns it into a runnable skeleton: git repo, SvelteKit + TypeScript PWA app,
Supabase local-dev config, CI, and an `AGENTS.md` carrying the locked decisions. Finished =
a fresh clone runs `npm install && npm run dev` and shows a placeholder page, `npm run check`
passes, and `supabase start` works locally.

## Context (measured)
- Directory today: `README.md` + `docs/design/{concept,encounters,architecture,mvp}.md`. No
  `package.json`, no `.git` (checked 2026-12-09).
- Locked decisions live in `docs/design/mvp.md` §5 and `concept.md` §2 — AGENTS.md must
  point at them, not restate them loosely.
- Stack direction (architecture.md §E): SvelteKit + PWA, TypeScript strict, Supabase
  (Postgres/auth/functions), mobile-first.

## Task
1. `git init` at repo root; `.gitignore` (node_modules, .svelte-kit, build, .env).
2. Scaffold SvelteKit app (TS, strict) at repo root (or `app/` if cleaner — decide and note
   in AGENTS.md). Add PWA manifest + service-worker placeholder.
3. `supabase init`; add `supabase/config.toml`; document `supabase start` in README.
4. CI workflow (GitHub Actions): `npm run check` + `npm test` (add a trivial smoke test).
5. Placeholder home page: "The Faucet — city of ink. Coming soon." Mobile-first styling.
6. Write `AGENTS.md`: repo layout, locked decisions (link design docs), discipline rules
   (server-authoritative mutation, integer money, banker controls = parameters, no
   hard-coded rates).
7. Update `README.md` to point at scaffold + docs.

## Acceptance criteria
- `git log` shows an initial commit; repo status clean after scaffold.
- `npm run check` → 0 errors; `npm test` → smoke test passes.
- `supabase start` succeeds locally (or README documents exact prereqs if Docker missing).
- CI workflow file present; placeholder page renders at `/`.

## Constraints
- Do NOT implement game features, schema, or auth flows — later tickets.
- TypeScript strict; Svelte 5 conventions.
- Mobile-first CSS from the start.

## Out of scope
- Hosted Supabase project creation (user-gated; needed before deployment, not local dev).
- Tile renderer (ticket 004). Schema (ticket 002).
## Report — 2026-12-09

status: done — repo is a runnable SvelteKit + TS PWA skeleton with local Supabase config, CI workflow, AGENTS.md, and a placeholder page.

### Gates run

- `npm run check` → 0 errors, 0 warnings (svelte-check + tsc strict).
- `npm test` → 1 file, 1 test passed (vitest smoke test on `src/lib/index.ts`).
- `supabase start` → succeeded (Docker 28.0.4 running); stack verified up, then `supabase stop`ped.
- Dev server smoke: `curl http://localhost:5199/` renders "The Faucet" + "city of ink. Coming soon."

### Deviations / unexpected items

1. **No worktree/PR flow** — per dispatch overrides, worked directly on `main` in the main checkout, committed locally, no push, no PR.
2. **CI cannot run yet** — `.github/workflows/ci.yml` is written (checkout → `npm ci` → `npm run check` → `npm test`, Node 22, push/PR on main) but there is no GitHub remote, so it has never executed. First real CI signal comes when a remote is created.
3. **`supabase/config.toml` does not exist in CLI v3** — `supabase init` (CLI 3.5.0) generates `supabase/config.jsonc` instead. Kept the JSONC config; AGENTS.md documents this. Supabase CLI also suggested an experimental "faster stack" (config.jsonc + per-worktree ports); not adopted.
4. **Port conflicts** — the default Supabase ports are taken on this machine (Colors stack on 543xx, hazards-app on 553xx). Shifted inkcity to 554xx in `supabase/config.jsonc` (api 55421, db 55422, studio 55423, mailpit 55424, analytics 55427, pooler 55429) to make `supabase start` succeed alongside them.
5. **App is at repo root**, not `app/` — the SvelteKit scaffold (`sv create --template minimal --types ts`) was generated in gitignored `scratch/` and moved to root; noted in AGENTS.md repo layout.
6. Scaffolder pins Svelte 5.57 + Kit 3.2 + Vite 8 + TS 6 (strict, runes mode compiler-enforced); vitest runs from a separate `vitest.config.ts` so unit tests don't load the SvelteKit plugin.
7. PWA is minimal by design: manifest + no-op service worker placeholder registered in production builds only; no icons yet (worth a follow-up when branding exists).
8. `docs/KICKOFF.md` left untracked and untouched, per dispatch brief.

### Commits

- `7e56e39` — single scaffold commit on `main` (local only, no remote)
