# CR — initial MVP work (tickets 001–015), reviewed in three slices

**Date:** 2026-12-11 · **Method:** three read-only perspective children (security / design /
consistency) over disjoint slices of `ff99007..main` code; findings synthesized by the manager;
top findings spot-verified against the tree. Full per-perspective findings:
`scratch/cr/slice-{1,2,3}-*-findings.md`.

**Slices:** 1 = database (supabase/, ~5,100 lines SQL) · 2 = server (src/routes/api, src/lib, hooks)
· 3 = UI (all .svelte, app.html, static).

Overall: the core contract holds — every mutation is server-authoritative through RPCs with
identity binding, ledger amounts are positive integers, admin surfaces are session-gated with
in-SQL `is_admin` + audit rows, no secrets found, no XSS surface (zero `@html`/`innerHTML`),
no client-trusted amounts. The findings below are races, error-path gaps, and drift.

---

## Slice 1 — database

| Severity | Where | Issue | Suggested fix |
|---|---|---|---|
| **major** | `20261209120500_home_base_onboarding.sql:275` `check_objectives` | Double-pay race: completion UPDATE lacks `and completed_at is null`; two concurrent calls both pay wallet + ledger | Add the null-guard, skip payment when rowcount = 0 (007/008 pattern) |
| **major** | `20261209120600_claims_auctions.sql:105-125` `expire_pending_claims` | Marks every due claim resolved even when the owner UPDATE no-ops → phantom "winners"; concurrent `claim_district` surfaces raw unique_violation | Only resolve when the update changed a row; catch unique_violation at the auction insert |
| **major** | `supabase/config.jsonc:77-82` | Seed enabled pointing at a **nonexistent** `supabase/seed.sql` (verified) — db reset tolerates it today, but it's drift waiting to bite | Add an empty seed.sql or disable seeding |
| minor | `20261209120700_encounters_commissions.sql:176+` | `commission_progress` casts authored JSONB unsafely; one bad row aborts the every-minute sweep for ALL encounters | Regex-guard casts or per-encounter exception handler in the sweep |
| minor | `20261209120800_boss_events.sql` | Boss `clear` deletes pixels through the forfeiture trigger → boss storms permanently forfeit victims' home-base benefits (undesigned interaction) | Exclude boss-event deletes from forfeiture, or document as intended |
| minor | `20261209120400_rent_accrual.sql:150` | Only the last-completed window settles; missed windows never pay; interval retune can double-pay overlapping buckets | Loop over unsettled windows (bounded) or record gaps |
| minor | `20261209120400_rent_accrual.sql:162` | Treasury `select … for update` has no `not found` check → silent NULL shortfalls | Raise/return on missing treasury row |
| minor | commission spec validated twice (008 engine vs 010 door) with drift | Extract one shared validator |
| nit | `profiles_public_read` exposes `is_admin` publicly | Admin enumeration — column-revoke or move the flag |
| nit | `buy_ink` unbounded amount → int4 overflow raw error | Clamp or catch |
| nit | `get_ledger` clamps at 500 rows, no cursor | Add `p_before_id` pagination |
| nit | `realtime.enabled: true` vs locked "no WebSockets" decision | Disable or comment as unused default |

## Slice 2 — server layer

| Severity | Where | Issue | Suggested fix |
|---|---|---|---|
| **major** | `api/districts/[id]/state/+server.ts:22` (also `tile`) | `params.id` interpolated raw into PostgREST filters — crafted segment injects/duplicates query params (verified) | Validate with `UUID_RE` before building the query |
| **major** | `src/lib/claims.ts:125` `minNextBid` | Returns `currentHighBid + 1` ignoring the reserve → UI can advertise a bid the RPC rejects (verified) | `Math.max(reserve, currentHighBid + 1)` |
| minor | `api/auth/signin:29` | `emailRedirectTo` echoes `request.url` (Host-header influenced); safety rests on Supabase allow-list | Pin redirect origin to configured site URL |
| minor | `src/lib/server/tile.ts:16` | District name unescaped into SVG aria-label | Escape or drop |
| minor | `api/districts/[id]/state:55` | Wallet RPC failures silently become `wallet: null` | Log the failure |
| minor | `src/lib/server/session.ts:96` | All Supabase client errors → 502, incl. expired sessions that should be 401 | Map auth-class errors to 401 |
| minor | `api/auctions/[id]/bids:31`, claims POST | Hardcoded 409 for every RPC failure (forbidden → 409 not 403) | Use `rpcErrorStatus` |
| minor | `src/lib/server/supabase.ts:56` `sbSelectAll` | Silent truncation at cap (10000) could return incomplete pixel sets | Signal truncation or derive cap |
| minor | polling: `getUser()` network round-trip on EVERY request incl. 304-eligible tile polls | Known MVP cost; revisit with cached session |
| nit | `ISO_RE` copy-pasted ×3; encounters/check uses its own UUID regex | Extract shared helpers |
| nit | dead exports: `isPlayerColor`, `splitReward`, `rentEstimatePerDay` | Wire in or remove |
| nit | response envelopes inconsistent (bare vs `{success:true}`); 404 shapes differ; boss announcement `''` vs `null` | Standardize |

## Slice 3 — UI layer

| Severity | Where | Issue | Suggested fix |
|---|---|---|---|
| **major ×4** | admin `_components/{AuditTimeline,ParameterTable,EncounterScheduler,LedgerExplorer}.svelte` | All four loaders: no `res.ok` check, no catch → network errors render as misleading EMPTY states ("no audited actions yet", "no matching rows") — an admin can read an outage as an empty ledger | Add ok-check + catch + error state (canvas `feed.loadError` pattern) |
| minor | `DistrictList`, `EncounterFeed`, `IncomePanel` | Errors conflated with empty states (`.catch(() => {})` patterns) | Separate error states |
| minor | `AuthPanel.signOut` | Ignores response; failed signout still shows signed-out | Check `res.ok`, surface error |
| minor | `districtFeed.svelte.ts:75` | Polling runs while tab hidden — wastes the mobile polling budget | Pause on `visibilitychange` |
| minor | `EncounterScheduler:224` | `Number(input)` NaN/empty → serializes to null | Use `parseIntegerParam` |
| minor | `+page.svelte:26` | authError never cleared from URL — banner persists/reappears | Strip params after first read |
| minor | `TileView` | Giant button, mouse-only cell selection despite focus styling | Keyboard nav or drop focus styling |
| nit | `robots.txt` empty Disallow (admin crawlable); no CSP header; manifest has no icons, description still "coming soon" | Quick fixes |
| nit | `canvas/+page.svelte:117` multi-reward `\n` never renders (no pre-line); raw Error.message in alert; mixed role=status/alert; `cf.zones = cf.zones` dead reassignments; admin `load()` returns unused data; ≥6 components duplicate button/banner styles (015 deferred debt) | Track as follow-ups |

---

## Verdicts
- **Slice 1 (DB):** solid core contract; three majors are real races/drift worth a fix-chain ticket
  before phase-2 work builds on claims/objectives.
- **Slice 2 (server):** no leaks or ungated writes; the PostgREST filter interpolation and
  `minNextBid` are quick, worthwhile fixes.
- **Slice 3 (UI):** no XSS or secret surface; the four admin empty-vs-error states are the one
  pattern worth fixing now (misleading admins during outages).

**Recommended next:** one "MVP hardening" ticket covering the 9 majors (3 DB races + seed config,
2 server fixes, 4 admin error states) — all small, all independently testable.