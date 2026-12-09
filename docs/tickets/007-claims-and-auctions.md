---
id: 007
title: Claims & auctions — pending-window district claims, competing claims trigger anti-snipe token auctions
status: in-progress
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
