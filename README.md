# The Faucet (working title)

_A collaborative city-building game. Directory stays `inkcity` until/unless renamed._

A persistent, collaborative city image built by players who own quantities of color —
called **ink** — issued by a central bank. Players deploy ink into districts of a
growing canvas, earn rent for ink that stays part of the city, and compete, cooperate,
or clash through scheduled encounters (objectives, battles, boss events).

**Status:** scaffolded (ticket 001). SvelteKit + TypeScript PWA skeleton runs locally;
game logic, schema, and auth are still ahead in the queue. Design decisions in
[`docs/design/`](docs/design/) are authoritative; locked decisions are carried in
[`AGENTS.md`](AGENTS.md).

## Design docs

- [`docs/design/mvp.md`](docs/design/mvp.md) — **MVP definition + build order** (start here)
- [`docs/design/concept.md`](docs/design/concept.md) — the game concept, economy loop, districts, rules
- [`docs/design/encounters.md`](docs/design/encounters.md) — encounter types and the extensibility model
- [`docs/design/architecture.md`](docs/design/architecture.md) — architecture: options, recommendations, decisions log

## Running it

Prereqs: Node 22+ and npm. For the local Supabase stack: Docker Desktop and the
Supabase CLI (not installed globally here — use `npx --yes supabase`).

```sh
npm install
npm run dev        # app at http://localhost:5173
npm run check      # type-check (must be 0 errors)
npm test           # smoke tests (vitest)

npx --yes supabase start   # local Postgres/auth/storage stack
npx --yes supabase stop
```

Note: local Supabase ports are offset to **554xx** (see `supabase/config.jsonc`) so the
stack can coexist with other local Supabase projects; `supabase start` prints the URLs.

## Work queue

[`docs/tickets/`](docs/tickets/) — 001 scaffold → 002 **core DB schema** → economy/canvas
(003–005) → player experience (006–007) → encounters (008–009) → admin (010) →
post-MVP live editing (011). See `mvp.md` §4 for the phase map.

## Relationship to The Official Color Registry (`Sites/Colors`)

This is a **new application**, not a retrofit. We borrow *patterns*, not code:

- double-entry transaction ledger; every money movement is a row
- integer coins only (no fractions)
- `fee_kind` text column instead of Postgres enum churn
- admin actions always write an audit log
- privileged mutations enforced server-side (DB functions), never client-side
- badge modifiers as economy multipliers

The Color Registry's Phase A economy plan (taxes/stipend/refunds on hex ownership) is
**superseded** by this design.