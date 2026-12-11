---
id: 022
title: MVP hardening — fix the 9 majors from the initial-work code review
status: open
created: 2026-12-11
depends-on: []
user-gated: false
---

# MVP hardening — fix the 9 majors from the initial-work code review

## Brief
The three-slice code review of the MVP (`docs/reviews/2026-12-11-mvp-initial-work.md`)
found 9 majors: 3 database races/config drift, 2 server-layer fixes, and 4 admin
components that render outages as misleading empty states. All were spot-verified
against the tree. "Finished" = every major fixed with a test or a demonstrated
clean `supabase db reset`, gates green, PR opened against `main`.

## Context (measured)
- `supabase/migrations/20261209120500_home_base_onboarding.sql:273-276` —
  `check_objectives` completion UPDATE has no `and completed_at is null` in its
  WHERE despite the comment "completed_at is the payout guard"; two concurrent
  calls both pay wallet + ledger. Verified 2026-12-11.
- `supabase/migrations/20261209120600_claims_auctions.sql:110-120` —
  `expire_pending_claims` marks every due claim `resolved` even when the
  districts UPDATE (`where owner_profile_id is null`) no-ops; phantom winners.
  Verified 2026-12-11. `claim_district` can surface a raw `unique_violation`
  on concurrent auction inserts (same file, ~:339 region per review).
- `supabase/config.jsonc:77-82` — seed `enabled: true` with `sql_paths:
  ["./seed.sql"]`; `supabase/seed.sql` does not exist (verified `ls`).
- `src/routes/api/districts/[id]/state/+server.ts:22` (and `tile/+server.ts:14`)
  — `params.id` interpolated raw into a PostgREST filter string (verified).
- `src/lib/claims.ts:125` — `minNextBid` returns `currentHighBid + 1` ignoring
  the reserve; `place_bid` requires `>= reserve AND > current_high_bid`, so the
  advertised minimum can be rejected (verified).
- Admin loaders with no `res.ok` check / no catch (review-verified):
  `src/routes/admin/_components/{AuditTimeline,ParameterTable,EncounterScheduler,LedgerExplorer}.svelte`.
  The canvas page already has the good pattern (`feed.loadError`).

## Task
1. **DB — new migration `supabase/migrations/20261211120000_mvp_hardening.sql`:**
   a. `create or replace` `check_objectives` with `and completed_at is null`
      added to the completion UPDATE's WHERE, and payout skipped when the
      UPDATE changed 0 rows (use `GET DIAGNOSTICS`; mirror the resolved_at
      idempotency pattern in 007/008/009).
   b. `create or replace` `expire_pending_claims` so a claim is only marked
      resolved-with-ownership when the districts UPDATE actually changed a row
      (`GET DIAGNOSTICS ROW_COUNT`); when the district is no longer
      owner-less, resolve the claim as a loss (inspect the claims schema for
      the right state/refund path — do not invent columns; if no loss state
      exists, mark `resolved` only after the ownership update succeeds and
      leave the claim pending otherwise is NOT acceptable — it would loop;
      pick the schema-honest option and note it in the report).
   c. Catch `unique_violation` around the auction insert in `claim_district`
      and return a clean jsonb error.
2. **Config:** fix the seed drift — either add a minimal `supabase/seed.sql`
   or set `"enabled": false` with a comment that seeding lives in migrations.
   `supabase db reset` must be clean afterwards.
3. **Server:** validate `params.id` as UUID (shared regex — reuse/extract
   `UUID_RE`; encounters/check has its own copy at
   `src/routes/api/encounters/check/+server.ts:16`) in `state` and `tile`
   routes before building any PostgREST filter; 404/400 cleanly on mismatch.
4. **Server:** `minNextBid` → `Math.max(reserve, currentHighBid + 1)`; add
   vitest cases: high-bid-below-reserve, no-bids, negative inputs unchanged.
5. **UI:** the four admin loaders — add `res.ok` check + try/catch + a visible
   error state (copy the canvas `feed.loadError` pattern: muted error line +
   retry hint). An error must never render as "no rows yet".

## Acceptance criteria
- `npm run check` → 0 errors; `npm test` → all files pass, 0 failed; new tests
  for minNextBid exist and pass.
- `supabase db reset` completes clean with the new migration applied
  (capture the output line in the report).
- `check_objectives` double-pay: demonstrate the guard (SQL inspection in the
  report: the WHERE clause contains `completed_at is null` and payout is
  rowcount-gated; a unit/integration test if the repo harness supports it).
- `expire_pending_claims`: same — rowcount-gated resolution demonstrated.
- grep: no `id=eq.${params.id}` raw interpolation remains in `src/routes/api/`.
- push → CI green (Unit tests, svelte-check).

## Constraints
- Server-authoritative mutation; integer money only; ledger stays the source of
  truth (amounts positive, direction explicit) — from AGENTS.md, do not relitigate.
- Do NOT modify existing migration files — hardening goes in the new migration
  via `create or replace` (migration history is append-only).
- Do NOT touch: `src/lib/tooltip.ts`, `src/routes/_components/Tooltip.svelte`
  (ticket 017 branch), `src/routes/_components/HeaderShell.svelte`,
  `src/app.css` (ticket 016, merged), district-economics files (ticket 021
  branch pending merge).
- OVERLAP WARNING: PR #2 (ticket 021) also extends
  `src/routes/api/districts/[id]/state/+server.ts`. If it merges while you
  work, rebase and keep BOTH the district-rates extension and the UUID
  validation. Your change is ≤5 lines at the top of the handler.
- TypeScript strict; Svelte 5 runes; mobile-first. No new deps.

## Out of scope
- The review's minor/nit findings (error-vs-empty conflation in player-facing
  components, robots.txt/CSP/manifest, ledger pagination, rent gap windows,
  commission validator consolidation, boss-clear forfeiture interaction,
  polling-while-hidden, dead exports, envelope standardisation) — future
  hardening ticket; the review doc lists them with file:line.
- Per-colour ink balances (decision pending with the user; would be its own
  schema ticket).
- Any 018/019/020 map/drawer work.