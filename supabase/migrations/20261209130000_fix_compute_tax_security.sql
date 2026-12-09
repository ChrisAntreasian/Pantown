-- Ticket 012: fix compute_tax permission defect.
--
-- Defect (measured 2026-12-09): public.compute_tax(integer, text) was created
-- SECURITY INVOKER in 20261209120200 but granted to `authenticated`, while it
-- calls public.get_bank_parameter_integer(text) whose EXECUTE was revoked from
-- authenticated in the same migration. A direct authenticated call failed:
--   set role authenticated; select public.compute_tax(100, 'place');
--   ERROR:  permission denied for function get_bank_parameter_integer
--
-- Fix: make compute_tax SECURITY DEFINER, matching the repo's established
-- pattern for parameter access (onboard_new_player, buy_ink,
-- admin_set_parameter are all DEFINER). Semantics are unchanged:
--   * stable, pinned search_path = public, pg_temp
--   * identical body: integer floor division p_amount * v_percent / 100,
--     same raises for negative amount and unknown tax kind
--   * grants unchanged: still granted to authenticated; anon still denied.
-- get_bank_parameter_integer stays revoked from public/anon/authenticated —
-- we deliberately do NOT re-grant it (that would broaden a revoked surface
-- for no benefit).
--
-- NOTE: create or replace function cannot change the security clause of an
-- existing function, so drop the old signature first. Dropping does not
-- cascade (nothing depends on compute_tax by name at the SQL level; the
-- TS-side tax preview mirrors the math) and grants are re-asserted below
-- because DROP FUNCTION removes them.

drop function if exists public.compute_tax(integer, text);

create or replace function public.compute_tax(p_amount integer, p_kind text)
returns integer
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_percent integer;
begin
  if p_amount < 0 then
    raise exception 'compute_tax: amount must be non-negative, got %', p_amount;
  end if;

  if p_kind = 'place' then
    v_percent := public.get_bank_parameter_integer('place_tax_percent');
  elsif p_kind = 'reclaim' then
    v_percent := public.get_bank_parameter_integer('reclaim_tax_percent');
  else
    raise exception 'compute_tax: unknown tax kind %', p_kind;
  end if;

  return p_amount * v_percent / 100; -- integer floor division
end;
$$;

-- Grants: same surface as 20261209120200 — authenticated only.
revoke all on function public.compute_tax(integer, text) from public, anon;
grant execute on function public.compute_tax(integer, text) to authenticated;
-- get_bank_parameter_integer grants intentionally untouched (still revoked
-- from public, anon, authenticated, service_role).