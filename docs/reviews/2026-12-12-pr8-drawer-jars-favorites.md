# CR — PR #8 · ticket 020: right drawer, ink jars, favourites

**Date:** 2026-12-12 · **Branch:** `ticket/020-drawer-jars-favorites` (commit `f1ede18`) vs `main`
**Method:** three read-only perspective children (security / design / consistency) over the diff;
findings synthesized by the manager. Diff: 12 files, +1,069/−16 — `Drawer.svelte`, `InkJars.svelte`,
`FavoritesSection.svelte`, `HeaderShell.svelte` toggle, `+page.svelte` panel removals,
`src/lib/{jars,favorites}.ts` + tests, `/api/ink-jars` + `/api/favorites` routes,
migration `20261213120000_drawer_jars_favorites.sql`.

## What the diff does

Right slide-in drawer (design §2) with Ink at Work (IncomePanel absorbed + CSS ink jars, fill =
deployed/total per §5), Encounters (EncounterFeed reused), Favorite districts (§6, collapsed-by-
default all-districts menu). New migration: `district_favorites` (own-row RLS, no write policies),
identity-bound `get_ink_jars` (plpgsql) + `set_district_favorite` RPCs; anon execute denied,
search_path pinned. Single income surface on the landing page.

## Gates (re-verified by manager in the worktree)

- `npm run check` → 0 errors, 0 warnings ✅
- `npm test` → 180/180 pass (16 files) ✅

## Comment-artifact pre-pass

`--strict` flagged 12 artifact candidates + 5 verbose blocks. Cleanup folded into the fix pass.

## Findings

### Blocker
None — security review clean: no secrets, identity session-bound (no client-supplied actor),
RLS own-row reads, anon execute revoked, UUID-validated district ids, no XSS, no internal leakage.

### Major

1. **Error-vs-empty conflation ×2** (the known repo pattern from the initial-work CR) —
   `FavoritesSection.svelte` and `InkJars.svelte`: failed fetches render misleading empty states
   ("no favourites yet" / "no ink jars yet"), telling users they have nothing when the server
   failed. → `loadError` state + explicit error/retry message distinct from empty.
2. **Dead payload** — `GET /api/favorites` returns an embedded `district` object no consumer uses
   (FavoritesSection joins against plane metadata instead); the join + reshape are dead logic.
   → Drop the embed, or use it and delete the client-side join.
3. **Drawer has no focus management or Escape handling** — focus falls to `<body>` on open, never
   returns to the toggle on close, no Escape-to-close. → Focus close button on open, return focus
   on close, window keydown Escape while open.

### Minor

4. `get_ink_jars` lower-cases `pixels.color_hex` but joins `wallet_ink.color_hex` raw — a mixed-case
   wallet row splits into two jars / misses the left-join (contradicts the migration's own comment).
   → `lower()` in the wallet branch too.
5. `GET /api/favorites` has no try/catch around `sbFetch` — PostgREST failure becomes an unhandled
   500. → Structured 502 json like `userRpc`.
6. Local `UUID_RE` re-declared instead of importing `#lib/server/uuid` (022 convention).
7. Favorites GET reads via service-role `sbFetch`, bypassing the own-row RLS the migration adds
   (policy is dead code for this route) while sibling RPCs run on the user's token. → Read through
   the user client, or document why service-role read is intended.
8. `limit=500` truncates silently. → `sbSelectAll` walk or surface the cap.
9. `GET /api/favorites` has zero test coverage (golden path, 401, reshape); error branches untested
   (404 `district_not_found`, jars 403 mapping). → Add stubbed tests.
10. Star toggle reload gated on `success || 404` — 401/502 failures swallow silently, star
    doesn't stick. → Reload on any response or show transient error.
11. Three near-identical two-endpoint loaders in the drawer (FavoritesSection, InkJars,
    IncomePanel variant). → Extract a small shared loader helper.
12. Drawer sections always mounted → all four endpoints fetch at page load even if the drawer is
    never opened; `/api/plane` duplicates HexPlane's polling. → Gate loading on first open;
    consider lifting the plane bundle or sharing it.
13. Orphaned CSS after landing-page removals (`.panel` rules, vestigial ≥48rem flex on `main`).
14. Design §6 district cards (owner/revenue/pixel-count/fill state) only partially surfaced —
    tracked as follow-up (belongs with map/district-popup work), noted here so it isn't lost.

### Nit

15. Error-mapping inconsistency between the two new routes (unexpected RPC failure → 400 vs 500).
16. `aria-controls` missing on the drawer toggle; three different names for the surface
    ("menu"/"open side panel"/"panel"). → One term.
17. `HeaderShell` `drawerOpen` defaults false even with a toggle wired — union-type it.
18. Server-derived colour key interpolated into inline style without hex validation (Svelte
    sanitizes; a malformed key silently drops the fill). → Validate `/^[0-9a-f]{6}$/i`.
19. `jarFillFraction` float division is display-only — add a one-line comment so it isn't mistaken
    for economy math.
20. Redundant `revoke ... from anon` (anon ∈ public) — cosmetic.
21. All 10 new files lack trailing newlines.
22. Comment artifacts / verbose blocks from the pre-pass (cleanup in fix pass).

## Verdict

**Changes requested** — no blockers; 3 majors (error-vs-empty ×2, dead payload, drawer a11y) plus
the minors must land before merge (user rule: minors fixed too). §2/§5/§6 spec conformance and
identity/RLS/grants hygiene otherwise verified clean.
---

## Verification round (2026-12-12, post fix pass `56fea43`)

Independent re-review: 19 FIXED, 1 intentional SKIP (§6 district cards — tracked in the 020
report; a queue ticket is still worth filing), 1 PARTIAL (ink-jars newline/CRLF). New minors:
IncomePanel error-vs-empty conflation. **Final round `97f30e7`** fixed: ink-jars route CRLF +
trailing newline (byte-verified), IncomePanel `loadError` + retry via shared `loadJson`
(component test skipped — repo has no component-test infra; `loadJson` failure path is covered),
`locals.supabase!` safety comment. Accepted as-is per review: planeCache expiry, drawer Tab
focus-trap. Gates re-verified by manager: check 0 errors, **197/197 tests**.
**Verdict: ready to merge.**
