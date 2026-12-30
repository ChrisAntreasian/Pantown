# Progress log — The Faucet

- **2026-12-09 — ticket 001 (scaffold): done.** SvelteKit + TS (strict, Svelte 5 runes)
  PWA skeleton at repo root; placeholder page at `/`; vitest smoke test; CI workflow
  written (cannot run — no remote yet); `supabase init` (CLI v3, `config.jsonc`, ports
  shifted to 554xx to coexist with Colors/hazards stacks); `supabase start` verified;
  AGENTS.md + README updated. Commit `7e56e39` on `main`. Next: ticket 002 (core DB schema).
- **2026-12-09 — ticket 002 (core DB schema): done.** Two migrations: core schema
  (profiles, wallets, append-only ledger w/ positive amounts + debit/credit direction,
  bank_parameters, issuance_schedule, districts, pixels, claims, auctions, encounters,
  admin_audit_log) + seeds (10 placeholder bank params, MVP Plaza 64×64 middle-grey
  district). RLS is SELECT-only everywhere; no client writes (verified live + via
  catalog). `docs/tickets/verification/002.sql`: 23 checks, clean after `db reset`.
  Commits `dc1d117`, `151b1fe` on `main`. Next: ticket 003 (bank-and-wallet RPCs).
- **2026-12-09 — ticket 003 (bank & wallet RPCs): done.** `20261209120200_bank_wallet_functions.sql`:
  onboard trigger on profiles (idempotent starter grant), atomic `buy_ink` (ledger-backed,
  bank-price parameter), RLS-scoped invoker reads (`get_wallet`/`get_ledger`), audited
  `admin_set_parameter` (in-SQL is_admin check), `compute_tax` helper — all integer math, all
  rates from `bank_parameters`. Fixed from interrupted partial work: CASE/raise syntax error,
  bad format() specifier, and a real grants leak (Supabase default privileges gave anon EXECUTE;
  now revoked per role) plus auth.uid() identity binding on buy_ink/admin_set_parameter.
  `docs/tickets/verification/003.sql` passes clean after `db reset`; `npm run check` 0 errors.
  Commits on `main` (see git log). Next: ticket 004 (tile renderer / placement).
- **2026-12-09 — ticket 005 (rent accrual): done.** `20261209120400_rent_accrual.sql`:
  `bank_treasury` singleton (tokens ≥ 0 CHECK, public-read), `rent_periods` idempotency
  table, `rent_accrual_interval_minutes` knob, `accrue_rent()` (SECURITY DEFINER,
  advisory lock + window PK ⇒ exactly-once per epoch-aligned window; rent =
  floor(deployed ink value × yield / 100) credited in **tokens**; treasury locked and
  clamped — shortfalls skip + log, never negative), `get_income_summary()` (invoker +
  identity binding). Scheduled via pg_cron `faucet-rent-accrual` */5 min — gotcha:
  pg_cron's SQL surface is the `cron` schema, NOT `extensions` (`with schema
  extensions` is a no-op; `extensions.cron.schedule` parses as cross-database).
  Verification `005.sql` (deactivates the live job during the run, re-activates at
  cleanup): exactly-once, proportional, shortfall clamp, zero-floor skip, grants/RLS —
  all pass after `db reset` (002→005 in sequence). Dashboard: `/api/income/[id]` +
  "Ink at work" panel on the landing page; +2 unit tests. `npm run check` 0 errors;
  `npm test` 9 passed; cron confirmed firing live. **Found (not fixed): 003 defect —
  `compute_tax` fails for `authenticated` callers** (its inner
  `get_bank_parameter_integer` EXECUTE was revoked); follow-up ticket suggested in the
  005 report.
- **2026-12-09 — ticket 006 (home base & onboarding): done.** New signup
  (`sign_up` RPC → `/api/signup`) creates profile + generated `home_base`
  district + `profiles.home_district_id`; the 003 trigger lands starter ink.
  Four authored single-player objectives (data rows in `objectives`, kinds:
  paint-cells / same-color / deployed-value in base) progress via
  `check_objectives` (SECURITY DEFINER, recomputes from pixels, idempotent,
  `player_objectives.completed_at` payout guard) and pay through new ledger
  fee_kind `objective_reward`. Forfeiture (principle 9): pixels-DELETE trigger
  accumulates `profiles.home_base_ink_drawn` when ink is reclaimed from the
  player's own base; at `home_base_forfeit_ink_threshold` the
  `home_base_benefits_forfeited` flag flips (UI note; mechanics are follow-up).
  UI: landing "Join the city" panel → lands new players in their base with a
  welcome; canvas home-base bar shows objectives + rewards + forfeit note.
  `docs/tickets/verification/006.sql` passes clean; 003/004/005 re-verified;
  `npm run check` 0 errors; `npm test` 16 passed; live E2E (signup → paint →
  reward) confirmed through the dev server. Commits `dc0afa6`, `069497a` on
  `main`. Gotcha recorded: never blanket-`revoke all on all tables` in a
  migration — it strips earlier tickets' grants. Next: ticket 007 (claims).
- **2026-12-09 — ticket 007 (claims & auctions): done.**
  `20261209120600_claims_auctions.sql`: `claim_district` (pending window from
  `claim_window_hours`; competing claim converts to auction with
  `auction_reserve_tokens` / new knob `auction_window_hours`; home bases
  never claimable), `place_bid` (integer escrow via guarded wallet UPDATE,
  immediate outbid refunds, anti-snipe `ends_at := greatest(ends_at, now() +
  auction_extend_minutes)`), idempotent `resolve_auction` (`resolved_at`
  guard; winner takes the district, winning escrow burns to the bank sink via
  one `auction_payout` ledger row, treasury untouched; no-bid auctions fail
  and re-open), `expire_pending_claims` (uncontested expiry wins outright),
  `sweep_claims` + pg_cron `faucet-claims-sweep` (1 min), `get_claims_state`
  read. UI: claims panel on the canvas page (claim CTA → pending countdown →
  contest → auction with bid box + extension feedback → resolution badge),
  district-list badges on the landing page, `/api/districts/[id]/claims` +
  `/api/auctions/[id]/bids` routes, `src/lib/claims.ts` + 6 unit tests.
  `docs/tickets/verification/007.sql` passes clean; live E2E confirmed
  (claim → contest → bids → cron resolution). **Gotcha recorded: on this
  PG 17.12 stack `if record_var is not null` in plpgsql ALWAYS takes the ELSE
  branch for rowtype variables — use `if not (record_var is null)`.** 002's
  cleanup FK error and 004's CHECK 8c failure are pre-existing (reproduced
  without 007). `npm run check` 0 errors; `npm test` 22 passed. Commits on
  `main`. Next: ticket 008 (encounter engine / commissions).
- **2026-12-09 — ticket 008 (encounter engine / commissions): done** *(log entry
  added retroactively during 009 — 008 committed without one)*.
  `20261209120700_encounters_commissions.sql`: encounter lifecycle sweep
  (`advance_encounters` + pg_cron `faucet-encounters-sweep`), commission
  detection + integer payout (`resolve_commission`, `resolved_at` idempotency
  guard), pattern-spec v1 docs (`docs/design/encounters.md` §4), authored
  Founders' Fountain on MVP Plaza, UI feed + check route. Also fixed 006's
  `track_base_ink_drawn` NULL-return regression (root cause of 004 CHECK 8c).
  Verification 008 clean; `npm run check` 0 errors. Commits `e43a319`,
  `c0d9703`, `8db2c64` on `main`.
- **2026-12-09 — ticket 009 (boss events): done.**
  `20261209120800_boss_events.sql`: the admin adversary.
  `schedule_boss_event` (in-SQL is_admin check + identity binding; requires
  announcement, future window, existing districts, stated stakes — the
  anti-arbitrary-edit contract is structural) -> sweep activates on schedule ->
  `resolve_boss_event` applies the transform ONLY inside the allow-rule window
  (state + `starts_at <= now() < ends_at` under a row lock), scoped to target
  districts, with optional owner/color filters; `overwrite` repaints in
  reserved black/white and moves ownership to the god-mode actor (boss never
  re-stamps its own ink), `clear` deletes rows. Impact: one `boss_transform`
  ledger debit per affected non-god pixel (recorded `ink_cost`, pixel refs);
  `admin_audit_log` gets schedule + apply + resolve rows; `resolved_at` makes
  re-runs no-ops. Encounters gain `created_by_admin_id`. Authored template:
  The Grey Tide (clear, MVP Plaza, 7 days out). Feed carries a generic `boss`
  block; landing page gets a dramatic black banner (countdown -> live warning
  -> aftermath summary; reduced-motion aware). `docs/design/encounters.md` §5
  documents the spec. `docs/tickets/verification/009.sql` passes clean; 002-008
  re-verified clean after reset; `npm run check` 0 errors; `npm test` 45
  passed; live feed E2E confirmed via dev server. Commits `27dd88b`, `a719294`
  on `main`. Gotcha: the agent toolchain mangles the byte sequence backslash-t
  + "ink" into backslash-l + "ink" — patch such lines via a placeholder/chr-code
  script, don't trust literal escapes through the edit tool. Next: ticket 010
  (admin dashboard — natural home for a boss-scheduling UI).
- **2026-12-09 — ticket 010 (admin dashboard): done.**
  `/admin?actor=<uuid>` (server-side gate in `+page.server.ts`, 403 before
  render) with four tabs: Parameters (rendered GENERICALLY from
  `bank_parameters` — new row = new field, no code change; integer-only
  editing via `admin_set_parameter`), Ledger (filter by player/fee_kind/date,
  read-only), Audit timeline (`admin_audit_log` via the 002-documented
  service-role path), Encounter scheduler. New migration
  `20261209120900_admin_encounter_scheduler.sql`: `admin_schedule_commission`
  (009 contract — identity binding, in-SQL is_admin check, encounter INSERT +
  audit row in one transaction; MVP single-district + integer-reward rules
  enforced at the door) + engine-internal `validate_commission_params`.
  Five `/api/admin` routes all gated server-side (`src/lib/server/admin.ts`);
  mutations ride the audited RPCs (`admin_set_parameter`,
  `admin_schedule_commission`, `schedule_boss_event` — boss form includes a
  live announcement preview). Pure helpers + 12 tests in `src/lib/admin.ts`.
  Divergence recorded: commissions had no scheduling RPC (008 shipped them as
  migration INSERTs), so one new audited admin RPC was added — no direct
  writes. Admin promotion is still a service-role UPDATE (bootstrap; future
  ticket if self-serve wanted). `verification/010.sql` passes (5 checks;
  009 re-verified); `npm run check` 0 errors; `npm test` 57 passed; live E2E
  confirmed (admin 200s, non-admin 403s everywhere, param change + commission
  + boss scheduling all landed with audit rows; fixtures cleaned). Gotcha:
  `jsonb_object_length` does not exist on this PG 17 stack — use
  `jsonb_object_keys`. Commits `0835670`, `43e7bb3` + report on `main`.
  Next: ticket 011 (live editing / realtime — the first post-MVP ticket).
- **2026-12-09 — MVP COMPLETE (tickets 001–010 all done).** The full playable loop is
  built: signup → home base + starter ink → buy ink → paint/reclaim pixels (taxed both
  ways, occupancy-atomic) → rent accrual (treasury, pg_cron) → base objectives →
  district claims w/ anti-snipe auctions → commission encounters (Founders' Fountain)
  → scheduled black/white boss events (Grey Tide) → admin dashboard (parameters, ledger,
  audit, scheduler). Gates at completion: `npm test` 57 passed, `npm run check` 0 errors,
  verification SQL 002–010 all clean. All work on local `main` (no GitHub remote yet).
  Known defect found + ticketed: 012 (compute_tax permission landmine — reproduced, fix
  chosen, worker dispatched). Phase 2 (loans) has a directional brief at
  `docs/design/phase2-loans-brief.md` — deliberately NOT ticketed until playtest 1
  (roadmap rule: feedback beats planning). Next: Chris's playtest via
  `docs/design/playtest-runbook.md`, then 011 (live editing) go/no-go.
- **2026-12-09 — ticket 012 (compute_tax defect): done.** `compute_tax` is now SECURITY
  DEFINER (search_path pinned, body unchanged) — authenticated direct calls no longer hit
  the revoked `get_bank_parameter_integer`; repro now returns 5 for `compute_tax(100,'place')`.
  Helper grants untouched. Verification `012.sql` clean; `npm test` 57/57; `npm run check`
  0 errors. Commit `8fafa02` on `main`. Note recorded: the 003 onboarding trigger fires on
  `public.profiles` inserts, not `auth.users` — fixture scripts must insert profiles.
- **2026-12-09 — code review + fix chain dispatched.** Full review of the MVP at
  `docs/reviews/2026-12-09-main-mvp.md` (commits `aa7492b`, fix proposals `2137837`):
  verdict ready-to-merge for the local trusted-circles playtest; the public-deployment
  blocker is claimed identity (B1/M1 — routes trust a client-supplied UUID; admin gate
  checks `is_admin` of the claimed actor; service-key RPC calls leave `auth.uid()`
  binding dormant). Chris approved the fix package ("Ok fix the issues please", which
  included the flagged `@supabase/ssr` dependency). Tickets written: **014** small-fixes
  batch (a11y button, shared error mapper, revoke anon EXECUTE on the 5 measured
  functions, dead exports, sbFetch sanitization, 51-comment-artifact cleanup, stale
  ticket-006 refs), **013** session auth (magic-link, session-derived identity, user-token
  RPC calls so RPC-level binding becomes the authority, route tests, runbook update),
  **015** component extraction (canvas/admin/landing split; after auth settles page
  shapes). Sequential chain dispatched 014 → 013 → 015 (each gated on the previous
  reaching `status: done` with a clean tree; halts on failure); logs in
  `scratch/worker-logs/chain.log`. Next: verify chain results and reports, then
  playtest 1 via `docs/design/playtest-runbook.md`.
- **2026-12-09 — ticket 015 (component extraction): done.** All three page files are now
  thin shells: canvas 929→322, admin 977→121, landing 770→160. Route-private components
  under `src/routes/*/ _components/` (13 components + `districtFeed.svelte.ts` rune-class
  poll loop); pure claim selectors (`activeAuction`, `activePending`, `ownerLabel`)
  extracted to `src/lib/claims.ts` with 3 new tests (95/95). `npm run check` 0 errors /
  0 warnings; scripted dev-server smoke passed (magic-link sign-in via Mailpit → signup →
  paint → admin 200). Gotcha found: extracted components must fetch in `onMount`, not at
  script top level — SvelteKit SSR rejects relative-URL eager fetch
  (`ssr_fetch_relative_url`); full mapping table in the ticket report. Smoke profile
  "Smoke015" (admin) left in the local DB. Commit on `main`. Next: playtest 1 via
  `docs/design/playtest-runbook.md`.
- **2026-12-09 — fix chain complete (014 → 013 → 015), manager-verified.** Chain ran
  serially to completion (`CHAIN COMPLETE` 19:48Z; commits `517f375`, `702e03a`,
  `2736f27`). Manager verification pass: `npm test` 95/95, `npm run check` 0 errors /
  0 warnings, `verification/013.sql` re-run → ALL CHECKS PASSED (independent of the
  workers' claims). Auth is live: magic-link sign-in (Mailpit locally), session-derived
  identity, every mutation RPC now called with the user's token so `auth.uid()` binding
  is the authority (B1 closed), admin gate checks the session's `is_admin` (M1 closed),
  claimed-identity inputs deleted, dev-actor picker removed, runbook updated (gotcha:
  magic links must be requested from `http://127.0.0.1:5173`, not `localhost` — GoTrue
  allowlist quirk; email rate limit raised to 50/h for local playtesting only).
  Extraction: canvas 929→322, admin 977→121, landing 770→160 lines; 13 route-private
  components; gotcha documented — extracted components must fetch in `onMount` (SSR
  rejects relative-URL eager fetch). Housekeeping: smoke-fixture profiles (Smoke015,
  E2E Player) demoted to non-admin; dev server healthy on 5173 (signin probe 200).
  **State: MVP + full fix package complete. Ready for playtest 1** — recommend a fresh
  `supabase db reset` + seed re-run before inviting players so the canvas starts clean.
  Remaining open items (unchanged): GitHub remote for off-machine backup; 011 go/no-go
  and Phase 2 re-rank after playtest.

## 2026-12-12 — Ticket 016: Pantown rename + design tokens + header shell (done)

Worker on `.worktrees/ticket-016`, branch `ticket/016-pantown-header`, commit
`2c33983` (local only — no remote, push/PR skipped). App renamed The Faucet →
Pantown across user-facing strings (page titles, PWA manifest); `src/hooks.server.ts`
keeps its internal `faucet-auth-token` Supabase cookie key deliberately (renaming
would log out sessions — noted for a future migration ticket). New `src/app.css`
introduces the design-token foundation (`--space-1..4`, 8px base, body 1rem /
0.01em tracking) imported from `+layout.svelte`. New `HeaderShell` component:
full-bleed bar, 1600px inner wrapper, wordmark left, user name / Sign in button
right. Landing welcome block removed; AuthPanel reachable via the header (auto-opens
for unclaimed profiles); authError banner moved to page level. Gates: `npm run check`
0 errors, `npm test` 95/95, dev smoke test renders the new shell (200). Drawer/map
tickets (017/018/020) untouched.

## 2026-12-11 — Ticket 017: reusable tooltip component (done)

Worker on `.worktrees/ticket-017`, branch `ticket/017-tooltip`, PR against
`main`. New `src/routes/_components/Tooltip.svelte` (runes mode): hover/focus
shows the bubble, click or Enter/Space pins it until outside pointerdown or
Escape; `mode="click"` covers the design's click-only pixel interaction (§7);
`placement` top/bottom/left/right/auto (`auto` resolves from viewport space);
bindable `open` + `onpinned` callback so parents can drive highlight reactions
(ticket 018 perimeter outlines). Pure helpers in `src/lib/tooltip.ts`:
`formatColorTooltip` (`#rrggbb — palette name`, documented §9 property slot)
and `choosePlacement`; 10 new unit tests. Note: ticket 016's global tokens are
NOT on main (branch unmerged), so the tooltip uses prefixed local styles.
Gates: `npm run check` 0 errors, `npm test` 105/105. No canvas wiring (018
owns that surface).

## 2026-12-11 — Ticket 021: district economics + bank panel (done)

Worker on `.worktrees/ticket-021`, branch `ticket/021-district-economics`,
commit `6f60386` + report commit; pushed, **PR #2** against `main`. Placement
economics are now per-district and bank-managed: migration
`20261210120000_district_economics` adds `pixel_cost`, `reclaim_cost`,
`place_tax_pct`, `reclaim_tax_pct`, `rent_yield_pct`, `volume_discount` (jsonb
tiers, shape-guarded via `valid_volume_discount_shape`), NULL = inherit global
`bank_parameters`; MVP Plaza seeded mid-tier (2 / 5/5 / 1), home bases ride the
cheap global fallback (tokens cheap, ink expensive). `place_pixel`/
`reclaim_pixel`/`accrue_rent`/`get_income_summary` read district rates;
volume discount is a district rule (default off, tier by pixels held in that
district); `compute_tax` gains a district-aware overload (2-arg intact per 012
history). Admin: audited `admin_set_district_econ` + `admin_issue_ink`
(arbitrary 6-hex colour, banker may issue black/white), anon EXECUTE revoked.
App read path: `/api/districts/[id]/state` returns district-RESOLVED rates;
cell previews follow the district (incl. reclaim fee). Bank panel gains a
**Bank** tab: district rule editor (tier editor included) + ink issuance with
colour picker (free hex, native picker, swatch, palette quick-picks). Gates:
`npm run check` 0 errors, `npm test` 111/111 (12 new), `supabase db reset`
clean + SQL smoke tests green (found/fixed two bugs mid-ticket: tiers jsonb
path, GROUP BY in income summary).

## 2026-12-11 — Ticket 023: per-colour ink + banker-set colour names (done)

Worker on `.worktrees/ticket-023`, branch `ticket/023-per-colour-ink`, commit
`f374fbf` + report commit; pushed. Foundation only (manager scope decision):
placement still spends fungible `wallets.ink` — the phase-2 spend switch stays
out. Migration `20261211130000_per_colour_ink` adds `wallet_ink` (per
profile×colour credit rows, lowercase-normalised, `amount >= 0` CHECK, RLS
own-row read), `wallet_ink_balances` (security definer, identity-bound,
jsonb `{color: amount}`, `{}` when empty; authenticated+service_role EXECUTE
only) and the global `colour_names` registry (public read, writes only via
admin RPC). `admin_issue_ink` create-or-replace keeps PR #2's guards, adds
optional `p_color_name` (validated before any mutation, last banker write
wins), upsert-credits `wallet_ink`, and its ledger note now states the colour
grant explicitly. API: `POST /api/admin/issue-ink` accepts `color_name`;
new `GET /api/colour-names`. Bank panel: optional Colour name input +
current-name display for the picked colour. Gates: `npm run check` 0 errors,
`npm test` 126/126 (5 new), `supabase db reset` clean, verification/023.sql
7/7 (Sunset→Ember demo, case normalisation, invalid names, negatives,
binding, RLS, grants).

## 2026-12-12 — Ticket 019: edit mode with soft-edit buffer (done)

Worker on `.worktrees/ticket-019`, branch `ticket/019-edit-mode-soft-buffer`,
commit `6d5716d`; pushed, **PR #7** against `main`. Edit mode (design §3/§8)
extends the 018 plane: District-mode players signed into a public (unowned) or
own district can draw freely into a client-side buffer
(`src/lib/editBuffer.ts`: intent resolution, integer per-pixel cost preview via
`taxPreview`, server-wins reconcile, sequential commit executor) — pulsing
buffer rendering, cost preview + explicit confirm before Commit, whole-section
persist through the existing per-pixel RPC routes (server re-validates;
failures keep the buffer recoverable), Cancel/Esc discard. "Public" =
`owner_profile_id IS NULL` until a zone flag exists. Rates ride the 021
district-resolved state route. Gates: `npm run check` 0 errors, `npm test`
189/189 (21 new), live RPC smoke (not_your_pixel / cell_occupied+refund /
out_of_bounds) green on the shared stack, test pixels cleaned up.

## 2026-12-12 — Ticket 020: right drawer, ink jars, favourites (done)

Worker on `.worktrees/ticket-020`, branch `ticket/020-drawer-jars-favorites`,
commit `f1ede18`; pushed, **PR #8** against `main`. The landing page gains the
right slide-in drawer (design §2): Ink at Work (IncomePanel absorbed + CSS ink
jars + coming-soon stub), Encounters, Favorite districts; collapsed state is an
edge tab, toggle in HeaderShell. Jars: fill = deployed/total per colour from
the new identity-bound `get_ink_jars` RPC (total=0 → empty jar, §5 decision
#2); Tooltip shows the numbers. Favourites persist server-side
(`district_favorites` own-row RLS + `set_district_favorite` RPC,
`/api/favorites` GET/POST/DELETE); all-districts menu collapsed by default,
favourites first (§6). Gates: `npm run check` 0 errors, `npm test` 180/180
(12 new), live magic-link session smoke of jars/favourites routes green on the
shared stack. Gotcha recorded in the ticket: LANGUAGE SQL can't parse that
CASE+aggregate body — the RPC is plpgsql on purpose.

## 2026-12-12 — PR #7 (019) + PR #8 (020) merged, worktrees cleaned

PR #7 `ticket/019-edit-mode-soft-buffer` (merge `e85df2f`) and PR #8
`ticket/020-drawer-jars-favorites` (merge `ee750be`) merged by the user after CR +
fix passes (`e7fa99a`/`424206c`, `56fea43`/`97f30e7`; verification rounds in
docs/reviews/2026-12-12-pr{7,8}-*.md). Post-close cleanup: both worktrees removed
(clean), local + remote branches deleted, `git worktree prune`. Queue next: 011
(deps updated to include 019), then 024 (hardening minors/nits).

## 2026-12-14 — Ticket 011: live editing realtime (done)

Worker on `.worktrees/ticket-011`, branch `ticket/011-live-editing-realtime`,
commit `6acaea7`; pushed, **PR #9** against `main`. Supabase Realtime
district-scoped `postgres_changes` broadcast over `pixels` (REPLICA IDENTITY
FULL + publication membership migration), pure `src/lib/live.ts` + manager
`src/lib/districtLive.ts` (burst coalescing, presence count, 8s watchdog →
polling fallback), HexPlane/canvas live feed with unconditional 15s safety-net
re-fetch, server-wins prune reconciled against ticket 019's soft buffer
(stolen cells revert + toast). Two-client verification
(`test/live-verification.mjs`): ~400ms latency, atomic same-cell race with
refund, 32-commit load monotone, realtime-down fallback REST-intact. Gates:
check 0 errors, 249/249 tests, `db reset` clean (re-verified by manager).

## 2026-12-14 — PR #9 (011) merged at user's go-ahead, worktree cleaned

Merged merge-commit `99dd2d2` after CR + fix rounds (`1ebdc67`, `656ed06`); M1 doc
wording (AGENTS.md/architecture.md realtime decision) approved by omission at merge.
Worktree removed (clean), local + remote branch deleted. Queue next: 024 (hardening
minors/nits — deps satisfied).

## 2026-12-12 — Ticket 024 (hardening minors/nits) done, PR #10 merged

Worktree `.worktrees/ticket-024`, branch `ticket/024-mvp-hardening` (`a66c16f`), PR #10
against main. PR #10 is merged to `main` by merge commit `b98bd09`.
One append-only migration
(`20261215120000_mvp_hardening_ii.sql`): shared commission validator (008+010 no
longer drift) + sweep exception guards; boss-event forfeits suppressed via
transaction-local `faucet.boss_event` GUC (reclaim unchanged, decision recorded);
rent catch-up bounded by new `rent_catchup_max_windows` knob with overlap guard +
loud treasury-missing failure; `profiles.is_admin` hidden via column-level grants
(`get_onboarding` rewritten for it); `buy_ink` cap knob + overflow guard;
`get_ledger` cursor pagination (and its latent 005 LIMIT-on-aggregate bug fixed).
Server: SITE_URL signin redirect, attr-escaped tile labels, 401-vs-502 transport
mapping, RPC-derived 409s, `sbSelectAll` truncation throws, shared ISO_RE. UI:
EncounterFeed retry, polling pauses when hidden, scheduler integer guards, auth
flag URL strip, prod CSP, PWA icon, dead exports/tests removed. Verification
`docs/tickets/verification/024.sql`: 22 checks ALL PASSED after `db reset`.
Gates: check 0 errors, 252/252 tests.
