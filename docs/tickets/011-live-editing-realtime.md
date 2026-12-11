---
id: 011
title: Live editing (post-MVP phase 1) — realtime tile broadcast over the per-cell commit RPCs, "building together now" energy
status: done
created: 2026-12-09
depends-on: [004, 019]
user-gated: false
---

# Live editing — the city paints together, now

## Brief
Add realtime presence to the canvas so players see each other's paint happen live — the
"building together now" energy that keeps interest in a game with no graphics. This is the
first post-MVP phase, committed early (design decision, `architecture.md` §B). Finished =
two players painting the same district see each other's cells appear within ~1–2s, with
conflicts still resolved atomically by the existing commit RPCs.

## Context (measured)
- Depends on 004: per-cell commit RPCs + tile versions were built live-edit-ready
  deliberately — every paint is already an atomic validated transaction.
- (2026-12-12, manager) Added 019 to depends-on: PR #7 reworked the paint/commit UI flow
  (soft-edit buffer committing through the same per-cell RPCs). This ticket's optimistic
  paint → commit → reconcile layer should build on the post-019 edit path, not the old
  immediate-commit flow.
- Decision (`architecture.md` §B, `concept.md` §9): live editing wanted; MVP may ship
  without it but it's committed early. Adding live = **adding a realtime transport, not a
  redesign**. Polling (ETag/version) remains the fallback/compat path.
- Pacing in live mode stays economic: place tax + ink rates are the brake, not cooldowns.
  Cooldowns may exist later as bank parameters if needed.

## Task
1. Realtime transport: subscribe clients to district-scoped tile version updates
   (Supabase Realtime or equivalent); on change, re-fetch tile image (ETag-aware).
2. Client live layer: optimistic local paint → commit via existing RPC → reconcile with
   server version; handle "occupied" conflicts gracefully (cell reverts + toast).
3. Optional presence (decide during spike): lightweight "N painters in this district"
   indicator; no cursor-tracking complexity in v1.
4. Fallback: if realtime unavailable, polling resumes automatically (no broken state).
5. Load check: a district with several simultaneous painters — commits stay atomic, no
   double-spend of ink, versions monotonic.
6. Verification: two simulated clients paint adjacent + same cells; outcomes match
   server truth; latency acceptable on mobile network profile.

## Acceptance criteria
- Two browsers paint the same district; each sees the other's cells within ~2s.
- Same-cell race: exactly one commit wins; loser's ink + tax refunded (same semantics
   as 004's SQL test, now over the wire).
- Polling fallback works with realtime disabled.
- `npm run check` green.

## Constraints
- No change to commit semantics — RPCs from 004 stay the single source of truth.
- No client-trusted state; optimistic UI only, server reconciles.
- Keep it district-scoped; global firehose subscription is a later optimization.

## Out of scope
- Cursors/presence avatars (maybe later). Voice/chat. Mobile push notifications of
  activity (separate ticket). Cooldown-as-parameter pacing (bank tuning, not code).

## Report — 2026-12-14

**Status: done** — branch `ticket/011-live-editing-realtime` (commit `6acaea7`), PR
[ChrisAntreasian/Pantown#9](https://github.com/ChrisAntreasian/Pantown/pull/9) against `main`.

### What was built
- **Transport** (`architecture.md` §B, Supabase Realtime — no new deps; `@supabase/supabase-js`
  was already present). Migration `20261214120000_realtime_pixels.sql`: `pixels` →
  `REPLICA IDENTITY FULL` (DELETE events carry the old row) + idempotent
  `supabase_realtime` publication membership. Applied via `npx supabase db reset`; verified
  in `psql` (publication member, `relreplident = f`).
- **`src/lib/live.ts`** (pure): district filter, live-status model (`off`/`connecting`/
  `live`/`polling`), server-wins soft-buffer prune built on ticket 019's edit buffer —
  stolen cells revert with toast wording, our own pending place survives while the cell is
  still empty-or-ours, reclaim kept while still ours.
- **`src/lib/districtLive.ts`**: district-scoped manager (`district:<id>` channel,
  `postgres_changes` on `public.pixels` filtered `district_id=eq.<id>`), burst coalescing
  (120ms), presence track → "N painters here" (task 3 — chose the lightweight count, no
  cursors), 8s watchdog → `polling`, idempotent teardown, injectable client seam → 12 new
  unit tests across `live.test.ts` + `districtLive.test.ts`.
- **Clients re-fetch truth, never trust payloads**: realtime change → re-fetch
  `/api/districts/[id]/pixels` → repaint + reconcile edit buffer. Commit RPCs from 004
  remain the single authority; optimistic UI only (constraint honoured).
- **UI**: HexPlane live feed per selected district + live/painters badge in edit and
  district panels; canvas page `DistrictFeed` live layer (instant refresh; 4s ETag poll
  keeps running underneath) + live chip in the statusbar. Env: `PUBLIC_SUPABASE_URL` /
  `PUBLIC_SUPABASE_ANON_KEY` (public by design; anon key only) in `src/env.ts` +
  `.env.example`.

### Verification (task 5 + 6, over the wire)
`test/live-verification.mjs` — re-runnable (picks free cells each run), 4 real signed-up
clients + anon watcher, RPC commits against the local 554xx stack. **ALL PHASES PASSED**:
- Two-client adjacent paint: every cell reached the watcher in **~400ms** steady state
  (budget 2000ms).
- Same-cell race: exactly one winner; loser ink+tax fully refunded (1992 → 1992), winner
  charged exactly once — 004's SQL-test semantics over the wire.
- Load: 4 painters × 8 cells = 32 concurrent commits — all succeed, each wallet delta ==
  RPC-reported spends (no double-spend), all 32 broadcast < 2s, versions monotone
  (fresh = 1; repaint bumps +1).
- Fallback: realtime container stopped → subscription never reports live, REST data plane
  stays readable; container restarted after (only `docker stop/start` on the realtime
  container — never `supabase stop`).
- Gates: `npm run check` 0 errors/0 warnings; `npm test` 249 tests / 21 files pass.

### Findings worth keeping
- **Silent socket death is real**: with the realtime container stopped, phoenix emitted no
  status transition within 20s (the socket can hang without erroring). Mitigation built in:
  HexPlane runs an **unconditional 15s safety-net re-fetch** regardless of status, and the
  canvas page's 4s poll never stops — a dead channel degrades, never breaks (task 4).
- **First-broadcast-after-idle quirk**: the first WAL event after an idle period or fresh
  subscription can be dropped/delayed by the local realtime server (observed twice in
  testing; steady-state is fine). Bounded staleness via the poll/safety-net above; noted
  for whoever picks up global-firehose or presence-heavy work later.
- supabase-js v2.120 ignores a `realtime.endpoint` override (RealtimeClient always gets the
  project URL) — that's why phase 4 stops the container instead of pointing at a dead port.

*(Progress-log entry intentionally not written: this worker's path containment allowed only
the worktree + this ticket file. Manager: please add the PROGRESS.md line.)*

### Flags
- No new npm dependencies. No change to commit semantics or RLS. `supabase/config.jsonc`
  untouched (realtime was already enabled; only publication membership was missing, which
  the migration fixes idempotently). Dev servers: none left running; local Supabase stack
  left up on 554xx as found.