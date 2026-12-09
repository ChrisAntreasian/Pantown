-- ============================================================================
-- Ticket 012 — verification script. Run AFTER `supabase db reset`, as the
-- postgres superuser:
--   docker exec -i supabase_db_inkcity psql -U postgres -d postgres \
--     < docs/tickets/verification/012.sql
-- (or: psql "$DATABASE_URL" -f docs/tickets/verification/012.sql)
--
-- "Runs clean" = every CHECK prints OK and the script ends with
-- VERIFICATION 012: ALL CHECKS PASSED, with no unexpected errors.
--
-- The defect: compute_tax(integer, text) was SECURITY INVOKER + granted to
-- authenticated while calling the revoked get_bank_parameter_integer(text),
-- so a direct authenticated call died with "permission denied". The fix
-- makes compute_tax SECURITY DEFINER with identical semantics.
--
-- RPC-path re-assertion (check 8): place/reclaim tax through the ticket-004
-- RPCs must be unchanged. With seeded percents (5%) and pixel_ink_cost=1,
-- tax floors to 0, so this script temporarily raises pixel_ink_cost to 10
-- (tax then = 5 per operation, observably non-zero) and restores it at the
-- end. Fixtures: one fresh test profile, auto-onboarded by the 003 trigger
-- (starter ink 2000 — plenty for one place + reclaim).
-- ============================================================================

\set ON_ERROR_STOP on

-- ---------------------------------------------------------------------------
-- fixtures
-- ---------------------------------------------------------------------------
insert into auth.users (id, email, email_confirmed_at, confirmation_token,
                        recovery_token, email_change_token_new,
                        email_change, email_change_token_current,
                        reauthentication_token, phone_change, phone_change_token)
values ('00000000-0000-4000-8000-0000000000c1', 'verify-012-a@example.test',
        now(), '', '', '', '', '', '', '', '');

-- profile row fires the 003 onboarding trigger (starter ink + tokens)
insert into public.profiles (id, display_name)
values ('00000000-0000-4000-8000-0000000000c1', 'Verifier 012 A')
on conflict (id) do nothing;

-- ---------------------------------------------------------------------------
-- 1. grants + security clause are as intended (superuser, pg_catalog reads):
--    compute_tax -> EXECUTE for authenticated only (not anon, not public),
--    prosecdef = true (SECURITY DEFINER), and get_bank_parameter_integer
--    remains revoked from authenticated, anon, public (and service_role).
-- ---------------------------------------------------------------------------
do $$
declare
  v_procdef record;
begin
  if not has_function_privilege('authenticated', 'public.compute_tax(integer, text)', 'EXECUTE') then
    raise exception 'CHECK FAILED [1]: authenticated lost EXECUTE on compute_tax';
  end if;
  if has_function_privilege('anon', 'public.compute_tax(integer, text)', 'EXECUTE') then
    raise exception 'CHECK FAILED [1]: anon unexpectedly can execute compute_tax';
  end if;
  if has_function_privilege('public', 'public.compute_tax(integer, text)', 'EXECUTE') then
    raise exception 'CHECK FAILED [1]: PUBLIC unexpectedly can execute compute_tax';
  end if;

  select p.prosecdef, p.proconfig
    into v_procdef
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where p.oid = 'public.compute_tax(integer, text)'::regprocedure;
  if not v_procdef.prosecdef then
    raise exception 'CHECK FAILED [1]: compute_tax is not SECURITY DEFINER';
  end if;
  if v_procdef.proconfig is null
     or v_procdef.proconfig <> array['search_path=public, pg_temp'] then
    raise exception 'CHECK FAILED [1]: compute_tax lost pinned search_path: %', v_procdef.proconfig;
  end if;

  -- helper stays server-side only
  if has_function_privilege('authenticated', 'public.get_bank_parameter_integer(text)', 'EXECUTE')
     or has_function_privilege('anon', 'public.get_bank_parameter_integer(text)', 'EXECUTE')
     or has_function_privilege('public', 'public.get_bank_parameter_integer(text)', 'EXECUTE')
     or has_function_privilege('service_role', 'public.get_bank_parameter_integer(text)', 'EXECUTE') then
    raise exception 'CHECK FAILED [1]: get_bank_parameter_integer grants were broadened';
  end if;
  raise notice 'OK [1]: compute_tax DEFINER + search_path pinned, authenticated-only; helper still revoked';
end;
$$;

-- ---------------------------------------------------------------------------
-- 2–5. the defect itself: as `authenticated`, compute_tax(100, 'place') must
--      return floor(100 * place_tax_percent / 100) with no permission error;
--      same for 'reclaim'; negative amount and unknown kind still raise with
--      the original messages. (This is the exact repro from the ticket.)
--      Role switch persists for the following statements; reset at the end.
-- ---------------------------------------------------------------------------
set role authenticated;

do $$
declare
  v_pct integer;
  v_got integer;
begin
  select value_integer into v_pct from public.bank_parameters where key = 'place_tax_percent';
  v_got := public.compute_tax(100, 'place');
  if v_got <> 100 * v_pct / 100 then
    raise exception 'CHECK FAILED [2]: place tax % <> expected %', v_got, 100 * v_pct / 100;
  end if;
  select value_integer into v_pct from public.bank_parameters where key = 'reclaim_tax_percent';
  v_got := public.compute_tax(100, 'reclaim');
  if v_got <> 100 * v_pct / 100 then
    raise exception 'CHECK FAILED [3]: reclaim tax % <> expected %', v_got, 100 * v_pct / 100;
  end if;
  raise notice 'OK [2/3]: authenticated compute_tax(100, place/reclaim) returns seeded percents (no permission error)';
end;
$$;

do $$
begin
  begin
    perform public.compute_tax(-1, 'place');
  exception when others then
    if sqlerrm like 'compute_tax: amount must be non-negative%' then
      raise notice 'OK [4]: negative amount still raises (authenticated)';
      return;
    end if;
    raise;
  end;
  raise exception 'CHECK FAILED [4]: negative amount did not raise';
end;
$$;

do $$
begin
  begin
    perform public.compute_tax(100, 'vandalism');
  exception when others then
    if sqlerrm like 'compute_tax: unknown tax kind%' then
      raise notice 'OK [5]: unknown kind still raises (authenticated)';
      return;
    end if;
    raise;
  end;
  raise exception 'CHECK FAILED [5]: unknown kind did not raise';
end;
$$;

reset role;

-- ---------------------------------------------------------------------------
-- 6. anon is denied compute_tax at execution time, not just by grant row
--    (belt and braces: switch to anon, expect the permission-denied error).
-- ---------------------------------------------------------------------------
set role anon;
do $$
begin
  begin
    perform public.compute_tax(100, 'place');
  exception when insufficient_privilege then
    raise notice 'OK [6]: anon denied compute_tax (permission denied at execution)';
    return;
  end;
  raise exception 'CHECK FAILED [6]: anon could execute compute_tax';
end;
$$;
reset role;

-- ---------------------------------------------------------------------------
-- 7. tax semantics unchanged at non-multiples: floor division holds.
--    compute_tax(105, 'place') = floor(105 * 5 / 100) = 5 (superuser; math
--    path identical, floor is what the TS preview mirrors).
-- ---------------------------------------------------------------------------
do $$
declare
  v_pct integer;
  v_got integer;
begin
  select value_integer into v_pct from public.bank_parameters where key = 'place_tax_percent';
  v_got := public.compute_tax(105, 'place');
  if v_got <> floor(105 * v_pct / 100.0)::integer then
    raise exception 'CHECK FAILED [7]: % <> floor division of 105 * % / 100', v_got, v_pct;
  end if;
  raise notice 'OK [7]: floor division semantics unchanged (105 @ %%% -> %)', v_pct, v_got;
end;
$$;

-- ---------------------------------------------------------------------------
-- 8. RPC-path re-assertion (ticket 004): with seeded percents (5%) and
--    pixel_ink_cost=1, tax floors to 0. Raise pixel_ink_cost to 10 and both
--    tax percents to 50 (the ticket-004 observability setup) so tax is
--    5 per operation, place then reclaim through place_pixel /
--    reclaim_pixel, assert ledger tax rows + wallet math, then restore.
-- ---------------------------------------------------------------------------
update public.bank_parameters set value_integer = 10 where key = 'pixel_ink_cost';
update public.bank_parameters set value_integer = 50 where key in ('place_tax_percent', 'reclaim_tax_percent');

do $$
declare
  v_district uuid := (select id from public.districts where name = 'MVP Plaza');
  v_a uuid := '00000000-0000-4000-8000-0000000000c1';
  v_cost integer;
  v_place_tax integer;
  v_ink0 integer;
  v_ink1 integer;
  v_ink2 integer;
  r_place jsonb;
  r_reclaim jsonb;
  n_place_tax int;
  n_reclaim_tax int;
begin
  select value_integer into v_cost from public.bank_parameters where key = 'pixel_ink_cost';
  v_place_tax := v_cost * 50 / 100; -- 10 * 50% = 5
  if v_place_tax <= 0 then
    raise exception 'CHECK FAILED [8]: test setup — tax must be > 0';
  end if;

  select ink into v_ink0 from public.wallets where profile_id = v_a;

  r_place := public.place_pixel(v_a, v_district, 8, 8, '00ff88');
  if not (r_place->>'success')::boolean then
    raise exception 'CHECK FAILED [8]: place failed: %', r_place;
  end if;
  if (r_place->>'tax')::integer <> v_place_tax then
    raise exception 'CHECK FAILED [8]: place tax % <> %', r_place->>'tax', v_place_tax;
  end if;

  select ink into v_ink1 from public.wallets where profile_id = v_a;
  if v_ink1 <> v_ink0 - v_cost - v_place_tax then
    raise exception 'CHECK FAILED [8]: wallet after place % <> %', v_ink1, v_ink0 - v_cost - v_place_tax;
  end if;

  select count(*) into n_place_tax from public.ledger
   where profile_id = v_a and currency = 'ink' and direction = 'debit'
     and fee_kind = 'place_tax' and amount = v_place_tax
     and ref_x = 8 and ref_y = 8;
  if n_place_tax < 1 then
    raise exception 'CHECK FAILED [8]: place tax ledger row missing';
  end if;

  r_reclaim := public.reclaim_pixel(v_a, v_district, 8, 8);
  if not (r_reclaim->>'success')::boolean then
    raise exception 'CHECK FAILED [8]: reclaim failed: %', r_reclaim;
  end if;
  if (r_reclaim->>'tax')::integer <> v_place_tax then
    raise exception 'CHECK FAILED [8]: reclaim tax % <> %', r_reclaim->>'tax', v_place_tax;
  end if;

  select ink into v_ink2 from public.wallets where profile_id = v_a;
  -- net: place paid cost+tax, reclaim refunded cost-tax
  if v_ink2 <> v_ink0 - 2 * v_place_tax then
    raise exception 'CHECK FAILED [8]: net wallet % <> % (place+reclaim tax not double-charged correctly)',
      v_ink2, v_ink0 - 2 * v_place_tax;
  end if;

  select count(*) into n_reclaim_tax from public.ledger
   where profile_id = v_a and currency = 'ink' and direction = 'debit'
     and fee_kind = 'reclaim_tax' and amount = v_place_tax
     and ref_x = 8 and ref_y = 8;
  if n_reclaim_tax < 1 then
    raise exception 'CHECK FAILED [8]: reclaim tax ledger row missing';
  end if;
  raise notice 'OK [8]: place/reclaim tax through 004 RPCs unchanged (cost %, tax % per op, net -%)',
    v_cost, v_place_tax, 2 * v_place_tax;
end;
$$;

-- ---------------------------------------------------------------------------
-- cleanup: restore tunables, clear the test pixel. (Ledger rows are
-- append-only by design — the fixture profile and its rows stay, matching
-- the ticket-004 cleanup convention.)
-- ---------------------------------------------------------------------------
do $$
declare
  n int;
begin
  delete from public.pixels where owner_profile_id = '00000000-0000-4000-8000-0000000000c1';
  get diagnostics n = row_count;
  update public.bank_parameters set value_integer = 1  where key = 'pixel_ink_cost';
  update public.bank_parameters set value_integer = 5  where key in ('place_tax_percent', 'reclaim_tax_percent');
  raise notice 'cleanup: removed % test pixel(s), tunables restored (10/50/50 -> 1/5/5)', n;
end;
$$;

\echo VERIFICATION 012: ALL CHECKS PASSED