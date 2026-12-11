-- ============================================================================
-- Ticket 024 (MVP hardening II) — verification script. Run AFTER
-- `supabase db reset` as the postgres superuser:
--   docker exec -i supabase_db_inkcity psql -U postgres -d postgres \
--     < docs/tickets/verification/024.sql
--
-- "Runs clean" = every CHECK prints OK and the script ends with
-- VERIFICATION 024: ALL CHECKS PASSED, with no unexpected errors.
--
-- Covers the DB slice of ticket 024 (migration
-- 20261215120000_mvp_hardening_ii.sql):
--   1. ONE shared commission validator (no engine/door drift); the validator
--      never raises — huge/absurd values come back as messages;
--   2. commission_progress is cast-safe: an authored spec that would have
--      raised 22003 now returns invalid_params, and advance_encounters
--      survives a poisoned row;
--   3. rent accrual: bounded catch-up over unsettled windows, walk stops at
--      contiguous settled history, overlap guard blocks retune double-pay,
--      and a MISSING treasury row raises instead of accruing NULL;
--   4. boss-event deletes no longer forfeit home-base benefits (GUC-gated
--      trigger; reclaim path untouched);
--   5. profiles.is_admin is not readable by client roles; the granted public
--      columns still are; get_onboarding still works under those grants;
--   6. buy_ink: banker-parameterized amount cap + int4-overflow guard return
--      clean errors, normal buys still work;
--   7. get_ledger: p_before_id cursor pages without overlap; new signature
--      granted to authenticated only;
--   8. (CR PR #10 fix pass) validator combined-reward ceiling, boss GUC reset,
--      forfeit-state columns no longer publicly readable + get_onboarding is
--      SECURITY DEFINER, and admin_set_parameter enforces the data-driven
--      min_value_integer floor (0 for the 024 knobs, and generically).
-- ============================================================================

\set ON_ERROR_STOP on

-- ---------------------------------------------------------------------------
-- fixtures: one player (P) through the real signup flow — sign_up() with a
-- session-bound auth.uid() creates the profile, the starter wallet (003
-- trigger) AND the home district the later checks need.
-- ---------------------------------------------------------------------------
insert into auth.users (id, email, email_confirmed_at, confirmation_token,
                        recovery_token, email_change_token_new,
                        email_change, email_change_token_current,
                        reauthentication_token, phone_change, phone_change_token)
values ('00000000-0000-4000-8000-000000000e24', 'verify-024-player@example.test',
        now(), '', '', '', '', '', '', '', '');

select set_config('request.jwt.claims',
                  '{"sub":"00000000-0000-4000-8000-000000000e24"}', false);
select public.sign_up('Verifier 024 Player');
select set_config('request.jwt.claims', '', false);

-- ---------------------------------------------------------------------------
-- 1. ONE shared validator: commission_progress calls
--    validate_commission_params (010's door function, hardened here), and the
--    validator never raises — values that would break ::integer (regex-passing
--    but beyond int4) come back as validation MESSAGES.
-- ---------------------------------------------------------------------------
do $$
declare
  v_def text;
  v_msg text;
begin
  v_def := pg_get_functiondef('public.commission_progress(uuid)'::regprocedure);
  if v_def not like '%validate_commission_params%' then
    raise exception 'CHECK FAILED [1a]: commission_progress no longer calls the shared validator';
  end if;
  raise notice 'OK [1a]: commission_progress uses validate_commission_params';

  -- '99999999999999999999' passes '^[0-9]+$' but ::integer would raise 22003;
  -- the numeric ceiling check must return a message instead.
  v_msg := public.validate_commission_params(
    '{"kind":"composition","zones":[{"zone":"nw","min_cells":{"ff0000":"99999999999999999999"}}],"reward":{"ink":5}}'::jsonb);
  if v_msg is null then
    raise exception 'CHECK FAILED [1b]: validator accepted an over-int4 min_cells value';
  end if;
  raise notice 'OK [1b]: over-int4 min_cells returns a message, not an exception: %', v_msg;

  v_msg := public.validate_commission_params(
    '{"kind":"composition","zones":[{"zone":"nw","min_cells":{"ff0000":"12"}}],"reward":{"ink":5}}'::jsonb);
  if v_msg is not null then
    raise exception 'CHECK FAILED [1c]: validator rejected a good spec: %', v_msg;
  end if;
  raise notice 'OK [1c]: a good spec still validates';

  -- CR PR #10 f1: per-field ceilings passed but the int4 ADD overflowed
  -- ({2147483647, 1}); the combined numeric sum must return a message.
  v_msg := public.validate_commission_params(
    '{"kind":"composition","zones":[{"zone":"nw","min_cells":{"ff0000":"12"}}],"reward":{"ink":2147483647,"tokens":1}}'::jsonb);
  if v_msg is null then
    raise exception 'CHECK FAILED [1d]: validator accepted an overflow-combined reward';
  end if;
  raise notice 'OK [1d]: combined reward overflow returns a message, not an exception: %', v_msg;
end;
$$;

-- ---------------------------------------------------------------------------
-- 2. Cast-safe engine + sweep resilience: a poisoned encounter (bad authored
--    JSONB) yields invalid_params from commission_progress, and
--    advance_encounters() completes without aborting.
-- ---------------------------------------------------------------------------
do $$
declare
  v_home   uuid;
  v_enc    uuid;
  v_result jsonb;
begin
  select home_district_id into v_home from public.profiles
   where id = '00000000-0000-4000-8000-000000000e24';

  insert into public.pixels (district_id, x, y, color_hex, owner_profile_id, ink_cost)
  values (v_home, 5, 5, 'ff0000', '00000000-0000-4000-8000-000000000e24', 1);

  insert into public.encounters (type, target_district_ids, starts_at, ends_at, params, state)
  values ('commission', array[v_home], now() - interval '2 hours', now() - interval '1 hour',
          '{"kind":"composition","zones":[{"zone":"anywhere","min_cells":{"ff0000":"99999999999999999999"}}],"reward":{"ink":5}}'::jsonb,
          'active')
  returning id into v_enc;

  -- Old engine: this RAISED (22003) and killed the whole sweep.
  v_result := public.commission_progress(v_enc);
  if (v_result->>'valid')::boolean or v_result->>'error' is distinct from 'invalid_params' then
    raise exception 'CHECK FAILED [2a]: poisoned spec did not return invalid_params: %', v_result;
  end if;
  raise notice 'OK [2a]: poisoned spec -> invalid_params, no exception';

  -- The every-minute sweep must survive the poisoned row (and keep going).
  perform public.advance_encounters();
  if not exists (select 1 from public.encounters where id = v_enc) then
    raise exception 'CHECK FAILED [2b]: sweep lost the encounter row';
  end if;
  raise notice 'OK [2b]: advance_encounters() completed with a poisoned row present';

  delete from public.encounters where id = v_enc;
end;
$$;

-- ---------------------------------------------------------------------------
-- 3. Rent accrual (items 3 + 4): bounded catch-up, contiguous-history stop,
--    overlap guard, loud treasury failure. 10-minute windows, yield 1% on a
--    1000-value deployment -> 10 tokens per settled window.
-- ---------------------------------------------------------------------------
update public.bank_parameters set value_integer = 10
 where key = 'rent_accrual_interval_minutes';
update public.bank_parameters set value_integer = 1
 where key = 'rent_catchup_max_windows';

do $$
declare
  v_p        uuid := '00000000-0000-4000-8000-000000000e24';
  v_home     uuid;
  v_bucket   timestamptz;
  v_before   integer;
  v_after    integer;
  v_treasury integer;
  v_result   jsonb;
begin
  select home_district_id into v_home from public.profiles where id = v_p;

  -- deployed value 1000 in the home district (plus the 1-cost ff0000 pixel
  -- above: 1001 total -> floor(1001 * 1/100) = 10 per district).
  insert into public.pixels (district_id, x, y, color_hex, owner_profile_id, ink_cost)
  values (v_home, 6, 6, '00ff00', v_p, 1000);

  v_bucket := to_timestamp(floor(extract(epoch from now()) / 600) * 600);

  -- 3a: fresh accrual settles the last completed window exactly once.
  delete from public.rent_periods;
  select tokens into v_before from public.wallets where profile_id = v_p;
  select tokens into v_treasury from public.bank_treasury;
  v_result := public.accrue_rent();
  if not (v_result->>'success')::boolean
     or (v_result->>'windows_settled')::integer <> 1
     or (v_result->>'total_paid')::integer <> 10 then
    raise exception 'CHECK FAILED [3a]: first accrual wrong: %', v_result;
  end if;
  select tokens into v_after from public.wallets where profile_id = v_p;
  if v_after <> v_before + 10 then
    raise exception 'CHECK FAILED [3a]: wallet delta % (expected +10)', v_after - v_before;
  end if;
  select tokens into v_treasury from public.bank_treasury;
  if v_treasury is null then
    raise exception 'CHECK FAILED [3a]: treasury went NULL';
  end if;
  if not exists (select 1 from public.rent_periods
                  where window_start = v_bucket - interval '10 minutes') then
    raise exception 'CHECK FAILED [3a]: rent_periods row missing';
  end if;
  raise notice 'OK [3a]: fresh accrual settles exactly the last completed window';

  -- 3b: running again is a no-op.
  v_result := public.accrue_rent();
  if not (v_result->>'already_processed')::boolean
     or (v_result->>'windows_settled')::integer <> 0 then
    raise exception 'CHECK FAILED [3b]: second accrual not a no-op: %', v_result;
  end if;
  raise notice 'OK [3b]: settled window is not paid twice';

  -- 3c: a gap BEHIND settled history is not chased forever — the walk stops
  -- at the contiguous settled window (one missed sweep pays on the next tick,
  -- but ancient debt needs ops, not an unbounded loop).
  delete from public.rent_periods;
  insert into public.rent_periods (window_start, window_end)
  values (v_bucket - interval '20 minutes', v_bucket - interval '10 minutes');
  v_result := public.accrue_rent();
  if (v_result->>'windows_settled')::integer <> 1 then
    raise exception 'CHECK FAILED [3c]: walk did not stop at settled history: %', v_result;
  end if;
  raise notice 'OK [3c]: walk stops at contiguous settled history';

  -- 3d: bounded catch-up pays missed windows (cap = 2 here).
  delete from public.rent_periods;
  update public.bank_parameters set value_integer = 2
   where key = 'rent_catchup_max_windows';
  select tokens into v_before from public.wallets where profile_id = v_p;
  v_result := public.accrue_rent();
  if (v_result->>'windows_settled')::integer <> 2
     or (v_result->>'total_paid')::integer <> 20 then
    raise exception 'CHECK FAILED [3d]: bounded catch-up wrong: %', v_result;
  end if;
  select tokens into v_after from public.wallets where profile_id = v_p;
  if v_after <> v_before + 20 then
    raise exception 'CHECK FAILED [3d]: wallet delta % (expected +20)', v_after - v_before;
  end if;
  raise notice 'OK [3d]: missed windows pay, bounded by rent_catchup_max_windows';

  -- 3e: overlap guard — a settled bucket OVERLAPPING the candidate window
  -- (interval-retune double-pay surface) is skipped, never re-paid.
  delete from public.rent_periods;
  update public.bank_parameters set value_integer = 1
   where key = 'rent_catchup_max_windows';
  insert into public.rent_periods (window_start, window_end)
  values (v_bucket - interval '5 minutes', v_bucket + interval '5 minutes');
  select tokens into v_before from public.wallets where profile_id = v_p;
  v_result := public.accrue_rent();
  if (v_result->>'windows_settled')::integer <> 0
     or not (v_result->>'already_processed')::boolean then
    raise exception 'CHECK FAILED [3e]: overlapping bucket was settled: %', v_result;
  end if;
  select tokens into v_after from public.wallets where profile_id = v_p;
  if v_after <> v_before then
    raise exception 'CHECK FAILED [3e]: overlapping bucket paid % tokens', v_after - v_before;
  end if;
  raise notice 'OK [3e]: interval-retune overlap guard skips, never double-pays';

  -- cleanup: restore the catch-up knob, clear the test buckets.
  delete from public.rent_periods;
  update public.bank_parameters set value_integer = 24
   where key = 'rent_catchup_max_windows';
end;
$$;

-- 3f: a MISSING treasury row raises (was: silent NULL shortfalls).
do $$
declare
  v_tokens integer;
begin
  select tokens into v_tokens from public.bank_treasury;
  delete from public.bank_treasury;
  begin
    perform public.accrue_rent();
    raise exception 'CHECK FAILED [3f]: missing treasury row did not raise';
  exception when others then
    if sqlerrm not like '%bank_treasury row missing%' then
      raise; -- unexpected error — let it abort
    end if;
  end;
  insert into public.bank_treasury (id, tokens) values (true, v_tokens);
  raise notice 'OK [3f]: missing treasury row raises instead of accruing NULL';
end;
$$;

-- ---------------------------------------------------------------------------
-- 4. Boss-event deletes are not forfeitures (item 2, decision recorded in the
-- migration): trigger honors faucet.boss_event, reclaim path untouched.
-- ---------------------------------------------------------------------------
do $$
declare
  v_p    uuid := '00000000-0000-4000-8000-000000000e24';
  v_home uuid;
  v_def  text;
begin
  select home_district_id into v_home from public.profiles where id = v_p;

  v_def := pg_get_functiondef('public.resolve_boss_event(uuid)'::regprocedure);
  if v_def not like '%faucet.boss_event%' then
    raise exception 'CHECK FAILED [4a]: resolve_boss_event does not set the boss-event GUC';
  end if;
  raise notice 'OK [4a]: resolve_boss_event sets faucet.boss_event';

  -- CR PR #10 f2: the transaction-local GUC must be turned back off after the
  -- district loop, so later deletes in the same transaction still forfeit.
  if strpos(v_def, 'off') = 0 then
    raise exception 'CHECK FAILED [4d]: resolve_boss_event never resets the boss-event GUC';
  end if;
  raise notice 'OK [4d]: resolve_boss_event resets faucet.boss_event after the transform';

  -- boss-mode delete: no forfeiture accounting. (Session GUC here; inside
  -- resolve_boss_event it is transaction-local via set_config(..., true).)
  insert into public.pixels (district_id, x, y, color_hex, owner_profile_id, ink_cost)
  values (v_home, 7, 7, '0000ff', v_p, 5);
  perform set_config('faucet.boss_event', 'on', false);
  delete from public.pixels where district_id = v_home and x = 7 and y = 7;
  perform set_config('faucet.boss_event', 'off', false);
  if exists (select 1 from public.profiles
              where id = v_p and (home_base_ink_drawn > 0 or home_base_benefits_forfeited)) then
    raise exception 'CHECK FAILED [4b]: boss-mode delete counted as forfeiture';
  end if;
  raise notice 'OK [4b]: boss-mode delete bypasses forfeiture accounting';

  -- reclaim-mode delete (GUC off): unchanged — 25 ink >= threshold 20 forfeits.
  insert into public.pixels (district_id, x, y, color_hex, owner_profile_id, ink_cost)
  values (v_home, 8, 8, 'ffff00', v_p, 25);
  delete from public.pixels where district_id = v_home and x = 8 and y = 8;
  if not exists (select 1 from public.profiles
                  where id = v_p and home_base_ink_drawn = 25
                    and home_base_benefits_forfeited) then
    raise exception 'CHECK FAILED [4c]: normal reclaim no longer forfeits';
  end if;
  raise notice 'OK [4c]: normal reclaim still counts and forfeits at threshold';
end;
$$;

-- ---------------------------------------------------------------------------
-- 5. profiles column grants (item 6 + CR PR #10 f3): client roles cannot
--    read is_admin OR the forfeit-state columns; granted public columns
--    still readable; get_onboarding (now SECURITY DEFINER) still works.
-- ---------------------------------------------------------------------------
do $$
declare
  v_def boolean;
begin
  select prosecdef into v_def from pg_proc
   where proname = 'get_onboarding' and pronamespace = 'public'::regnamespace;
  if not coalesce(v_def, false) then
    raise exception 'CHECK FAILED [5c]: get_onboarding is not SECURITY DEFINER';
  end if;
  raise notice 'OK [5c-pre]: get_onboarding is SECURITY DEFINER';
end;
$$;

set role authenticated;

do $$
begin
  begin
    execute 'select is_admin from public.profiles limit 1';
    raise exception 'CHECK FAILED [5a]: is_admin still readable by authenticated';
  exception when insufficient_privilege then
    null;
  end;
  raise notice 'OK [5a]: authenticated cannot read profiles.is_admin';
end;
$$;

-- CR PR #10 f3: the forfeit-state columns left the public column grant too.
do $$
declare
  v_col text;
begin
  foreach v_col in array array['home_base_ink_drawn', 'home_base_benefits_forfeited'] loop
    begin
      execute format('select %I from public.profiles limit 1', v_col);
      raise exception 'CHECK FAILED [5a]: % still readable by authenticated', v_col;
    exception when insufficient_privilege then
      null;
    end;
  end loop;
  raise notice 'OK [5a]: forfeit-state columns no longer readable by authenticated';
end;
$$;

do $$
declare
  v_name text;
begin
  execute 'select display_name from public.profiles limit 1' into v_name;
  raise notice 'OK [5b]: granted public columns still readable';
end;
$$;

do $$
declare
  v_result jsonb;
begin
  v_result := public.get_onboarding('00000000-0000-4000-8000-000000000e24');
  if not (v_result->>'success')::boolean then
    raise exception 'CHECK FAILED [5c]: get_onboarding broke under the column grants: %', v_result;
  end if;
  if not (v_result ? 'base_ink_drawn') or not (v_result ? 'benefits_forfeited') then
    raise exception 'CHECK FAILED [5c]: get_onboarding lost the forfeiture fields: %', v_result;
  end if;
  raise notice 'OK [5c]: get_onboarding (SECURITY DEFINER) works and still reports forfeiture state';
end;
$$;

reset role;

-- ---------------------------------------------------------------------------
-- 6. buy_ink (item 7): amount cap (banker parameter) + int4-overflow guard;
--    normal buys unchanged.
-- ---------------------------------------------------------------------------
do $$
declare
  v_p         uuid := '00000000-0000-4000-8000-000000000e24';
  v_result    jsonb;
  v_before    integer;
  v_after     integer;
  v_old_price integer;
begin
  -- over the banker cap (default 1,000,000):
  v_result := public.buy_ink(v_p, 2000000, 'standard');
  if (v_result->>'success')::boolean
     or v_result->>'error' is distinct from 'invalid_amount' then
    raise exception 'CHECK FAILED [6a]: over-cap amount accepted: %', v_result;
  end if;
  raise notice 'OK [6a]: over-cap amount rejected cleanly';

  -- under the cap but overflowing amount * price in int4 (price temporarily
  -- 100,000 -> 50,000 * 100,000 = 5e9 > 2,147,483,647). CR PR #10 round-2 R7:
  -- capture the old price and restore IT (not a hard-coded 10), so the check
  -- stays correct if the seeded price changes.
  select value_integer into v_old_price from public.bank_parameters
   where key = 'ink_buy_price_tokens';
  update public.bank_parameters set value_integer = 100000
   where key = 'ink_buy_price_tokens';
  select tokens into v_before from public.wallets where profile_id = v_p;
  v_result := public.buy_ink(v_p, 50000, 'standard');
  update public.bank_parameters set value_integer = v_old_price
   where key = 'ink_buy_price_tokens';
  if (v_result->>'success')::boolean or v_result->>'error' is distinct from 'invalid_amount' then
    raise exception 'CHECK FAILED [6b]: overflow amount accepted: %', v_result;
  end if;
  select tokens into v_after from public.wallets where profile_id = v_p;
  if v_after is distinct from v_before then
    raise exception 'CHECK FAILED [6b]: overflow buy mutated the wallet';
  end if;
  raise notice 'OK [6b]: int4-overflow amount rejected cleanly, wallet untouched';

  -- normal buy still works (5 ink @ 10 tokens):
  select tokens into v_before from public.wallets where profile_id = v_p;
  v_result := public.buy_ink(v_p, 5, 'standard');
  if not (v_result->>'success')::boolean then
    raise exception 'CHECK FAILED [6c]: normal buy rejected: %', v_result;
  end if;
  select tokens into v_after from public.wallets where profile_id = v_p;
  if v_after <> v_before - 50 then
    raise exception 'CHECK FAILED [6c]: normal buy charged % (expected 50)', v_before - v_after;
  end if;
  raise notice 'OK [6c]: normal buy unchanged';
end;
$$;

-- ---------------------------------------------------------------------------
-- 7. get_ledger (item 8): p_before_id cursor; signature swap keeps grants
--    (authenticated only) and drops the old (uuid, integer) function.
-- ---------------------------------------------------------------------------
do $$
declare
  v_p       uuid := '00000000-0000-4000-8000-000000000e24';
  v_page1   jsonb;
  v_page2   jsonb;
  v_min_id  bigint;
  v_overlap integer;
begin
  if to_regprocedure('public.get_ledger(uuid, integer)') is not null then
    raise exception 'CHECK FAILED [7a]: old get_ledger(uuid, integer) still exists';
  end if;
  if not has_function_privilege('authenticated',
       'public.get_ledger(uuid, integer, bigint)', 'EXECUTE') then
    raise exception 'CHECK FAILED [7a]: authenticated lost EXECUTE on the new signature';
  end if;
  raise notice 'OK [7a]: get_ledger signature swapped, grants intact';

  v_page1 := public.get_ledger(v_p, 3);
  if jsonb_array_length(v_page1) <> 3 then
    raise exception 'CHECK FAILED [7b]: expected 3 rows on page 1, got %', jsonb_array_length(v_page1);
  end if;
  select min((r->>'id')::bigint) into v_min_id from jsonb_array_elements(v_page1) r;
  v_page2 := public.get_ledger(v_p, 3, v_min_id);
  select count(*) into v_overlap
    from jsonb_array_elements(v_page1) a
    join jsonb_array_elements(v_page2) b on (a->>'id')::bigint = (b->>'id')::bigint;
  if v_overlap <> 0 then
    raise exception 'CHECK FAILED [7c]: cursor pages overlap by % rows', v_overlap;
  end if;
  if jsonb_array_length(v_page2) = 0 then
    raise exception 'CHECK FAILED [7c]: cursor returned no second page';
  end if;
  raise notice 'OK [7b/7c]: p_before_id pages cleanly, no overlap';
end;
$$;

-- ---------------------------------------------------------------------------
-- 8. CR PR #10 f8 + round-2 R3: admin_set_parameter enforces the DATA-DRIVEN
--    min_value_integer floor — the 024 knobs (seeded at 1) reject 0, a
--    temporarily-raised floor on another knob rejects under-floor values,
--    and parameters at the default floor 0 keep the original 003
--    non-negative rule.
-- ---------------------------------------------------------------------------
do $$
declare
  v_p      uuid := '00000000-0000-4000-8000-000000000e24';
  v_old    integer;
  v_result jsonb;
begin
  update public.profiles set is_admin = true where id = v_p;

  v_result := public.admin_set_parameter(v_p, 'rent_catchup_max_windows', 0);
  if (v_result->>'success')::boolean
     or v_result->>'error' is distinct from 'invalid_value' then
    raise exception 'CHECK FAILED [8a]: zero accepted for rent_catchup_max_windows: %', v_result;
  end if;

  v_result := public.admin_set_parameter(v_p, 'buy_ink_max_amount', 0);
  if (v_result->>'success')::boolean
     or v_result->>'error' is distinct from 'invalid_value' then
    raise exception 'CHECK FAILED [8b]: zero accepted for buy_ink_max_amount: %', v_result;
  end if;

  -- a knob at the default floor (min_value_integer = 0) still accepts 0 —
  -- the original 003 non-negative rule is just floor = 0
  select value_integer into v_old from public.bank_parameters
   where key = 'place_tax_percent';
  v_result := public.admin_set_parameter(v_p, 'place_tax_percent', 0);
  if not (v_result->>'success')::boolean then
    raise exception 'CHECK FAILED [8c]: knob at floor 0 rejected zero: %', v_result;
  end if;
  update public.bank_parameters set value_integer = v_old
   where key = 'place_tax_percent';

  -- CR PR #10 round-2 R3: the floor is data, not a hard-coded key list — a
  -- temporarily raised min_value_integer on ANY knob is enforced.
  update public.bank_parameters set min_value_integer = 5
   where key = 'place_tax_percent';
  v_result := public.admin_set_parameter(v_p, 'place_tax_percent', 3);
  if (v_result->>'success')::boolean
     or v_result->>'error' is distinct from 'invalid_value' then
    raise exception 'CHECK FAILED [8d]: under-floor value accepted: %', v_result;
  end if;
  v_result := public.admin_set_parameter(v_p, 'place_tax_percent', 5);
  if not (v_result->>'success')::boolean then
    raise exception 'CHECK FAILED [8d]: value AT the floor rejected: %', v_result;
  end if;
  update public.bank_parameters
     set min_value_integer = 0, value_integer = v_old
   where key = 'place_tax_percent';

  -- the two 024 knobs really carry the seeded floor
  if (select count(*) from public.bank_parameters
       where min_value_integer = 1
         and key in ('rent_catchup_max_windows', 'buy_ink_max_amount')) <> 2 then
    raise exception 'CHECK FAILED [8e]: 024 knobs do not carry min_value_integer = 1';
  end if;

  update public.profiles set is_admin = false where id = v_p;
  raise notice 'OK [8a-e]: data-driven min_value_integer floor enforced; 024 knobs seeded at 1';
end;
$$;

select 'VERIFICATION 024: ALL CHECKS PASSED' as result;
