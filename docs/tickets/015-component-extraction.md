---
id: 015
title: Component extraction — split the three oversized page components (admin 986, canvas 960, landing 716 lines)
status: done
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

---

## Report — 2026-12-09

**status: done** — all three pages extracted to thin shells; `npm run check` 0 errors / 0 warnings, `npm test` 95/95, dev-server smoke (sign in → signup → paint → admin) passed.

### Line counts (measured after)

| Page | Before (measured at HEAD `702e03a`) | After | Target |
|---|---|---|---|
| `src/routes/canvas/[id]/+page.svelte` | 929 | **322** | ≲ 350 ✅ |
| `src/routes/admin/+page.svelte` | 977 | **121** | ≲ 350 ✅ |
| `src/routes/+page.svelte` | 770 | **160** | ≲ 350 ✅ |

Divergence from the ticket's context: the review's counts (986/960/716) predate tickets
013/014, which shifted the files; measured counts above are authoritative. "Done" is
unchanged.

### Component location + mapping

All components are **route-private** under `src/routes/<page>/_components/` — the `#lib/*`
import alias only maps flat `src/lib/*.ts` files, and nothing is shared across pages, so
`src/lib/components/` would have needed alias changes for no benefit.

**Canvas page** (929 → 322):

| Old range (pre-extraction) | Content | New home |
|---|---|---|
| 17, 41–46, 96–105, 130–171 | `POLL_MS`, canvas/etag/tileKey state, `refresh`, `poll`, `loadClaims` | `_components/districtFeed.svelte.ts` (`DistrictFeed` class, route-local rune module — the ticket's "poll loop into a route-local hook" option) |
| 63–64, 173–244, 449–529 | bid/claim state, `claimDistrict`, `bid`, claims markup | `_components/ClaimsPanel.svelte` |
| 251–262, 309–385, 541–570 | `place`, `reclaim`, pending-state derivations, actionbar markup | `_components/CellActions.svelte` |
| 246–283, 411–448 | `loadOnboarding` stays; objectives markup + first-objective selection | `_components/HomeBar.svelte` |
| 571–581, palette CSS | palette grid | `_components/Palette.svelte` |
| 530–540, tilewrap CSS | tile image + click target | `_components/TileView.svelte` |
| rest | session (`/api/me`), onboarding fetch/check, banner, pending selection, statusbar, header | page shell |

**Admin page** (977 → 121):

| Old range | Content | New home |
|---|---|---|
| 28–66, 285–332 + param CSS | parameters state/load/save + table | `_components/ParameterTable.svelte` |
| 69–98, 333–387 + ledger CSS | ledger filters/load + rows + gated profile list | `_components/LedgerExplorer.svelte` |
| 100–107, 388–411 + audit CSS | audit load + timeline | `_components/AuditTimeline.svelte` |
| 110–268, 412–end + form CSS | encounters list, `scheduleCommission`, `scheduleBoss`, district name resolution | `_components/EncounterScheduler.svelte` (renders its own three `.panel` sections) |
| rest | tab nav + page chrome | page shell |

**Landing page** (770 → 160):

| Old range | Content | New home |
|---|---|---|
| 30–38, 76–128, 185–248 + signup CSS | sign-in/signup/sign-out flows + join panel (013 surface) | `_components/AuthPanel.svelte` |
| 141–183, 250–312 + enc CSS | encounters feed + check flow | `_components/EncounterFeed.svelte` |
| 296–306, 682–724 | boss banner | `_components/BossBanner.svelte` |
| 39–44, 129–140, 313–354 + stats CSS | income dashboard | `_components/IncomePanel.svelte` |
| 18–25, 61–72, 355–379 + list CSS | district rows + fetch | `_components/DistrictList.svelte` |
| rest | `/api/me` session ownership, admin footer, layout | page shell |

**Pure logic → tested lib:** the page-level claim selectors extracted as pure functions in
`src/lib/claims.ts` with unit tests in `claims.test.ts`: `activeAuction`, `activePending`,
`ownerLabel` (+3 tests; suite went 92 → 95).

### Gates run

- `npm run check` — **0 errors, 0 warnings**.
- `npm test` — **95/95 passed** (8 files), incl. the 3 new selector tests.
- Dev-server smoke (per `docs/design/playtest-runbook.md` §1.5, scripted headlessly against
  the local stack): landing 200 with all panels SSR'd; canvas page 200; magic-link sign-in
  for `smoke-015@example.test` via Mailpit (port 55424) → `/auth/confirm` → session cookie;
  `/api/signup` → home district assigned; **painted a pixel** (`POST /api/districts/…/pixels`
  → `ink_spent: 1`, balance 1999); promoted profile to admin, `/admin` 200 rendering
  "Banker controls"; admin parameters/ledger/audit/encounters + public encounters/income
  endpoints all 200. Smoke account left in the local dev DB (local only).

### Notes / follow-ups (no action taken)

- **SSR fetch discipline:** the first extraction pass called relative-URL `fetch` at script
top level in the new components; SvelteKit rejects that during SSR
(`ssr_fetch_relative_url`, caught by smoke). Fixed by moving all component fetches into
`onMount` — same client-side timing as before. Worth remembering for ticket 011.
- Minor intentional deltas, all behavior-neutral: admin `/api/admin/profiles` and
  `/api/districts` now fetch when the ledger/encounters tab opens instead of once at page
  load (fewer requests, same data when needed); the landing sign-out button uses its own
  `signout` class (identical styles, previously borrowed `.enc-check`); `IncomePanel`
  loads via `$effect` on profile presence instead of a `loadMe` callback.
- The ticket named an "IncomePanel" for the canvas page; the canvas page has no income
dashboard (its wallet line is a 12-line statusbar kept in the shell). The income dashboard
exists on the landing page and was extracted there.
- Test residue: local Supabase DB now contains profile "Smoke015" (admin) from the smoke
  run; harmless locally, wipe with the usual `supabase db reset` if desired.

### Commits

See `git log` — single commit on `main` (no remote; per dispatch brief).
