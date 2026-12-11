---
id: 021
title: District economics — bank-managed per-district rules (pixel cost, tax, rent yield, volume discounts) + bank panel colour picker
status: in-progress
created: 2026-12-10
depends-on: []
user-gated: false
---

# District economics + bank panel

## Brief
Make placement economics **per-district and bank-managed**: every economic
parameter lives on the district row/params and is edited from the admin (bank)
panel — pixel cost, reclaim cost, tax rates, rent yield, optional volume
discounts — plus a colour picker for issuing arbitrary colours. Global balance
direction: tokens cheap, ink expensive. Spec: `docs/design/ui-and-map-direction.md`
§10–§11 (authoritative).

## Context (measured)
- Admin surface exists: `src/routes/admin/` (`+page.server.ts`, `+page.svelte`,
  `_components/`; dashboard built in ticket 010) with `src/lib/admin.ts`.
- Bank parameters are already data-driven (concept principle 13;
  `supabase/migrations/20261209120100_seed_mvp_defaults.sql` seeds defaults).
- `compute_tax` RPC + fixed bug history (ticket 012) — extend, don't rewrite.
- Design decisions locked (2026-12-10): per-pixel cost varies by district
  (home cheap / downtown expensive); rent yield district-bound; volume discount
  a district rule (default off); all edited from the bank panel; ink issuance
  gets a colour picker (any colour, not just palette).
- Integration branch: `main`. Remote exists (`origin` = github.com/ChrisAntreasian/Pantown) — push the branch and open a PR against `main`.

## Task
1. Migration: per-district economic parameters (columns or a params table):
   `pixel_cost`, `reclaim_cost`, `place_tax_pct`, `reclaim_tax_pct`,
   `rent_yield_pct`, `volume_discount` (tiers or off). Seed sane defaults
   (home-base districts cheap, others mid; document chosen seed numbers).
2. Rework `compute_tax` (and place/reclaim paths) to read the district's rates;
   keep integer math and server authority; volume discount applied per district
   rule when enabled.
3. Rent accrual reads `rent_yield_pct` per district instead of the global rate
   (check ticket 005's accrual code first).
4. Bank panel UI: per-district rule editing (view + edit each parameter with
   validation), and a **colour picker** (free hex input + preview) when issuing
   ink; issued colours need not be palette entries.
5. Expose current district rates to the app (read path used by commit previews
   and tooltips) — extend an existing API route rather than adding a new one
   if possible.
6. Unit tests for the rate-resolution and discount math (integer only).

## Acceptance criteria
- `npm run check` → 0 errors; `npm test` → all pass, new math covered.
- Migration applies cleanly on a fresh `npx supabase start` + migrate.
- Bank panel: edit a district's pixel_cost → next placement preview/charge in
  that district reflects it; issue an off-palette colour via the picker.
- Balance guard: combined place+reclaim tax stays below rent paid over a
  reasonable horizon per district (assert with a small simulation test using
  the seeded defaults).

## Constraints
- Integer money, server-authoritative, banker controls as parameters (AGENTS.md).
- Do not touch the landing/drawer/plane surfaces (016/018/020 own those).
- Keep existing global parameters as fallbacks where a district has none.

## Out of scope
- Colour *properties* registry (home-colour mechanics, synergies, road ink) —
  phase 2; this ticket only provides the rules plumbing + UI hooks.
- Loans/interest changes beyond leaving the existing knob intact.