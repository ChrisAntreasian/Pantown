---
id: 009
title: Boss event — admin adversary using reserved black/white god-mode ink to transform a district (scheduled, announced, audit-logged)
status: in-progress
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