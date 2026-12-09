---
id: 001
title: Project scaffold — git repo, SvelteKit+TS PWA skeleton, Supabase local setup, CI, AGENTS.md
status: open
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