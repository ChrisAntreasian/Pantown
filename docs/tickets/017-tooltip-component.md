---
id: 017
title: Reusable tooltip component — hover + click-to-pin, used for colours, pixels, districts
status: open
created: 2026-12-10
depends-on: []
user-gated: false
---

# Reusable tooltip component

## Brief
One consistent tooltip pattern for the whole app, per
`docs/design/ui-and-map-direction.md` §7 (authoritative). It must support hover
and click-to-pin modes, be positionable (above/below/fixed), and be built as a
reusable component other tickets (018 plane, 020 drawer) consume.

## Context (measured)
- No tooltip primitive exists today (`rg -i tooltip src` → nothing).
- Canvas page: `src/routes/canvas/[id]/` (district view); palette in
  `src/lib/canvas.ts` (`PALETTE`, 12 hex colours with name comments).
- Components live in `src/routes/_components/` (Svelte 5 runes; see
  `AuthPanel.svelte` for conventions).
- Ticket 016 introduces global tokens (`src/app.css`) — if 016 has landed, use
  its tokens; if not, define tooltip-local styles that won't conflict.
- Integration branch: `main`. **No git remote** — commit locally, no push/PR.

## Task
1. Create `src/routes/_components/Tooltip.svelte` (or `src/lib` if shared
   across routes): props for content (snippet/children), placement
   (`top|bottom|left|right|auto`), and mode (`hover` default, `pinned` on
   click until click-outside / Esc).
2. Pinned mode: emits events or exposes state so parents can react (e.g.
   highlight callbacks); closes on outside click and Escape; accessible
   (role=tooltip/status, keyboard-dismissable).
3. Colour tooltip content helper: given a hex, show `#rrggbb` (and a name when
   one is known from the palette); leave a documented slot for future
   colour-property text (§9 of the design doc).
4. Add a small unit test for any pure positioning/format helper
   (`src/**/*.test.ts` picked up by vitest).
5. Demo usage is NOT required, but the component must be import-ready for
   ticket 018's pixel/district tooltips.

## Acceptance criteria
- `npm run check` → 0 errors; `npm test` → all pass including new helper test.
- Component file exists, runes-mode, documented props; hover shows, click pins,
  outside-click and Escape dismiss pinned.

## Constraints
- No server changes. No new dependencies.
- Do not wire tooltips into the canvas page yet (ticket 018 owns that surface).

## Out of scope
- Pixel-owner thumbnails and perimeter outlines (ticket 018 — needs the plane).
- District ownership tooltips content (ticket 018 supplies the data).