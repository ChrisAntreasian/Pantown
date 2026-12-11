---
id: 024
title: MVP hardening II — deferred minor/nit findings from the 2026-12-11 initial-work CR
status: open
created: 2026-12-12
depends-on: [019, 020]
user-gated: false
---

# MVP hardening II — deferred minors and nits

## Brief
The 2026-12-11 three-slice CR (`docs/reviews/2026-12-11-mvp-initial-work.md`) found 9 majors
(fixed in ticket 022) plus a long tail of minors/nits deliberately deferred. This ticket works
that tail: races and error-path gaps in the DB, error-mapping and hygiene fixes in the server
layer, and error-vs-empty / UX-cleanliness fixes in the UI. "Finished" = every listed item is
fixed, or recorded as already-fixed/superseded with evidence.

## Context (measured)
- Source list: `docs/reviews/2026-12-11-mvp-initial-work.md` (slices 1–3 tables). Majors are
  done (ticket 022); **do not redo them**.
- Some items have moved or been fixed since the CR was written — the tree has changed
  (DistrictList deleted by 018; IncomePanel error state fixed in PR #8's fix round;
  signOut now lives in `src/routes/+page.svelte:67`, not AuthPanel). **Re-verify each item
  against current `main` before fixing; mark anything already fixed as such in the report.**
- Integration branch: `main`. Push the branch and open a PR against `main`.

## Task — item list (re-verify each first)

### DB (`supabase/migrations/` — append a new migration, never edit applied ones)
1. `commission_progress` casts authored JSONB unsafely; one bad row aborts the every-minute
   sweep for ALL encounters (008 migration ~line 176+). Regex-guard casts or per-encounter
   exception handler in the sweep.
2. Boss `clear` deletes pixels through the forfeiture trigger → boss storms permanently forfeit
   victims' home-base benefits (undesigned interaction). Exclude boss-event deletes from
   forfeiture, or document as intended — pick one and record the decision.
3. Rent accrual settles only the last-completed window; missed windows never pay; interval
   retune can double-pay overlapping buckets (005 migration ~line 150). Loop over unsettled
   windows (bounded) or record gaps.
4. Treasury `select … for update` has no `not found` check → silent NULL shortfalls
   (005 migration ~line 162). Raise/return on missing treasury row.
5. Commission spec validated twice with drift (008 engine vs 010 admin door) — extract one
   shared validator.
6. `profiles_public_read` exposes `is_admin` publicly (admin enumeration) — column-revoke or
   move the flag.
7. `buy_ink` unbounded amount → raw int4 overflow error. Clamp or catch.
8. `get_ledger` clamps at 500 rows with no cursor. Add `p_before_id` pagination.

### Server (`src/routes/api/`, `src/lib/server/`)
9. `api/auth/signin` `emailRedirectTo` echoes `request.url` (Host-header influenced) — pin
   redirect origin to the configured site URL.
10. `src/lib/server/tile.ts:17` — district name unescaped into SVG `aria-label`. Escape or drop.
11. `api/districts/[id]/state` — wallet RPC failures silently become `wallet: null`. Log.
12. `src/lib/server/session.ts` — all Supabase client errors map to 502, including expired
    sessions that should be 401. Map auth-class errors to 401.
13. `api/auctions/[id]/bids`, claims POST — hardcoded 409 for every RPC failure; use
    `rpcErrorStatus` (forbidden → 403).
14. `sbSelectAll` silent truncation at its cap could return incomplete pixel sets — signal
    truncation or derive the cap.
15. Nits: extract shared `ISO_RE`/UUID helpers (copies ×3+); wire in or remove dead exports
    (`isPlayerColor`, `splitReward`, `rentEstimatePerDay` — re-check they're still dead);
    standardize response envelopes/404 shapes where cheap.

### UI (`src/routes/`, `src/lib/`)
16. `EncounterFeed.svelte:25` still has `.catch(() => {})` — error conflated with empty state.
    Give it the loadError/retry pattern (see `InkJars.svelte` / `loadJson` post-PR #8).
17. Sign-out ignores the response — failed signout still shows signed-out (`+page.svelte:67`).
    Check `res.ok`, surface error.
18. Canvas polling runs while the tab is hidden (now in `src/routes/canvas/[id]/+page.svelte`,
    formerly `districtFeed.svelte.ts`) — pause on `visibilitychange`.
19. `EncounterScheduler` `Number(input)` NaN/empty serializes to null — use the repo's
    integer-param guard.
20. `+page.svelte` `authError` never cleared from the URL — banner persists/reappears. Strip
    params after first read.
21. `TileView` cell selection is mouse-only despite focus styling — keyboard nav or drop the
    focus styling.
22. Nits: `robots.txt` empty Disallow (admin crawlable); add a basic CSP header if cheap;
    manifest description/icons still placeholder; canvas multi-reward `\n` never renders;
    raw `Error.message` in alert; dead reassignments; admin `load()` unused data.

## Acceptance criteria
- Every item above is FIXED / ALREADY-FIXED / SUPERSEDED in the report with a one-line evidence
  pointer (file:line or commit).
- `npm run check` → 0 errors; `npm test` → all pass; new/changed SQL covered by
  `docs/tickets/verification/024.sql` (or equivalent) run against the local stack.
- `supabase db reset` applies cleanly.

## Constraints
- Server-authoritative mutation; integer money; banker controls are parameters (AGENTS.md).
- Append-only migrations; keep grants/RLS hygiene (revoke from public/anon per ticket 014).
- No new npm deps; no WebSockets **except** — do NOT touch `realtime.enabled` in
  `supabase/config.jsonc`: ticket 011 (live editing) may legitimately enable it; leave the
  flag and its comment alone.
- Do not touch `HexPlane.svelte`, edit-buffer, or drawer internals (tickets 019/020 territory).

## Out of scope
- The 9 majors (ticket 022, done).
- Deferred MVP-cost item: `getUser()` round-trip on every request (cached-session work).
- Component/button-style duplication debt (ticket 015).