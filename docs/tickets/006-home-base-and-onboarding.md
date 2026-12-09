---
id: 006
title: Home base & onboarding — assign base district at signup, starter flow, single-player improvement objectives v1
status: in-progress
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