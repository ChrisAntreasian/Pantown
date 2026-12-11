# CR — PR #10 · ticket 024: MVP hardening II (deferred minors/nits)

**Date:** 2026-12-15 · **Branch:** `ticket/024-mvp-hardening` (commit `a66c16f`) vs `main`
**Method:** three read-only perspective children (security / design / consistency) over the diff
(31 files, +1,729/−145; dominant: migration `20261215120000_mvp_hardening_ii.sql` ~1,061 lines,
verification SQL 435 lines). Findings synthesized by the manager; overlapping duplicates merged.

## Gates (re-verified by manager in the worktree)

- `npm run check` → 0 errors ✅ · `npm test` → 252/252 ✅ (5 tests deleted with the removed
  dead exports — legitimate; report's "was 255" is wrong, baseline was 257)
- Worker ran `docs/tickets/verification/024.sql` (22 checks) → ALL PASSED after `db reset`;
  two real bugs found & fixed during that iteration (positional `INTO` misalignment in
  `get_onboarding`; `LIMIT` on a single aggregate row in old `get_ledger`).

## Comment-artifact pre-pass

`--strict`: 60 comment lines added, 20 artifact candidates, 3 verbose blocks. Cleanup folded into
the fix pass.

## Findings

### Blocker / Major
None. Security verified: no dynamic SQL; `search_path` set on every touched SECURITY DEFINER
function; grants/RLS carried correctly (old 2-arg `get_ledger` dropped, new one granted properly);
`buy_ink` identity binding is an improvement; `escapeAttr` fix complete; CSP prod-only and sane;
no secrets in verification SQL/env stubs; `SITE_URL` stays server-side.

### Minor

1. **`validate_commission_params` int4-add overflow** (migration ~113) — per-field ceilings pass,
   then `(ink)::integer + (tokens)::integer` is an int4 ADD that raises 22003 for
   {2147483647, 1}: the exact bug class this item removes. → Sum in `numeric` + combined ceiling.
   (Design child found no raising path; security child did — trust security; fix regardless.)
2. **Boss forfeiture GUC never turned off** (migration ~700) — `set_config('faucet.boss_event',
   'on', true)` is transaction-local but outlives the boss transform within the sweep; later
   pixel deletions in the same transaction would silently skip forfeiture. Benign today only via
   loop ordering. → Reset to `off` after the district loop or run in a subtransaction.
3. **Forfeit-state columns publicly readable** (migration ~296) — `profiles_public_read
   (using (true))` + per-column grants expose `home_base_ink_drawn`/`home_base_benefits_forfeited`
   for every player (new exposure; `get_onboarding` is SECURITY INVOKER so a straight revert
   breaks it). → Make `get_onboarding` SECURITY DEFINER and drop both from the public grant, or
   record the exposure as intended.
4. **SITE_URL fallback still Host-echoing** (signin/+server.ts:33) — unset → echoes request Host
   (the surface item 24 set out to close); malformed value → `new URL` throws → signin 500.
   (Found by all three children.) → URL-validating env schema; restrict fallback to DEV.
5. **`sbSelectAll` off-by-one at exactly `cap`** (supabase.ts:42-55) — a complete 10,000-pixel
   district throws "truncated" → tile/pixels/state 500. → Probe page or `<=` with full-page check.
6. **UUID_RE dedup left half-done** (ticket item 15) — three local copies remain
   (`districtLive.ts:49`, admin `districts`, admin `issue-ink`) despite `src/lib/server/uuid.ts`;
   report doesn't record the deferral. → Swap imports or record it.
7. **Report factual errors** — "was 255; 3 deleted tests" (actually 257 baseline, 5 deleted);
   "banker knobs need an admin UI when one is built" (ParameterTable already lists
   `bank_parameters` generically — knobs are live-tunable today). → Correct both.
8. **`admin_set_parameter` allows 0 for the new knobs** (migration ~283) — 0 makes `accrue_rent`
   raise every sweep / rejects all buys; description phrasing "0 = feature off is rejected" is
   confusing. → State "must be ≥ 1" or reject 0 for these keys.

### Nit

9. `rpcTransportStatus` regex `/jwt|…|token|auth session/i` too broad — bare "token" in any 502-
   class message misclassifies as 401. → Narrow or match GoTrue error codes. (Found ×3.)
10. `accrue_rent` `from public.bank_treasury where id for update` — obscure bare-boolean
    predicate, nondeterministic if >1 row. → `where id = true` + comment.
11. Treasury drawdown guard not checked with `get diagnostics` — provably unreachable today, but
    make it loud if it ever misses.
12. Two `bank_parameters` descriptions literally start `PLACEHOLDER:` — reword before merge.
13. `HEX_RE` in canvas.ts now unused after export removal — delete.
14. `+page.svelte` params cleanup: redundant second `URLSearchParams` copy, drops hash fragment,
    `onSignedOut()` doesn't clear stale `authError`.
15. Manifest SVG-only icon — iOS/some Android ignore SVG; add 192/512 PNG icons when a proper
    set exists. (Found ×2.)
16. TileView `role="presentation"` on a click-bearing div — drop the role or verify CellActions
    covers selection.
17. State route logs wallet RPC failure but still returns `wallet: null` silently — consider a
    `walletDegraded` flag.
18. Trailing newlines missing: `iso.ts`, `robots.txt`, `icon.svg` (+ any others added).
19. CSP prod-only `script-src 'self'` never smoke-tested against a real prod build — record a
    pre-first-deploy follow-up.
20. Comment-artifact cleanup from the pre-pass (20 candidates, 3 verbose blocks).

## Verdict

**Changes requested** — no blockers/majors; 8 minors + nits all into the fix pass (user rule:
minors included). Item 3 needs a design call: the fix worker should pick the SECURITY DEFINER
route and record it, unless Chris vetoes.
## Verification round (fix commits `873b3ae` + `ba6f191`)

Independent read-only verification of findings 1–20 against the fix pass:

- **19/20 FIXED** with file:line evidence; special-attention items all confirmed
  (combined int4 ceiling rejects {2147483647,1}; GUC reset after the whole loop;
  `get_onboarding` SECURITY DEFINER still caller-bound, forfeit columns revoked;
  SITE_URL prod-missing → clear 500 never Host echo; `sbSelectAll` accepts exactly-cap and
  still throws on genuine truncation; 0-rejection scoped to the two new knobs only).
- **Finding 7** resolved via the appended correction note in the ticket report (257 baseline /
  5 deleted tests; ParameterTable already covers the knobs) — verification child initially
  flagged it open because it read the committed version.
- Fix-pass-introduced nits (4 files missing trailing newlines) fixed in `ba6f191`; verified
  diff touches only newline markers.
- Nothing gratuitously changed outside the finding list.

Gates re-verified by manager at `ba6f191`: `npm run check` 0 errors/0 warnings,
`npm test` 265/265 (23 files); verification SQL 27 checks ALL PASSED post-`db reset`.

### Verdict: **ready to merge** (pending Chris).

---

## Review round 2 — pre-merge pass at tip `ba6f191` (2026-12-15)

Fresh three-perspective review of the full merge diff (original commit + both fix commits,
42 files), since the fix-pass code had not had perspective eyes on it. Gates re-verified by
the consistency child: check 0 errors, 265/265, verification SQL 27 OK.

### Blocker
None. Security confirmed the fix pass tightened rather than loosened: grants equal-or-narrower,
env validation hardened, no SECURITY DEFINER scope creep, PNGs carry no metadata chunks, icon
generator has no input surface, authRedirect strip is same-origin only.

### Major

R1. **`walletDegraded` incomplete on both ends** (state/+server.ts:108 + canvas page) —
   (a) only set for result-level `success:false`; transport-class failures (`'error' in
   called`, incl. the new 401 auth class) leave `wallet:null` + `walletDegraded:false`, the
   exact silent-null case the flag targets; (b) **no client consumer exists** — the UI still
   renders degraded identically to signed-out/empty, so the stated invariant is not achieved.
   → Set in both non-success branches; render a distinct "wallet unavailable — retry" state.

### Minor

R2. `.env.example:14` comment stale — fallback is now DEV-only; prod requires SITE_URL.
R3. `admin_set_parameter` hard-codes the ≥1 key list — future strict-positive knobs need code
    edits, contrary to "knobs are data". → Generic `min_value_integer` column (default 0) in
    the unshipped migration, enforced in the function.
R4. TileView lost ALL keyboard access to tile selection (no tabindex/keydown; svelte-ignores
    paper over it) while selection is a required interaction. → Restore a keyboard path or
    prove CellActions covers every tile.
R5. `sbSelectAll` pages by offset with no `order=` — concurrent writes can duplicate/drop rows
    across pages. → Stable `order=id.asc` (or documented snapshot caveat).
R6. `districtLive.ts` (client) imports `#lib/server/uuid` — recorded decision, but misleading
    convention. → Relocate `UUID_RE` to `src/lib/uuid.ts`, update importers.
R7. Verification SQL 6b resets `ink_buy_price_tokens` to hard-coded 10, not the captured old
    value; fixtures uncleaned. → Capture-and-restore (as 8c does) or state run-after-reset.
R8. Migration comment "admin_set_parameter recreated (005 body unchanged)" wrong twice —
    function is from 003 and the body changed. → Correct wording (also in 024.sql ×2).

### Nit

R9. `sbSelectAllPaged` error message says `sbSelectAll:` (stale name; test freezes it).
R10. Manifest icons lack `maskable` + `apple-touch-icon`.
R11. `authRedirect` doesn't strip GoTrue's `error` param (only `auth`/`error_code`).
R12. `sbSelectAll` wrapper query construction (limit/offset/prefer) untested.
R13. `faucet.boss_event` GUC is role-settable — convention, not boundary; note it.
R14. `AUTH_CLASS_RE` could false-401 a loose "invalid … token" 502-class message; optionally
    anchor to GoTrue error prefixes.
R15. Report item-15 label hygiene (PARTIAL not an acceptance category).

### Verdict round 2

**Changes requested** — R1 is a genuine incomplete fix (major); R2–R8 + nits into the fix pass
per the user's fix-everything rule.

## Round 2 verification (fix commit `b72004a`)

Independent read-only verification of R1–R15: **14 FIXED, 1 SKIP (R15 — report-label hygiene,
done by manager on main: item 15 relabelled "FIXED (scoped)")**. Highlights: walletDegraded set
in both non-success shapes with a traced render + retry path; generic `min_value_integer` floor
reproduces the 003 rule exactly for existing knobs (only the two 024 knobs seeded at 1);
TileView keyboard path single-fires through the shared click path; `order=id.asc` default audited
against all 7 call sites; zero remaining `#lib/server/uuid` imports.

Non-blocking observations recorded for the future a11y backlog: TileView keyboard activation
selects only the centre cell (no directional nav); `sbSelectAll` order-append is string concat,
fine for current callers.

Gates re-verified by manager at `b72004a`: check 0 errors, 270/270 (23 files); verification SQL
incl. new 8d/8e floor checks ALL PASSED post-`db reset`.

### Verdict round 2: **ready to merge** (pending Chris).

## Close-out (fix commit `ba17530`, at user's request)

Both non-blocking observations fixed and pushed: keyboard cell navigation (roving-cursor model,
pure `moveCell` helper + 4 tests; within-district cells are a square grid, not odd-row hex) and
robust order append (`withDefaultOrder` pure helper + 6 tests). Gates re-verified by manager:
check 0 errors, 280/280. **PR #10 final tip: `ba17530` — ready to merge.**
