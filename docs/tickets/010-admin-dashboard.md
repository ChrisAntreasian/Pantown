---
id: 010
title: Admin dashboard — bank parameter editor, ledger view, audit log, encounter scheduler, boss-event trigger
status: done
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

## Report — 2026-12-09

**status: done** — admin dashboard live at `/admin?actor=<uuid>`: generic parameter
editor, ledger explorer, audit timeline, encounter scheduler (commissions + boss
with announcement preview); all mutations through audited admin RPCs, gating is
server-side at page load AND every API route (RPCs re-check in-SQL).

**What shipped**
- `supabase/migrations/20261209120900_admin_encounter_scheduler.sql`:
  `validate_commission_params` (engine-internal, mirrors pattern-spec v1 checks
  from 008) + `admin_schedule_commission` (009 `schedule_boss_event` contract:
  identity binding, in-SQL is_admin check, encounter INSERT + audit row in one
  transaction; MVP rules enforced at the door — exactly one existing target
  district, integer-only reward, valid window). Grants: anon denied,
  authenticated-only, validator server-internal.
- `src/routes/admin/` — `+page.server.ts` server-side gate (403 before render)
  + tabbed dashboard (Parameters / Ledger / Audit / Encounters). Parameters
  render **generically from `bank_parameters`** — no key list in code; integer
  params editable via `admin_set_parameter`, numeric params read-only (the RPC
  is integer-only by design). Ledger: filter by player / fee_kind / date, read-only.
  Scheduler forms serialize via pure helpers; boss form shows a live
  announcement preview styled like the player-facing banner.
- `src/routes/api/admin/{parameters,ledger,audit,encounters,encounters/boss}` —
  all gated server-side (`src/lib/server/admin.ts` checks `profiles.is_admin`
  via the service role before any data leaves or mutation runs); reads of
  ledger/audit/encounters use the service role (002 shipped no client read
  policy on audit — this is the documented path).
- `src/lib/admin.ts` + `src/lib/admin.test.ts` — pure form-serialization/validation
  helpers mirroring the server validators (client-side only; RPCs authoritative).
- Landing page: discreet `admin` footer link carrying the selected dev actor.

**Divergence from ticket context (recorded, did not change "done")**: task 4 says
"create a commission instance as data" but 008 shipped commissions only as
authored migration INSERTs — there was no existing RPC to call. The constraints
("all mutations via audited admin RPCs, no new privileged writes") were honored
by adding ONE new audited admin RPC in a migration (same 003/009 shape) rather
than any direct table write or client-trusted path.

**Admin promotion (bootstrap)**: still a service-role action —
`update public.profiles set is_admin = true where id = '<uuid>'` (no client can
set it; documented in verification/010.sql header). Worth a future ticket if a
self-serve path is wanted.

**Gates**
- `npm run check` — 0 errors (2 pre-existing a11y warnings in canvas viewer).
- `npm test` — 57 passed (was 45; +12 in `src/lib/admin.test.ts`).
- `supabase db reset` clean with the new migration; `verification/009.sql`
  re-run clean; `verification/010.sql` passes all 5 checks + cleanup
  (non-admin denied; 7 bad-spec rejections incl. fractional reward; valid
  commission scheduled + audited + engine-valid via `commission_progress`;
  parameter change took effect — tax 5 -> 10 — and was audited, then restored;
  grants correct).
- Live E2E via dev server: admin gets 200s on all five API routes, non-admin
  gets 403 everywhere (routes AND `/admin` page); POST parameter change,
  POST commission (201) and POST boss (201) created correct encounter rows
  with matching `admin_audit_log` rows. E2E fixtures cleaned afterwards.

**Unexpected / follow-ups worth a ticket**
- No real auth yet, so "admin" = dev-actor picker + service-role promotion;
  when auth lands (011+), the `?actor=` gate should become a session check.
- `jsonb_object_length` does not exist on this stack (PG 17) — used
  `jsonb_object_keys` instead (first-draft migration bug caught by 010.sql).
- Boss `affects` filters (owners/colors) are RPC-capable but not exposed in
  the dashboard form — deliberately left minimal; add when playtesting asks.

**Commits**: `0835670` (in-progress), `43e7bb3` (implementation), report commit follows.