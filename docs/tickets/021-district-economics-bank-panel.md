---
id: 021
title: District economics — bank-managed per-district rules (pixel cost, tax, rent yield, volume discounts) + bank panel colour picker
status: done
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

## Report — 2026-12-11

status: **done** — per-district economics fully wired (schema → RPCs → app read
path → bank panel UI), gates green, PR #2 opened against `main`.

### What shipped
- `supabase/migrations/20261210120000_district_economics.sql`:
  - `districts` gain `pixel_cost`, `reclaim_cost`, `place_tax_pct`,
    `reclaim_tax_pct`, `rent_yield_pct`, `volume_discount` (jsonb tiers).
    NULL = inherit global `bank_parameters`. Seeds: **MVP Plaza** mid-tier
    (pixel_cost 2, taxes 5/5, yield 1, discount off); home bases stay NULL →
    cheap global fallback (direction: tokens cheap, ink expensive).
  - Shape guard lives in immutable helper `valid_volume_discount_shape(jsonb)`
    — CHECK constraints can't contain subqueries, so the helper backs both the
    schema CHECK and the admin RPC (single source of truth). 1–10 tiers,
    `at_least ≥ 1`, `discount_pct 0–100`.
  - `district_rates(uuid)` — SECURITY INVOKER read helper (resolved rates +
    `district_set` + globals); `compute_tax` gains a district-aware 3-arg
    overload; the 2-arg version is untouched (012 history).
  - `place_pixel` charges district `pixel_cost` and applies the best eligible
    volume-discount tier (based on pixels already held **in that district**;
    floor-integer discount, result never below 1 ink; additive result fields
    `base_pixel_cost`, `discount_pct`). `reclaim_pixel` charges district
    reclaim tax + flat `reclaim_cost` fee (additive `fee`). `accrue_rent`
    reads per-district `rent_yield_pct` (window idempotency, advisory lock,
    treasury guard unchanged). `get_income_summary` estimate is now
    district-aware per day.
  - `admin_set_district_econ(...)` and `admin_issue_ink(...)` — SECURITY
    DEFINER, session-derived identity (`auth.uid()` binding), in-SQL `is_admin`,
    full validation, `admin_audit_log` row each; issuance accepts arbitrary
    6-hex colour incl. black/white (banker-only privilege), writes an
    `admin_adjust` ledger row. Anon EXECUTE revoked (014 hygiene).
- `src/lib/district-econ.ts` (+ `.test.ts`): pure rate resolution, discount
  math, form validation/serialization, colour normalisation, plus the
  **balance-guard simulation** — seeded defaults (incl. home-base fallback) keep
  combined place+reclaim tax below rent across the horizon; a pathological
  config proves the assertion can fail (not vacuous).
- App read path: `/api/districts/[id]/state` returns district-RESOLVED rates
  (extended existing route per task 5); `CellActions.svelte` reclaim preview now
  subtracts tax **and** fee.
- Bank panel (`/admin`, new **Bank** tab): `DistrictEcon.svelte` — per-district
  editor for all six knobs + tier editor, empty field = inherit, client
  validation then audited RPC; `IssueInk.svelte` — player + amount + colour
  picker (free hex input, native `<input type="color">`, live swatch, palette
  quick-picks from `#lib/canvas`); issued colours need not be palette entries.
- API shells: `/api/admin/districts` (GET list, POST save) and
  `/api/admin/issue-ink` (POST) — session identity via `requireAdminSession`.

### Gates (observed)
- `npm run check` — **0 errors, 0 warnings**.
- `npm test` — **111/111 passed** (9 files; 12 new district-econ tests).
- `npx supabase db reset` — fresh apply of all 14 migrations **clean**.
- SQL smoke tests on the reset DB: district cost override charged (2 vs global
  1); volume-discount tier crossing (held 1 → cost 2, held 2 → cost 1);
  reclaim fee debited (`fee: 1`); per-district rent estimate (12/day from the
  50%-yield district vs 0 from 1%); admin RPCs wrote correct ledger rows +
  audit entries; `has_function_privilege` — anon EXECUTE **f/f** on the new
  admin RPCs, authenticated **t** on `district_rates`.

### Divergences / notes
- Ticket context says "No git remote — commit locally, no push/PR"; the
  dispatch brief overrides this (remote `Pantown` exists, PR requested) —
  **PR #2** opened against `main` per the brief.
- Two bugs found and fixed during smoke testing: place_pixel iterated
  `volume_discount` instead of `-> 'tiers'`; `get_income_summary` GROUP BY
  missing `rent_yield_pct`. Both fixed before the final commit/reset.
- Balance guard is a test-level simulation on seeded defaults, per the
  acceptance criterion — no runtime banker alert; a live guard could be a
  follow-up ticket if desired.

### Commits
- `6f60386` feat(021): district economics + bank panel (code)
- (report + progress-log commit follows)
