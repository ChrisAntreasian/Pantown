---
id: 019
title: Edit mode — soft-edit buffer with whole-section Commit/Cancel and cost preview
status: open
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