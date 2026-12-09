---
id: 003
title: Bank & wallet RPCs — signup grant, buy_ink, balance reads, admin parameter updates (all SECURITY DEFINER + audited)
status: done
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

## Report — 2026-12-09

status: **done** — all five RPCs implemented, documented verification SQL passes clean (happy + failure paths), gates green.

### What shipped
- `supabase/migrations/20261209120200_bank_wallet_functions.sql`:
  - `profiles.is_admin` boolean (default false; promotion is service-role, ticket 010 territory).
  - `onboard_new_player(uuid)` — SECURITY DEFINER, wired as an AFTER INSERT trigger on `public.profiles` (not auth.users — ledger/wallet FK to profiles); credits starter ink+tokens from `bank_parameters`; one `grant` ledger row per currency; idempotent via ledger grant-row check (`already_onboarded` rejection). Execute revoked from anon/authenticated/service_role — server-side only.
  - `buy_ink(uuid, integer, text)` — SECURITY DEFINER; atomic balance guard inside the UPDATE…WHERE (race-safe, no overdraft); price from `ink_buy_price_tokens`; two `buy` ledger rows; rejects invalid amounts/tiers, insufficient funds, unknown wallet.
  - `get_wallet(uuid)` / `get_ledger(uuid, limit)` — SECURITY **INVOKER** on purpose: 002's RLS policies already scope both tables to the caller's own row, so invoker = RLS does the scoping (no leak path, no duplicated auth check). Ledger limit clamped 1–500.
  - `admin_set_parameter(uuid, text, integer)` — in-SQL `is_admin` check, integer-typed parameters only, rejects unknown keys, writes `admin_audit_log`.
  - `compute_tax(integer, text)` — place/reclaim tax % from `bank_parameters`, integer floor division; unit-verified.
  - Helper `get_bank_parameter_integer(text)` — raises on missing/non-integer parameter (money math never sees NULL).
- `docs/tickets/verification/003.sql` — 11 check groups, self-cleaning fixtures; run after `supabase db reset`.

### Fixes made to the interrupted partial work (kept, then repaired)
1. **Migration didn't apply:** `raise exception` inside a CASE expression is a statement, not an expression — `compute_tax` rewritten to if/elsif/else. `supabase db reset` initially failed on this.
2. **`format('no parameter named %', …)`** — bare `%` is not a format specifier ("unterminated format() type specifier"); changed to `%s`. This had made check 8 abort.
3. **Grants leak (security):** Supabase default privileges grant EXECUTE on public functions directly to `anon`/`authenticated`/`service_role` at creation, so `revoke … from public` left anon able to execute every RPC (verification proved it: anon successfully bought ink). Now revoked explicitly per role; anon gets nothing, `onboard_new_player`/helper revoked from authenticated too.
4. **Identity binding added:** the ticket signatures pass `user_id`/`admin_id` from the caller, which would be client-trusted ownership (AGENTS.md: no client-trusted ownership). `buy_ink` and `admin_set_parameter` now reject with `forbidden` when `auth.uid()` (JWT) is set and differs from the passed id; superuser/service contexts (auth.uid() NULL — triggers, migrations, verification) are unaffected. Verification covers this.
5. **Verification script:** `expect_failure` helper's `when raise_exception then raise` clause swallowed expected failures (plain RAISE uses the same errcode) — removed; `ON_ERROR_STOP` flipped to `on` so the final "ALL CHECKS PASSED" echo is honest; cleanup now clears `bank_parameters.updated_by` stamped by the admin happy-path (FK blocked profile deletion).

### Gates run
- `supabase db reset` (ports 554xx stack): all 3 migrations apply clean.
- `docs/tickets/verification/003.sql` via psql, `ON_ERROR_STOP on`: exit 0, every check prints OK, ends `VERIFICATION 003: ALL CHECKS PASSED`. Covers: onboard amounts/ledger/idempotency; buy_ink happy path, overdraft (nothing changed), invalid amounts; compute_tax (seed percents, floor, zero, unknown kind); admin denied/unknown-key/happy/restore; read helpers; RLS scoping as authenticated; anon + client-callable-onboard denial; identity-binding `forbidden`.
- `npm run check`: 0 errors, 0 warnings. `npm test`: 1 file, 1 test passed.

### Divergences / notes
- Verification expected results are read from `bank_parameters` rows, not hard-coded, but two assertions do assume the seeded 2000/100/50-token balances implicitly via `100 - 5*v_price` and `2000 + 5`; harmless today, would need touching if seeds change materially.
- Design divergence documented in the migration header: onboard is a profiles trigger (ticket 002 shipped no admin mechanism, so `is_admin` was added here).
- `docs/KICKOFF.md` left untracked/untouched per manager instruction.

### Commits
- see progress log entry / `git log` (this report committed together with the fix pass).