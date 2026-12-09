---
id: 003
title: Bank & wallet RPCs — signup grant, buy_ink, balance reads, admin parameter updates (all SECURITY DEFINER + audited)
status: in-progress
created: 2026-12-09
depends-on: [002]
user-gated: false
---

# Bank & wallet RPCs

## Brief
Implement the first server-side functions on top of ticket 002's schema: signup starter
grant, buying ink from the bank, wallet reads, and admin parameter editing — all
`SECURITY DEFINER`, all re-validating identity/permissions in-SQL, all money movement
writing ledger rows. Finished = documented SQL verification passes for happy + failure paths.

## Context (measured)
- Schema from 002: `wallets`, `ledger` (fee_kind CHECK), `bank_parameters`,
  `admin_audit_log`. No functions exist yet.
- Pattern reference (Color Registry, `Sites/Colors/supabase/migrations/002_marketplace_functions.sql`):
  `RETURNS JSONB`, `LANGUAGE plpgsql SECURITY DEFINER`, jsonb success/error objects,
  inline balance checks. Reuse the shape, not the code.
- MVP rules (`docs/design/mvp.md` §2): starter grant on signup; buy ink at bank prices;
  every rate comes from `bank_parameters` (no hard-coded numbers); banker controls extensible.

## Task
1. `onboard_new_player(user_id)` — credit starter ink + tokens from `bank_parameters`;
   insert ledger `grant` rows; idempotent (reject if wallet already funded). Called from
   auth trigger or signup RPC.
2. `buy_ink(user_id, amount, color_tier)` — debit tokens, credit ink at bank price
   (price lookup from parameters), ledger rows `buy` (token side) + `buy` (ink side);
   reject insufficient funds with error jsonb; atomic.
3. `get_wallet(user_id)` / `get_ledger(user_id, limit)` — read helpers (RLS-friendly).
4. `admin_set_parameter(admin_id, key, value)` — is_admin check in-SQL, update
   `bank_parameters`, write `admin_audit_log`; reject unknown keys.
5. Helper `compute_tax(amount, kind)` reading `bank_parameters` (place/reclaim tax %) —
   used later by 004; define + unit-verify now.

## Acceptance criteria
- Verification SQL (`docs/tickets/verification/003.sql`): onboard credits exactly the
  seeded starter amounts; buy_ink moves tokens↔ink correctly at seeded price; buying
  beyond balance returns error and changes nothing; non-admin calling
  `admin_set_parameter` gets permission-denied jsonb; every success writes ledger rows.
- `npm run check` green.

## Constraints
- No client-trusted amounts; all math server-side; integers only.
- No hard-coded rates — everything from `bank_parameters`.
- Don't touch canvas/pixels (004) or encounters (008).

## Out of scope
- Ink taps / second faucet (event-only, post-MVP). Loans (post-MVP). P2P trading (post-MVP).