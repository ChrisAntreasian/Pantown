---
id: 009
title: Boss event — admin adversary using reserved black/white god-mode ink to transform a district (scheduled, announced, audit-logged)
status: done
created: 2026-12-09
depends-on: [008]
user-gated: false
---

# Boss event — the dramatic adversary

## Brief
Implement the admin adversary: a scheduled, announced event where god-mode ink (reserved
black & white) transforms a district — the only sanctioned way player ink is altered
removal-wise. Finished = an admin schedules a boss event, it activates on schedule, applies
a black/white transformation to a target district within an allow-rule window, is fully
audit-logged, and resolves cleanly.

## Context (measured)
- Depends on 008 (encounter engine + scheduler + transform primitive) + 004 (pixels,
  black/white reservation) + 002 (encounters, audit log).
- Rules (`concept.md` principle 11, §5; `encounters.md` E2): black & white reserved for
  banker/god mode; boss events are **named, scheduled, telegraphed, audit-logged — never
  arbitrary unilateral edits**. Boss ink may remove/overwrite player ink ONLY within the
  event window (the `allow-rule` primitive, scoped + time-boxed).
- Middle-grey canvas makes black/white visually unmistakable.

## Task
1. `boss` encounter type: params = target district(s), transformation spec (which cells
   become black/white / get cleared), window (start/end), announcement text, stakes.
2. `transform` primitive within the boss window: god-mode ink can remove/overwrite player
   pixels ONLY while the encounter is active and scoped to its target district(s). Outside
   the window, normal occupancy rules (004) fully apply.
3. Admin RPC `schedule_boss_event(admin_id, params)` — is_admin in-SQL, creates the
   encounter, writes `admin_audit_log`; announcement surfaced to players ahead of time.
4. Scheduler activates the boss event on schedule; transformation applies; event resolves
   (idempotent); ledger/audit rows for the transform + any impacts.
5. UI: countdown/announcement banner, visual transformation of the district (black/white),
   post-event summary. Mobile-first.
6. Verification: boss event outside window cannot touch player pixels; within window it
   transforms target district only; non-target districts untouched; audit log complete;
   re-run resolver doesn't double-apply.

## Acceptance criteria
- Verification SQL: player ink is immutable except inside an active boss window on its
  target district; transform applies once; audit log has schedule + apply + resolve rows.
- Non-admin cannot schedule a boss event (permission-denied jsonb).
- ≥1 authored boss event template exists.
- `npm run check` green.

## Constraints
- Black/white remain unplaceable by normal players (004 rule stands); only god-mode ink
  uses them, only inside a boss window.
- Scheduled + announced + audited — no silent admin edits.
- Server-side transformation; idempotent.

## Out of scope
- Player counter-play / mitigating the boss (design follow-up). PvP battles (post-MVP E3).
- Recurring/rotating boss campaigns (tuning/follow-up).

## Report — 2026-12-09

**status: done** — boss events shipped end-to-end: admin scheduling RPC,
window-bounded allow-rule transform resolver, ledger + audit trail, authored
template, UI banner, verification clean.

### What was built

- **Migration `20261209120800_boss_events.sql`:**
  - `encounters.created_by_admin_id` (additive column, 008 precedent).
  - `validate_boss_params` — structural spec validation (kind=transform, ink
    must be reserved black/white, mode overwrite|clear, required stakes,
    optional affects owners/colors filters).
  - `schedule_boss_event(admin_id, districts[], starts_at, ends_at, params,
    announcement)` — identity binding + in-SQL `is_admin` check (003 pattern);
    rejects blank announcements, past/invalid windows, unknown districts,
    player-color "god" ink, stakes-less specs; writes the encounter +
    `admin_audit_log` row ('schedule_boss_event') atomically.
  - `resolve_boss_event` — the allow-rule lives here: refuses unless
    `state='active'` AND `starts_at <= now() < ends_at`; transforms only
    target-district pixels matching the affects filters; skips god-owned ink;
    `overwrite` repaints in god ink and re-owns to the god-mode actor
    (scheduling admin, fallback earliest admin; encounter fails cleanly with a
    diagnostic if no admin exists); `clear` deletes rows. Impact: one
    `boss_transform` ledger debit per affected non-god pixel (recorded
    `ink_cost`, pixel-ref coords, encounter link) written pre-mutation in the
    same transaction; audit rows 'boss_event_applied' + 'boss_event_resolved';
    `resolved_at` claimed under FOR UPDATE = idempotent.
  - `advance_encounters` extended: activates (generic), resolves commissions,
    resolves bosses, expires ended rows. Transform applies at activation — the
    storm hits when announced; a late/stalled event expires untouched.
  - `get_active_encounters` carries a generic `boss` block (no name branching).
  - Authored template: **The Grey Tide** — clear mode on MVP Plaza, announced
    7 days ahead, stated stakes (acceptance: ≥1 authored template).
  - Grants: scheduling admin-only via in-SQL check (authenticated EXECUTE);
    resolver/spec/validator server-only; service_role keeps on-demand resolve.
- **UI (mobile-first):** landing-page encounters panel renders boss rows as a
  black banner — countdown while scheduled ("The black storm arrives in 7d."),
  live warning + stakes while active, aftermath summary once resolved
  (cells affected / ink lost). Pulse animation honors
  `prefers-reduced-motion`. Visual transformation needs no canvas change: the
  tile renderer draws god ink generically over the middle-grey base, and the
  version-bump trigger makes polled tiles update.
- **`src/lib/encounters.ts`:** `BossInfo`/`BossResult` types + `godInkName`,
  `countdownLabel`, `bossStatusLine`, `bossResultLine` pure helpers; 12 new
  unit tests.
- **Docs:** `docs/design/encounters.md` §5 — boss transform spec v1 (the §3
  contract requires a docs entry per new handler type).

### Gates run

- `docs/tickets/verification/009.sql` after `supabase db reset`: **ALL CHECKS
  PASSED** (11 checks + cleanup) — non-admin denied (permission_denied), bad
  specs rejected, outside-window future AND ended both refuse with pixels
  untouched, ended row expired by sweep, in-window overwrite transforms target
  only (3 cells black, god-owned, bystander untouched, admin-owned ink skipped,
  ledger 3 rows / 8 ink, audit schedule+apply+resolve), re-run no-op, sweep
  applies color-filtered clear boss, authored template valid, feed carries boss
  block, grants split verified via set role.
- Regression: **002–008 all pass clean** after the same reset (002's historical
  cleanup-FK error no longer reproduces either).
- `npm run check`: **0 errors** (2 pre-existing a11y warnings in the untouched
  canvas page). `npm test`: **45 passed** (5 files).
- Live E2E: dev server `/api/encounters` returns the scheduled Grey Tide with
  its boss block.

### Unexpected items / follow-ups

- **Toolchain gotcha:** the agent tool-call serialization mangles a tab
  escape immediately followed by "ink" (tab+ink becomes backslash-l+ink);
  two source files had to be patched via a placeholder/chr-code script.
  Worth knowing for future worker sessions.
- Boss scheduling has **no UI** by design — ticket 010 (admin dashboard) is the
  natural home; the RPC + feed + banner are ready for it.
- The authored Grey Tide targets 'MVP Plaza' by name at migration time; if the
  plaza is renamed the template silently doesn't insert (same pattern as 008's
  Founders' Fountain).
- Player counter-play/mitigation, purge events (E4), and recurring campaigns
  remain out of scope per the ticket.

### Commits

- `27dd88b` mark in-progress
- `a719294` implementation (migration, verification, lib + tests, UI, docs)
- (this commit) report + progress log
