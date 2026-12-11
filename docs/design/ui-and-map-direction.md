# Design brief: Pantown UI & map direction

_Structured from Chris's design session, 2026-12-10. Supersedes the "The Faucet"
working title. Complements `concept.md` (locked principles still apply)._

## 0. Rename

App renames **The Faucet → Pantown** ("pan" = paint + plane). Affects: `+page.svelte`
title/head, KICKOFF.md references, any branding strings. Keep `inkcity` as repo name.

## 1. App shell & layout

- **Header bar**, full-bleed, inner wrapper max-width **1600px**.
  - Left: wordmark **"Pantown"**.
  - Right: signed-in user's name, or a **Sign in** button.
- **Token scale in rem, 8px base**: declare a margin/spacing token set
  (`--space-1: 0.5rem` … `--space-4: 2rem`). Body font-size **16px (1rem)**,
  slightly increased letter-spacing (~0.01em) for readability.
- The old welcome block is **removed**.
- Everything below the header is the **map plane** (see §3).

## 2. Right slide-in drawer

- Slides in from the right edge; toggle button in/near the header.
- **Expandable/collapsible** (collapsed = tab/edge; expanded = fixed panel width).
- Sections, top to bottom:
  1. **Ink at Work** — placeholder section, design later.
  2. **Encounters** — existing `EncounterFeed`, restyled into the drawer.
  3. **Favorite districts** — user-favorited districts only (see §6).
- Existing panels (`IncomePanel`, `DistrictList`) get absorbed here.

## 3. Map: the plane

- Districts sit on a **2D plane** — districts relate spatially to each other.
- **Adjacency model: offset honeycomb** (hex grid) — decided 2026-12-10. District
  positions use axial/offset hex coordinates; adjacency (incl. future synergy
  rules) is 6-neighbour hex adjacency.
- Layout rule: districts arranged **adjacency-minimal** — near neighbours, but
  not tiled edge-to-edge; keep gaps small and even.
- Implementation: one large pannable/zoomable canvas layer; districts are
  positioned regions (not a single flat pixel grid) so zoom levels differ per view.

### Lazy loading & thumbnails (decided 2026-12-10)

- **Districts are the loading unit.** All district *metadata* loads up front
  (id, hex position, owner, rates, pixel count — enough to draw the plane).
  *Pixel data* loads lazily: only districts in/near the viewport (visible ring +
  one hex lookahead), evicted via an LRU client cache when far away. Zoomed out
  = shapes/ownership only; zoom in = pixels stream in.
- **Thumbnails are pre-baked snapshots, not runtime renders.** On district change
  (commit), the server regenerates a tiny PNG (≈64×64) stored with the district.
  Client requests an image URL; browser HTTP cache + small in-memory map handle
  the rest. Cheap at expected scale (not thousands of districts).

### Modes

| Mode | Purpose | Entered by | Exited by |
|---|---|---|---|
| **Navigate** | Pan/zoom the whole plane; click districts | default | — |
| **District** | Zoomed into one district; info popup at bottom of screen | click a district | back button / Esc |
| **Edit** | Draw/erase with the mouse | in District mode, if district is public or owned by you | Cancel or Commit |

## 4. Zoom

- Zoom feature over the plane: whole-map view ↔ district view.
- Zoom helps **drawing precision** in District/Edit mode (finer pixel targeting).
- Persist last zoom/position per session if cheap (URL state or localStorage).

## 5. Ink representation: jars

- Each colour the user owns renders as a **small jar showing fill percentage**.
- **Fill baseline (decided): deployed / total** — how much of that ink is out in
  the city vs total held. Total = 0 → jar empty (not a divide-by-zero state).
- **Decision: CSS jar, not vector icon.** A div-based jar with a fill layer whose
  height = percentage; optionally a thin SVG jar outline overlaid for shape.
  Vectors alone can't show partial fill cleanly; CSS fill % is trivial and animatable.
- Jar colour = the ink colour; tooltip (§7) shows deployed/total numbers.

## 6. Districts menu → Favorites

- Districts list is **collapsed by default** (not expanded).
- The menu becomes **Favorites**: user stars a district → it appears in their
  drawer section. Non-favorited districts remain reachable via the map.
- District cards show: owner, revenue generated, pixel count, fill state.

## 7. Hover, highlight & pixel info

- **Tooltip pattern: one reusable component** (consistent across the app), used
  for inks, pixels, districts, jars. Requirement: non-obtrusive, appears on
  hover, positionable (above/below/fixed).
- Colour tooltips:
  - Colour with properties → property description.
  - Plain colour → hex value (or named colour where feasible).
- **Pixel interaction (decided: click, not hover** — hover is too aggressive on a
  dense canvas; outside edit mode):
  - **Click a pixel** → tooltip opens and stays pinned until click-outside:
    - who drew it,
    - **thumbnail of the owner's home base** (mini render of their district),
    - link to the owner's **home district on the map** (pan/zoom to it).
  - **Perimeter outline** of all pixels drawn by that user highlighted in a
    bright off-white/yellow, shown while the tooltip is pinned.
- District hover/click → ownership info: revenue, owner, pixel count (§6).

## 8. Edit mode: soft edits with commit

- In Edit mode the mouse **draws freely** — changes go to a **client-side
  buffer only** (soft edit):
  - Add/remove pixels locally, no persistence, no tax charged yet.
  - **Commit whole section at once** (decided 2026-12-10) → sends buffered
    changes to the server; cost + tax apply at commit time (§11).
  - **Cancel** → buffer discarded, canvas unchanged.
- Outside edit mode the canvas is read-only (matches principle 3, no vandalism).
- Commit UI shows a **cost preview** before confirming (existing `taxPreview`
  helper + district rates from §11).

## 9. Ink colour properties (economy expansion)

Ideas raised — all should follow **principle 13: properties are data, not code**
(a registry/table of colour behaviours, like encounters):

- **Home colour**: picked at game start from a preselection of **6 primary +
  secondary colours** (decided 2026-12-10); becomes the player's identity colour
  and generates revenue. Colours do **not** need to be exclusive — duplicates are
  fine because tooltips identify who drew what. *(Base mechanic — aligns with
  existing home-base + starter-ink flow.)*
- **Lock-in colour**: once set (e.g. via a white/special ink), a pixel/district
  keeps that colour permanently barring event actions. *(Alternative to preselection;
  both could coexist — preselection sets home colour, special inks lock colours.)*
- **Synergy colours**: e.g. yellow adjacent to a home-colour region speeds up
  resource generation; green generates the owner's favourite colour ink; one
  colour acts as **road** (movement/trade modifier).
- v1 UI only needs the **tooltip hook** so these can be documented as they ship.
  Actual property effects are a phase-2 economy feature, not MVP.

## 10. Central bank panel

- New surface (admin/banker). Proposed capabilities:
  - **Issue ink** — including a **colour picker** so the banker can issue any
    colour, not just palette entries (decided 2026-12-10), plus amounts/schedule.
  - **Create districts** — placed on the hex plane (§3), size, rules: public/private.
  - **Per-district economic rules** — the full §11 rule set, editable per district.
  - **Global parameters** — tax rates, buy price, rent yield defaults, loan interest.
- Aligns with existing admin dashboard (ticket 010) and `admin.ts` — extend it
  rather than build a new system.

## 11. District economics (bank-managed rules)

**Decision 2026-12-10:** placement cost is per pixel, but **every economic
parameter is district-bound and set from the bank panel** (principle 13 — rules
are data, never code). Per-district parameters:

| Parameter | Meaning | Example spread |
|---|---|---|
| `pixel_cost` | cost to place one pixel | home base: cheap · downtown: expensive |
| `reclaim_cost` | cost/tax to take a pixel back | district-set |
| `place_tax_pct` / `reclaim_tax_pct` | tax on top of cost | district-set, global defaults |
| `rent_yield_pct` | income rate earned on deployed ink | **district-bound** — richer districts pay more |
| `volume_discount` | optional discount tiers for large ink use | district rule; off by default |

Global balance direction (agreed): **tokens stay cheap, ink gets expensive** —
tokens are the cost of doing business; ink is the scarce asset. This tightens
concept principle 4: keep combined place+reclaim tax below what deployed rent
pays over a reasonable horizon, *per district*.

The bank panel (§10) is the only place these are edited; the app reads them per
district (tooltips and commit previews show the district's current rates).

## Decisions log (2026-12-10)

| # | Question | Decision |
|---|---|---|
| 1 | Adjacency model | Offset honeycomb (hex) |
| 2 | Jar fill baseline | Deployed / total |
| 3 | Soft-edit granularity | Commit whole section at once; tax rules for bulk commit to be designed (§8) |
| 4 | Pixel tooltip link | Owner's home district on the map + home-base thumbnail |
| 5 | Home colour preselection | 6 primary + secondary; non-exclusive (tooltips disambiguate) |
| 6 | Bulk-commit tax model | Per-pixel cost at commit; rates are district-bound (§11) |
| 7 | Economic rules location | All district economics bank-managed (§11), incl. rent yield + volume discounts |
| 8 | Map data loading | Viewport-driven lazy loading per district + LRU eviction (§3) |
| 9 | Home-base thumbnails | Server-baked PNG snapshots, HTTP-cached (§3) |

## Remaining design work before tickets

- Hex plane coordinate system choice (axial vs offset) — implementation detail.
- Default numeric values for §11 parameters (balance pass; bank panel makes them
  tunable, but seeds need sane defaults).

## Rough shape of work

1. Rename + design tokens (rem margins, 16px/letter-spacing) + header shell.
2. Tooltip component (reusable) + click-to-pin pixel tooltip (thumbnail, home-district
   link) + perimeter outline.
3. Hex plane + **zoom/pan** (§4) + Navigate/District/Edit modes.
4. Soft-edit buffer with whole-section Commit/Cancel in Edit mode (+ tax rules).
5. Drawer (Ink at Work stub, Encounters, Favorites) + jars (deployed/total fill).
6. **Central bank panel** (§10: issue ink w/ colour picker, create districts, tax
   rates) + colour-properties registry (phase 2).