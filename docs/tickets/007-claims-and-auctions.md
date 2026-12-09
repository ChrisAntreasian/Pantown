---
id: 007
title: Claims & auctions — pending-window district claims, competing claims trigger anti-snipe token auctions
status: done
created: 2026-12-09
depends-on: [004]
user-gated: false
---

# Claims & auctions — real estate conflict resolution

## Brief
Implement real-estate claims on districts with a pending window; if a competing claim
arrives during the window, the district goes to auction (bank reserve, token bids,
anti-snipe timer extension, losers refunded). Finished = a player can claim a district,
a second claimant triggers an auction, bidding extends the timer, and the winner takes
the district while losers are refunded.

## Context (measured)
- Depends on 002 (claims/auctions tables) + 003 (wallets/ledger) + 004 (districts exist).
- Rules (`concept.md` §4a): pending window (suggest hours, not minutes); competing claim
  → auction; bank-set reserve; token bids; **each new bid extends the timer (anti-snipe,
  e.g. +10 min)**; winner pays + takes plot; losers' claims refund; auction proceeds are a
  bank-controlled sink. Window length + reserve are `bank_parameters`.
- Pixel collisions are NOT here — those are atomic in 004. This is district-level real estate.

## Task
1. `claim_district(user_id, district_id)` — SECURITY DEFINER: create a pending claim with
   window_end from parameter; reject if district already owned/claimed-active.
2. Competing-claim detection: a second `claim_district` during an active pending window
   converts the district to an **auction** (create auctions row, reserve from parameters).
3. `place_bid(user_id, auction_id, amount)` — validate tokens, deduct/escrow, extend
   ends_at by the extension parameter if a bid lands near the deadline, ledger rows;
   reject below reserve / below current high bid.
4. `resolve_auction(auction_id)` — scheduled/on-demand: winner pays (tokens burn to bank
   sink), district ownership transfers, loser escrows refund, ledger + audit rows;
   idempotent.
5. UI: district claim button, pending/auction state display, bid box with countdown +
   extension feedback, ownership badge. Mobile-first.
6. Verification: claim → competing claim → auction created; bid extends timer; resolve
   transfers ownership + refunds loser exactly once.

## Acceptance criteria
- Verification SQL: competing claim creates auction; a bid within the extension window
  pushes ends_at out; resolve_auction run twice credits/refunds exactly once; winner owns
  district; treasury/sink reflects proceeds.
- UI shows claim → auction → countdown → resolution.
- `npm run check` green.

## Constraints
- Token bids only; integers. Reserve/window/extension from `bank_parameters`.
- Idempotent resolution (no double-transfer/double-refund).
- Escrowed bids must not be spendable elsewhere while an auction is live.

## Out of scope
- Pixel-level collisions (004). PvP battles over districts (post-MVP, E3).
- District stitching / multi-district auctions (reserve).

## Report — 2026-12-09

status: **done** — a player can claim a district, a second claimant triggers an
anti-snipe token auction, bids escrow/extend/refund correctly, resolution
transfers the district exactly once with the winning bid burning to the bank
sink, and the UI walks claim → auction → countdown → resolution. All
acceptance criteria met; `docs/tickets/verification/007.sql` passes clean
after `db reset`; `npm run check` 0 errors; `npm test` 22 passed.

### What shipped

- `supabase/migrations/20261209120600_claims_auctions.sql`
  - `auctions` gains live-bid state: `current_high_bid`, `current_high_bidder`,
    `bid_count`, `resolved_at` (the idempotency key).
  - New knob `auction_window_hours` (placeholder 24) — the ticket required
    window/reserve/extension as parameters but no auction-length parameter was
    seeded; documented in the migration's DESIGN NOTES as the one divergence.
  - `claim_district(user, district)` — SECURITY DEFINER + identity binding.
    Unclaimed/failed → pending claim (`claim_window_hours`); a second claimant
    during the window converts the district to an auction (reserve from
    `auction_reserve_tokens`, length from `auction_window_hours`, challenger's
    own claim attached); third claimant while live → `auction_in_progress`;
    rejects owned (`already_owned`), duplicate own claim (`already_pending`),
    home bases (`not_claimable` — generated, never claimed), unknown ids.
    Lazily settles due windows/auctions for the district before deciding.
  - `place_bid(user, auction, amount)` — integer tokens only; validates
    resolved/ended/reserve/high-bid/funds; escrows via a guarded wallet UPDATE
    (escrowed bids are unspendable elsewhere by construction) with an
    `auction_bid` ledger debit; refunds the outbid high bid immediately
    (`refund` credit); anti-snipe: `ends_at := greatest(ends_at, now() +
    auction_extend_minutes)` — near-deadline bids push the timer out, early
    bids never shorten it.
  - `resolve_auction(auction)` — idempotent via `resolved_at`; refuses early
    resolution; winner takes the district and their escrowed bid burns to the
    bank sink via one bank-side ledger row (`auction_payout`, NULL profile —
    treasury untouched, the sink is a sink); losers' claims go `failed`
    (escrows already refunded on outbid). No-bid auctions fail and the district
    returns to the claimable pool.
  - `expire_pending_claims` — uncontested expired window ⇒ claimant wins the
    district outright (no toll; the window exists to attract competition).
  - `sweep_claims()` (advisory-locked) + pg_cron `faucet-claims-sweep` every
    minute so nothing can strand; `get_claims_state(district)` for the UI.
  - Explicit per-role grants (anon locked out of mutations, reads public; the
    Supabase default-privileges leak lesson from 003 applied up front).
- `docs/tickets/verification/007.sql` — 9 check groups + cleanup (deactivates
  the cron job during the run, re-activates at the end, 005 pattern): claim
  window from parameters; duplicate/owned/home-base rejections; competing claim
  → auction with both claims attached; bid validation + escrow + outbid refund
  + anti-snipe extension (and never-shorten); resolve transfers ownership,
  burns the bid, leaves treasury untouched, and is idempotent; uncontested
  expiry via sweep; no-bid auction fails and re-opens; `get_claims_state` read
  shape; grants + identity binding; cron job scheduled.
- UI (mobile-first, dev-actor pattern until auth):
  - `/api/districts/[id]/claims` GET/POST and `/api/auctions/[id]/bids` POST
    thin shells over `sbRpc`; `/api/districts` now carries `claim_state` +
    `owner_profile_id`.
  - Canvas page: ownership badge, "Claim this district" CTA, pending-window
    panel with countdown + "Contest → start auction", auction panel with
    reserve/high-bid/bid-count, live countdown, bid box (min-bid hint) and
    extension/refund feedback banners. Countdowns tick with the existing 4s
    poll.
  - Landing page district list: owned / auction / claim-pending / unclaimed
    badges.
  - `src/lib/claims.ts` pure helpers (`minNextBid`, `formatCountdown`,
    `describeClaimError`) + `src/lib/claims.test.ts` (6 tests).

### Gotchas found (recorded)

- **PL/pgSQL `if record_var is not null` is broken on this stack (PG 17.12)** —
  for rowtype variables it took the ELSE branch even when a row WAS found,
  while `(record_var is null)` evaluated correctly. `get_claims_state` silently
  returned null blocks until rewritten as `if not (record_var is null)`. The
  quirk is documented in the migration.
- `claim_district` originally read the district BEFORE lazy expiry, so a
  window that expired mid-call routed into the auction branch with a NULL
  pending claim (NOT NULL violation). Fixed by re-reading after expiry.

### Gates

- `docs/tickets/verification/007.sql`: ALL CHECKS PASSED (after `db reset`).
- 002–006 re-verified after a fresh reset: 003/005/006 clean; 002 passes with
  a pre-existing cleanup FK error; 004 has one pre-existing failure
  (CHECK 8c) — both reproduced WITHOUT the 007 migration, so not regressions.
- `npm run check` 0 errors (2 pre-existing `<img>` a11y warnings);
  `npm test` 22 passed.
- Live E2E through the dev server: signup → claim → contest → bids (150 →
  200, outbid refund) → validation errors (`below_high_bid`,
  `insufficient_funds`) → pg_cron sweep resolved the auction → Smoke C owns
  the district, 200 burned to sink, ledger rows exact.

Next: ticket 008 (encounter engine / commissions).
