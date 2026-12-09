---
id: 006
title: Home base & onboarding — assign base district at signup, starter flow, single-player improvement objectives v1
status: done
created: 2026-12-09
depends-on: [004]
user-gated: false
---

# Home base & onboarding — first minutes matter

## Brief
Give new players a home: assign a home-base district at signup, walk them through the
starter flow (starter ink → paint their base), and ship a small authored set of
single-player improvement objectives tied to the base. Finished = a new signup lands in a
home base, sees objectives, and can improve it; drawing ink from the base is flagged as
forfeiting base benefits.

## Context (measured)
- Depends on 002 (profiles.home_district_id, districts) + 003 (onboard grant) + 004
  (place/reclaim). 
- Rules (`concept.md` principle 9, §9 decision): starter ink seeds a home-base district;
  single-player objectives improve it; **ink drawn FROM the base forfeits base benefits**
  (access-vs-benefits tradeoff). MVP enforcement of "forfeit" can be minimal/rule-based.
- Onboarding = retention layer; keep it small and authored.

## Task
1. On signup: assign a home-base district (from an unclaimed pool or generated) and set
   `profiles.home_district_id`; ensure starter grant (003) lands.
2. Onboarding flow UI: land new player in their base, explain starter ink + how to paint,
   point at first objective. Mobile-first, minimal copy.
3. Single-player improvement objectives v1: author a small set (e.g. "paint N cells in
   your base", "place a border", "fill a motif") — reuse the commission detection from 008
   if available, else lightweight base-scoped checks. Grant small rewards via ledger.
4. Base-benefit rule: track "ink drawn from base"; when above threshold, surface that base
   benefits are forfeited (minimal MVP enforcement — a flag + UI note; full mechanical
   forfeiture can be follow-up).
5. Verification: signup → base assigned → starter ink present → painting base cells
   progresses an objective.

## Acceptance criteria
- New signup gets a home district + starter ink automatically.
- At least 3 authored single-player objectives exist and can complete + reward.
- Drawing ink from base sets the "benefits forfeited" flag (visible in UI).
- `npm run check` green.

## Constraints
- Reuse commission machinery where possible (coordinate with 008); don't fork logic.
- Keep authored content small — this is onboarding, not the whole game.
- No hard-coded rewards; from parameters/ledger.

## Out of scope
- Full mechanical base-benefit forfeiture (follow-up ticket if needed).
- District ownership/tenancy deeper mechanics (007 claims).
- Community bank / group objectives (post-MVP).

## Report — 2026-12-09

status: **done** — new signups land in a generated home base with starter ink,
see four authored single-player objectives, and can improve it with ledger-paid
rewards; drawing ink from the base accumulates toward a visible "benefits
forfeited" flag. All acceptance criteria met, all gates green.

### What shipped

- `supabase/migrations/20261209120500_home_base_onboarding.sql`
  - ledger `fee_kind` CHECK extended with `objective_reward` (TEXT CHECK
    drop/re-add, never an enum — 002 lesson; 003's onboarding idempotency keys
    on `grant` only, so the two can never collide).
  - `profiles.home_base_ink_drawn` + `profiles.home_base_benefits_forfeited`.
  - `objectives` — authored content as data (slug/title/description/kind/
    target/reward_ink/reward_tokens/display_order/enabled), open CHECK on kind
    so new objective kinds are data + handler branches. Seeded 4
    onboarding-scale objectives (placeholder rewards): First strokes (5 cells),
    Foundation (20 cells), Monochrome heart (12 same-color), Homestead (100
    deployed ink value).
  - `player_objectives` — per-player progress; `completed_at` is the once-only
    payout guard (set in the same transaction as the wallet + ledger write).
    RLS: own-row read only.
  - New knob `home_base_forfeit_ink_threshold` (placeholder 20) — principle 13.
  - `sign_up(display_name)` — creates an auth.users stub (id + placeholder
    email only; real email auth has no ticket yet — documented in the migration
    header) → profile (the 003 trigger lands the starter grant) → generated
    home-base district (`zone_type 'home_base'`, owned, `claim_state
    'resolved'`, name derived from the profile id for the UNIQUE constraint)
    → `profiles.home_district_id`. Home bases are GENERATED, not drawn from a
    pool: a pool needs reclaim/rotation mechanics that belong to ticket 007,
    and generation has no exhaustion/race surface. Server-side only (service
    role via `/api/signup`); anon/authenticated get nothing.
  - `check_objectives(user_id)` — SECURITY DEFINER + identity binding;
    recomputes base-scoped progress from pixels (nothing client-supplied),
    completes + pays every objective that reaches target. Idempotent.
    Deliberately NOT the 008 commission primitive (008 not built): lightweight
    base-scoped checks per the ticket's fallback. When 008 lands it should
    reuse the `objective_reward` ledger shape rather than fork it.
  - `get_onboarding(user_id)` — SECURITY INVOKER + identity binding (003/005
    pattern): home district, wallet, objectives + progress, forfeiture state,
    in one RLS-scoped read. Parameters read directly (public-read) because
    `get_bank_parameter_integer` is revoked from client roles.
  - `track_base_ink_drawn` — pixels-DELETE trigger (principle 9, minimal
    enforcement): ink reclaimed from a player's OWN home base accumulates on
    `home_base_ink_drawn`; at the threshold parameter
    `home_base_benefits_forfeited` flips true and stays (reversal is
    follow-up). Reclaim elsewhere counts for nothing.
- `docs/tickets/verification/006.sql` — 8 check groups: signup assigns an
  owned, distinct home base + starter grant lands; painting 5 base cells
  completes First strokes with exactly one `objective_reward` ledger row and
  wallet credit; second check pays nothing; same-color motif completes only
  Monochrome heart; 20 cells complete Foundation; deploy-value completes from
  pixel cost sums; reclaiming the base accumulates drawn ink below threshold
  and flips the flag at it, while reclaiming outside the base changes nothing;
  `get_onboarding` reflects all of it; grants (anon locked out of all three
  RPCs) + identity binding + `sign_up` not client-callable, tested as the
  `authenticated` role with JWT claims (003 pattern).
- App: `POST /api/signup`, `GET /api/onboarding/[id]`,
  `POST /api/onboarding/[id]/check` (thin shells over the RPCs, service key,
  dev-actor pattern until auth lands). `src/lib/onboarding.ts` — shared API
  shapes + `nextObjective` / `rewardSummary` helpers + 7 unit tests.
- UI (mobile-first, minimal copy): landing page gains a "Join the city"
  signup panel — on success the player is taken straight to their home base
  (`/canvas/<id>?welcome=1`). The canvas shows, when the selected player is
  in their own base: a dismissible welcome ("starter ink — tap a cell,
  paint"), the objectives list with progress/rewards (first incomplete one
  highlighted), and the forfeit notice once the flag is set; a link back when
  their base is elsewhere. After every place/reclaim in the base the client
  calls the check endpoint and banners any rewards.

### Gates run

- `supabase db reset` + `verification/006.sql` as postgres (`ON_ERROR_STOP
  on`): ends `VERIFICATION 006: ALL CHECKS PASSED`.
- Regression: `verification/003.sql`, `004.sql` (×3 runs), `005.sql` each pass
  clean on a fresh reset with the new migration applied. 002's two ERROR lines
  are its own expected-exception blocks (it ends ALL CHECKS PASSED).
- `npm run check`: 0 errors (2 pre-existing a11y warnings on the 004 tile
  `<img>`, unchanged). `npm test`: 3 files, 16 tests passed (was 9; +7).
- Live E2E through the dev server + local 554xx stack: `POST /api/signup` →
  profile + home base + wallet 2000 ink/100 tokens; 5 painted cells via
  `POST /api/districts/<home>/pixels`; `POST /api/onboarding/<id>/check` →
  "First strokes" rewarded (+50 ink, wallet 2045); `GET /api/onboarding/<id>`
  returns objectives + progress.

### Divergences / unexpected

- **Blanket revoke footgun (caught by 003's verification rerun):** the first
  draft of the migration ran `revoke all on all tables in schema public` before
  re-granting the new tables — which also stripped 002's grants on
  profiles/wallets/ledger from anon/authenticated and broke client-role reads.
  Fixed to targeted revokes on the two new tables only; noted here because the
  same mistake would silently break any future migration that touches grants.
- **Verification-script bug found in my own first draft** (reward assertion
  ignored placement costs) — fixed before the run counted; recorded for
  honesty, not as a repo issue.
- **One flaky 004 run** (`8c version 3 expected 4`) occurred immediately after
  back-to-back `db reset` cycles; it did not reproduce in three subsequent
  clean runs and 004 passes deterministically with and without this migration.
  Suspect reset/restart timing rather than the migration.
- PostgREST needed a restart (`docker restart supabase_rest_inkcity`) to pick
  up the new functions after a reset — `notify pgrst` alone was not enough on
  this stack. Environment note, not a code issue.
- `sign_up` inserts an `auth.users` stub with a placeholder email — real magic
  link auth (concept §9 account model) has no ticket yet; when it lands,
  sign_up is replaced by the auth flow creating the profile and the
  home-base assignment moves with it (documented in the migration header).

### Follow-ups worth a ticket

- Mechanical base-benefit forfeiture (rent multiplier off / objective pauses
  once forfeited) — today it is a flag + UI note, per the ticket's minimal
  enforcement scope.
- Forfeit reversal (redeploy to the base to restore benefits?) — undecided in
  concept.md; flag currently never clears.
- 008 should adopt the `objective_reward` ledger fee_kind + `player_objectives`
  payout-guard pattern for commissions rather than forking a parallel shape.
- The 003 `compute_tax` authenticated-callers defect (found in the 005 report)
  still stands — untouched here.

### Commits

- `dc0afa6` mark in-progress
- `069497a` migration + verification + API routes + lib/tests + UI
