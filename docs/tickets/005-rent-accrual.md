---
id: 005
title: Rent accrual — scheduled treasury-funded rent on deployed ink, income display in dashboard
status: in-progress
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
