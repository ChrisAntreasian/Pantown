---
id: 011
title: Live editing (post-MVP phase 1) — realtime tile broadcast over the per-cell commit RPCs, "building together now" energy
status: open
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