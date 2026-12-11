---
id: 017
title: Reusable tooltip component — hover + click-to-pin, used for colours, pixels, districts
status: done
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
- Integration branch: `main`. Remote exists (`origin` = github.com/ChrisAntreasian/Pantown) — push the branch and open a PR against `main`.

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
## Report — 2026-12-11

status: done — reusable `Tooltip.svelte` (hover + click-to-pin) plus pure
`#lib/tooltip` helpers (`choosePlacement`, `formatColorTooltip`, palette
colour-name map) with unit tests; import-ready for tickets 018/020.

- Component: `src/routes/_components/Tooltip.svelte` (runes mode, documented
  props: `children` trigger / `content` bubble snippets, `placement`
  `top|bottom|left|right|auto`, `mode` `hover`|`click`, bindable `open`,
  `onpinned` callback for parent highlight reactions). Pinned bubbles close on
  outside pointerdown and Escape; trigger is keyboard-operable (Enter/Space),
  bubble is `role="tooltip"` linked via `aria-describedby`.
- Helpers: `src/lib/tooltip.ts` — `formatColorTooltip` renders `#rrggbb — name`
  for the 12 palette colours (bare hex otherwise) with a documented
  `properties` slot for §9 colour-property text; `choosePlacement` resolves
  `auto` placement from viewport space.
- Tests: `src/lib/tooltip.test.ts` (10 tests, incl. name map ≡ `PALETTE`).
- Gates: `npm run check` → 0 errors, 0 warnings; `npm test` → 9 files, 105/105
  passed (was 95 before this ticket).

Unexpected items:
- Ticket 016 has NOT landed on `main` (branch `ticket/016-pantown-header` is
  unmerged, local-only per its report), so no global tokens exist here —
  tooltip uses prefixed local styles that won't collide. If 016 merges later,
  tokens can be adopted in a cleanup pass.
- Design §7 says pixel tooltips are click-only; the `mode="click"` prop covers
  that for ticket 018 while the default `hover` mode serves jars/districts.
- No demo usage wired (per ticket); 018 can import the component from
  `src/routes/_components/` or the helpers from `#lib/tooltip`.

Commits: `e967c5c` (code), docs commit follows (ticket report + progress log).
