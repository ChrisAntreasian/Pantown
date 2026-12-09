---
id: 013
title: Session auth — magic-link sign-in, session-bound identity on API routes, user-token RPC calls (fixes review B1/M1)
status: open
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