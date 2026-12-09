# The Faucet (working title)

_A collaborative city-building game. Directory stays `inkcity` until/unless renamed._

A persistent, collaborative city image built by players who own quantities of color —
called **ink** — issued by a central bank. Players deploy ink into districts of a
growing canvas, earn rent for ink that stays part of the city, and compete, cooperate,
or clash through scheduled encounters (objectives, battles, boss events).

**Status:** design phase. No code yet. Everything below is decisions-to-make, not decisions-made.

## Design docs

- [`docs/design/mvp.md`](docs/design/mvp.md) — **MVP definition + build order** (start here)
- [`docs/design/concept.md`](docs/design/concept.md) — the game concept, economy loop, districts, rules
- [`docs/design/encounters.md`](docs/design/encounters.md) — encounter types and the extensibility model
- [`docs/design/architecture.md`](docs/design/architecture.md) — architecture: options, recommendations, decisions log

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