---
id: 022
title: MVP hardening — fix the 9 majors from the initial-work code review
status: done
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
## Report

status: done — 2026-12-11, branch `ticket/022-mvp-hardening`

### What changed

**1. DB — new migration `supabase/migrations/20261211120000_mvp_hardening.sql`**
(append-only: existing migrations untouched; three `create or replace`s)

- **`check_objectives`** — the completion UPDATE now carries
  `and completed_at is null` in its WHERE, and `GET DIAGNOSTICS v_paid =
  row_count` gates the payout: a caller whose UPDATE changed 0 rows lost the
  race and `continue`s before any wallet credit or ledger insert.
- **`expire_pending_claims`** — ownership is now decided first, by the
  districts UPDATE (`where owner_profile_id is null`), and the claim state
  follows the rowcount (`GET DIAGNOSTICS v_rows`): rowcount 1 → claim
  `resolved` (real winner, district owned by them); rowcount 0 → claim
  `failed`. **Schema-honest loss choice:** the `claims.state` check
  constraint already allows `failed` (auction losers use the same state);
  claimants are never charged for claiming (007 DESIGN NOTES), so there is no
  refund path to honour. No columns invented; claims are never left pending
  (no loop) and never marked resolved on a no-op ownership UPDATE.
- **`claim_district`** — the auction-start block (challenger claim insert +
  auctions insert + claim/district flips) is wrapped in a savepointed
  `BEGIN ... EXCEPTION WHEN unique_violation` that returns a clean
  `{success:false, error:"auction_in_progress"}` and rolls the half-started
  attempt back. **While tracing the race I found a sibling leak outside the
  ticket's literal wording:** after the challenger's locked fetch
  (`select ... for update`), a concurrent auction start can leave zero
  pending claims, so `v_pending` is NULL and the auctions insert would raise
  a raw `not_null_violation` — the unique_violation catch would not fire.
  Added a small `if not found` guard on that fetch returning the same clean
  `auction_in_progress` error. Both guards are belt-and-braces for the same
  race window; the realistic interleaving (verified below) hits the
  not-found path, the catch covers any path that still lands on the UNIQUE
  constraint.

**2. Config — seed drift fixed** (`supabase/config.jsonc`)
`db.seed.enabled` set to `false` with a comment explaining that all seed data
lives in migrations (`20261209120100_seed_mvp_defaults.sql`) and
`sql_paths` emptied (the referenced `supabase/seed.sql` never existed). Chose
disable-over-add: seeding as migration history keeps it append-only and
reviewed.

**3. Server — UUID validation**
- New shared module `src/lib/server/uuid.ts` exporting `UUID_RE`;
  `src/lib/server/admin.ts` now imports and re-exports it (existing route
  imports keep working); `src/routes/api/encounters/[id]/check/+server.ts`
  upgraded from the loose `/^[0-9a-f-]{36}$/` copy to the shared `UUID_RE`
  (the ticket cited `src/routes/api/encounters/check/+server.ts:16`; the
  actual path is `encounters/[id]/check`).
- `src/routes/api/districts/[id]/state/+server.ts` and `.../tile/+server.ts`
  validate `params.id` with `UUID_RE` **before** any PostgREST filter string
  is built; mismatch → clean 400 (`invalid_id` json / plain 400 for the SVG
  route). The `id=eq.${params.id}` interpolations remain in those two files,
  but are now only reachable with values that passed the UUID regex
  (fail-closed) — the review's filter-injection surface is gone. No other
  file under `src/routes/api/` interpolates `params.id` into a filter (the
  remaining `params.id` uses pass through RPCs, not filter strings).

**4. Server — `minNextBid`** (`src/lib/claims.ts`)
Now `Math.max(reserve, currentHighBid + 1)` (was `currentHighBid > 0 ?
currentHighBid + 1 : reserve`, which advertised bids place_bid rejects when
the high bid sat below the reserve). Integer/negative-input guards unchanged.
New vitest cases in `src/lib/claims.test.ts`: high-bid-below-reserve
(`minNextBid(100, 40) === 100`, `minNextBid(100, 99) === 100`), no-bids with
zero reserve (`minNextBid(0, 0) === 1` — place_bid rejects ≤ 0), plus the
pre-existing reserve/no-bid/integer/negative cases all still pass.

**5. UI — four admin loaders** (`AuditTimeline`, `ParameterTable`,
`EncounterScheduler`, `LedgerExplorer`)
Each loader got `loadError` state + `res.ok` check + try/catch, and the
markup renders a visible error line (`role="alert"`, muted-red text + retry
button — canvas `feed.loadError` pattern) **ahead of** the empty-state
branch, so an outage can never render as "no rows yet" / "nothing scheduled".
An error leaves `loaded` false only behind the error branch, so retry
re-runs the fetch.

### Gates

- `npm run check` → **svelte-check found 0 errors and 0 warnings**.
- `npm test` → **Test Files 8 passed (8), Tests 96 passed (96), 0 failed**
  (includes the new minNextBid reserve-floor cases).
- `supabase db reset` → clean, with the new migration applied:
  `Applying migration 20261211120000_mvp_hardening.sql...` /
  `Finished supabase db reset on branch ticket/022-mvp-hardening.`
  Re-run after the final edit; the closing reset also wiped the test fixtures
  below.

### Race-guard demonstrations (live local DB, then fixtures wiped by final reset)

**check_objectives double-pay** — two psql sessions, deterministic via the
player_objectives row lock: session A ran `BEGIN; SELECT
check_objectives(...)` (paid: `rewarded:[{...50 ink}], ink_balance:2050`)
and held the transaction open; session B's concurrent `check_objectives`
blocked on the row lock, resumed after A's COMMIT and returned
`"rewarded": []`. Ledger verification: exactly **1** `objective_reward`
credit row, **50** total; wallet 2050/100 (2000 seeded + 50). Old code would
have paid twice.

**expire_pending_claims** — one district, two expired pending claims (A
older, B newer). After `expire_pending_claims(district)`: A → `resolved` and
owns the district; B → `failed` (was `resolved` before — the phantom-winner
bug). Single-claim uncontested expiry still resolves-and-wins (same run).

**claim_district race** — X claims (pending), then Y opens the auction inside
an uncommitted transaction while Z claims concurrently: Z blocked on the
locked claim row, resumed after Y's COMMIT and got
`{"error":"auction_in_progress","message":"this district just went to
auction — try again to bid"}` — a clean jsonb result, no raw Postgres
violation.

**Deployed-function inspection** (`pg_proc.prosrc` on the reset DB —
`pg_get_functiondef` errors in this local stack, prosrc is equivalent):
all six markers present — `check_objectives`: `and completed_at is null` +
`get diagnostics v_paid = row_count`; `expire_pending_claims`: `get
diagnostics v_rows = row_count` + the `else 'failed' end` loss path;
`claim_district`: `exception when unique_violation` + the not-found guard.

The repo's test harness is vitest-only (no DB integration harness exists), so
the DB guards are demonstrated by the SQL runs above rather than as committed
tests.

### Constraints honored

- No existing migration modified; integer math only; ledger untouched as
  source of truth (payouts still write positive-amount ledger rows).
- Untouched: `tooltip.ts`, `Tooltip.svelte`, `HeaderShell.svelte`, `app.css`,
  district-economics files. PR #2 overlap not triggered —
  `state/+server.ts` gained only the UUID guard at the top of the handler
  (≤5 lines) plus its import; if PR #2 lands after this, the rebase is
  trivial.
- No new dependencies.

### Note for the reviewer

One deliberate addition beyond the ticket's literal task list: the
`if not found` guard in `claim_district` (rationale above — without it the
realistic concurrent-challenger interleaving leaks `not_null_violation` even
with the required unique_violation catch in place).
