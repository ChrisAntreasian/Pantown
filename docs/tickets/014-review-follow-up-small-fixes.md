---
id: 014
title: Review follow-up — small-fixes batch (a11y, shared error mapper, grants hygiene, dead exports, sbFetch sanitization, comment-artifact cleanup, stale refs)
status: open
created: 2026-12-09
depends-on: []
user-gated: false
---

# Review follow-up: small-fixes batch (F2)

## Brief
All findings below are measured in `docs/reviews/2026-12-09-main-mvp.md` (F2 section).
They are small, independent of each other, and independent of the auth work — this ticket
runs first in the fix chain. No behavior changes beyond what is listed.

## Task
1. **m1 a11y:** `src/routes/canvas/[id]/+page.svelte` around line 563 — the clickable
   `<img>` (color palette / tile affordance) must become a real `<button type="button">`
   (keep the visual; add focus styles). Goal: `npm run check` at **0 errors, 0 warnings**.
2. **m2 one shared error mapper:** create `src/lib/server/errors.ts` exporting a single
   `rpcErrorStatus(error)`. Merge the pixels route's local codes
   (`cell_occupied`, `not_your_pixel`, `pixel_not_found` → 409) with the existing
   `rpcErrorStatus` in `src/lib/server/admin.ts` (403/422/404/400 map). Move/alias so no
   duplicate mapper remains; update every route shell to import the shared one. Add unit
   tests for the merged map.
3. **m3 grants hygiene (measured current state):** `anon` can currently EXECUTE
   `block_ledger_mutation`, `set_updated_at`, `check_encounter`, `get_active_encounters`,
   `get_claims_state`. The app's browser client never calls PostgREST directly (all calls
   are server-side route shells), so the target end state is **zero anon-executable
   functions** in `public`. New migration: revoke EXECUTE from `anon` on all five; re-run
   the relevant verification SQL (002/007/008) as superuser to confirm triggers still fire
   and RPC paths still work through `authenticated`/service-role. If any function genuinely
   needs anon execute, document the exception in the report instead of forcing it.
4. **m4 dead exports:** `GAME_NAME`/`TAGLINE` in `src/lib/index.ts` are used nowhere.
   Delete them and trim `src/lib/index.test.ts` accordingly (or, if wiring `GAME_NAME`
   into `+layout.svelte`'s title is genuinely one line, do that instead — your call,
   document it).
5. **n1 sanitize upstream errors:** in `src/lib/server/supabase.ts`, `sbFetch` currently
   throws with the full Supabase response body in the message. Log the raw body
   server-side (`console.error` is acceptable in server route code for this), throw a
   sanitized `Error` (`Supabase request failed (<status>)`), so the canvas page's
   `loadError` path can never surface internals.
6. **M2 comment-artifact cleanup:** `scratch/review/artifacts.txt` lists 51 flagged hits
   (regenerate with
   `node C:/Users/chris/.agents/skills/code-review/extract-comment-artifacts.mjs --base=ff99007`
   if missing). Classify each per the code-review skill's block-comment criteria:
   **delete** pure narration ("(ticket 0NN)" headers, task references, rationale essays);
   **rewrite** terse (≤3 lines) when the comment carries a genuine invariant — e.g.
   `supabase.ts`'s "WHY NOT @supabase/supabase-js" note should be compressed to ≤3 lines
   or moved to AGENTS.md; **keep** short JSDoc on exported types. Targeted edits only —
   never a regex strip. Run the test suite after; restore anything a failing test names.
   Success check: `grep -rn "(ticket 0" src/` returns nothing.
7. **M3 docs half:** `src/routes/api/profiles/+server.ts` header says "Real auth replaces
   this picker in ticket 006" — 006 is done and did not implement auth; reword to point at
   ticket 013. `AGENTS.md`'s "Out of scope until their tickets say otherwise: … auth flows
   (ticket 002+)" line is a stale scaffold leftover — update it to reflect current state.

## Acceptance criteria
- `npm run check` → 0 errors, **0 warnings**; `npm test` → all passing (including new
  mapper tests).
- Catalog check: no `public` function executable by `anon`; verification SQL for the
  touched areas still clean.
- `grep -rn "(ticket 0" src/` → empty.
- Report section written on this ticket; frontmatter `status: done`.

## Constraints
- No new dependencies. No behavior changes beyond the listed fixes. Do not touch auth or
  identity handling (ticket 013). Do not edit `docs/handoffs/PROGRESS.md`.
- Commit directly to `main` (no remote exists).

## Out of scope
- Session auth (013), component extraction (015), the broader grants-model philosophy
  beyond the measured anon-executable list.