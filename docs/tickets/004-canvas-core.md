---
id: 004
title: Canvas core — place/reclaim pixel RPCs (taxed, occupancy-atomic), tile rendering, district viewer UI (pixel-by-pixel, mobile-first)
status: in-progress
created: 2026-12-09
depends-on: [003]
user-gated: false
---

# Canvas core — the city gets paintable

## Brief
The defining feature: players place and reclaim ink pixels in districts, with taxes both
ways and atomic occupancy rules, and see the result in a mobile-first district viewer
rendered from tiles. Finished = a player can buy ink, paint cells in their district,
see taxes deducted in the ledger, reclaim cells, and the viewer reflects changes via
polled tile versions.

## Context (measured)
- Depends on 002 (pixels/districts tables) + 003 (wallets, compute_tax helper).
- Rules (`concept.md` §2, §4a): no overwriting others' ink — simultaneous same-cell
  deploys resolve by transaction order, loser gets "occupied" + tax refunded; black/white
  reserved for god mode (player placement of `000000`/`FFFFFF` must be rejected);
  middle-grey base canvas; per-cell commit RPCs from day one (live-edit-ready).
- Rendering (`architecture.md` §A): raster tiles, district = tile unit; polls via
  version/ETag. No websockets in MVP (that's 011).

## Task
1. `place_pixel(user_id, district_id, x, y, color_hex)` — SECURITY DEFINER: validate
   ownership of ink, occupancy (cell empty or self-owned only), color not black/white,
   deduct ink + place tax, upsert pixel with version bump, ledger rows; atomic; return
   jsonb result incl. new version.
2. `reclaim_pixel(user_id, district_id, x, y)` — validate ownership, deduct reclaim tax,
   return ink to wallet, clear cell (version bump), ledger rows.
3. Tile endpoint: `GET /tiles/{district_id}.png` (or SVG) rendering current pixels at
   middle-grey base; version/ETag header from max(pixel.version).
4. District viewer UI (SvelteKit route): renders district tile(s), tap/click a cell to
   paint with selected color from palette (pixel-by-pixel only — no brush), shows wallet
   + tax preview before commit, polls tile version and re-fetches on change.
5. Error UX: "cell occupied" / "not enough ink" surfaced cleanly (mobile-friendly).

## Acceptance criteria
- Verification SQL: placing on an occupied-by-other cell fails and refunds tax; placing
  black/white fails; successful place/reclaim produce correct ledger + wallet deltas;
  version increments.
- Viewer: painting a cell updates the tile after poll; two simulated concurrent
  same-cell places → exactly one wins, other refunded (SQL-level test).
- `npm run check` green; viewer usable at mobile viewport.

## Constraints
- No client-direct writes; every mutation via the RPCs.
- Integers; taxes from `bank_parameters` via compute_tax.
- No realtime/websockets (011). No brushes. No black/white for players.

## Out of scope
- Rent accrual (005). Claims/auctions on districts (007). Encounter overlays (008).
- Live editing transport (011).