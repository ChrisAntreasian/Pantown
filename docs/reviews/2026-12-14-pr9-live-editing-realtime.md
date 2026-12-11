# CR — PR #9 · ticket 011: live editing (realtime pixel broadcast)

**Date:** 2026-12-14 · **Branch:** `ticket/011-live-editing-realtime` (commit `6acaea7`) vs `main`
**Method:** three read-only perspective children (security / design / consistency) over the diff;
findings synthesized by the manager. Diff: 11 files, ~1,240 lines — migration
`20261214120000_realtime_pixels.sql`, `src/lib/live.ts`, `src/lib/districtLive.ts` (+20 tests),
`HexPlane.svelte`, canvas page + `districtFeed.svelte.ts`, `src/env.ts`, `.env.example`,
`test/live-verification.mjs`.

## What the diff does

District-scoped Supabase Realtime broadcast over `public.pixels` (REPLICA IDENTITY FULL +
idempotent publication membership). Clients re-fetch server truth on events (payloads never
trusted); RPCs stay authoritative. New pure `live.ts` (district filter, status model, server-wins
soft-buffer prune built on ticket 019's edit buffer) + `districtLive.ts` manager (channel mgmt,
120ms burst coalescing, presence count, 8s watchdog → polling fallback). Live/painters badges,
unconditional 15s safety-net re-fetch. Two-client wire verification script: ~400ms latency,
atomic same-cell race with refund, 32-commit monotone load, realtime-down fallback.

## Gates (re-verified by manager in the worktree)

- `npm run check` → 0 errors, 0 warnings ✅
- `npm test` → 249/249 pass (21 files) ✅
- `npx supabase db reset` → clean ✅ (migration applied; publication + relreplident verified by worker)

## Comment-artifact pre-pass

`--strict` flagged 15 artifact candidates + 9 verbose blocks. Cleanup folded into the fix pass.

## Findings

### Blocker
None. Security review clean: only the public anon key reaches the client; `pixels` is
public-read so the broadcast carries nothing beyond existing RLS exposure; filter injection can't
widen scope; no XSS; verification script uses anon key only.

### Major

1. **Docs contradiction** (design + consistency) — `AGENTS.md` locked rules and
   `architecture.md` §E2 still say "no WebSockets in MVP / no live editing exists"; this branch
   ships the §B-anticipated realtime transport without updating the §3 decisions log. The next
   worker reads a contradiction. → Decisions-log entry + §E2 correction + AGENTS.md bullet.
   **User gate: design-doc changes need Chris's approval — the proposed wording is in the fix
   branch; veto before merge if wrong.**
2. **Heavy un-ETagged safety-net poll** — the 15s re-fetch pulls the full pixel-row set per open
   district even when live (and on every burst); a 4096-row-scale JSON payload on mobile.
   → Back the safety net off (e.g. 60s) while status is `live`; keep 15s in polling fallback.

### Minor

3. Misleading comment: "4s interval … when not SUBSCRIBED" but code is unconditional 15s.
4. Live reload can clobber `editNotice` (prune toast over "commit failed") and prunes `ops`
   while a commit is in flight — skip pruning/notice assignment while `committing`.
5. `reloadDistrictPixels` near-verbatim copy of `ensureDistrictPixels` — merge with a `force`
   param.
6. `changeBelongsToDistrict` exported + tested but zero production callers — wire into the
   payload handler or drop.
7. `districtId` (from URL param) interpolated into realtime filter/channel without UUID
   validation — validate, bail to `off` if invalid.
8. Fresh `SupabaseClient` (and socket) per `DistrictLive` instance — hoist to a module-level
   lazy singleton; keep channels per-district.
9. `replica identity full` WAL cost on the hottest write table — **keep** (required so UPDATE
   events carry non-key column changes), but document the justification + cost in the migration
   comment (security's drop-suggestion would break UPDATE detection).
10. Presence count includes your own tabs ("1 painting here" for a solo user) — exclude own
    presence or show only when ≥2.
11. `reloadDistrictPixels` drops a burst arriving mid-`inFlight` with no dirty-flag follow-up —
    re-fetch once when the in-flight fetch settles.
12. Verification script: hard-coded `RT_CONTAINER` default likely mismatches the real container
    name (derive from `docker ps`/`supabase status`); four permanent auth users accumulate per
    run (reuse or clean up); hardcoded password (randomize).
13. `PUBLIC_SUPABASE_*` duplicates server env values — drift risk; add a dev guard/test or
    derivation.
14. Verification script hand-rolls `.env` parsing and has no npm script — add `test:live` and a
    note on why kit-env isn't reused.
15. Acceptance says "two browsers"; the script exercises supabase-js over the wire, not the UI
    path, and phase 4 checks the script's watcher, not `DistrictLive`'s transition (unit-covered
    only) — approximate; browser-side smoke is a follow-up. (Recorded here; report wording.)
16. Badge markup copy-pasted 3× with 3 style variants — share within HexPlane now; extract a
    `<LiveChip>` under ticket 015.

### Nit

17. `postgres_changes` callback lacks the `stopped` guard the other callbacks have.
18. `stop()` swallows unsubscribe errors in a bare catch — `console.warn`.
19. Missing trailing newlines on all new files (CRLF convention).
20. Test gaps: CHANNEL_ERROR → late SUBSCRIBED recovery; `stop()` → `start()` restart.
21. "polling — realtime offline" copy while phoenix is still retrying → "reconnecting…".
22. Comment artifacts / verbose blocks from the pre-pass (cleanup in fix pass).

## Verdict

**Changes requested** — no blockers; major 1 needs the user's design-doc nod, major 2 is a real
mobile-load fix. All findings go into the fix pass (user rule: minors included).
## Verification round (fix commit `1ebdc67` + `656ed06`)

Independent read-only verification of all 22 findings against the fix pass:

- **21/22 FIXED** with evidence (see worker log; highlights: prune gated by new pure
  `shouldReconcileOnReload`; UUID-guarded `start()`; module-singleton client with
  per-district channel removal only; presence excludes own tab; verification-script
  password in a gitignored file, no secrets in `git show --stat`; badge snippet shared).
- **Finding 15** recorded as intentional SKIP (browser-vs-wire approximation noted in
  the ticket report; browser smoke = follow-up).
- **Finding 9 (replica identity)**: kept FULL per manager judgment, justified in migration.
- **M2 initially PARTIAL**: fix introduced a `liveTicks` reset bug (backoff collapsed back
  to 15s after the first 60s fire). Fixed in `656ed06` (one line: reset after firing);
  re-verified in the diff — sustained ~60s while live, 15s in polling/off. **Now FIXED.**

Gates re-verified by manager at `656ed06`: `npm run check` 0 errors/0 warnings,
`npm test` 257/257.

**M1 wording is in the branch for the user's veto** (AGENTS.md locked bullet,
architecture.md §E2 rewrite + §3 decisions-log entry — quoted in the verification log).

### Verdict: **ready to merge** (pending Chris's merge + M1 wording approval).
