---
id: 020
title: Right slide-in drawer — Ink at Work stub, Encounters, Favorites; ink jars (deployed/total); collapsed district menu
status: done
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
## Report — 2026-12-12

status: done — right slide-in drawer with Ink at Work / Encounters / Favorite
districts, CSS ink jars (fill = deployed/total), server-persisted favourites.

**Gates**

- `npm run check` → 0 errors, 0 warnings.
- `npm test` → 180/180 pass (16 files), incl. new `src/lib/jars.test.ts`
  (5) and `src/lib/server/favorites.test.ts` (7).
- `npx supabase db reset` → all 18 migrations apply (new:
  `20261213120000_drawer_jars_favorites.sql`).

**What shipped**

- `Drawer.svelte`: fixed right panel (min(22rem, 88vw), full height under the
  header), slides via transform; collapsed state = slim vertical edge tab;
  close button + HeaderShell toggle (`onToggleDrawer`/`drawerOpen` optional
  props — other HeaderShell users unaffected). Sections top-down: Ink at Work
  (IncomePanel absorbed + `InkJars` + "coming soon" stub note), Encounters
  (`EncounterFeed` reused), Favorite districts.
- `InkJars.svelte`: CSS jar per owned colour, fill height = deployed/total via
  `jarFillFraction` (total ≤ 0 → empty jar; over-deployed clamps to 1);
  Tooltip (017) shows name + deployed/total + %; labels from
  `/api/colour-names`.
- `FavoritesSection.svelte`: starred districts list + all-districts menu
  **collapsed by default**, favourites first; star/unstar re-reads from the
  server (no localStorage truth).
- Migration: `district_favorites` (own-row RLS, no write policies),
  `get_ink_jars(p_user_id)` (identity-bound plpgsql; per-colour
  {total, deployed}; pixel hex lower-cased so FF0000/ff0000 can't split jars;
  colours union wallet_ink ∪ deployed pixels), `set_district_favorite`
  (identity from auth.uid() only — no actor param). Anon EXECUTE denied
  (014 hygiene); grants authenticated + service_role / authenticated.
- Routes: `/api/ink-jars` GET, `/api/favorites` GET/POST/DELETE — session-only
  identity, user-token RPCs, UUID body validation (400), 401/403/404 mapping.
- Landing page: EncounterFeed + IncomePanel sections removed; single income
  surface (drawer). HexPlane untouched (ticket 018 territory).

**Live smoke (shared stack, magic-link session via GoTrue admin API)**

- `/api/ink-jars` → `{"ff0000":{"total":10,"deployed":3},"00ff00":{"total":0,
  "deployed":0}}` — 30% fill; total=0 colour safe.
- `/api/favorites` POST → GET shows the star with embedded district → DELETE →
  GET empty; persisted across requests/reload. Bad district_id → 400; no
  cookie → 401.
- SQL as `authenticated` with JWT claims: own jars OK, other user's jars →
  forbidden; star via RLS own-row read-back OK; anon key → permission denied
  on the RPC.
- SSR page contains drawer + header toggle with section order
  ink-at-work → encounters → favorites (byte-offset checked).

**Unexpected items / follow-ups**

- Postgres parse quirk found: a LANGUAGE SQL function whose CASE-ELSE branch
  contains the nested-aggregate subquery fails to parse ("syntax error at or
  near ';'"), while the identical body parses standalone and in plpgsql. The
  RPC uses plpgsql (get_income_summary pattern) as a result — noted here so
  nobody "simplifies" it back to `language sql`.
- The shared stack had a leftover `auth.users` row (id 11111111-…) with a
  starter-grant ledger I didn't create — possibly the sibling worker's test
  data; I left it untouched and used a fresh user (jar2@example.test) for the
  smoke. Test data (jar-test/jar2 profiles, pixels, colour name "Crimson")
  remains in the local dev DB; harmless, `db reset` clears it.
- District-card design §6 (owner/revenue/pixel-count/fill-state cards) is
  only partially surfaced in the drawer (name + owner + pixel count); the
  full card treatment belongs with the district-popup/map work, not the
  drawer stub.

**Commits**: `f1ede18` (branch `ticket/020-drawer-jars-favorites`, PR #8
against `main`).

- Follow-up (fix pass, CR PR #8 finding 14): design §6 district cards (owner/revenue/pixel-count/fill state) remain only partially surfaced in the drawer — full card treatment is tracked for the district-popup/map work, not the drawer stub.
