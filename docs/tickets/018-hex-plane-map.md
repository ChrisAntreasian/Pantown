---
id: 018
title: Hex plane map — zoom/pan, lazy district loading, Navigate & District modes, pixel click-tooltips
status: done
created: 2026-12-10
depends-on: [016, 017]
user-gated: false
---

# Hex plane map

## Brief
Replace the flat district list with a 2D **hex plane**: districts positioned on
an offset-honeycomb grid, pannable and zoomable, with lazy per-district loading
and three-mode navigation (Navigate → District; Edit comes in ticket 019).
Authoritative spec: `docs/design/ui-and-map-direction.md` §3, §4, §7.

## Context (measured)
- Current surface: `src/routes/+page.svelte` (landing, 168 lines) +
  `src/routes/canvas/[id]/` per-district canvas + `DistrictList.svelte` (131 lines).
- District pixel data is served by existing RPCs under `src/routes/api/districts/`;
  server-authoritative (AGENTS.md).
- Design decisions locked (2026-12-10): offset honeycomb adjacency; viewport-driven
  lazy loading (all district **metadata** up front; pixel data only for districts in
  viewport + one hex lookahead; LRU eviction); **server-baked PNG thumbnails** for
  home bases (§3).
- Tooltip component from ticket 017 is available.
- Integration branch: `main`. Remote exists (`origin` = github.com/ChrisAntreasian/Pantown) — push the branch and open a PR against `main`.

## Task
1. Define the hex coordinate system (axial recommended; document the choice) and a
   district placement table/seed so districts have plane positions. If positions
   need persistence, add a migration adding plane coords to the districts table
   with sane seed values (near-neighbour layout, small even gaps).
2. Build the plane view: render district shapes at their hex positions from
   metadata; pan (drag) + zoom (wheel/pinch); zoom from whole-map to district.
3. Lazy loading: fetch all district metadata once; stream pixel data for
   districts in/near viewport (+1 hex lookahead); LRU-evict far districts.
4. Modes: **Navigate** (default; pan/zoom, click district → District mode) and
   **District** (zoomed in; bottom-of-screen popup with district info: owner,
   revenue, pixel count). Back button / Esc returns to Navigate.
5. Pixel interaction (outside edit mode): **click** a pixel → pinned tooltip with
   who drew it, a **thumbnail of the owner's home base** (image URL — see server
   task below), and a link that pans/zooms to the owner's home district. While
   pinned, outline that user's pixels on the plane in bright off-white/yellow.
6. Server: bake a small (≈64×64) PNG thumbnail of a district's home base when its
   pixels change; serve it via an API route or Supabase Storage URL. Keep it
   server-authoritative and cheap (regenerate on commit, not per request).
7. Keep the existing per-district canvas route working (District mode can reuse
   its renderer at high zoom if practical; otherwise the plane hosts its own
   renderer — document the choice in the report).

## Acceptance criteria
- `npm run check` → 0 errors; `npm test` → all pass; new pure helpers
  (hex math, viewport culling) have unit tests.
- `npm run dev`: plane renders districts at hex positions; pan/zoom smooth;
  clicking a district opens District mode with info popup; clicking a pixel pins
  the owner tooltip with thumbnail + home-district link; perimeter outline shows.
- Network panel: opening the map does not request every district's pixels.

## Constraints
- Server-authoritative mutation (AGENTS.md); the plane is read-only here —
  drawing arrives with ticket 019.
- No WebSockets (architecture §E): polling/refetch only.
- Mobile-first; pinch-zoom counts as a first-class input.
- Do not touch the admin panel (ticket 021 owns it).

## Out of scope
- Edit mode / soft-edit buffer (ticket 019).
- Drawer and favourites (ticket 020) — the plane replaces the district list, but
  the drawer re-surfacing favourites is 020's job.
- Colour properties (phase 2).

## Report

**Status: done** — branch `ticket/018-hex-plane-map`, gates green
(`npm run check` 0 errors, `npm test` 164/164 across 14 files), smoke-tested
against the local Supabase stack (ports 554xx) with a real dev server.

### What landed

**Coordinate system (task 1)** — axial (q, r), pointy-top. Documented at the top
of `src/lib/hex.ts`: the design doc locks the adjacency model (offset honeycomb),
not the indexing scheme, and axial removes parity juggling for neighbors,
spiral fills, and picking. Pure helpers: `axialToPixel`, `pixelToAxial`
(cube-rounding), `hexDistance`, `hexNeighbors`, `hexCorners`, `spiralPositions`
— unit-tested in `hex.test.ts` (13 tests, incl. round-trip picking and a
negative-zero rounding bug found by test).

**Persistence** — migration `20261212120000_hex_plane.sql`: nullable
`districts.plane_q`/`plane_r`, existing rows seeded to (0,0), partial unique
index on the coordinate pair, and `public.get_plane_metadata()` (SECURITY
DEFINER, execute revoked from anon/authenticated per ticket-014 hygiene)
returning id/name/size/base_color/pixel_version/plane coords/owner id+name/
pixel_count/lifetime_rent_tokens in one round trip. Applied and verified on
the local stack. Placement policy lives client-side in `src/lib/plane.ts`:
persisted coords win; NULL-coord districts get deterministic spiral slots
(adjacent to origin first), so "sane seed values, near-neighbour layout" is a
pure, tested function (`plane.test.ts`) instead of hand-maintained SQL.

**Plane view (task 2)** — `src/routes/_components/HexPlane.svelte` replaces
`DistrictList.svelte` (deleted) in the landing page: SVG hexes at grid
positions, drag-pan, wheel zoom (non-passive, cursor-anchored), two-pointer
pinch zoom (mid-point anchored), whole-map initial fit with sessionStorage
camera restore, name labels past 0.5×. Districts render smaller than their
cell (`PLANE_DRAW_RADIUS` < grid radius) which gives the "small even gaps";
the pixel tile is the largest square fitting inside the drawn hexagon.

**Lazy loading (task 3)** — metadata fetched once from `/api/plane` (plus a
15 s poll — no WebSockets, architecture §E). Pixel rows stream from the new
`GET /api/districts/[id]/pixels` for districts in the viewport rect +1 hex
lookahead (`visibleDistrictIds`, tested), 150 ms debounce, LRU capacity 8
(`src/lib/pixelCache.ts`, tested; render reads use `peek` so drawing never
skews eviction). Pixels only load at ≥8× zoom, so opening the map at whole-map
fit never requests district pixels (acceptance criterion 3).

**Modes (task 4)** — Navigate (default) → click a district hex → District mode
(zoom to fit, bottom-sheet popup with owner / lifetime revenue / pixel count,
back button + Esc to return). Edit mode intentionally absent (ticket 019).

**Pixel tooltips (task 5)** — in District mode a click picks the pixel via
`cellFromWorldPoint` (tested) and pins a ticket-017 Tooltip (added opt-in
`interactive` prop so the bubble can host the clickable home link) showing
owner display name (new `GET /api/players/[id]`), the pixel colour, a
64×64 thumbnail of the owner's home base, and a "→ home district" button that
jumps to it. While pinned, that user's pixels are outlined on the plane in
bright off-white (`pixelPerimeterEdges`, tested). Escape unwinds topmost
first (Tooltip's pinned tooltip, then District mode).

**Server thumbnails (task 6)** — `GET /api/districts/[id]/thumbnail` bakes a
64×64 PNG server-side with a dependency-free encoder (`src/lib/server/png.ts`:
hand-rolled CRC32 verified against known vectors, platform
`CompressionStream('deflate-raw')` — no new npm deps, no `node:` imports
since the repo has no @types/node) with integer-math bucket averaging over the
base colour. Regeneration is keyed on `pixel_version` (bumped by the existing
pixels trigger) through an ETag + LRU of 64 rasters: the bake cost is paid
once per committed pixel change, not per request, and verified pixel-exact
against the local stack. Storage URLs weren't used — the bucket isn't in the
MVP surface and a route keeps the cache-control story simple.

**Renderer decision (task 7)** — the plane hosts its own SVG renderer rather
than reusing `/canvas/[id]`'s TileView: districts are hexagonal regions, not
per-district square images, and pixels render as SVG rects from the same
lazily-fetched rows the outline/tooltip use (avoids N tile requests at zoom).
`/canvas/[id]` is untouched and still returns 200.

### Verification
- `npm run check` → 0 errors/warnings; `npm test` → 164 passed (42 new: hex,
  plane, LRU, PNG).
- Migration applied on the running local stack; `get_plane_metadata`,
  `/api/plane`, `/api/players/[id]`, pixels GET, and the thumbnail route all
  exercised with curl; thumbnail decoded and confirmed pixel-exact (test
  pixels appeared at the right buckets, base colour elsewhere); ETag reflects
  `pixel_version`.
- Landing page SSR renders the plane; canvas route unaffected.
- Note: local DB retains one renamed test profile
  (`[ticket-018 test residue …]`) — the append-only ledger (by design) blocks
  deleting its rows, and it carries no tokens.

### Follow-ups for later tickets
- District-mode popup is intentionally minimal; the ticket-020 drawer may want
  this data.
- Metadata poll interval (15 s) is a constant, not a knob — promote to a
  parameter if the banker-control sweep ever touches client polling.