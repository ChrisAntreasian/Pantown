---
id: 004
title: Canvas core — place/reclaim pixel RPCs (taxed, occupancy-atomic), tile rendering, district viewer UI (pixel-by-pixel, mobile-first)
status: done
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

## Report — 2026-12-09

status: **done** — place/reclaim RPCs, tile rendering, and a mobile-first district
viewer shipped; verification SQL passes clean; `npm run check` 0 errors, `npm test`
green; end-to-end smoke through the dev server verified.

### What shipped
- `supabase/migrations/20261209120300_canvas_functions.sql`:
  - `districts.pixel_version bigint` (monotone tile ETag) + trigger-bumped on any
    pixel insert/delete; `pixels.ink_cost` recorded at place time.
  - New bank parameter `pixel_ink_cost` (seed 1) — knob is data, not code.
  - `place_pixel(uuid, uuid, int, int, text)` / `reclaim_pixel(uuid, uuid, int, int)`
    — SECURITY DEFINER, jsonb results, integer math via `compute_tax`.
  - `refund_failed_placement(...)` helper — revoked from anon/authenticated.
  - Explicit grants (003's leak lesson applied up front): RPCs to `authenticated`
    + `service_role` only; helpers revoked from all client roles.
- Frontend (SvelteKit 3 / Svelte 5 runes, `#lib` alias):
  - `src/lib/server/supabase.ts` — service-role PostgREST fetch/RPC helpers
    (no new dependencies), paginated select, env via Kit 3 `src/env.ts`.
  - `src/lib/server/tile.ts` — server-rendered SVG tile (crispEdges, per-cell
    rects, base color underlayer, `role="img"` + aria-label), ETag from
    `pixel_version`.
  - `src/lib/canvas.ts` + `canvas.test.ts` — palette (no black/white for players),
    integer `taxPreview`, cell math, shared types.
  - API routes: `GET /api/districts`, `GET /api/districts/[id]/tile` (ETag +
    If-None-Match → 304), `GET /api/districts/[id]/state`, `POST/DELETE
    /api/districts/[id]/pixels` (thin shell over the RPCs, 409 on occupancy/
    ownership conflicts), `GET /api/profiles`.
  - `/canvas/[id]` viewer — mobile-first: full-bleed SVG tile, tap/click a cell →
    action bar (place/repaint/reclaim), palette, bank-param-driven tax preview,
    "playing as" dev-actor picker, 4 s polling of `/state` + ETag tile refresh.
    No websockets (architecture §E2 / ticket 011).
  - Landing page now lists districts and links to the viewer.
- `docs/tickets/verification/004.sql` — 10 check groups; covers place happy path
  (wallet + ledger deltas), occupied-by-other refund, repaint-own-cell, black/white
  rejection (case-insensitive), reclaim refunds the **recorded** `ink_cost` not the
  current parameter, tax>0 path (params temporarily raised, then restored), concurrent
  same-cell places → exactly one winner, `pixel_version` monotonicity across
  place/reclaim, RLS (no direct client writes).
- Fixed pre-existing bug in `docs/tickets/verification/002.sql` cleanup: deleted
  ledger rows by `note`, missing 003's onboard `grant` rows (FK blocked profile
  deletion) — now deletes by `profile_id`.
- `.env` + `.env.example` (`SUPABASE_URL`, `SUPABASE_ANON_KEY`,
  `SUPABASE_SERVICE_ROLE_KEY`); `.env` gitignored.

### Key decisions (recorded in migration/route headers)
- Tile ETag = `districts.pixel_version` (trigger-bumped), **not**
  `max(pixels.version)` — the latter isn't monotone under deletes (reclaim removes
  rows, which could move the max backwards and poison cached 304s).
- Reclaim refunds `pixels.ink_cost` recorded at place time, not the current
  parameter — retuning `pixel_ink_cost` can't mint ink via paint/reclaim cycles.
- Repainting your own cell is allowed and charged again (no refund of the prior
  color) — simple, predictable, still occupancy-atomic.
- Black (`000000`) / white (`FFFFFF`) rejected case-insensitively for players;
  reserved for banker/god-mode surfaces.
- Identity: API routes take an explicit dev actor id until ticket 006 lands real
  auth; RPCs' `auth.uid()` binding stays dormant for service-key calls by design
  (same pattern as 003). The service key never leaves the server.

### Repo/harness fixes needed along the way
- **Kit 3 replaced `$env/*`:** added `src/env.ts` (`defineEnvVars`) and imported
  server config from `$app/env/private`; removed the interim `$env/dynamic/private`
  ambient declaration. Env var names in `.env` had to match (`SUPABASE_*` prefix).
- **`#lib` subpath imports didn't resolve under tsc:** TS resolves package
  `imports` targets as exact files here, so extensionless `#lib/canvas` failed
  while `#lib/assets/favicon.svg` worked. `package.json` imports remapped:
  `#lib` → `./src/lib/index.ts`, `#lib/assets/*` passthrough, `#lib/*` →
  `./src/lib/*.ts`. Vite unaffected.
- **Svelte 5 gotchas hit:** `on:click` deprecated (→ `onclick`); a component
  variable named `state` makes the `$state` rune parse as a legacy store access
  (renamed to `canvasState`); `$state` type arguments need the generic-call form
  (`$state<T>(null)`) — the annotated form loses the annotation through svelte2tsx.

### Gates run
- `supabase db reset` + `verification/002.sql`, `003.sql`, `004.sql` in sequence
  via psql (`ON_ERROR_STOP on`): all exit 0, `ALL CHECKS PASSED` each.
- `npm run check`: **0 errors** (2 remaining warnings are svelte a11y advisories
  on the tile `<img>` click handler — the tile is a picture surface; the action
  bar carries the keyboard-accessible confirm/reclaim buttons. Flagged for the
  a11y pass rather than worked around here).
- `npm test`: 2 files, 7 tests passed (palette/tax/cell math + scaffold smoke).
- Dev-server smoke (local 554xx stack): districts/state/profiles/tile endpoints
  200; place → repaint → occupied-by-other 409 + refund → reserved-color 400 →
  reclaim (foreign 409, own success) all behaved; tile ETag tracked
  `pixel_version`; wallet/ledger deltas matched RPC output.

### Notes / follow-ups
- Verification temporarily raises `pixel_ink_cost` to 10 and tax percents to 50 to
  exercise the tax>0 ledger path (seeded 5% of cost 1 floors to 0 and the ledger
  CHECK forbids 0-amount rows); it restores the originals before finishing.
- `docs/KICKOFF.md` left untracked/untouched per manager instruction.
- No remote configured; commits landed directly on `main` per override.

### Commits
- `85f09be` mark in-progress · `3a0c3f9` DB layer + verification · `7db7b85`
  frontend + API + viewer · (this report).