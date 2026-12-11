---
id: 020
title: Right slide-in drawer — Ink at Work stub, Encounters, Favorites; ink jars (deployed/total); collapsed district menu
status: open
created: 2026-12-10
depends-on: [016]
user-gated: false
---

# Right drawer, ink jars, favourites

## Brief
Add the right-hand slide-in drawer that becomes the app's side panel, and the
ink-jar representation of owned ink. Spec: `docs/design/ui-and-map-direction.md`
§2, §5, §6 (authoritative).

## Context (measured)
- Existing panels to absorb: `IncomePanel.svelte` (142 lines),
  `DistrictList.svelte` (131), `EncounterFeed.svelte` (211) in
  `src/routes/_components/`.
- Ticket 016 provides the header shell + tokens (drawer toggle lives in/near it).
- Wallets hold ink quantities today; "deployed vs total" may need a small
  server-side addition (count deployed units per colour per user) — measure
  the schema in `supabase/migrations/` first and add the minimal query/RPC needed,
  server-authoritative.
- Design decisions: jar fill % = **deployed / total** (decision #2); drawers
  sections top-down = Ink at Work (stub), Encounters, Favorite districts;
  districts collapsed by default; favourites = user-starred districts (§6).
- Integration branch: `main`. Remote exists (`origin` = github.com/ChrisAntreasian/Pantown) — push the branch and open a PR against `main`.

## Task
1. Drawer component: slides in from the right, collapsible to an edge tab,
   toggle button in the header area; fixed width when expanded; mobile-friendly
   (full-height, sensible width on phones).
2. Sections top-down: **Ink at Work** (visible stub: heading + "coming soon"
   note), **Encounters** (reuse EncounterFeed), **Favorite districts**.
3. Favourites: star/unstar a district (persist per user — table or column +
   RPC/API route, server-authoritative); favourited districts list in the drawer.
4. Districts menu: collapsed by default wherever districts are listed; the
   full list remains reachable, favourites surfaced first.
5. Ink jars: for each colour the user owns, render a small CSS jar whose fill
   height = deployed/total; tooltip (reuse ticket 017's Tooltip if landed)
   shows deployed/total numbers. Handle total=0 (empty jar, no div-by-zero).
6. Move IncomePanel content into the drawer or Ink at Work section as fits —
   do not leave two competing income surfaces.

## Acceptance criteria
- `npm run check` → 0 errors; `npm test` → all pass.
- `npm run dev`: drawer opens/closes from header toggle; three sections in the
  right order; starring a district persists across reload; jars show fill %
  matching deployed/total from the API.

## Constraints
- Server-authoritative persistence for favourites (no localStorage-only truth).
- Integer amounts; Svelte 5 runes; mobile-first (AGENTS.md).
- No map work (018) or edit mode (019) — the drawer coexists with the landing
  surface; if 018 hasn't landed, integrate against the existing canvas page.

## Out of scope
- "Ink at Work" real content (later design session).
- Colour properties and bank-managed rates (ticket 021 / phase 2).