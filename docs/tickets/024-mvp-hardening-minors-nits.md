---
id: 024
title: MVP hardening II — deferred minor/nit findings from the 2026-12-11 initial-work CR
status: done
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

## Report — 2026-12-12

**status: done** — all 22 items FIXED or recorded as already-fixed/superseded below.
Branch `ticket/024-mvp-hardening`, commit `a66c16f`, **PR #10** against `main`.

### Item-by-item

**DB** (all in `supabase/migrations/20261215120000_mvp_hardening_ii.sql`):
1. FIXED — one shared `validate_commission_params` (item 5) called by `commission_progress`;
   regex-guarded, `::numeric` compares, int4-ceiling messages, never raises. Sweep defence:
   `advance_encounters` wraps each resolve in `begin…exception` so one bad encounter can't
   abort the sweep. Verified 1a–c, 2a–b.
2. FIXED (decision: boss deletes are NOT forfeitures — forfeiture is the player reclaiming
   from their own base; a storm is an attack) — `resolve_boss_event` sets transaction-local
   GUC `faucet.boss_event`; `track_base_ink_drawn` returns early while it's on. Reclaim path
   unchanged. Decision recorded in migration comments. Verified 4a–c.
3. FIXED — bounded backwards catch-up over unsettled windows with new banker knob
   `rent_catchup_max_windows` (default 24); walk stops at contiguous settled history; overlap
   guard (`tstzrange && tstzrange`) blocks double-pay on interval retune. Verified 3a–e.
4. FIXED — `select … for update` now `if not found then raise 'bank_treasury row missing'`.
   Verified 3f.
5. FIXED — shared validator above; 010 door and 008 engine can no longer drift.
6. FIXED — table-level select revoked from anon/authenticated; column-level grant for
   `(id, display_name, home_district_id, home_base_ink_drawn, home_base_benefits_forfeited)`;
   `get_onboarding` rewritten with explicit scalar into-vars (its `select *` would be refused,
   and INTO-record positional assignment bit us once during verification — fixed in-migration).
   RLS policy kept for defence in depth. Verified 5a–c.
7. FIXED — banker knob `buy_ink_max_amount` (default 1 000 000) + bigint product guard
   (`amount * price > 2147483647` → `invalid_amount`). Verified 6a–c.
8. FIXED — `get_ledger(uuid, integer, bigint)` with `p_before_id` cursor; old signature dropped;
   grants re-applied. **Bonus:** the 005 `LIMIT` sat on the single aggregate row and never
   actually limited anything — rewritten as a subquery LIMIT (verification caught this: limit 3
   returned 8 rows). Verified 7a–c.

**Server**:
9. FIXED — optional `SITE_URL` env (`src/env.ts`, `.env.example`); `api/auth/signin` builds
   `emailRedirectTo` from it, falling back to `request.url` when unset.
10. FIXED — `escapeAttr()` in `src/lib/server/tile.ts` (escapes `& < > " '`).
11. FIXED — district-state route logs `[district-state] get_wallet failed` on RPC error.
12. FIXED — `rpcTransportStatus()` in `src/lib/server/session.ts`: auth/JWT/token-class
    messages → 401, everything else 502; status logged.
13. FIXED — bids + claims POST now derive status from `rpcErrorStatus(result.error)`.
14. FIXED — `sbSelectAll` throws `sbSelectAll: <table> result truncated at cap <n>` instead of
    silently returning a truncated set.
15. PARTIAL/FIXED — shared `ISO_RE` extracted to `src/lib/server/iso.ts` (3 copies gone);
    dead exports removed (`isPlayerColor`, `rentEstimatePerDay`, `splitReward` — all still
    dead, all unused). Response-envelope standardisation left alone: current shapes are
    consistent enough and churning them has no MVP payoff (recorded, not done).

**UI**:
16. FIXED — `EncounterFeed.svelte` uses `loadJson` + loadError state + retry button (the
    post-PR #8 pattern). Note: `loadJson.ts` already existed, so "extract" became "reuse".
17. FIXED — `signOut` checks `res.ok`, surfaces the failure, only clears auth on success
    (`src/routes/+page.svelte`; `DistrictList`'s copy is gone — 018 deleted it).
18. FIXED — `districtFeed.svelte.ts` pauses polling on `visibilitychange` hidden, catches up
    on visible.
19. FIXED — `EncounterScheduler.svelte` uses `parseIntegerParam(...) ?? NaN` so NaN never
    serializes; empty input blocks submit.
20. FIXED — auth flags read once into `authError` state, then stripped from the URL with
    `goto(..., { replaceState: true })`.
21. FIXED (chose: drop) — `TileView` cell `<button>` → `<div role="presentation">`; the dead
    `:focus-visible` rule removed. Selection stays click/drag (map pan/zoom is mouse-driven).
22. FIXED — `robots.txt` `Disallow: /admin`; production-only CSP in `hooks.server.ts`
    (realtime ws origin + `'unsafe-inline'` style-src for Svelte component styles; dev exempt
    for Vite HMR); `static/icon.svg` + manifest icons/description; canvas banner
    `white-space: pre-line`; raw `Error.message` in districtFeed replaced with a generic line;
    4 dead `cf.zones = cf.zones;` reassignments removed; admin `load()` is gate-only.

**Already-fixed / superseded (evidence):**
- IncomePanel error state — fixed in PR #8's fix round (verified: it has loadError/retry).
- `DistrictList` duplicate of `+page.svelte` signOut — deleted by 018.
- `rpcErrorStatus` — already existed in `src/lib/server/errors.ts`; reused, not recreated.

### Gates
- `supabase db reset` applies cleanly (all migrations incl. 20261215120000).
- `docs/tickets/verification/024.sql` — 22 checks, ends `VERIFICATION 024: ALL CHECKS PASSED`.
- `npm run check` → 0 errors, 0 warnings. `npm test` → 252/252 (was 255; the 3 deleted tests
  covered the removed dead exports).

### Unexpected / follow-ups worth a ticket
- `get_ledger` LIMIT bug above — fixed here, but worth noting the 005 aggregate-LIMIT pattern
  may exist elsewhere; a quick grep found no other instances.
- `resolve_boss_event`'s GUC approach means forfeiture suppression is trust-the-server by
  design; if a future client path can delete pixels directly, revisit.
- The `rent_catchup_max_windows` knob and `buy_ink_max_amount` should be surfaced in the admin
  parameter UI when one is built (currently DB-only, seeded via migration).
- Commits: `a66c16f`.