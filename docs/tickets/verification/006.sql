-- ============================================================================
-- Ticket 006 — verification script. Run AFTER `supabase db reset`, as the
-- postgres superuser:
--   docker exec -i supabase_db_inkcity psql -U postgres -d postgres \
--     < docs/tickets/verification/006.sql
-- (or: psql "$DATABASE_URL" -f docs/tickets/verification/006.sql)
--
-- "Runs clean" = every CHECK prints OK and the script ends with
-- VERIFICATION 006: ALL CHECKS PASSED, with no unexpected errors.
--
-- Flow covered (ticket task 5): signup -> home base assigned -> starter ink
-- present -> painting base cells progresses objectives -> objectives complete
-- + reward via ledger -> reclaiming from the base accumulates drawn ink ->
-- forfeit flag flips at the threshold. Plus grants/RLS on the new surface.
--
-- Notes: place_pixel/reclaim_pixel are called in superuser context
-- (auth.uid() NULL -> identity binding dormant, same as 004 verification);
-- one extra pixel batch is inserted directly (superuser) to reach the
-- homestead deploy-value target without 80 more RPC round-trips.
-- ============================================================================

\set ON_ERROR_STOP on

-- ---------------------------------------------------------------------------
-- fixtures: two signups through the real RPC.
-- ---------------------------------------------------------------------------
do $$
declare
  r  jsonb;
  rb jsonb;
begin
  r  := public.sign_up('Verifier 006');
  rb := public.sign_up('Verifier 006 B');

  if not (r->>'success')::boolean or not (rb->>'success')::boolean then
    raise exception 'sign_up failed: % / %', r, rb;
  end if;

  -- task 1: profile + home district assigned, districts are distinct.
  if (select home_district_id from public.profiles where id = (r->>'profile_id')::uuid)
     is distinct from (r->>'home_district_id')::uuid then
    raise exception 'CHECK 1 FAILED: home_district_id not set on profile';
  end if;
  if (select zone_type from public.districts where id = (r->>'home_district_id')::uuid)
     <> 'home_base'
     or (select owner_profile_id from public.districts where id = (r->>'home_district_id')::uuid)
     <> (r->>'profile_id')::uuid
     or (select claim_state from public.districts where id = (r->>'home_district_id')::uuid)
     <> 'resolved' then
    raise exception 'CHECK 1 FAILED: generated district is not an owned home_base';
  end if;
  if (r->>'home_district_id') = (rb->>'home_district_id') then
    raise exception 'CHECK 1 FAILED: two signups shared a home district';
  end if;
  raise notice 'OK [1]: signup assigns owned home_base district (distinct per player)';

  -- task 1: starter grant (003 trigger) landed through sign_up.
  if (select count(*) from public.ledger
       where profile_id = (r->>'profile_id')::uuid and fee_kind = 'grant') <> 2
     or (select ink from public.wallets where profile_id = (r->>'profile_id')::uuid)
        <> (select get_bank_parameter_integer('starter_grant_ink')) then
    raise exception 'CHECK 1 FAILED: starter grant did not land';
  end if;
  raise notice 'OK [1]: starter grant landed via the 003 trigger';
end;
$$;

-- ---------------------------------------------------------------------------
-- capture ids for the rest of the run.
-- ---------------------------------------------------------------------------
create temp table v006 as
select public.sign_up('Verifier 006 C') as r;
-- (C is the painting subject; A/B above were schema-level checks only)

do $$ begin
  raise notice 'OK [2]: fixtures — fresh subject via sign_up';
end $$;

-- ---------------------------------------------------------------------------
-- 3. paint 5 cells in the base -> first-strokes completes + rewards once.
-- ---------------------------------------------------------------------------
do $$
declare
  v_pid      uuid := (select (r->>'profile_id')::uuid from v006);
  v_home     uuid := (select (r->>'home_district_id')::uuid from v006);
  res        jsonb;
  ink_after_paint integer;
begin
  for i in 0..4 loop
    res := public.place_pixel(v_pid, v_home, i, 0, 'ff2d2d');
    if not (res->>'success')::boolean then
      raise exception 'CHECK 3 FAILED: place_pixel: %', res;
    end if;
  end loop;
  ink_after_paint := (select ink from public.wallets where profile_id = v_pid);

  res := public.check_objectives(v_pid);
  if not (res->>'success')::boolean
     or jsonb_array_length(res->'rewarded') <> 1
     or (res->'rewarded'->0->>'title') <> 'First strokes' then
    raise exception 'CHECK 3 FAILED: first-strokes not the sole reward: %', res;
  end if;

  if (select ink from public.wallets where profile_id = v_pid)
     <> ink_after_paint
        + (select reward_ink from public.objectives where slug = 'first-strokes') then
    raise exception 'CHECK 3 FAILED: reward ink not credited to wallet';
  end if;

  if not exists (
    select 1 from public.ledger
     where profile_id = v_pid and fee_kind = 'objective_reward'
       and currency = 'ink' and direction = 'credit'
       and amount = (select reward_ink from public.objectives where slug = 'first-strokes')
       and ref_district_id = v_home) then
    raise exception 'CHECK 3 FAILED: no objective_reward ledger row';
  end if;
  raise notice 'OK [3]: painting base cells completes first-strokes + ledger reward';

  -- idempotency: a second check pays nothing more.
  res := public.check_objectives(v_pid);
  if jsonb_array_length(res->'rewarded') <> 0 then
    raise exception 'CHECK 3 FAILED: second check re-paid a reward: %', res;
  end if;
  raise notice 'OK [3]: check_objectives is idempotent (no double payout)';
end;
$$;

-- ---------------------------------------------------------------------------
-- 4. 12 same-color cells -> monochrome-heart completes (foundation stays
--    open at 17 cells); then 3 more cells -> foundation completes at 20.
-- ---------------------------------------------------------------------------
do $$
declare
  v_pid  uuid := (select (r->>'profile_id')::uuid from v006);
  v_home uuid := (select (r->>'home_district_id')::uuid from v006);
  res    jsonb;
  i      integer;
begin
  for i in 0..11 loop
    res := public.place_pixel(v_pid, v_home, i, 5, '2d7dd2');
    if not (res->>'success')::boolean then
      raise exception 'CHECK 4 FAILED: place_pixel: %', res;
    end if;
  end loop;

  res := public.check_objectives(v_pid);
  if jsonb_array_length(res->'rewarded') <> 1
     or (res->'rewarded'->0->>'title') <> 'Monochrome heart' then
    raise exception 'CHECK 4 FAILED: expected only monochrome-heart: %', res;
  end if;
  raise notice 'OK [4]: same-color motif completes monochrome-heart only';

  for i in 0..2 loop
    res := public.place_pixel(v_pid, v_home, 20 + i, 5, '7ac74f');
    if not (res->>'success')::boolean then
      raise exception 'CHECK 4 FAILED: place_pixel: %', res;
    end if;
  end loop;

  res := public.check_objectives(v_pid);
  if jsonb_array_length(res->'rewarded') <> 1
     or (res->'rewarded'->0->>'title') <> 'Foundation' then
    raise exception 'CHECK 4 FAILED: expected only foundation: %', res;
  end if;
  raise notice 'OK [4]: 20 painted cells complete foundation';
end;
$$;

-- ---------------------------------------------------------------------------
-- 5. deploy-value objective: top the base up to >= 100 deployed ink value
--    (direct inserts, superuser — recorded ink_cost is what the check reads).
-- ---------------------------------------------------------------------------
do $$
declare
  v_pid  uuid := (select (r->>'profile_id')::uuid from v006);
  v_home uuid := (select (r->>'home_district_id')::uuid from v006);
  v_have integer;
  res    jsonb;
begin
  select coalesce(sum(ink_cost), 0) into v_have
    from public.pixels where district_id = v_home and owner_profile_id = v_pid;

  insert into public.pixels (district_id, x, y, color_hex, owner_profile_id, ink_cost)
  select v_home, 40 + (n % 10), 40 + (n / 10), 'ffd23f', v_pid, 10
    from generate_series(0, ceil((100 - v_have)::numeric / 10)::integer - 1) n;

  res := public.check_objectives(v_pid);
  if jsonb_array_length(res->'rewarded') <> 1
     or (res->'rewarded'->0->>'title') <> 'Homestead' then
    raise exception 'CHECK 5 FAILED: expected only homestead: %', res;
  end if;
  raise notice 'OK [5]: deployed-value objective completes from pixel cost sums';
end;
$$;

-- ---------------------------------------------------------------------------
-- 6. forfeiture (principle 9): reclaiming from the OWN base accumulates
--    drawn ink; at the threshold the flag flips and stays. Reclaiming
--    elsewhere does not count.
-- ---------------------------------------------------------------------------
do $$
declare
  v_pid  uuid := (select (r->>'profile_id')::uuid from v006);
  v_home uuid := (select (r->>'home_district_id')::uuid from v006);
  v_plaza uuid := (select id from public.districts where name = 'MVP Plaza');
  threshold integer := (select value_integer from public.bank_parameters
                         where key = 'home_base_forfeit_ink_threshold');
  res    jsonb;
  i      integer;
begin
  -- a pixel in MVP Plaza (not the home base) — reclaiming it must not count.
  res := public.place_pixel(v_pid, v_plaza, 1, 1, 'e84f99');
  if not (res->>'success')::boolean then
    raise exception 'CHECK 6 FAILED: plaza place: %', res;
  end if;

  -- reclaim below threshold: drawn ink grows, flag stays false.
  -- painted so far (cost 1 each): 5 red at (0..4,0), 12 blue at (0..11,5),
  -- 3 green at (20..22,5). Reclaim 5 + 12 + 2 = 19 ink (< threshold 20).
  for i in 0..4 loop
    res := public.reclaim_pixel(v_pid, v_home, i, 0);
    if not (res->>'success')::boolean then
      raise exception 'CHECK 6 FAILED: base reclaim (red): %', res;
    end if;
  end loop;
  for i in 0..11 loop
    res := public.reclaim_pixel(v_pid, v_home, i, 5);
    if not (res->>'success')::boolean then
      raise exception 'CHECK 6 FAILED: base reclaim (blue): %', res;
    end if;
  end loop;
  for i in 20..21 loop
    res := public.reclaim_pixel(v_pid, v_home, i, 5);
    if not (res->>'success')::boolean then
      raise exception 'CHECK 6 FAILED: base reclaim (green): %', res;
    end if;
  end loop;

  if (select home_base_ink_drawn from public.profiles where id = v_pid) <> (threshold - 1)
     or (select home_base_benefits_forfeited from public.profiles where id = v_pid) then
    raise exception 'CHECK 6 FAILED: pre-threshold state wrong';
  end if;
  raise notice 'OK [6]: reclaiming from base accumulates drawn ink below threshold';

  -- cross the threshold: flag flips true.
  res := public.reclaim_pixel(v_pid, v_home, 22, 5);
  if not (res->>'success')::boolean then
    raise exception 'CHECK 6 FAILED: threshold reclaim: %', res;
  end if;
  if (select home_base_ink_drawn from public.profiles where id = v_pid) <> threshold
     or not (select home_base_benefits_forfeited from public.profiles where id = v_pid) then
    raise exception 'CHECK 6 FAILED: forfeit flag did not flip at threshold';
  end if;
  raise notice 'OK [6]: forfeit flag flips at the threshold parameter';

  -- reclaim outside the base changes nothing.
  res := public.reclaim_pixel(v_pid, v_plaza, 1, 1);
  if not (res->>'success')::boolean then
    raise exception 'CHECK 6 FAILED: plaza reclaim: %', res;
  end if;
  if (select home_base_ink_drawn from public.profiles where id = v_pid) <> threshold then
    raise exception 'CHECK 6 FAILED: non-base reclaim counted toward forfeiture';
  end if;
  raise notice 'OK [6]: reclaiming outside the base does not forfeit benefits';
end;
$$;

-- ---------------------------------------------------------------------------
-- 7. get_onboarding: single read reflects everything above.
-- ---------------------------------------------------------------------------
do $$
declare
  v_pid uuid := (select (r->>'profile_id')::uuid from v006);
  res   jsonb;
begin
  res := public.get_onboarding(v_pid);
  if not (res->>'success')::boolean
     or res->>'benefits_forfeited' <> 'true'
     or (res->>'base_ink_drawn')::integer <> (select value_integer from public.bank_parameters
                                               where key = 'home_base_forfeit_ink_threshold')
     or jsonb_array_length(res->'objectives') <> 4
     or (select count(*) from jsonb_array_elements(res->'objectives') o
          where (o->>'completed')::boolean) <> 4 then
    raise exception 'CHECK 7 FAILED: onboarding read wrong: %', res;
  end if;
  if res->'home_district' is null or res->'wallet' is null then
    raise exception 'CHECK 7 FAILED: onboarding read missing home/wallet';
  end if;
  raise notice 'OK [7]: get_onboarding returns home, wallet, objectives, forfeit state';
end;
$$;

-- ---------------------------------------------------------------------------
-- 8. grants & RLS on the new surface (003 pattern).
-- ---------------------------------------------------------------------------
do $$
declare
  fails text[] := '{}';
begin
  if has_function_privilege('anon', 'public.sign_up(text)', 'EXECUTE') then
    fails := fails || 'anon can execute sign_up';
  end if;
  if has_function_privilege('anon', 'public.check_objectives(uuid)', 'EXECUTE') then
    fails := fails || 'anon can execute check_objectives';
  end if;
  if has_function_privilege('anon', 'public.get_onboarding(uuid)', 'EXECUTE') then
    fails := fails || 'anon can execute get_onboarding';
  end if;
  if not has_function_privilege('authenticated', 'public.check_objectives(uuid)', 'EXECUTE') then
    fails := fails || 'authenticated cannot execute check_objectives';
  end if;
  if not has_function_privilege('authenticated', 'public.get_onboarding(uuid)', 'EXECUTE') then
    fails := fails || 'authenticated cannot execute get_onboarding';
  end if;
  if has_table_privilege('anon', 'public.player_objectives', 'SELECT') then
    fails := fails || 'anon can select player_objectives';
  end if;
  if not has_table_privilege('anon', 'public.objectives', 'SELECT') then
    fails := fails || 'anon cannot select objectives (authored content is public)';
  end if;
  if array_length(fails, 1) is not null then
    raise exception 'CHECK 8 FAILED: %', array_to_string(fails, '; ');
  end if;
  raise notice 'OK [8]: grants — anon locked out, authenticated bound by identity check';
end;
$$;

-- identity binding + role behavior as `authenticated` (003 pattern).
do $$
declare
  v_pid uuid := (select (r->>'profile_id')::uuid from v006);
  other uuid := '00000000-0000-4000-8000-0000000000c1';
  res   jsonb;
begin
  execute format($q$ select set_config('request.jwt.claims', '%s', false) $q$,
                  jsonb_build_object('sub', v_pid)::text);
  execute $q$ set role authenticated $q$;

  -- own onboarding read works (RLS-scoped invoker read)
  execute format('select public.get_onboarding(%L)', v_pid) into res;
  if res ->> 'success' is distinct from 'true' then
    raise exception 'CHECK 8 FAILED [get_onboarding own]: %', res;
  end if;

  -- identity binding: cannot check another profile's objectives
  execute format('select public.check_objectives(%L)', other) into res;
  if res ->> 'error' <> 'forbidden' then
    raise exception 'CHECK 8 FAILED [check_objectives identity]: expected forbidden, got %', res;
  end if;

  -- sign_up is not client-callable
  begin
    execute $q$ select public.sign_up('sneaky') $q$ into res;
    raise exception 'CHECK 8 FAILED [sign_up]: authenticated could execute sign_up';
  exception when insufficient_privilege then
    null; -- expected: permission denied
  end;

  execute $q$ reset role $q$;
  perform set_config('request.jwt.claims', '', false);
  raise notice 'OK [8]: identity binding holds; sign_up is server-side only';
end;
$$;

select 'VERIFICATION 006: ALL CHECKS PASSED' as result;