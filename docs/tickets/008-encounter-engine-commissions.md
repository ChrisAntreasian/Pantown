---
id: 008
title: Encounter engine v1 — encounter definitions + scheduler + commission primitive (district pattern detection → grant), one authored commission
status: done
created: 2026-12-09
depends-on: [004]
user-gated: false
---

# Encounter engine v1 — commissions prove the extensibility model

## Brief
Build the generic encounter machinery with ONE encounter type wired end-to-end:
commissions/objectives (a designed district composition that pays out on detection).
Finished = an encounter can be defined as data (type + params + schedule + target), the
scheduler activates/resolves it, a commission's pattern is detected server-side at
district level, and a reward is granted via the ledger. At least one authored commission
ships.

## Context (measured)
- Depends on 002 (encounters table) + 003 (wallets/grants) + 004 (pixels to detect).
- Design (`encounters.md` §1, §3): encounters are tables + parameters + scheduler; generic
  primitives `grant`, `transform`, `allow-rule`, `contest`, `commission`, `auction`. The
  app must NOT branch on encounter names. New instance of a type = pure data.
- MVP ships the `commission` primitive + `grant` payout only. Other primitives stubbed or
  deferred (boss=009, auction=007, allow-rule/contest=post-MVP).
- Detection runs at district level (cheap pattern queries over pixels).

## Task
1. Encounter lifecycle: states scheduled → active → resolved; scheduler transitions on
   starts_at/ends_at (Supabase scheduled function / pg_cron); resolution idempotent.
2. `commission` handler: given params (target district, pattern spec, reward), detect the
   composition over `pixels` server-side; on match, `grant` reward via ledger; mark resolved.
3. Pattern-spec format: document a small declarative format (e.g. required colors +
   relative positions/regions within the district) — keep it verifiable, not arbitrary.
4. Author ≥1 commission (tie to a home-base improvement objective from 006 if convenient —
   coordinate, don't fork detection logic).
5. UI: active-encounters display (announcement, target district, progress/requirements),
   commission completion feedback. Mobile-first.
6. Verification: seed a matching district pattern → commission resolves + grants once;
   non-matching → no grant; re-run resolver → no double-grant.

## Acceptance criteria
- Verification SQL: matching pattern grants reward exactly once; resolver idempotent;
  encounter state transitions correctly.
- ≥1 authored commission is completable in-app.
- Adding a SECOND commission instance is pure data (no code change) — demonstrate it.
- `npm run check` green.

## Constraints
- Server-side detection only; no client-trusted completion.
- Data-driven definitions; app never switches on encounter names.
- Rewards via ledger/parameters, not hard-coded.

## Out of scope
- Boss/god-mode transform (009). Purge/allow-rule (post-MVP E4). PvP contest (post-MVP E3).
- Multi-district / stitched encounters (reserve).

## Report

**Done.** Encounter engine v1 ships: data-defined encounters, a scheduler sweep, the
`commission` primitive (server-side pattern detection → ledger grant), one authored
commission, and a mobile-first UI panel.

### Shipped

- **Migration `20261209120700_encounters_commissions.sql`**
  - `encounters` gains `resolved_at` + `result jsonb`; state CHECK gains `expired`.
  - New ledger `fee_kind` **`commission_reward`** (deliberately not `grant`, so 006's
    onboarding idempotency keys can't collide).
  - **`commission_progress(uuid)`** — validates the declarative pattern spec
    (`{kind: composition, zones: [{zone: nw|ne|sw|se|anywhere, min_cells: {hex: n}}],
    reward: {ink, tokens}, payout: contributors|owner}`), quadrant math
    `x*2 < size` / `y*2 < size`, one aggregate over `pixels`, per-zone have/need +
    overall `matched`.
  - **`resolve_commission(uuid)`** — activates if due, detects, pays via wallets +
    ledger in one transaction; idempotent via `resolved_at` under `FOR UPDATE`.
    Contributors payout = equal integer split (floor, deterministic remainder to
    lowest ids); owner payout returns `awaiting_owner` and stays active until an
    owner exists.
  - **`advance_encounters()`** — advisory-locked sweep: activate → resolve due
    commissions → expire past `ends_at`; scheduled every minute via pg_cron job
    **`faucet-encounters-sweep`**.
  - **`get_active_encounters()`** — feed of scheduled/active + recently settled
    (7 days) encounters with generic commission progress; no branching on names.
  - **Authored commission: "Founders' Fountain"** on MVP Plaza — 10 green in nw,
    10 blue in se, 6 yellow anywhere; reward 300 ink + 150 tokens split among
    contributors; 30-day window. Pure data.
  - Grants: engine internals server-only; `check_encounter` / `get_active_encounters`
    readable; resolver + sweep to `service_role` only.
- **Pattern spec v1 documented** in `docs/design/encounters.md` §4.
- **API**: `GET /api/encounters` (feed) and `POST /api/encounters/[id]/check`
  (server-side detection trigger, idempotent).
- **UI**: landing-page Encounters panel (announcement, state badge, district link,
  requirement lines with have/need, reward + payout line, Check-pattern button with
  completion feedback). Mobile-first. Pure helpers + tests in
  `src/lib/encounters.ts` / `src/lib/encounters.test.ts`.

### Acceptance criteria

- **Grants exactly once / resolver idempotent / state transitions** —
  `docs/tickets/verification/008.sql` CHECKs 1–9 (+cleanup), all passing on a
  clean `supabase db reset`: scheduled→active on `starts_at`, non-match → no
  grant, match with boundary probes (quadrant edges) → exact payout once,
  re-runs → no double-grant, owner-payout `awaiting_owner` path, expiry, grants
  split, cron job installed.
- **Authored commission completable in-app** — live E2E through the dev server:
  `place_pixel` via API → check → `commission_paid` (5 ink + 2 tokens to the
  contributor) → second check returns `already_resolved`.
- **Second commission = pure data** — verification CHECK 5 inserts two more
  commissions as INSERT rows only; the sweep resolves both with no code change.
- **`npm run check`** — 0 errors (2 pre-existing warnings in the canvas viewer).
  **`npm test`** — 35 tests pass (5 files).

### Notable find (fixed here)

While verifying 008 I found the root cause of the 004 CHECK 8c failure that earlier
tickets had recorded as pre-existing: 006's `track_base_ink_drawn` is a BEFORE
DELETE row trigger that ended with `return null`, and PostgreSQL treats a NULL
return as **"skip this row's operation"** — so since 006 *no pixel could be
deleted* (reclaim kept the cell, refunded the ink, and still incremented the
home-base draw counter). Fixed in the 008 migration by returning `OLD`;
`VERIFICATION 004` now passes in full, as does the whole suite 002–008 on a clean
reset.

### Env notes

- Local Supabase on ports 554xx as before; `npx --yes supabase db reset` applies
  all migrations cleanly through 008.
- The verification script quiesces `faucet-encounters-sweep` at start and re-
  activates it at cleanup (the live minute-sweep otherwise races the fixtures).