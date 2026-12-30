# Pantown

_A collaborative city-building game. Repo directory stays `inkcity`._

A persistent, collaborative city image built by players who own quantities of color —
called **ink** — issued by a central bank. Players deploy ink into districts of a
canvas, earn rent for ink that stays part of the city, and compete, cooperate, or
clash through scheduled encounters (objectives, battles, boss events).

**Status:** pre-alpha implementation toy. The MVP loop, Pantown UI/map direction,
session auth, realtime editing, per-colour balance records, and hardening fixes are
implemented locally. No playtest findings or production deployment have been recorded.
See [`docs/CURRENT_STATUS.md`](docs/CURRENT_STATUS.md) for the compact feature/maturity
view. Design decisions in [`docs/design/`](docs/design/) are authoritative; locked
decisions are carried in [`AGENTS.md`](AGENTS.md).

## Design docs

- [`docs/design/ui-and-map-direction.md`](docs/design/ui-and-map-direction.md) — **current UI/map direction** (start here)
- [`docs/design/mvp.md`](docs/design/mvp.md) — MVP definition + build order
- [`docs/design/concept.md`](docs/design/concept.md) — the game concept, economy loop, districts, rules
- [`docs/design/encounters.md`](docs/design/encounters.md) — encounter types and the extensibility model
- [`docs/design/architecture.md`](docs/design/architecture.md) — architecture and decisions log

## Running it

Prereqs: Node 22+ and npm. For the local Supabase stack: Docker Desktop and the
Supabase CLI (use `npx --yes supabase …`).

```sh
cp .env.example .env   # fill in from `npx supabase status -o env`
npm install
npx --yes supabase start
npm run dev            # app at http://127.0.0.1:3000
npm run check          # type-check (must be 0 errors)
npm test               # smoke tests (vitest)
```

Note: local Supabase ports are offset to **554xx** (see `supabase/config.jsonc`)
so the stack can coexist with other local Supabase projects; Mailpit (caught
sign-in emails) is at `http://127.0.0.1:55424`. The dev server is pinned to port
3000 to match `auth.site_url`.

## Work queue

[`docs/tickets/`](docs/tickets/) contains the historical build queue and reports.
Tickets 001–024 are marked delivered. There is no currently active implementation
queue; new work should start with a fresh ticket after playtest or scope decisions.

## Relationship to The Official Color Registry (`Sites/Colors`)

This is a **new application**, not a retrofit. We borrow *patterns*, not code:
double-entry ledger, integer coins only, admin audit logs, server-side-only
privileged mutations, badge modifiers as economy multipliers.