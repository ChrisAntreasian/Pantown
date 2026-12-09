-- ============================================================================
-- Ticket 005 — verification script. Run AFTER `supabase db reset`, as the
-- postgres superuser:
--   docker exec -i supabase_db_inkcity psql -U postgres -d postgres \
--     < docs/tickets/verification/005.sql
-- (or: psql "$DATABASE_URL" -f docs/tickets/verification/005.sql)
--
-- "Runs clean" = every CHECK prints OK and the script ends with
-- VERIFICATION 005: ALL CHECKS PASSED, with no unexpected errors.
--
-- Fixtures: three fresh test profiles (auto-onboarded by the 003 trigger).
-- Pixels are inserted directly (superuser context) with recorded ink_cost —
-- rent math reads owner + ink_cost only, exactly as accrue_rent() does.
-- Observability: rent_yield_percent is raised to 10 and treasury set to a
-- known 1000 so rents are non-trivial integers; both are restored at the end.
-- ============================================================================

\set ON_ERROR_STOP on

-- ---------------------------------------------------------------------------
-- -1. quiet the live scheduler: the pg_cron job (installed by migration 005)
--     ticks every 5 minutes on this local stack and could settle the current
--     window between fixtures and checks. Deactivate for the run, re-activate
--     in cleanup. Check 6a still asserts the job EXISTS.
-- ---------------------------------------------------------------------------
select cron.alter_job(
         (select jobid from cron.job where jobname = 'faucet-rent-accrual'),
         active := false);

-- ---------------------------------------------------------------------------
-- fixtures
-- ---------------------------------------------------------------------------
insert into auth.users (id, email, email_confirmed_at, confirmation_token,
                        recovery_token, email_change_token_new,
                        email_change, email_change_token_current,
                        reauthentication_token, phone_change, phone_change_token)
values ('00000000-0000-4000-8000-0000000000c1', 'verify-005-a@example.test',
        now(), '', '', '', '', '', '', '', ''),
       ('00000000-0000-4000-8000-0000000000c2', 'verify-005-b@example.test',
        now(), '', '', '', '', '', '', '', ''),
       ('00000000-0000-4000-8000-0000000000c3', 'verify-005-c@example.test',
        now(), '', '', '', '', '', '', '', '')
on conflict (id) do nothing;

insert into public.profiles (id, display_name)
values ('00000000-0000-4000-8000-0000000000c1', 'Verifier 005 A'),
       ('00000000-0000-4000-8000-0000000000c2', 'Verifier 005 B'),
       ('00000000-0000-4000-8000-0000000000c3', 'Verifier 005 C')
on conflict (id) do nothing;

-- ---------------------------------------------------------------------------
-- 0. tunables + fixtures: yield 10%, known treasury, deployed pixels.
--    A: 2 pixels x cost 10 (value 20). B: 4 pixels x cost 10 (value 40).
--    C: no pixels (ineligible).
-- ---------------------------------------------------------------------------
do $$
declare
  v_district uuid := (select id from public.districts where name = 'MVP Plaza');
  v_a uuid := '00000000-0000-4000-8000-0000000000c1';
  v_b uuid := '00000000-0000-4000-8000-0000000000c2';
begin
  update public.bank_parameters set value_integer = 10 where key = 'rent_yield_percent';
  update public.bank_treasury set tokens = 1000 where id;

  insert into public.pixels (district_id, x, y, color_hex, owner_profile_id, ink_cost) values
    (v_district, 40, 40, 'ff2d2d', v_a, 10),
    (v_district, 40, 41, 'ff8f1f', v_a, 10),
    (v_district, 41, 40, '7ac74f', v_b, 10),
    (v_district, 41, 41, '2d7dd2', v_b, 10),
    (v_district, 42, 40, '7b5fe0', v_b, 10),
    (v_district, 42, 41, 'e84f99', v_b, 10);

  raise notice 'OK [0]: fixtures — A value 20, B value 40, C none; yield 10, treasury 1000';
end;
$$;

-- ---------------------------------------------------------------------------
-- 1. first accrual run: exactly-once crediting, rent ∝ deployed value,
--    treasury drawn down, ledger rows correct.
--    Expected: A rent = 20*10/100 = 2; B = 40*10/100 = 4; total 6;
--    treasury 1000 -> 994; wallets 100 -> 102 / 104 (starter tokens = 100).
-- ---------------------------------------------------------------------------
do $$
declare
  v_a uuid := '00000000-0000-4000-8000-0000000000c1';
  v_b uuid := '00000000-0000-4000-8000-0000000000c2';
  v_c uuid := '00000000-0000-4000-8000-0000000000c3';
  v_res jsonb;
  v_a0 integer; v_b0 integer; v_c0 integer;
  v_a1 integer; v_b1 integer; v_c1 integer;
  v_t0 integer; v_t1 integer;
  n_a int; n_b int; n_c int; n_treasury int;
  v_treasury_debit integer;
begin
  select tokens into v_a0 from public.wallets where profile_id = v_a;
  select tokens into v_b0 from public.wallets where profile_id = v_b;
  select tokens into v_c0 from public.wallets where profile_id = v_c;
  select tokens into v_t0 from public.bank_treasury where id;

  -- A cron tick BEFORE this script was deactivated may have already settled
  -- the current window over an empty world (total_paid = 0, no ledger rows).
  -- Such a zero-window carries no fixture-relevant state; clear it so this
  -- check exercises a real settlement. Never clear a paid window.
  delete from public.rent_periods where total_paid = 0;

  v_res := public.accrue_rent();
  if not (v_res->>'success')::boolean or (v_res->>'already_processed')::boolean then
    raise exception 'CHECK FAILED [1a]: first run did not settle — %', v_res;
  end if;
  if (v_res->>'total_paid')::integer <> 6
     or (v_res->>'profiles_paid')::integer <> 2
     or (v_res->>'profiles_skipped')::integer <> 0 then
    raise exception 'CHECK FAILED [1a]: summary wrong — %', v_res;
  end if;

  select tokens into v_a1 from public.wallets where profile_id = v_a;
  select tokens into v_b1 from public.wallets where profile_id = v_b;
  select tokens into v_c1 from public.wallets where profile_id = v_c;
  select tokens into v_t1 from public.bank_treasury where id;

  if v_a1 <> v_a0 + 2 then
    raise exception 'CHECK FAILED [1b]: A wallet % expected % (rent 2)', v_a1, v_a0 + 2;
  end if;
  if v_b1 <> v_b0 + 4 then
    raise exception 'CHECK FAILED [1b]: B wallet % expected % (rent 4)', v_b1, v_b0 + 4;
  end if;
  if v_c1 <> v_c0 then
    raise exception 'CHECK FAILED [1b]: ineligible C wallet moved % -> %', v_c0, v_c1;
  end if;
  if v_t1 <> v_t0 - 6 then
    raise exception 'CHECK FAILED [1b]: treasury % expected %', v_t1, v_t0 - 6;
  end if;

  -- rent ∝ deployed value (Sybil defense): double the value, double the rent
  if v_b1 - v_b0 <> 2 * (v_a1 - v_a0) then
    raise exception 'CHECK FAILED [1c]: rent not proportional to deployed value';
  end if;

  -- ledger: exactly one rent credit per eligible profile, none for C, and one
  -- bank-side treasury debit equal to the total paid
  select count(*) into n_a from public.ledger
   where profile_id = v_a and fee_kind = 'rent' and direction = 'credit'
     and currency = 'token' and amount = 2;
  select count(*) into n_b from public.ledger
   where profile_id = v_b and fee_kind = 'rent' and direction = 'credit'
     and currency = 'token' and amount = 4;
  select count(*) into n_c from public.ledger
   where profile_id = v_c and fee_kind = 'rent';
  select count(*), coalesce(sum(amount), 0) into n_treasury, v_treasury_debit
    from public.ledger
   where fee_kind = 'rent' and direction = 'debit' and profile_id is null
     and note like '%treasury rent payout%';
  if n_a <> 1 or n_b <> 1 or n_c <> 0 then
    raise exception 'CHECK FAILED [1d]: ledger rows wrong (A %, B %, C %)', n_a, n_b, n_c;
  end if;
  if n_treasury <> 1 or v_treasury_debit <> 6 then
    raise exception 'CHECK FAILED [1d]: treasury ledger row wrong (rows %, amount %)',
      n_treasury, v_treasury_debit;
  end if;
  raise notice 'OK [1]: first run — exactly-once credits, rent ∝ value, treasury 1000->%, ledger correct', v_t1;
end;
$$;

-- ---------------------------------------------------------------------------
-- 2. idempotency: immediate re-run must be a no-op (no double-pay).
-- ---------------------------------------------------------------------------
do $$
declare
  v_a uuid := '00000000-0000-4000-8000-0000000000c1';
  v_b uuid := '00000000-0000-4000-8000-0000000000c2';
  v_res jsonb;
  v_a1 integer; v_b1 integer; v_t1 integer; n_rent int;
begin
  select tokens into v_a1 from public.wallets where profile_id = v_a;
  select tokens into v_b1 from public.wallets where profile_id = v_b;
  select tokens into v_t1 from public.bank_treasury where id;
  select count(*) into n_rent from public.ledger where fee_kind = 'rent';

  v_res := public.accrue_rent();
  if not (v_res->>'success')::boolean
     or not (v_res->>'already_processed')::boolean then
    raise exception 'CHECK FAILED [2a]: re-run not detected as already_processed — %', v_res;
  end if;

  if (select tokens from public.wallets where profile_id = v_a) <> v_a1
     or (select tokens from public.wallets where profile_id = v_b) <> v_b1
     or (select tokens from public.bank_treasury where id) <> v_t1
     or (select count(*) from public.ledger where fee_kind = 'rent') <> n_rent then
    raise exception 'CHECK FAILED [2b]: re-run moved money';
  end if;
  raise notice 'OK [2]: re-run is a no-op — already_processed, nothing moved';
end;
$$;

-- ---------------------------------------------------------------------------
-- 3. treasury shortfall: settle a fresh window (delete the current
--    rent_periods row — test-only; in production settled windows are never
--    deleted) with treasury at 3. Deterministic order (owner id): A (rent 2)
--    is paid, B (rent 4) is skipped. Treasury stays >= 0.
-- ---------------------------------------------------------------------------
do $$
declare
  v_a uuid := '00000000-0000-4000-8000-0000000000c1';
  v_b uuid := '00000000-0000-4000-8000-0000000000c2';
  v_ws timestamptz;
  v_res jsonb;
  v_a1 integer; v_b1 integer; v_t1 integer;
  n_b_rent int; n_a_rent int;
begin
  delete from public.rent_periods; -- re-settle the current window (test fixture)
  update public.bank_treasury set tokens = 3 where id;

  select tokens into v_a1 from public.wallets where profile_id = v_a;
  select tokens into v_b1 from public.wallets where profile_id = v_b;

  v_res := public.accrue_rent();
  if not (v_res->>'success')::boolean then
    raise exception 'CHECK FAILED [3a]: shortfall run failed — %', v_res;
  end if;
  if (v_res->>'profiles_paid')::integer <> 1
     or (v_res->>'profiles_skipped')::integer <> 1
     or (v_res->>'total_paid')::integer <> 2 then
    raise exception 'CHECK FAILED [3a]: shortfall summary wrong — %', v_res;
  end if;

  select tokens into v_t1 from public.bank_treasury where id;
  select window_start into v_ws from public.rent_periods
   order by window_start desc limit 1;

  if (select tokens from public.wallets where profile_id = v_a) <> v_a1 + 2 then
    raise exception 'CHECK FAILED [3b]: A should have been paid 2';
  end if;
  if (select tokens from public.wallets where profile_id = v_b) <> v_b1 then
    raise exception 'CHECK FAILED [3b]: B should have been skipped';
  end if;
  if v_t1 <> 1 or v_t1 < 0 then
    raise exception 'CHECK FAILED [3c]: treasury % (expected 1, never negative)', v_t1;
  end if;
  -- This run re-settles the SAME epoch window as check 1 (rent_periods was
  -- deleted, not time advanced), so match rows by the window stamped in the
  -- note: the skipped profile must have exactly its check-1 row and no
  -- duplicate; the paid profile gains a second one.
  select count(*) into n_b_rent from public.ledger
   where profile_id = v_b and fee_kind = 'rent'
     and note like 'rent for window ' || v_ws::text || '%';
  if n_b_rent <> 1 then
    raise exception 'CHECK FAILED [3d]: skipped profile rows for window = % (expected 1, no dupes)', n_b_rent;
  end if;
  select count(*) into n_a_rent from public.ledger
   where profile_id = v_a and fee_kind = 'rent'
     and note like 'rent for window ' || v_ws::text || '%';
  if n_a_rent <> 2 then
    raise exception 'CHECK FAILED [3d]: paid profile rows for window = % (expected 2)', n_a_rent;
  end if;
  raise notice 'OK [3]: treasury shortfall — A paid, B skipped+logged, treasury clamped at %', v_t1;
end;
$$;

-- ---------------------------------------------------------------------------
-- 4. zero-floor skip: yield 1% on value 25 (A) / 40 (B) floors to 0 rent —
--    no ledger rows, treasury untouched, period recorded with total 0.
-- ---------------------------------------------------------------------------
do $$
declare
  v_district uuid := (select id from public.districts where name = 'MVP Plaza');
  v_a uuid := '00000000-0000-4000-8000-0000000000c1';
  v_res jsonb;
  v_t0 integer; v_t1 integer; n_rent int;
begin
  delete from public.rent_periods; -- next window
  update public.bank_parameters set value_integer = 1 where key = 'rent_yield_percent';
  update public.bank_treasury set tokens = 100 where id;
  insert into public.pixels (district_id, x, y, color_hex, owner_profile_id, ink_cost)
  values (v_district, 43, 40, 'ffd23f', v_a, 5); -- A value now 25

  select tokens into v_t0 from public.bank_treasury where id;
  select count(*) into n_rent from public.ledger where fee_kind = 'rent';

  v_res := public.accrue_rent();
  if not (v_res->>'success')::boolean
     or (v_res->>'total_paid')::integer <> 0 then
    raise exception 'CHECK FAILED [4a]: zero-floor run wrong — %', v_res;
  end if;
  if (select tokens from public.bank_treasury where id) <> v_t0
     or (select count(*) from public.ledger where fee_kind = 'rent') <> n_rent then
    raise exception 'CHECK FAILED [4b]: zero-floor run moved money or wrote rows';
  end if;
  raise notice 'OK [4]: zero-floor rents skipped — no rows, treasury untouched';
end;
$$;

-- ---------------------------------------------------------------------------
-- 5. get_income_summary: dashboard read for a seeded player.
--    A: 3 pixels, value 25 (2x10 + 5), yield 1 -> est/day = floor(25*1*1440/(60*100)) = 6.
-- ---------------------------------------------------------------------------
do $$
declare
  v_a uuid := '00000000-0000-4000-8000-0000000000c1';
  v_res jsonb;
begin
  v_res := public.get_income_summary(v_a);
  if not (v_res->>'success')::boolean then
    raise exception 'CHECK FAILED [5a]: income summary failed — %', v_res;
  end if;
  if (v_res->>'deployed_pixels')::bigint <> 3
     or (v_res->>'deployed_value')::integer <> 25 then
    raise exception 'CHECK FAILED [5b]: deployed stats wrong — %', v_res;
  end if;
  if (v_res->>'estimated_rent_per_day')::integer <> 6 then
    raise exception 'CHECK FAILED [5c]: estimated rent/day % expected 6',
      v_res->>'estimated_rent_per_day';
  end if;
  if (v_res->>'lifetime_rent_tokens')::integer <> 4 then
    -- paid 2 in check 1 + 2 in check 3
    raise exception 'CHECK FAILED [5d]: lifetime rent % expected 4',
      v_res->>'lifetime_rent_tokens';
  end if;
  if jsonb_array_length(v_res->'recent_rent') < 1 then
    raise exception 'CHECK FAILED [5e]: recent_rent empty despite lifetime rent';
  end if;
  raise notice 'OK [5]: get_income_summary — pixels %, value %, est/day %, recent rows %',
    v_res->>'deployed_pixels', v_res->>'deployed_value',
    v_res->>'estimated_rent_per_day', jsonb_array_length(v_res->'recent_rent');
end;
$$;

-- ---------------------------------------------------------------------------
-- 6. scheduling + RLS/grants:
--    a) pg_cron job 'faucet-rent-accrual' is scheduled
--    b) anon holds no EXECUTE on accrue_rent; authenticated can execute
--       get_income_summary but anon cannot
--    c) rent_periods has no client read path (RLS on, no policy, no grant);
--       bank_treasury is public-read
-- ---------------------------------------------------------------------------
do $$
declare
  n_jobs int;
  fn text;
  n_policies int;
  anon_execute boolean;
  treasury_readable boolean;
begin
  select count(*) into n_jobs from cron.job where jobname = 'faucet-rent-accrual';
  if n_jobs <> 1 then
    raise exception 'CHECK FAILED [6a]: cron job rows = % (expected 1)', n_jobs;
  end if;
  raise notice 'OK [6a]: pg_cron job faucet-rent-accrual scheduled';

  -- anon must hold no EXECUTE on either function (004 check-10 pattern)
  foreach fn in array array['accrue_rent', 'get_income_summary'] loop
    select exists (
      select 1
        from pg_proc p
        join pg_namespace nm on nm.oid = p.pronamespace
        join aclexplode(p.proacl) ax on true
       where nm.nspname = 'public' and p.proname = fn
         and ax.grantee = (select oid from pg_roles where rolname = 'anon')
    ) into anon_execute;
    if anon_execute then
      raise exception 'CHECK FAILED [6b]: anon has grants on %', fn;
    end if;
  end loop;
  if not has_function_privilege('authenticated', 'public.get_income_summary(uuid)', 'execute') then
    raise exception 'CHECK FAILED [6b]: authenticated cannot execute get_income_summary';
  end if;
  raise notice 'OK [6b]: anon holds no EXECUTE; authenticated can read income';

  select count(*) into n_policies from pg_policies
   where schemaname = 'public' and tablename = 'rent_periods';
  if n_policies <> 0 then
    raise exception 'CHECK FAILED [6c]: rent_periods has % policies (expected 0)', n_policies;
  end if;
  select has_table_privilege('anon', 'public.rent_periods', 'select') into treasury_readable;
  if treasury_readable then
    raise exception 'CHECK FAILED [6c]: anon can select rent_periods';
  end if;
  if not has_table_privilege('anon', 'public.bank_treasury', 'select') then
    raise exception 'CHECK FAILED [6c]: anon cannot read bank_treasury (transparency)';
  end if;
  raise notice 'OK [6c]: rent_periods not client-readable; bank_treasury public-read';
end;
$$;

-- ---------------------------------------------------------------------------
-- cleanup: remove fixture pixels, restore tunables + treasury. Fixture
-- profiles + ledger rows stay (ledger is append-only by design; 004 pattern).
-- ---------------------------------------------------------------------------
do $$
begin
  delete from public.pixels;
  update public.bank_parameters set value_integer = 1 where key = 'rent_yield_percent';
  update public.bank_treasury set tokens = 10000000 where id;
  perform cron.alter_job(
         (select jobid from cron.job where jobname = 'faucet-rent-accrual'),
         active := true);
  raise notice 'OK [cleanup]: fixture pixels removed, tunables restored, cron re-activated';
end;
$$;

select 'VERIFICATION 005: ALL CHECKS PASSED' as result;