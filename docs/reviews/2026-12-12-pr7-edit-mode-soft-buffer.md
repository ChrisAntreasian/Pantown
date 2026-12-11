# CR — PR #7 · ticket 019: edit mode with soft-edit buffer

**Date:** 2026-12-12 · **Branch:** `ticket/019-edit-mode-soft-buffer` (commit `6d5716d`) vs `main`
**Method:** three read-only perspective children (security / design / consistency) over the diff;
findings synthesized by the manager. Diff: `src/lib/editBuffer.ts` (+257), `src/lib/editBuffer.test.ts`
(+260), `src/routes/_components/HexPlane.svelte` (+546) — 1,053 lines, client-only.

## What the diff does

Adds a third map mode (Edit) to the hex plane: players signed into a public (unowned) or own
district draw into a client-side buffer (new pure lib `editBuffer.ts`: intent resolution, integer
per-pixel cost/tax preview via `taxPreview`, server-wins reconcile, sequential commit executor over
the existing `/api/districts/[id]/pixels` routes). Pulsing buffer rendering, cost preview + explicit
confirm before Commit, Cancel/Esc discard, reclaim through the same flow. 21 new unit tests.

## Gates (re-verified by manager in the worktree)

- `npm run check` → 0 errors, 0 warnings ✅
- `npm test` → 189/189 pass (15 files) ✅

## Comment-artifact pre-pass

`--strict` flagged 4 artifact candidates + 6 verbose blocks (>3-line blocks) in the added comments.
Cleanup folded into the fix pass (per project pattern from PRs #5/#6).

## Findings

### Blocker
None. Server authority, integer math, runes usage, strict TS, no-WebSockets, and §8 spec items all
check out.

### Major

1. **Commit reconcile on re-fetch failure double-charges / wedges the buffer** —
   `HexPlane.svelte` `commitBuffer`: if the post-commit `/state` re-fetch fails or is `!ok`,
   reconciliation is skipped and the full pending buffer is kept; a retry re-sends succeeded
   ops (repaints charge ink again) and reclaimed ops halt the run at `pixel_not_found`.
   → On any re-fetch failure, still drop `outcome.succeeded` ops (or retry the fetch), and surface
   a notice.
2. **`commitBuffer` has no `catch`** — a network throw on the re-fetch escapes `void commitBuffer()`
   unhandled; UI freezes with zero feedback. → Wrap in catch, set `editNotice`.
3. **`enterEdit` failure is never shown** — `editNotice` renders only inside the edit sheet, which
   requires `mode === 'edit'`; an enterEdit failure (e.g. state fetch fails) leaves the Edit button
   appearing dead. → Render the notice in the district popup too (or reset + surface elsewhere).
4. **Cost preview ignores volume discount** — `previewEditCosts` charges flat `pixel_ink_cost`, but
   `place_pixel` (021 migration) applies the district `volume_discount` tier and taxes the
   DISCOUNTED cost. A confirm-before-spend screen must not misquote. → Use the district-econ
   discount helpers / pass tiers through the state route.
5. **Unbounded sequential per-pixel commits** — no cap on buffer size; district size is unbounded,
   so a big section = thousands of serial round trips with the UI locked in "Committing…".
   → Cap ops per commit or chunk with progress.

### Minor

6. Reclaim preview silently falls back to `rates.pixel_ink_cost` when the cell is absent from the
   stale snapshot — fabricates a figure. → Skip/flag instead of inventing.
7. Third independent `fetch('/api/me')` in the app with a catch that conflates 401/offline;
   `+page.svelte` already owns `me`. → Pass identity in as a prop.
8. "Fetch state → set rates/committed → refresh pixels" block duplicated verbatim in `enterEdit`
   and `commitBuffer`. → Extract `loadDistrictState(districtId)`.
9. `cellFromWorldPoint` setup dance copied 3×. → Extract `cellUnderPointer`.
10. `painting` stays true through a two-finger pinch; lifting one finger resumes painting and can
    draw an unintended stroke. → Clear `painting`/`lastPaintKey` when a second pointer joins.
11. In Edit mode single-pointer drag paints with no alternative pan — users can get stuck unable to
    reposition. → Keep a pan path (e.g. two-finger drag pans).
12. Escape/"back" silently discard an uncommitted buffer once `ops.size > 0` — one stray keypress
    loses all drawing. → Confirm/discard warning when the buffer is non-empty.
13. `previewEditCosts` (via `taxPreview`) throws on non-integer rates inside a `$derived` —
    malformed server params would crash the plane component. → Validate rates on set or guard.
14. AC "server rejects editing another player's private district (test the RPC path)" has no
    automated test — only pure helpers are tested. → Route-level test (mocked userRpc) or canEdit
    predicate test. Also missing: `rpc_failed` invalid-response path, reclaim fallback case,
    negative-coordinate out-of-bounds.

### Nit

15. Edit swatches (~28px) below 44px mobile touch-target guidance. → Bump hit area.
16. `districtId` interpolated into fetch URLs without `encodeURIComponent`/UUID validation.
17. `.edit-sheet` lacks a desktop width variant (sibling popup has one).
18. `src/lib/editBuffer.ts` missing trailing newline.
19. Comment artifacts / verbose blocks from the pre-pass (cleanup in fix pass).

## Verdict

**Changes requested** — no blockers, but 5 majors (commit-path correctness ×3, preview accuracy,
commit bounding) must land before merge. Fix pass dispatched; findings 1–19 all in scope
(user rule: minors fixed too).
---

## Verification round (2026-12-12, post fix pass `e7fa99a`)

Independent re-review: 18/19 findings verified FIXED; finding 5 (commit bounding) PARTIAL
(progress only, no cap). New minors: outer-catch drop missing, silent preview catch, test-file
newline, swatch hit-area overlap. **Final round `424206c`** fixed all of it:
`MAX_OPS_PER_COMMIT = 500` (refuse up front, `too_many_ops` notice, buffer intact; tests for
over-cap and at-cap), outer catch drops landed ops, preview catch console.warns, `editBuffer.test.ts`
CRLF + trailing newline, tool-row gap widened to 1rem (hit areas touch, no overlap; 44px kept).
Gates re-verified by manager: check 0 errors, **200/200 tests**. **Verdict: ready to merge.**
