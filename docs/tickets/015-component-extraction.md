---
id: 015
title: Component extraction — split the three oversized page components (admin 986, canvas 960, landing 716 lines)
status: open
created: 2026-12-09
depends-on: [013]
user-gated: false
---

# Component extraction (F3)

## Brief
Review finding m5 (`docs/reviews/2026-12-09-main-mvp.md`): three page components carry
UI + logic inline — `src/routes/admin/+page.svelte` (986 lines),
`src/routes/canvas/[id]/+page.svelte` (960), `src/routes/+page.svelte` (716). After
ticket 013 (auth) has settled the page shapes, extract sub-components so pages become
thin shells — mirroring the discipline the API routes already follow. Pure logic stays in
the tested `src/lib/*.ts` modules. **No behavior changes.**

## Task
1. **Canvas page first** (011 live-editing will land heavy changes here): extract
   `Palette`, `TileView`, `IncomePanel` (and, if cleanly separable, the poll loop into a
   tested module or route-local hook). Target: page shell ≲ 300 lines.
2. **Admin page:** extract `ParameterTable`, `LedgerExplorer`, `AuditTimeline`,
   `EncounterScheduler`.
3. **Landing page:** extract `SignupForm` (or the 013 sign-in surface), `DistrictList`,
   `BossBanner`, income dashboard if present.
4. Component location: `src/routes/<page>/_components/` (route-private) or
   `src/lib/components/` (shared) — your call per component; document the mapping.
   Move the associated mobile-first styles with each component.
5. Unit-test any extracted pure logic. Keep Svelte 5 runes conventions; `npm run check`
   and `npm test` green.

## Acceptance criteria
- All three pages ≲ 350 lines (document any justified exception).
- No behavior regressions: existing tests pass; smoke the dev server (sign in, paint a
  pixel, open admin) and note it in the report; `npm run check` 0 errors / 0 warnings.
- Report includes an old-line-range → new-component mapping table.
- Frontmatter `status: done`.

## Constraints
- No new dependencies. Do not change RPCs or API routes (013's territory). Do not touch
  design docs. Commit directly to `main`.

## Out of scope
- Any new feature; CSS framework migration; state-management library.