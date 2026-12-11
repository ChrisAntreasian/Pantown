---
id: 019
title: Edit mode — soft-edit buffer with whole-section Commit/Cancel and cost preview
status: done
created: 2026-12-10
depends-on: [018]
user-gated: false
---

# Edit mode with soft edits

## Brief
In District mode, players who own the district (or it is public) can enter
**Edit mode** and draw freely: changes live in a client-side buffer only
(soft edit), and **Commit** persists the whole buffered section at once through
the existing server-authoritative path, with a cost preview before confirming.
**Cancel** discards. Spec: `docs/design/ui-and-map-direction.md` §8.

## Context (measured)
- Ticket 018 delivers the plane, District mode, and the mode scaffold this
  ticket extends (depends-on: 018).
- Existing per-pixel commit RPCs and `compute_tax` live in the DB
  (`supabase/migrations/`, `src/routes/api/`); `taxPreview` helper in
  `src/lib/canvas.ts:26` mirrors public.compute_tax (integer floor math).
- District-bound economics (per-district pixel cost/rent) are ticket 021;
  until then, use the existing global rates for the preview.
- Integration branch: `main`. Remote exists (`origin` = github.com/ChrisAntreasian/Pantown) — push the branch and open a PR against `main`.

## Task
1. Add **Edit mode** to the mode machine: available only when the district is
   public or owned by the signed-in user; mouse draws add/remove pixels into a
   local buffer (Map/Set keyed by pixel, tracking author intent).
2. Buffer renders distinctly (e.g. pulsing outline) vs committed pixels; nothing
   touches the server until Commit.
3. **Cost preview**: before Commit, show total cost + tax for the buffered
   changes (sum of per-pixel cost/tax via the existing preview helper, integer
   math only) and require explicit confirmation.
4. **Commit**: send buffered changes through the existing server RPC path
   (per-pixel or batched RPC as the schema allows — server re-validates
   everything; no client-trusted amounts). On success, reconcile buffer with
   server truth (server wins on disagreement). On failure, show the error and
   keep the buffer recoverable.
5. **Cancel**: clear the buffer, confirm no server writes happened.
6. Reclaim (erase own pixels) follows the same soft-edit → commit flow.

## Acceptance criteria
- `npm run check` → 0 errors; `npm test` → all pass; buffer/cost-math helpers
  unit-tested (integer math only).
- `npm run dev`: in an editable district, drawing changes nothing server-side;
  Commit shows cost preview, persists on confirm, pixels appear after reload;
  Cancel leaves the canvas untouched.
- Editing another player's private district is impossible from the UI, and the
  server rejects any such attempt (test the RPC path exists/behaves).

## Constraints
- Server-authoritative mutation; integer money (AGENTS.md locked rules).
- Do not invent new tax rules — bulk commit uses per-pixel cost at commit time
  (decision #6 in the design doc); district-rate variation comes via ticket 021.
- No WebSockets; commit is a normal request/response flow.

## Out of scope
- Per-stroke commit / partial commits (decided: whole section).
- District-rate economics (ticket 021).
- Realtime co-editing broadcast (ticket 011, post-MVP).
## Report — 2026-12-12

status: done — Edit mode with a client-side soft-edit buffer, whole-section
Commit (cost preview + explicit confirm) and Cancel, per design §3/§8.

### What landed

- **`src/lib/editBuffer.ts`** (new, pure): `applyEdit` (per-cell intent
  resolution — place/reclaim, idempotent repaint/erase, local refusal of
  others' pixels / empty erases / out-of-bounds), `previewEditCosts`
  (integer per-pixel cost + tax sums via `taxPreview`; reclaim previews use
  each pixel's recorded `ink_cost` + district `reclaim_fee`), `reconcileOps`
  (server-wins after commit), `commitEditBuffer` (sequential per-pixel writes
  through `/api/districts/[id]/pixels`, stops at first failure, injectable
  fetch for tests).
- **`HexPlane.svelte`**: third mode `edit`, entered from the district popup
  only when signed in and the district is unowned (public) or owned by the
  user (`canEdit`). Tap/drag paints into the buffer (single-pointer drag
  paints in edit mode instead of panning; pinch still zooms). Pulsing
  overlays + silhouette outline mark buffered cells. Edit sheet shows live
  integer cost preview → **Commit…** opens a confirm step with totals →
  sequential RPCs → refetch state, reconcile buffer against server truth,
  exit on full success; on failure the error is shown and the buffer stays
  recoverable. **Cancel/Esc/back** discard with no server writes. Erase uses
  the same soft-edit → commit flow.
- **`src/lib/editBuffer.test.ts`** (new): 21 tests — intent rules, per-pixel
  floor tax math (bulk never rounds), recorded-cost refunds, reconcile,
  commit happy path/stop-on-failure/network error.

### Gates

- `npm run check` → 0 errors, 0 warnings.
- `npm test` → 189/189 pass (168 pre-existing + 21 new).
- Dev smoke (`npm run dev`, port 3001 — 3000 held by sibling): page 200,
  `/api/plane`, `/api/me`, `/api/districts/[id]/state` all OK with the new
  component compiled; dev server killed afterwards.
- Live RPC behaviour (service-role, local stack): place on empty cell →
  success (2 ink, 0 tax at plaza rates); reclaim another player's pixel →
  `not_your_pixel`; place over another's pixel → `cell_occupied` with refund;
  out-of-bounds → refused. Test pixels reclaimed; plaza left empty.

### Divergences / notes for the manager

- Ticket context said district-bound economics are ticket 021 "until then use
  global rates" — 021 already merged (PR #2), and `/api/districts/[id]/state`
  returns district-RESOLVED rates, so the preview uses those. No new rates
  invented; bulk commit is per-pixel cost at commit (decision #6).
- "Public" has no dedicated column; interpreted as **unowned**
  (`owner_profile_id IS NULL`, e.g. MVP Plaza). Owned districts (home bases,
  claimed) count as private. If a zone-level public/private flag is ever
  added, `canEdit` is the single place to widen.
- Edit mode additionally requires a signed-in session (commit RPCs are
  auth-bound; signed-out drawing could never commit).
- The commit is sequential per-pixel RPCs (schema has no batch RPC); the
  failure path reconciles against server truth so a partially-committed
  section stays recoverable. A batched commit RPC would be a future
  optimisation ticket, not required by the spec.
- Browser-level click-through of the full draw→confirm→reload loop wasn't
  possible headless here; the buffer/cost/commit logic is unit-tested and
  the RPC path was verified live against the shared stack.

### Commits

- `6d5716d` feat(019): Edit mode — soft-edit buffer, whole-section commit
  with cost preview. PR: https://github.com/ChrisAntreasian/Pantown/pull/7
