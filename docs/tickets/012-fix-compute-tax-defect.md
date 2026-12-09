---
id: 012
title: Fix compute_tax permission defect — INVOKER function granted to authenticated calls a revoked helper
status: open
created: 2026-12-09
depends-on: []
user-gated: false
---

# compute_tax permission defect fix

## Brief
Flagged in the ticket 005 report and **reproduced 2026-12-09**: `public.compute_tax(integer, text)`
is SECURITY INVOKER but is granted to `authenticated` (migration `20261209120200`, line 418), and it
internally calls `public.get_bank_parameter_integer(text)` whose EXECUTE was **revoked** from
`authenticated` (same migration, line 406). A direct call as an authenticated role fails:

```
set role authenticated; select public.compute_tax(100, 'place');
ERROR:  permission denied for function get_bank_parameter_integer
```

Currently latent — every player-facing RPC is SECURITY DEFINER and the client tax preview mirrors
the math in TS (`src/lib/canvas.ts`) — but it is a landmine for any future direct call.
Finished = a new migration makes `compute_tax` work for authenticated callers **without** broadening
the revoked-helper surface, plus verification SQL and a report.

## Context (measured)
- Repro command above, run via `docker exec supabase_db_inkcity psql` as `authenticated` (2026-12-09).
- Audit of `20261209120200_bank_wallet_functions.sql`: `compute_tax` is the ONLY invoker-permitted
  function calling a revoked helper. `get_wallet`/`get_ledger` are invoker but don't call it;
  `onboard_new_player`, `buy_ink`, `admin_set_parameter` are all SECURITY DEFINER.
- Chosen fix: `CREATE OR REPLACE FUNCTION public.compute_tax ... SECURITY DEFINER`, keeping
  `stable` + pinned `search_path = public, pg_temp` and the identical body (integer floor division,
  same error messages) from `20261209120200` lines ~49–74. It is a pure read-only parameter helper;
  DEFINER is the repo's established pattern for parameter access.
- Rejected alternative: re-granting EXECUTE on `get_bank_parameter_integer` to `authenticated` —
  that broadens a deliberately-revoked surface for no benefit.

## Task
1. New migration (e.g. `supabase/migrations/20261209XXXXXX_fix_compute_tax_security.sql`):
   `create or replace function public.compute_tax(p_amount integer, p_kind text) returns integer
   language plpgsql stable security definer set search_path = public, pg_temp` with the same body
   as 20261209120200 (floor division `p_amount * v_percent / 100`; same raises for negative amount
   and unknown kind).
2. Grants unchanged: `compute_tax` stays granted to `authenticated`; do NOT touch
   `get_bank_parameter_integer` grants.
3. `docs/tickets/verification/012.sql`: as `authenticated`, `compute_tax(100,'place')` returns the
   floor of the seeded `place_tax_percent`; negative amount and unknown kind still raise; `anon`
   still denied; re-assert a place/reclaim tax through the 004 RPC path unchanged.
4. Write a `## Report` section on this ticket; set frontmatter `status: done` only if everything
   above passes.

## Acceptance criteria
- `set role authenticated; select public.compute_tax(100, 'place');` → integer, no permission error.
- Verification `012.sql` passes clean (apply via the running local stack or `supabase db reset`).
- `npm run check` → 0 errors; `npm test` → all passing (57+ at time of writing).
- `get_bank_parameter_integer` remains revoked from `authenticated`, `anon`, `public`.

## Constraints
- Do not re-grant `get_bank_parameter_integer`. Do not change tax semantics. Do not touch other
  functions or the TS-side tax preview (it mirrors floor division already).
- Do not edit `docs/handoffs/PROGRESS.md` — the manager writes progress entries.

## Out of scope
- Broader grants-model audit (this is the only measured instance; a full audit can be a later
  ticket if desired).
- Any player-facing behavior change (there is none — this removes a latent failure).