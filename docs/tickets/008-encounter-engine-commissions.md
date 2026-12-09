---
id: 008
title: Encounter engine v1 — encounter definitions + scheduler + commission primitive (district pattern detection → grant), one authored commission
status: in-progress
created: 2026-12-09
depends-on: [004]
user-gated: false
---

# Encounter engine v1 — commissions prove the extensibility model

## Brief
Build the generic encounter machinery with ONE encounter type wired end-to-end:
commissions/objectives (a designed district composition that pays out on detection).
Finished = an encounter can be defined as data (type + params + schedule + target), the
scheduler activates/resolves it, a commission's pattern is detected server-side at
district level, and a reward is granted via the ledger. At least one authored commission
ships.

## Context (measured)
- Depends on 002 (encounters table) + 003 (wallets/grants) + 004 (pixels to detect).
- Design (`encounters.md` §1, §3): encounters are tables + parameters + scheduler; generic
  primitives `grant`, `transform`, `allow-rule`, `contest`, `commission`, `auction`. The
  app must NOT branch on encounter names. New instance of a type = pure data.
- MVP ships the `commission` primitive + `grant` payout only. Other primitives stubbed or
  deferred (boss=009, auction=007, allow-rule/contest=post-MVP).
- Detection runs at district level (cheap pattern queries over pixels).

## Task
1. Encounter lifecycle: states scheduled → active → resolved; scheduler transitions on
   starts_at/ends_at (Supabase scheduled function / pg_cron); resolution idempotent.
2. `commission` handler: given params (target district, pattern spec, reward), detect the
   composition over `pixels` server-side; on match, `grant` reward via ledger; mark resolved.
3. Pattern-spec format: document a small declarative format (e.g. required colors +
   relative positions/regions within the district) — keep it verifiable, not arbitrary.
4. Author ≥1 commission (tie to a home-base improvement objective from 006 if convenient —
   coordinate, don't fork detection logic).
5. UI: active-encounters display (announcement, target district, progress/requirements),
   commission completion feedback. Mobile-first.
6. Verification: seed a matching district pattern → commission resolves + grants once;
   non-matching → no grant; re-run resolver → no double-grant.

## Acceptance criteria
- Verification SQL: matching pattern grants reward exactly once; resolver idempotent;
  encounter state transitions correctly.
- ≥1 authored commission is completable in-app.
- Adding a SECOND commission instance is pure data (no code change) — demonstrate it.
- `npm run check` green.

## Constraints
- Server-side detection only; no client-trusted completion.
- Data-driven definitions; app never switches on encounter names.
- Rewards via ledger/parameters, not hard-coded.

## Out of scope
- Boss/god-mode transform (009). Purge/allow-rule (post-MVP E4). PvP contest (post-MVP E3).
- Multi-district / stitched encounters (reserve).