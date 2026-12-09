---
id: 002
title: Core database schema — wallets, ledger, bank parameters, districts, pixels, claims, encounters, audit log
status: done
created: 2026-12-09
depends-on: [001]
user-gated: false
---

# Core DB schema — the spine of The Faucet

## Brief
Write the first real migration(s) defining every core table for the MVP
(`docs/design/mvp.md` §2). Finished = migrations apply cleanly via `supabase db reset`,
documented verification SQL passes, seeds exist. **Applying to any hosted project is a
separate user-gated step — local only here.**

## Context (measured)
- Design sources: `docs/design/mvp.md` (scope), `concept.md` §2–4 (principles, economy,
  districts), `architecture.md` §G (money model). No schema exists yet.
- Carried lessons from the Color Registry repo (`C:/Users/chris/Sites/Colors`):
  - `users.balance` was INTEGER and a later NUMERIC clause was a silent no-op →
    **integers only, one money type per column, no redundant ALTERs**.
  - Postgres enum `ADD VALUE` can't run inside Supabase migrations → use a
    **`fee_kind` TEXT column with CHECK**, never enum churn.
  - Admin actions always write `admin_audit_log`.

## Task — tables to define (one migration file, or clearly ordered files)
1. `profiles` (id ↔ auth.users, display name, home_district_id, created_at).
2. `wallets` (profile_id, ink INTEGER ≥0, tokens INTEGER ≥0) — or per-currency rows;
   pick one and document why.
3. `ledger` — append-only: id, profile_id nullable (bank rows null), amount INTEGER,
   currency CHECK ('ink','token'), `fee_kind` TEXT CHECK (listed kinds: buy, place_tax,
   reclaim_tax, rent, grant, auction_bid, auction_payout, refund, boss_transform,
   admin_adjust), ref ids (pixel/district/encounter), created_at. No UPDATE/DELETE grants.
4. `bank_parameters` — key TEXT PK, value INTEGER/NUMERIC, description, updated_by/at.
   Seed MVP defaults (starter grant, place/reclaim tax %, rent yield, auction window,
   reserve) as *placeholders* — values are banker-tunable, exact numbers are playtest items.
5. `issuance_schedule` (id, ink_color/tier, amount, window, objective_ref nullable).
6. `districts` (id, name, size param default 64, zone_type, base_color middle grey,
   owner_profile_id nullable, claim state).
7. `pixels` (district_id, x, y, color_hex, owner_profile_id, placed_at, version) —
   PK (district_id,x,y); CHECK color not in ('000000','FFFFFF') **enforced at RPC layer**
   (documented; players can't place black/white).
8. `claims` (district_id, claimer, state pending/auction/resolved/failed, window_end,
   auction_id nullable).
9. `auctions` (claim_id, reserve, winner, ends_at, bid-extension params).
10. `encounters` (id, type CHECK ('commission','boss','purge',...), target districts,
    starts_at/ends_at, params JSONB, state, announcement).
11. `admin_audit_log` (admin_id, action_type, target_type/id, description, ts).
12. RLS: public read of districts/pixels/encounters; own-wallet/own-ledger reads;
    **no direct writes from client** (all mutation via SECURITY DEFINER functions,
    ticket 003+).
13. Seed: one MVP district grid placeholder + default bank parameters.

## Acceptance criteria
- `supabase db reset` applies all migrations with 0 errors.
- `docs/tickets/verification/002.sql` (created by this ticket) runs clean: constraints
  reject negative amounts, black/white seed attempt documented, ledger append-only.
- `npm run check` still green (types regenerated or hand-added).

## Constraints
- Integers everywhere; no floats for money.
- No client-writable tables for money/ownership.
- Don't build RPCs — schema + RLS + seeds only.

## Out of scope
- RPC functions (003+). Admin dashboard (010). Hosted-project application (user-gated).

## Report — 2026-12-09

**status: done** — core schema, RLS, and seeds landed; migrations apply clean via
`supabase db reset`; verification SQL runs clean (23 checks, 0 unexpected errors).

### Gates run (observed numbers)
- `npx --yes supabase start` + `npx --yes supabase db reset` — both migrations applied,
  0 errors (ports 554xx stack; one iteration needed — see below).
- `docs/tickets/verification/002.sql` via `docker exec -i supabase_db_inkcity psql -U postgres`
  — **23 checks OK, 0 errors, ends `VERIFICATION 002: ALL CHECKS PASSED`**. Covers:
  negative/zero wallet + ledger amounts rejected, bad currency/fee_kind/encounter type
  rejected, ledger UPDATE/DELETE rejected (append-only trigger, blocks even superuser),
  malformed hex rejected, **black/white documented** (DB accepts them by design for
  boss/god-mode; player ban is RPC-layer, ticket 004), bank-parameter consistency, seeds
  present (10 parameters, MVP Plaza size 64 base 808080), RLS catalog posture
  (0 non-SELECT policies, SELECT-only grants, no client policies on admin_audit_log).
  Script cleans up its fixtures.
- Live role test (manual, beyond the SQL file): as `authenticated`, INSERT into
  wallets/districts → `permission denied`; SELECT on districts works.
- `npm run check` — 0 errors, 0 warnings.

### Divergences / decisions worth knowing
- **Ledger gained a `direction` column** (`debit`/`credit`, TEXT+CHECK) beyond the
  ticket's column list. With `amount` constrained `> 0` ("constraints reject negative
  amounts"), direction must be explicit — otherwise `admin_adjust` could never debit.
  fee_kind stays the category; direction says which way. Documented in the migration.
- **Wallets: one row per profile, `ink` + `tokens` columns** (not per-currency rows).
  Rationale documented in the migration: two-currency settlements touch both in one
  atomic step; only two currencies exist by design; hot read is one row.
- **Black/white is deliberately NOT a DB CHECK** (ticket wording: enforced at RPC
  layer). Boss events must place them; boundary documented in migration + verification.
- **District seed is one row, not 4,096 grey pixel rows** — empty cells are absence of
  a pixel row, rendered from `districts.base_color`. Documented in the seed file.
- Append-only trigger raises `check_violation` (not the default `raise_exception`
  errcode) so callers can distinguish it; verification disables triggers only to
  delete its own fixture rows.
- Small additions beyond the ticket's list: `updated_at` columns + triggers on mutable
  tables; public-read policy on `profiles` (display name is public game identity);
  owner-read policies on `claims`/`auctions` (needed for claim UI); `pixels` bounds
  check (`x,y < district.size`) deferred to the placement RPC (004) — commented.
- `bank_parameters` uses two value columns (`value_integer` / `value_numeric`) with a
  consistency CHECK; money parameters must use the integer column. No floats anywhere.

### Follow-ups worth tickets
- Ticket 003 (RPCs) must: re-validate black/white for player placement, enforce
  `x,y < size`, keep wallet/ledger writes inside the same transaction, and set
  `ledger.direction` explicitly.
- Ticket 010 will need a service-role/SECURITY DEFINER read path for
  `admin_audit_log` (no client policies by design).

### Commits
- `dc1d117` ticket status → in-progress
- `151b1fe` schema + seeds + verification SQL