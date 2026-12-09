---
id: 005
title: Rent accrual — scheduled treasury-funded rent on deployed ink, income display in dashboard
status: done
created: 2026-12-09
depends-on: [004]
user-gated: false
---

# Rent accrual — deployed ink earns while it's part of the city

## Brief
Implement the passive-income mechanic: deployed ink slowly earns rent funded from the bank
treasury at an admin-set yield, proportional to deployed ink value. Finished = a scheduled
job credits rent to wallets for deployed pixels, ledger reflects it, and players see
"your ink at work" income in the dashboard.

## Context (measured)
- Depends on 004 (pixels with owner + version exist; wallets/ledger from 002/003).
- Rules (`concept.md` §3, §9 decision): rent is paid from **bank treasury** at an
  admin-set yield (NOT tax-funded pool — that's the refund/bonus fund); rent proportional
  to deployed ink value is the built-in Sybil defense. Rent yield is a `bank_parameter`.
- Scheduling: Supabase scheduled function / pg_cron (decide + document).

## Task
1. `accrue_rent()` — SECURITY DEFINER scheduled function: for each profile with deployed
   pixels, compute rent = f(deployed ink value, yield parameter, time since last accrual);
   credit tokens (or ink — decide + document) via ledger `rent` rows; idempotent per
   accrual window (no double-pay on re-run).
2. Treasury accounting: track treasury balance; rent draws from it; ledger `rent` rows
   reference treasury. Prevent negative treasury (skip/clamp + log).
3. Schedule the job (Supabase scheduled function or pg_cron); document cadence.
4. Dashboard income view: per-profile "ink at work" — deployed count, estimated rent/day,
   recent rent ledger entries.
5. Verification: seed deployed pixels, run accrual twice, assert exactly-once crediting
   and correct proportional amounts.

## Acceptance criteria
- Verification SQL: two consecutive accrual runs credit each eligible profile exactly once
  per window; rent ∝ deployed value; treasury never negative; ledger rows correct.
- Dashboard shows income for a seeded player.
- `npm run check` green.

## Constraints
- Treasury-funded (not tax pool). Yield from `bank_parameters`. Integers.
- Idempotent — a re-run must never double-pay.
- No client-trusted deployment state; computed server-side from pixels.

## Out of scope
- Tax-funded rent pool (post-MVP / community bank). Rent multipliers from badges
  (post-MVP tuning). Decay/weathering (reserve idea).

## Report — 2026-12-09

status: done — scheduled treasury-funded rent accrual is live (pg_cron), ledger-backed and
idempotent, with an "ink at work" dashboard read; all gates green.

### What shipped

- `supabase/migrations/20261209120400_rent_accrual.sql`
  - `bank_treasury` — single-row treasury (boolean PK singleton), `tokens >= 0` CHECK;
    placeholder seed 10,000,000; public-read (transparency), no client writes.
  - `rent_periods` — one row per settled window; `window_start` PK is the idempotency
    key. No RLS policy: not client-readable.
  - New knob `rent_accrual_interval_minutes` (placeholder 60).
  - `accrue_rent()` — SECURITY DEFINER; advisory xact lock + window PK ⇒ never
    double-pays; settles the LAST COMPLETED epoch-aligned window; rent =
    `floor(sum(pixels.ink_cost) * rent_yield_percent / 100)` per profile, credited in
    **tokens** (decision documented in the migration header: tokens are the spendable
    faucet currency; paying rent in ink would compound the scarce deployment resource
    and weaken the Sybil cost). Treasury row locked FOR UPDATE; shortfalls skip +
    RAISE NOTICE + `profiles_skipped` counter — negative treasury is impossible
    (CHECK + guarded UPDATE). Bank-side ledger row (`profile_id NULL`, 002 convention)
    records each treasury payout; per-profile `rent` credit rows carry window, pixel
    count, and value in the note.
  - `get_income_summary(uuid)` — SECURITY INVOKER + identity binding (003 pattern);
    deployed count/value, yield/interval, estimated rent/day, lifetime rent, recent
    rent rows. Reads parameters directly (public-read) because
    `get_bank_parameter_integer` is revoked from client roles.
  - Grants (003/004 pattern): `accrue_rent` server-side only (service_role for manual
    triggers); `get_income_summary` authenticated only.
  - Schedule: pg_cron job `faucet-rent-accrual`, `*/5 * * * *`, documented cadence —
    the job settles each window within 5 min of its boundary; later ticks are no-ops.
- `docs/tickets/verification/005.sql` — 7 check groups: first run settles with
  exactly-once credits and rent ∝ deployed value; re-run is a no-op; treasury
  shortfall pays in deterministic owner order and clamps at ≥ 0 with the skipped
  profile logged; zero-floor rents write nothing; `get_income_summary` numbers;
  cron job exists + grant/RLS assertions.
- Frontend: `GET /api/income/[id]` (server-side RPC, service key, dev-actor pattern
  until ticket 006); landing page gains an "Ink at work" panel (player picker,
  deployed px/value, estimated rent/day, lifetime rent, recent rent entries);
  `rentEstimatePerDay` helper + unit tests in `src/lib/canvas.ts`.

### Gates run

- `supabase db reset` + `verification/002.sql → 003 → 004 → 005` in sequence via
  psql (`ON_ERROR_STOP on`): all exit 0; 005 ends `VERIFICATION 005: ALL CHECKS PASSED`.
- `npm run check`: 0 errors (2 pre-existing a11y warnings on the 004 tile `<img>`,
  unchanged). `npm test`: 2 files, 9 tests passed (was 7; +2 rent-estimate tests).
- Live smoke (dev server, local 554xx stack): seeded a pixel + rent row, then
  `/api/income/<id>` returned 200 with correct aggregates (est/day matched
  `floor(10*1*1440/6000)=2`), invalid id → 400, `/` → 200. pg_cron fired on its own
  at the next 5-minute tick after cleanup re-activated the job: `cron.job_run_details`
  shows `succeeded`.

### Divergences / unexpected

- **pg_cron SQL surface lives in the `cron` schema, not `extensions`.** The first
  migration draft used `extensions.cron.schedule(...)` — parsed as a three-part
  (cross-database) name and failed the migration. `create extension pg_cron with
  schema extensions` is also a no-op (non-relocatable). Fixed to plain
  `create extension if not exists pg_cron;` + `cron.schedule(...)`.
- **`postgres` is not the superuser on this local stack** (`supabase_admin` is), so
  verification can't UPDATE `cron.job` directly; it uses `cron.alter_job(jobid,
  active := false/true)` as the job owner instead.
- **Live cron interferes with verification** (it settles the current window over an
  empty world before checks run): 005 deactivates the job at start, re-activates at
  cleanup, and clears zero-payment settled windows before check 1. Never clears a
  paid window.
- **Pre-existing 003 defect found (not fixed — out of scope):** `compute_tax` is
  granted to `authenticated` but internally calls `get_bank_parameter_integer`,
  whose EXECUTE was revoked from client roles — `set role authenticated; select
  compute_tax(10,'place')` fails with permission denied. Nothing calls it via
  PostgREST today (the viewer computes tax previews client-side), but any future
  RPC route using it as authenticated will break. Suggested ticket: make
  `get_bank_parameter_integer` SECURITY DEFINER (or `compute_tax` DEFINER) and
  re-verify 003.
- Rent ledger rows are per-profile aggregates (no pixel refs), not per-pixel — at
  64×64 scale per-pixel rows would drown the ledger; rationale in the migration header.

### Follow-ups worth a ticket

- Admin surface to retune `rent_yield_percent` / treasury top-ups (numeric params
  are already rejected by `admin_set_parameter`; treasury needs its own RPC).
- The `compute_tax` grants defect above.

### Commits

- `9b2a297` mark in-progress · `043e2cd` DB layer + verification · (this report +
  frontend commit). No remote; committed directly on `main` per override.
