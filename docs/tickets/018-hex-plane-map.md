---
id: 018
title: Hex plane map — zoom/pan, lazy district loading, Navigate & District modes, pixel click-tooltips
status: open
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