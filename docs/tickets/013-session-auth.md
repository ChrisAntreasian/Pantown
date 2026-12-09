---
id: 013
title: Session auth — magic-link sign-in, session-bound identity on API routes, user-token RPC calls (fixes review B1/M1)
status: done
created: 2026-12-09
depends-on: [014]
user-gated: false
---

# Session auth (F1 + F4)

## Brief
The MVP review's only blocker: identity is client-claimed. Player routes take a
`user_id`/`actor` UUID from body/query; RPCs are called with the service key so their
`auth.uid()` binding is dormant; the admin gate checks `is_admin` **of the claimed
actor**; `/api/profiles` leaks admin UUIDs. Any client can act as any player — including
admin. Fix per `docs/reviews/2026-12-09-main-mvp.md` F1/F4: magic-link sessions,
session-derived identity, user-token RPC calls so the RPCs' own binding becomes the
authority. **Dependency authorization:** Chris approved `@supabase/ssr` (+ its required
`@supabase/supabase-js` peer) on 2026-12-09 ("Ok fix the issues please" in reply to a
message that explicitly flagged the dependency) — record this in the report.

## Context (measured)
- RPCs already carry identity binding, e.g. `get_income_summary` returns `forbidden` when
  `auth.uid() is not null and p_user_id is distinct from auth.uid()`
  (`20261209120400_rent_accrual.sql` ~line 272). Verify each player RPC's binding behavior
  as you go (003 buy_ink, 004 place/reclaim, 007 claims/bids, 008 check_encounter,
  005/006 reads).
- 18 `+server.ts` route shells; none has session handling; `src/hooks.server.ts` does not
  exist. `src/lib/server/supabase.ts` = service-key `sbFetch`/`sbRpc`/`sbSelectAll`.
- Onboarding trigger fires on `public.profiles` inserts (not `auth.users`) — measured in
  ticket 012. `sign_up` RPC (006) creates profile + generated home base + starter grant.
- Dev-actor UI: actor picker on the canvas page; landing reads income/onboarding by
  profile id (`/api/income/[id]`, `/api/onboarding/[id]`).
- Local stack: Supabase CLI v3, `supabase/config.jsonc`, ports 554xx (API gateway per
  `supabase start` output / `.env`).

## Task
1. **Session plumbing:** add `@supabase/ssr` + `@supabase/supabase-js`. Create
   `src/hooks.server.ts`: per request, build a server client bound to `event.cookies`
   (getAll/setAll adapters), resolve `event.locals.user` via `getUser()`. Types in
   `src/app.d.ts`. Env: `PUBLIC_SUPABASE_URL` + `PUBLIC_SUPABASE_ANON_KEY` (the anon key
   is public by design; the **service key stays server-only**).
2. **Magic-link sign-in:** minimal sign-in surface (landing section or `/login`): email →
   `signInWithOtp`; handle the callback (code exchange via the server client's cookies).
   **Local delivery:** verify magic links actually arrive in the local stack and document
   the method in the report (auth container logs are an acceptable interim: read the link
   from `supabase` auth logs and complete sign-in for local playtest). Do not add docker
   services without flagging it in the report.
3. **Sign-up flow for first-time users:** magic-link sign-in creates an `auth.users` row
   but no profile. If the session user has no profile row, show a display-name step and
   call `sign_up` — adapt the RPC minimally if needed so it binds to the session user
   (when `auth.uid()` is non-NULL and ≠ target → `forbidden`, matching the existing
   pattern). Additive change only; no redesign.
4. **Player-facing routes:** derive the user from `locals.user` (401 when absent);
   **delete `user_id`/`actor` from request parsing entirely** — claimed identity must stop
   existing as an input. Call RPCs with the **user's access token** (user-scoped client),
   not the service key, so `auth.uid()` is non-NULL and the RPCs' binding checks become
   the authority. Keep routes thin shells (no business logic). Routes to convert:
   pixels (POST/DELETE), claims, bids, encounters check, onboarding check, income,
   onboarding state, signup. `/api/income/[id]` + `/api/onboarding/[id]`: make
   session-scoped (drop the `[id]` identity path, or keep `[id]` but the RPC forbidden
   check + UI only ever links the session user's own — your call, document it).
5. **Admin routes + `/admin` page:** gate on `locals.user` (401/403); pass
   `locals.user.id` as `p_admin_id` where RPCs need it; keep the in-SQL `is_admin`
   re-checks (defence in depth). Remove every `?actor=`/body-actor path. Admin RPC calls
   may stay service-key **or** move to user token — prefer user token so the in-SQL check
   binds to a real session; document the choice.
6. **Remove the dev-actor picker UI** (canvas page, landing).
7. **F4 route tests:** unit-test the session/user derivation helper + route guards; add at
   least one golden path per mutation class with a mocked user client (place → 200;
   acting as another user → 403 via RPC binding). Don't invest in testing throwaway
   patterns.
8. **Docs:** update `docs/design/playtest-runbook.md` — sign-in step replaces the
   dev-actor picker; include the local magic-link retrieval method. Note the change in
   the ticket report (do NOT edit PROGRESS.md — the manager writes entries).

## Acceptance criteria
- Unauthenticated client: 401 on every player mutation route; **no route accepts a
  claimed `user_id`/`actor` anymore** (`grep -rn "actor" src/routes/api/` shows only
  session-derived usage, if any).
- User A cannot act as user B through any route (place/bid/claim/check) — demonstrate via
  tests or a scripted verification (write `docs/tickets/verification/013.sql` for the
  RPC-level binding checks; run it clean).
- Admin routes: non-admin session → 403; admin session → works; no claimed-actor bypass.
- Magic-link sign-in works end-to-end locally; method documented.
- `npm test` + `npm run check` green (0 errors; warnings 0 if 014 landed first).
- Report section written; frontmatter `status: done`.

## Constraints
- All mutation stays server-authoritative via RPCs; integer math untouched; no schema
  redesign (auth.users/profiles exist; adaptations additive only).
- Service key never reaches the browser. Do not re-grant anything ticket 014 revoked.
- Commit directly to `main`.

## Out of scope
- Component extraction (015), live editing (011), rate limiting / Sybil measures beyond
  magic-link auth (the locked intermediate defense), production deploy concerns.

---

## Report — 2026-12-09, worker

**Dependency authorization (required record):** Chris approved `@supabase/ssr` (with its
required `@supabase/supabase-js` peer) on 2026-12-09 — "Ok fix the issues please" in
reply to a message that explicitly flagged the dependency. Installed:
`@supabase/ssr@0.12.7`, `@supabase/supabase-js@2.120.0`.

### What was built

**Session plumbing (task 1)**
- `src/hooks.server.ts`: per-request `createServerClient` (@supabase/ssr, cookie adapters
  over `event.cookies`, storage key `faucet-auth-token`) → `locals.supabase`; session user
  resolved via `auth.getUser()` → `locals.user`. Types in `src/app.d.ts`.
- `src/lib/server/session.ts`: `requireSession` (401), `requireAdminSession` (401 → 403,
  probes `is_admin` of the **session** id), `userRpc` (calls RPCs with the user's access
  token; client-level failures → 502). Env unchanged: hooks use the existing
  `SUPABASE_URL`/`SUPABASE_ANON_KEY` private env (the anon key stays in the browser via
  supabase-js anyway; the **service key never left the server**).
- Kit 3 notes: `Handle` type comes from `@sveltejs/kit/hooks`; `redirect()` takes
  `(status, location)`.

**Magic-link sign-in + sign-up (tasks 2–3)**
- `POST /api/auth/signin` → `signInWithOtp` (`shouldCreateUser: true`,
  `emailRedirectTo = origin + /auth/confirm`, uniform response — no email enumeration).
- `/auth/confirm`: handles both PKCE `code` exchange and `token_hash` verify; open-redirect
  guard on `next` (must start `/` and not `//`); failure → `/?auth=error`.
- `POST /api/auth/signout`.
- Migration `20261209150000_sign_up_session_binding.sql` (additive): `sign_up` binds the
  profile to `auth.uid()` when non-NULL, refuses `profile_exists` for accounts that already
  have a profile (no double starter grant), keeps the legacy auth.users-stub behavior when
  `auth.uid()` IS NULL (seeds/tooling). Grants EXECUTE to `authenticated` only. Fixed one
  issue found while applying: `COMMENT ON` requires a single string literal (no `||`).
- Landing page: magic-link sign-in form + display-name step for session users without a
  profile + sign-out/welcome states. Canvas page: picker removed; identity from `/api/me`.

**Player routes (task 4)**
- All identity inputs deleted, not just ignored: pixels POST/DELETE, claims POST, bids
  POST, encounters check, onboarding state/check, income, signup. `user_id` no longer
  exists as a request input anywhere (`grep` clean — only comments mention it).
- **Decision (ticket allowed either way):** `/api/income/[id]`, `/api/onboarding/[id]`
  (and its `check/`) were **replaced by session-scoped** `/api/income`, `/api/onboarding`,
  `/api/onboarding/check` — claimed identity stops existing as an input, so the `[id]`
  path parameter had no safe meaning. Public data stays public reads via the service key
  (`districts`, `encounters` GET, claims GET, district state); identity-scoped reads and
  all mutations go through the user token.
- `/api/profiles` (public, leaked every profile id incl. admins) **removed**; replaced by
  admin-gated `/api/admin/profiles`.

**Admin (task 5)**
- audit/ledger/parameters/encounters/encounters-boss all gate via
  `requireAdminSession(locals, isAdmin)` and pass `p_admin_id = locals.user.id` through
  `userRpc` (**user token, per the ticket's preference** — the in-SQL `auth.uid()` binding
  and `is_admin` re-checks are now live, defence in depth). `?actor=` gone; `/admin` page
  gates on the session (401/403).

**Tests (task 7)**
- `src/lib/server/session.test.ts` (helpers/guards) + `src/lib/server/routes.test.ts`
  (route golden paths with a mocked user client): 401 unauth on all 8 mutation entry
  points; place→200 / claim→200 / bid→200 / checks→200 / signup→201; body-claimed
  `user_id` never reaches the RPC (session wins); RPC `forbidden` → 403; admin non-admin →
  403 without RPC, admin → 200 with `p_admin_id = session id`.
- `vitest.config.ts`: aliased `$app/env/private` to `test/env-stubs.ts` so route modules
  import cleanly under vitest (no SvelteKit plugin in unit tests).
- **92 tests pass (was 61); `npm run check` 0 errors, 0 warnings.**

### Live verification (local stack)

- **`docs/tickets/verification/013.sql` written and run clean** after `supabase db reset`
  (and re-run once to prove re-runnability; it cleans up after itself). Checks:
  sign_up grants (authenticated-only), sign_up binds to `auth.uid()` + starter grant +
  owned home base, double sign-up refused, service-key path keeps legacy stub behavior,
  and the dormant RPC bindings exercised as `authenticated` via
  `request.jwt.claims` + `set role`: cross-user place → `forbidden`, self place → 200,
  reclaiming another's pixel → `not_your_pixel` (note: reclaim's ownership check reports
  `not_your_pixel`, not `forbidden`), own reclaim → 200.
- **Magic-link E2E end-to-end locally:** POST `/api/auth/signin` → email landed in
  **Mailpit** (`http://127.0.0.1:55424`, web UI; JSON API at `/api/v1/messages`) → clicked
  the verify link → `/auth/confirm` exchanged the PKCE code and set the session cookie →
  `/api/me` authenticated → `/api/signup` created profile + home base → place/reclaim/income/
  onboarding-check all 200 with the session cookie → unauthenticated pixel POST 401 →
  admin params 403 as non-admin, 200 after `is_admin = true` → `/admin` 200 as admin.
  No docker services added; Mailpit was already part of the local stack.
- **Config changes (`supabase/config.jsonc`):** added `http://127.0.0.1:5173` and
  `http://localhost:5173` to `auth.additional_redirect_urls`; raised
  `auth.rate_limit.email_sent` 2 → 50 (local playtesting only; the runbook's two-account
  tour would exhaust 2/hour).
- **Gotcha documented in the runbook:** GoTrue v2.199's generated allowlist does not match
  `localhost`-host links here — magic links must be requested from
  **`http://127.0.0.1:5173`** (loopback-IP hosts are always accepted; `localhost` was
  silently falling back to `site_url`). Playtesters should open the dev server by IP.
- E2E fixture accounts were cleaned up afterwards; `pixel_ink_cost` restored to 1.

### Docs
- `docs/design/playtest-runbook.md`: new §1.5 "Sign in" (magic-link steps, Mailpit
  retrieval, the 127.0.0.1-not-localhost gotcha, admin promotion SQL); tour step 1 updated.
  PROGRESS.md untouched (manager writes entries).

### Residual notes
- Public read routes (`districts`, `claims` GET, `districts/[id]/state`, `encounters` GET)
  still use the service key — they expose only public data; `state` attaches the wallet
  only for the signed-in session. Worth revisiting if read policies ever tighten.
- `sign_up` keeps its service-key stub path for seeds/tooling by design (migration comment
  documents it).
- Verification of tickets 002–012 scripts against a post-reset DB was not re-run; only
  013.sql is claimed here.