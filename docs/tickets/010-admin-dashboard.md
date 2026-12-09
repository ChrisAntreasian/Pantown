---
id: 010
title: Admin dashboard — bank parameter editor, ledger view, audit log, encounter scheduler, boss-event trigger
status: in-progress
created: 2026-12-09
depends-on: [003, 008, 009]
user-gated: false
---

# Admin dashboard — banker controls in one place

## Brief
Build the admin surface that makes "banker controls" real: edit bank parameters, view the
ledger, read the audit log, schedule encounters, and trigger boss events — all through the
audited admin RPCs. Finished = an admin can tune any rate, inspect money movement, see
every privileged action, and schedule encounters/boss events from a mobile-compatible
dashboard.

## Context (measured)
- Depends on 003 (parameter/ledger RPCs) + 008 (encounter engine) + 009 (boss event RPC).
- Principle (`concept.md` principle 13): banker controls are extensible — the dashboard
  should render parameters from `bank_parameters` generically (new parameter = new row,
  no dashboard code change).
- Every admin action writes `admin_audit_log` (002/003).
- Pattern reference: Color Registry admin dashboard (`Sites/Colors/src/lib/admin.ts`,
  routes) — reuse the *shape* (RPC-backed, audit-logged), not the code.

## Task
1. Parameters view: list `bank_parameters` with current values + descriptions; admin edit
   via `admin_set_parameter` (003); render generically from the registry (extensible).
2. Ledger view: filterable ledger explorer (by player, fee_kind, date) — read-only.
3. Audit log view: `admin_audit_log` timeline (who did what, when).
4. Encounter scheduler: list encounters (state/target/window), create a commission instance
   as data (008), and trigger `schedule_boss_event` (009) with announcement preview.
5. Access control: dashboard routes gated to admins (server-side check, not just UI hiding).
6. Mobile-compatible layout (admin may be on a phone).

## Acceptance criteria
- Admin can change a parameter and see it take effect (e.g. tax % changes a place cost).
- Ledger + audit views render real rows; non-admins get denied (server-side).
- Scheduling a commission/boss event from the UI creates the encounter correctly.
- `npm run check` green.

## Constraints
- No hard-coded parameter list in the UI — render from the registry.
- All mutations via existing audited admin RPCs; dashboard adds no new privileged writes.
- Server-side admin gating.

## Out of scope
- New admin capabilities beyond parameters/ledger/audit/encounters (future).
- Player-facing analytics. Public statistics pages (maybe later).