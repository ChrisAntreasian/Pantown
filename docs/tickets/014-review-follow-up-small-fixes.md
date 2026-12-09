---
id: 014
title: Review follow-up — small-fixes batch (a11y, shared error mapper, grants hygiene, dead exports, sbFetch sanitization, comment-artifact cleanup, stale refs)
status: done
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

## Report — 2026-12-09

**status: done** — all seven fixes landed; check/test/catalog/grep gates all clean.

### What was done

1. **m1 a11y:** the canvas tile `<img>` is now wrapped in a real
   `<button type="button" class="tilebutton">` (visual preserved; `:focus-visible`
   outline added; `touch-action` moved to the button). Both svelte-check a11y
   warnings gone — baseline was 0 errors / 2 warnings, now **0 / 0**.
2. **m2 shared error mapper:** new `src/lib/server/errors.ts` with the merged
   `rpcErrorStatus` (409 canvas codes + 403/422/404/400 map). Removed the mapper
   from `src/lib/server/admin.ts` (no re-export — no duplicate left); the pixels
   route's local `errorStatus` deleted; all four consumer routes now import from
   `#lib/server/errors`. New unit tests: `src/lib/server/errors.test.ts` (5 cases).
3. **m3 grants hygiene:** new migration
   `supabase/migrations/20261209140000_revoke_anon_execute.sql` — revokes EXECUTE
   from `anon` on all five functions **and** adds
   `alter default privileges … revoke execute on functions from anon` to close the
   leak at the source (002 only revoked table/sequence defaults; function defaults
   were the reason anon had execute at all). Applied to the running stack and
   recorded in `supabase_migrations.schema_migrations`. **No exceptions needed** —
   nothing genuinely required anon execute. Catalog check now returns zero
   public functions with an anon ACL entry.
4. **m4 dead exports:** deleted `GAME_NAME`/`TAGLINE` and `src/lib/index.test.ts`
   (the whole file tested only those constants). `src/lib/index.ts` remains as the
   `#lib` barrel entry. Chose deletion over wiring: every page already sets its own
   hardcoded `<title>`, so wiring GAME_NAME into the layout would have meant also
   editing 3+ page titles (scope creep).
5. **n1 sbFetch sanitization:** upstream body is now `console.error`-logged
   server-side; the thrown Error is `Supabase request failed (<status>)` only.
6. **M2 comment cleanup:** all 51 flagged hits classified against the block-comment
   criteria: header essays → rewritten to ≤3-line summaries (ticket/task narration
   and stale "until ticket 006" identity notes stripped); pure narration (test-file
   header lines, landing-page in-body notes) → deleted; section banners and short
   JSDoc kept minus the `(ticket 0NN)` tags; `describe()` names in three test files
   trimmed. The supabase.ts "WHY NOT @supabase/supabase-js" note compressed to one
   clause in the 3-line header. No test depended on any comment text (full suite
   passed with no restorations).
7. **M3 docs half:** `profiles/+server.ts` header now points at ticket 013;
   AGENTS.md's out-of-scope line rewritten to current state (session auth 013 +
   component extraction 015 are the open items; 002–010 built).

### Gates run (observed numbers)

- `npm run check` → **0 errors, 0 warnings** (baseline: 2 warnings).
- `npm test` → **6 test files, 61 tests passed** (was 58 before the 3 new mapper tests; index.test.ts's 1 test removed).
- Catalog: `pg_proc` query for `anon=` ACL in schema public → **empty**.
- Verification re-run as superuser: **002 ALL CHECKS PASSED** (ledger triggers still fire — trigger execution doesn't consult EXECUTE grants), **007 ALL CHECKS PASSED**, **008 ALL CHECKS PASSED**.
- PostgREST smoke: `rpc/get_active_encounters` via service key → **200**; via anon key → **401**.
- `grep -rn "(ticket 0" src/` → **empty** (also checked `static/`).

### Divergences / unexpected items

- **Verification scripts needed updating** (beyond the ticket's literal steps): 007's
  check 8 asserted anon *could* execute `get_claims_state`, and 008's check 8 ran
  `check_encounter`/`get_active_encounters` as anon expecting success. Both scripts
  were flipped to assert the new intended state (anon denied everywhere; 007 also
  now asserts authenticated *can* execute get_claims_state). Without this, the
  ticket's own "re-run 007/008" instruction would have failed against the new grants.
- **Extra scope in the migration:** the `alter default privileges` line. Without it
  the five revokes hold but any future `create function` re-grants anon execute by
  default — the ticket's stated goal ("zero anon-executable functions") wouldn't
  survive the next migration.
- The tile button's click rect is now the button box (4px narrower than the old
  img border-box at the edges); `cellFromPoint` clamps, so no functional change,
  noted for the 015 extraction.
- `authenticated` still holds EXECUTE on `check_encounter` / `get_active_encounters` /
  `get_claims_state` — left intact deliberately (ticket scope was anon; ticket 013's
  user-token RPC calls may still use them). `block_ledger_mutation` / `set_updated_at`
  also keep authenticated execute — flagged for the grants-model philosophy ticket
  if one ever opens (explicitly out of scope here).
- Per the ticket's constraint, `docs/handoffs/PROGRESS.md` was **not** touched
  (the worker skill's progress-log step is overridden by the ticket).

### Commits

- Single commit on `main`: see `git log` (fix(014): review follow-up small-fixes batch).