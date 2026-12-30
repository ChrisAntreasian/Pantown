# AGENTS.md — Pantown

Orientation for AI workers and contributors. Read this before touching code.

## What this is

A collaborative city-building game: players own quantities of color ("ink"), deploy it into
districts of a canvas, earn rent, and compete/cooperate through scheduled encounters.
The product name is **Pantown**; the repository directory stays `inkcity`.
For a concise current-state and feature-maturity summary, read
[`docs/CURRENT_STATUS.md`](docs/CURRENT_STATUS.md).

## Repo layout

- **SvelteKit app lives at the repo root** (no `app/` subdirectory — decided in ticket 001):
  - `src/routes/` — pages and layouts (Svelte 5, runes mode enforced)
  - `src/lib/` — shared code, imported via the `#lib` alias
  - `static/` — `manifest.webmanifest` (PWA) and `sw.js` (service-worker placeholder)
  - `package.json`, `vite.config.ts`, `vitest.config.ts`, `tsconfig.json`
- `supabase/` — local Supabase stack (`supabase init` done in ticket 001). Config is
  **`supabase/config.jsonc`** (Supabase CLI v3 generates JSONC, not the legacy
  `config.toml`). Ports are offset to the **554xx** range because other local Supabase
  projects (Colors on 543xx, hazards-app on 553xx) already run on this machine.
- `docs/design/` — the design docs (authoritative, see below)
- `docs/tickets/` — the work queue
- `.github/workflows/ci.yml` — CI: `npm run check` + `npm test`

## Locked decisions — do not relitigate; read the source

Do not restate these loosely; open the doc and follow it:

- **[`docs/design/mvp.md`](docs/design/mvp.md) §5** — what MVP must NOT compromise:
  server-authoritative everything, integer math with ledger as source of truth, banker
  controls as parameters, no vandalism surface beyond designed boss-event windows,
  mobile-first UI.
- **[`docs/design/concept.md`](docs/design/concept.md) §2** — the 13 core principles
  (ink is fungible, the bank is the only faucet, events are data not code, badges are
  multipliers, integer economy, etc.).
- **[`docs/design/architecture.md`](docs/design/architecture.md) §E/§E2** — frontend is
  SvelteKit + PWA in TypeScript strict; all mutation flows through server-side database
  functions; reads via RLS-scoped queries; **pixel updates ride district-scoped
  Supabase Realtime with polling fallback — no other WebSocket transports** (ticket 011).
- **[`docs/design/architecture.md`](docs/design/architecture.md) §3** — decisions log and
  remaining open questions. Check it before assuming anything is settled.

## Discipline rules

- **Server-authoritative mutation.** No client-trusted amounts, balances, or ownership.
  Writes go through Postgres functions / RPC that re-validate everything atomically.
  The client never writes directly.
- **Integer money. Always.** No fractions anywhere; no floats for amounts.
- **Banker controls are parameters.** No hard-coded rates (buy price, rent yield, tax,
  interest). Everything tunable lives in parameters/tables — new knobs are data, not code.
- **TypeScript strict** is on; keep it on. Svelte 5 conventions (runes: `$state`,
  `$derived`, `$props`) — runes mode is compiler-enforced in this repo.
- **Mobile-first CSS** from the start: base styles are the phone layout, scale up with
  `min-width` queries.
- **Out of scope until their tickets say otherwise:** session auth (ticket 013 — until it
  lands, API route shells carry a claimed dev-actor id) and component extraction
  (ticket 015). The MVP game features, schema, and tile renderer (tickets 002–010) are
  built; don't expand them ad hoc.

## Commands

- `npm run dev` — dev server
- `npm run check` — svelte-check + tsc (must stay at 0 errors)
- `npm test` — vitest smoke tests (`src/**/*.test.ts`)
- `npx supabase start` / `npx supabase stop` — local Supabase stack. Requires Docker
  running. Studio at `http://127.0.0.1:55423`, DB at `127.0.0.1:55422` (see
  `supabase start` output for the full URL list). Supabase CLI is not installed globally
  here — use `npx --yes supabase …`.

## Environment notes (measured)

- Node 22, npm 10. No GitHub remote yet — CI workflow exists but cannot run until a
  remote is created.
- This machine already runs other local Supabase stacks; do not change inkcity back to
  default ports without checking `docker ps`.