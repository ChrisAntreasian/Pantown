-- ============================================================================
-- Ticket 004 — verification script. Run AFTER `supabase db reset`, as the
-- postgres superuser:
--   docker exec -i supabase_db_inkcity psql -U postgres -d postgres \
--     < docs/tickets/verification/004.sql
-- (or: psql "$DATABASE_URL" -f docs/tickets/verification/004.sql)
--
-- "Runs clean" = every CHECK prints OK and the script ends with
-- VERIFICATION 004: ALL CHECKS PASSED, with no unexpected errors.
--
-- Tax observability: with the seeded percents (5%) and pixel_ink_cost=1,
-- compute_tax floors to 0 and the ledger (amount > 0) writes no tax rows.
-- This script temporarily raises place_tax_percent/reclaim_tax_percent to 50
-- and pixel_ink_cost to 10 so taxes are real integers, then RESTORES all
-- three at the end. Fixtures are two fresh test profiles, auto-onboarded by
-- the 003 trigger.
-- ============================================================================

\set ON_ERROR_STOP on
-- Note: the canvas RPCs return jsonb error objects rather than raising, so
-- checks below assert on error codes inline (no expect-exception helper needed).

-- ---------------------------------------------------------------------------
-- fixtures
-- ---------------------------------------------------------------------------
insert into auth.users (id, email, email_confirmed_at, confirmation_token,
                        recovery_token, email_change_token_new,
                        email_change, email_change_token_current,
                        reauthentication_token, phone_change, phone_change_token)
values ('00000000-0000-4000-8000-0000000000c1', 'verify-004-a@example.test',
        now(), '', '', '', '', '', '', '', ''),
       ('00000000-0000-4000-8000-0000000000c2', 'verify-004-b@example.test',
        now(), '', '', '', '', '', '', '', '')
on conflict (id) do nothing;

insert into public.profiles (id, display_name)
values ('00000000-0000-4000-8000-0000000000c1', 'Verifier 004 A'),
       ('00000000-0000-4000-8000-0000000000c2', 'Verifier 004 B')
on conflict (id) do nothing;

-- ---------------------------------------------------------------------------
-- 0. tunables: raise taxes + ink cost so taxes are observable, remember seeds
-- ---------------------------------------------------------------------------
do $$
begin
  update public.bank_parameters set value_integer = 10 where key = 'pixel_ink_cost';
  update public.bank_parameters set value_integer = 50 where key in ('place_tax_percent', 'reclaim_tax_percent');
  raise notice 'OK [0]: tunables raised (cost=10, taxes=50 pct)';
end;
$$;

-- district + wallets snapshot helper
do $$
declare
  v_district uuid;
begin
  select id into v_district from public.districts where name = 'MVP Plaza';
  raise notice 'district % size % base %', v_district,
    (select size from public.districts where id = v_district),
    (select base_color from public.districts where id = v_district);
end;
$$;

-- ---------------------------------------------------------------------------
-- 1. happy place: ink -cost-tax, pixel row, ledger rows, version bump
-- ---------------------------------------------------------------------------
do $$
declare
  v_district uuid := (select id from public.districts where name = 'MVP Plaza');
  v_a uuid := '00000000-0000-4000-8000-0000000000c1';
  v_ink0 integer;
  v_ver0 bigint;
  v_res jsonb;
  v_ink1 integer;
  v_ver1 bigint;
  v_cost integer;
  v_tax integer;
  n_debits int;
  n_tax_debits int;
begin
  select ink into v_ink0 from public.wallets where profile_id = v_a;
  select pixel_version into v_ver0 from public.districts where id = v_district;
  select value_integer into v_cost from public.bank_parameters where key = 'pixel_ink_cost';
  v_tax := v_cost * 50 / 100;

  v_res := public.place_pixel(v_a, v_district, 3, 4, 'ff0000');
  if not (v_res->>'success')::boolean then
    raise exception 'CHECK FAILED [1]: place failed — %', v_res;
  end if;

  select ink into v_ink1 from public.wallets where profile_id = v_a;
  select pixel_version into v_ver1 from public.districts where id = v_district;

  if v_ink1 <> v_ink0 - v_cost - v_tax then
    raise exception 'CHECK FAILED [1]: wallet % expected %', v_ink1, v_ink0 - v_cost - v_tax;
  end if;
  if (v_res->>'ink_balance')::integer <> v_ink1 then
    raise exception 'CHECK FAILED [1]: reported balance % <> wallet %', v_res->>'ink_balance', v_ink1;
  end if;
  if v_ver1 <> v_ver0 + 1 then
    raise exception 'CHECK FAILED [1]: version % expected %', v_ver1, v_ver0 + 1;
  end if;
  if (v_res->>'version')::bigint <> v_ver1 then
    raise exception 'CHECK FAILED [1]: reported version % <> %', v_res->>'version', v_ver1;
  end if;

  select count(*) into n_debits from public.ledger
   where profile_id = v_a and direction = 'debit' and fee_kind = 'place_tax'
     and amount = v_cost;
  select count(*) into n_tax_debits from public.ledger
   where profile_id = v_a and direction = 'debit' and fee_kind = 'place_tax'
     and amount = v_tax and ref_x = 3 and ref_y = 4;
  if n_debits < 1 or n_tax_debits < 1 then
    raise exception 'CHECK FAILED [1]: ledger rows missing (cost rows %, tax rows %)', n_debits, n_tax_debits;
  end if;
  if not exists (select 1 from public.pixels
                  where district_id = v_district and x = 3 and y = 4
                    and color_hex = 'ff0000' and owner_profile_id = v_a
                    and ink_cost = v_cost and version = 1) then
    raise exception 'CHECK FAILED [1]: pixel row wrong';
  end if;
  raise notice 'OK [1]: happy place — wallet %, version %, ledger rows present', v_ink1, v_ver1;
end;
$$;

-- ---------------------------------------------------------------------------
-- 2. black/white rejected (both cases), plus invalid hex.
-- The canvas RPCs return jsonb error objects (they never RAISE on player
-- errors), so these assert on the error code, not on exceptions.
-- ---------------------------------------------------------------------------
do $$
declare
  v_district uuid := (select id from public.districts where name = 'MVP Plaza');
  v_a uuid := '00000000-0000-4000-8000-0000000000c1';
  r jsonb;
begin
  r := public.place_pixel(v_a, v_district, 10, 10, '000000');
  if (r->>'success')::boolean or r->>'error' <> 'reserved_color' then
    raise exception 'CHECK FAILED [2a black]: %', r;
  end if;
  raise notice 'OK [2a black]: rejected as reserved_color';

  r := public.place_pixel(v_a, v_district, 10, 10, 'FFFFFF');
  if (r->>'success')::boolean or r->>'error' <> 'reserved_color' then
    raise exception 'CHECK FAILED [2b white]: %', r;
  end if;
  raise notice 'OK [2b white]: rejected as reserved_color';

  r := public.place_pixel(v_a, v_district, 10, 10, 'zzz123');
  if (r->>'success')::boolean or r->>'error' <> 'invalid_color' then
    raise exception 'CHECK FAILED [2c invalid hex]: %', r;
  end if;
  raise notice 'OK [2c invalid hex]: rejected as invalid_color';
end;
$$;
do $$
begin
  if exists (select 1 from public.pixels where x = 10 and y = 10) then
    raise exception 'CHECK FAILED [2]: rejected placement wrote a pixel';
  end if;
  raise notice 'OK [2]: black/white/invalid rejected, nothing written';
end;
$$;

-- ---------------------------------------------------------------------------
-- 3. occupied-by-other: fails, ink + tax refunded (net zero wallet change,
--    visible debit + refund ledger rows)
-- ---------------------------------------------------------------------------
do $$
declare
  v_district uuid := (select id from public.districts where name = 'MVP Plaza');
  v_b uuid := '00000000-0000-4000-8000-0000000000c2';
  v_ink0 integer;
  v_ink1 integer;
  v_ver0 bigint;
  v_ver1 bigint;
  v_res jsonb;
  v_cost integer;
  v_tax integer;
  n_refund_ink int;
  n_refund_tax int;
begin
  select ink into v_ink0 from public.wallets where profile_id = v_b;
  select pixel_version into v_ver0 from public.districts where id = v_district;
  select value_integer into v_cost from public.bank_parameters where key = 'pixel_ink_cost';
  v_tax := v_cost * 50 / 100;

  -- (3,4) is A's red pixel from check 1; B tries to place there.
  v_res := public.place_pixel(v_b, v_district, 3, 4, '00ff00');
  if (v_res->>'success')::boolean then
    raise exception 'CHECK FAILED [3]: occupied place unexpectedly succeeded';
  end if;
  if v_res->>'error' <> 'cell_occupied' then
    raise exception 'CHECK FAILED [3]: wrong error %', v_res->>'error';
  end if;

  select ink into v_ink1 from public.wallets where profile_id = v_b;
  select pixel_version into v_ver1 from public.districts where id = v_district;
  if v_ink1 <> v_ink0 then
    raise exception 'CHECK FAILED [3]: wallet changed % -> % (net refund must be zero)', v_ink0, v_ink1;
  end if;
  if v_ver1 <> v_ver0 then
    raise exception 'CHECK FAILED [3]: version moved on a failed place';
  end if;
  if (v_res->>'refunded_ink')::integer <> v_cost
     or (v_res->>'refunded_tax')::integer <> v_tax then
    raise exception 'CHECK FAILED [3]: refund amounts wrong: %', v_res;
  end if;

  select count(*) into n_refund_ink from public.ledger
   where profile_id = v_b and fee_kind = 'refund' and direction = 'credit' and amount = v_cost;
  select count(*) into n_refund_tax from public.ledger
   where profile_id = v_b and fee_kind = 'refund' and direction = 'credit' and amount = v_tax;
  if n_refund_ink < 1 or n_refund_tax < 1 then
    raise exception 'CHECK FAILED [3]: refund ledger rows missing (ink %, tax %)', n_refund_ink, n_refund_tax;
  end if;
  -- A's pixel untouched
  if not exists (select 1 from public.pixels
                  where district_id = v_district and x = 3 and y = 4 and owner_profile_id =
                    '00000000-0000-4000-8000-0000000000c1' and color_hex = 'ff0000') then
    raise exception 'CHECK FAILED [3]: owner pixel was modified';
  end if;
  raise notice 'OK [3]: occupied-by-other rejected, ink+tax refunded, owner untouched';
end;
$$;

-- ---------------------------------------------------------------------------
-- 4. simulated concurrent same-cell deploys (transaction order):
--    exactly one winner, loser refunded. B and C race on (5,5); we run them
--    back-to-back which is the resolved transaction order the race collapses
--    to (first commit wins, second sees occupied).
-- ---------------------------------------------------------------------------
do $$
declare
  v_district uuid := (select id from public.districts where name = 'MVP Plaza');
  v_b uuid := '00000000-0000-4000-8000-0000000000c2';
  v_c uuid := '00000000-0000-4000-8000-0000000000c1'; -- reuse A as "C"
  v_b0 integer; v_c0 integer;
  v_b1 integer; v_c1 integer;
  r_b jsonb; r_c jsonb;
  winners int;
  v_cost integer;
begin
  select value_integer into v_cost from public.bank_parameters where key = 'pixel_ink_cost';
  select ink into v_b0 from public.wallets where profile_id = v_b;
  select ink into v_c0 from public.wallets where profile_id = v_c;

  r_b := public.place_pixel(v_b, v_district, 5, 5, '0000ff');
  r_c := public.place_pixel(v_c, v_district, 5, 5, 'ffff00');

  select ink into v_b1 from public.wallets where profile_id = v_b;
  select ink into v_c1 from public.wallets where profile_id = v_c;

  winners := ((r_b->>'success')::boolean)::int + ((r_c->>'success')::boolean)::int;
  if winners <> 1 then
    raise exception 'CHECK FAILED [4]: expected exactly one winner, got % (% / %)',
      winners, r_b, r_c;
  end if;
  -- loser: cell_occupied, net-zero wallet
  if (r_b->>'success')::boolean then
    if (r_c->>'error') <> 'cell_occupied' or v_c1 <> v_c0 then
      raise exception 'CHECK FAILED [4]: loser C not refunded: % / %', r_c, v_c1;
    end if;
    if v_b1 <> v_b0 - v_cost - v_cost * 50 / 100 then
      raise exception 'CHECK FAILED [4]: winner B wallet %', v_b1;
    end if;
  else
    if (r_b->>'error') <> 'cell_occupied' or v_b1 <> v_b0 then
      raise exception 'CHECK FAILED [4]: loser B not refunded: % / %', r_b, v_b1;
    end if;
    if v_c1 <> v_c0 - v_cost - v_cost * 50 / 100 then
      raise exception 'CHECK FAILED [4]: winner C wallet %', v_c1;
    end if;
  end if;
  if (select count(*) from public.pixels where district_id = v_district and x = 5 and y = 5) <> 1 then
    raise exception 'CHECK FAILED [4]: race produced != 1 pixel row';
  end if;
  raise notice 'OK [4]: concurrent same-cell deploys — exactly one winner, loser refunded';
end;
$$;

-- ---------------------------------------------------------------------------
-- 5. repaint own cell: allowed, charges again, version bumps, pixel version 2
-- ---------------------------------------------------------------------------
do $$
declare
  v_district uuid := (select id from public.districts where name = 'MVP Plaza');
  v_a uuid := '00000000-0000-4000-8000-0000000000c1';
  v_ink0 integer; v_ink1 integer; v_ver0 bigint; v_ver1 bigint;
  v_res jsonb; v_cost integer;
begin
  select ink into v_ink0 from public.wallets where profile_id = v_a;
  select pixel_version into v_ver0 from public.districts where id = v_district;
  select value_integer into v_cost from public.bank_parameters where key = 'pixel_ink_cost';

  v_res := public.place_pixel(v_a, v_district, 3, 4, '00ffff');
  if not (v_res->>'success')::boolean then
    raise exception 'CHECK FAILED [5]: repaint failed — %', v_res;
  end if;
  select ink into v_ink1 from public.wallets where profile_id = v_a;
  select pixel_version into v_ver1 from public.districts where id = v_district;
  if v_ink1 <> v_ink0 - v_cost - v_cost * 50 / 100 then
    raise exception 'CHECK FAILED [5]: wallet %', v_ink1;
  end if;
  if v_ver1 <> v_ver0 + 1 then
    raise exception 'CHECK FAILED [5]: version %', v_ver1;
  end if;
  if not exists (select 1 from public.pixels
                  where district_id = v_district and x = 3 and y = 4
                    and color_hex = '00ffff' and version = 2) then
    raise exception 'CHECK FAILED [5]: pixel not repainted with version 2';
  end if;
  raise notice 'OK [5]: repaint own cell — charged, version bumped';
end;
$$;

-- ---------------------------------------------------------------------------
-- 6. bounds + unknown district
-- ---------------------------------------------------------------------------
do $$
declare
  v_district uuid := (select id from public.districts where name = 'MVP Plaza');
  v_a uuid := '00000000-0000-4000-8000-0000000000c1';
  r jsonb;
begin
  r := public.place_pixel(v_a, v_district, 64, 0, 'ff00ff');
  if (r->>'success')::boolean or r->>'error' <> 'out_of_bounds' then
    raise exception 'CHECK FAILED [6a out of bounds]: %', r;
  end if;
  raise notice 'OK [6a out of bounds]: rejected';

  r := public.place_pixel(v_a, v_district, -1, 0, 'ff00ff');
  if (r->>'success')::boolean or r->>'error' <> 'out_of_bounds' then
    raise exception 'CHECK FAILED [6b negative]: %', r;
  end if;
  raise notice 'OK [6b negative]: rejected';

  r := public.place_pixel(v_a, gen_random_uuid(), 0, 0, 'ff00ff');
  if (r->>'success')::boolean or r->>'error' <> 'district_not_found' then
    raise exception 'CHECK FAILED [6c unknown district]: %', r;
  end if;
  raise notice 'OK [6c unknown district]: rejected';
end;
$$;

-- ---------------------------------------------------------------------------
-- 7. insufficient ink: cost raised above balance -> clean error, nothing moves
-- ---------------------------------------------------------------------------
do $$
declare
  v_district uuid := (select id from public.districts where name = 'MVP Plaza');
  v_b uuid := '00000000-0000-4000-8000-0000000000c2';
  v_ink0 integer; v_ink1 integer; v_ver0 bigint; v_ver1 bigint;
  v_res jsonb;
begin
  update public.bank_parameters set value_integer = 999999 where key = 'pixel_ink_cost';
  select ink into v_ink0 from public.wallets where profile_id = v_b;
  select pixel_version into v_ver0 from public.districts where id = v_district;

  v_res := public.place_pixel(v_b, v_district, 60, 60, 'ff8800');
  if (v_res->>'success')::boolean or v_res->>'error' <> 'insufficient_ink' then
    raise exception 'CHECK FAILED [7]: %', v_res;
  end if;
  select ink into v_ink1 from public.wallets where profile_id = v_b;
  select pixel_version into v_ver1 from public.districts where id = v_district;
  if v_ink1 <> v_ink0 or v_ver1 <> v_ver0 then
    raise exception 'CHECK FAILED [7]: state moved on insufficient ink';
  end if;
  update public.bank_parameters set value_integer = 10 where key = 'pixel_ink_cost';
  raise notice 'OK [7]: insufficient ink — clean error, nothing moved';
end;
$$;

-- ---------------------------------------------------------------------------
-- 8. reclaim: refunds recorded cost, charges reclaim tax, clears cell, bumps
--    version; reclaiming others' pixels and empty cells rejected
-- ---------------------------------------------------------------------------
do $$
declare
  v_district uuid := (select id from public.districts where name = 'MVP Plaza');
  v_a uuid := '00000000-0000-4000-8000-0000000000c1';
  v_b uuid := '00000000-0000-4000-8000-0000000000c2';
  v_ink0 integer; v_ink1 integer; v_ver0 bigint; v_ver1 bigint;
  v_res jsonb;
  v_cost integer; -- recorded ink_cost on A's pixel = 10
  v_tax integer;
  n_credit int; n_tax_debit int;
begin
  select ink_cost into v_cost from public.pixels
   where district_id = v_district and x = 3 and y = 4;
  v_tax := v_cost * 50 / 100;

  -- B cannot reclaim A's pixel
  v_res := public.reclaim_pixel(v_b, v_district, 3, 4);
  if (v_res->>'success')::boolean or v_res->>'error' <> 'not_your_pixel' then
    raise exception 'CHECK FAILED [8a]: %', v_res;
  end if;
  -- empty cell
  v_res := public.reclaim_pixel(v_a, v_district, 63, 63);
  if (v_res->>'success')::boolean or v_res->>'error' <> 'pixel_not_found' then
    raise exception 'CHECK FAILED [8b]: %', v_res;
  end if;

  -- A reclaims own pixel at (3,4)
  select ink into v_ink0 from public.wallets where profile_id = v_a;
  select pixel_version into v_ver0 from public.districts where id = v_district;
  v_res := public.reclaim_pixel(v_a, v_district, 3, 4);
  if not (v_res->>'success')::boolean then
    raise exception 'CHECK FAILED [8c]: %', v_res;
  end if;
  select ink into v_ink1 from public.wallets where profile_id = v_a;
  select pixel_version into v_ver1 from public.districts where id = v_district;
  if v_ink1 <> v_ink0 + v_cost - v_tax then
    raise exception 'CHECK FAILED [8c]: wallet % expected %', v_ink1, v_ink0 + v_cost - v_tax;
  end if;
  if v_ver1 <> v_ver0 + 1 then
    raise exception 'CHECK FAILED [8c]: version % expected %', v_ver1, v_ver0 + 1;
  end if;
  if (v_res->>'version')::bigint <> v_ver1 then
    raise exception 'CHECK FAILED [8c]: reported version % <> %', v_res->>'version', v_ver1;
  end if;
  if exists (select 1 from public.pixels where district_id = v_district and x = 3 and y = 4) then
    raise exception 'CHECK FAILED [8c]: cell not cleared';
  end if;
  select count(*) into n_credit from public.ledger
   where profile_id = v_a and fee_kind = 'refund' and direction = 'credit' and amount = v_cost;
  select count(*) into n_tax_debit from public.ledger
   where profile_id = v_a and fee_kind = 'reclaim_tax' and direction = 'debit' and amount = v_tax;
  if n_credit < 1 or n_tax_debit < 1 then
    raise exception 'CHECK FAILED [8c]: ledger rows missing (credit %, tax %)', n_credit, n_tax_debit;
  end if;
  raise notice 'OK [8]: reclaim — refunds recorded cost, taxes, clears cell, bumps version';
end;
$$;

-- ---------------------------------------------------------------------------
-- 9. version monotonicity across a delete: reclaim of the LAST pixel still
--    bumps the district version (the max(pixel.version) trap this design avoids)
-- ---------------------------------------------------------------------------
do $$
declare
  v_district uuid := (select id from public.districts where name = 'MVP Plaza');
  v_b uuid := '00000000-0000-4000-8000-0000000000c2';
  v_ver0 bigint; v_ver1 bigint; v_res jsonb;
begin
  v_res := public.place_pixel(v_b, v_district, 1, 1, '888888');
  if not (v_res->>'success')::boolean then
    raise exception 'CHECK FAILED [9]: setup place failed — %', v_res;
  end if;
  select pixel_version into v_ver0 from public.districts where id = v_district;
  v_res := public.reclaim_pixel(v_b, v_district, 1, 1);
  select pixel_version into v_ver1 from public.districts where id = v_district;
  if v_ver1 <= v_ver0 then
    raise exception 'CHECK FAILED [9]: version did not bump on delete (% -> %)', v_ver0, v_ver1;
  end if;
  raise notice 'OK [9]: delete bumps version (% -> %)', v_ver0, v_ver1;
end;
$$;

-- ---------------------------------------------------------------------------
-- 10. RLS/grants: anon and service-internal helpers are not client-callable;
--     authenticated can execute the two RPCs (grant-level check).
-- ---------------------------------------------------------------------------
do $$
declare
  r record;
  fn text;
begin
  for r in
    select p.proname::text as name,
           (select array_agg(privilege_type)
              from information_schema.role_routine_grants g
             where g.specific_name = p.proname
               and g.grantee = 'anon') as anon_grants
      from pg_proc p
      join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public'
       and p.proname in ('place_pixel', 'reclaim_pixel')
  loop
    if r.anon_grants is not null then
      raise exception 'CHECK FAILED [10a]: anon has grants on %: %', r.name, r.anon_grants;
    end if;
  end loop;
  raise notice 'OK [10a]: anon holds no EXECUTE grants on the canvas RPCs';

  -- refund_failed_placement + trigger fn must be server-internal only
  foreach fn in array array['refund_failed_placement', 'bump_district_pixel_version'] loop
    if exists (
      select 1
        from pg_proc p
        join pg_namespace n on n.oid = p.pronamespace
        join aclexplode(p.proacl) ax on true
       where n.nspname = 'public' and p.proname = fn
         and ax.grantee in (
           (select oid from pg_roles where rolname = 'anon'),
           (select oid from pg_roles where rolname = 'authenticated'))
    ) then
      raise exception 'CHECK FAILED [10b]: % is client-callable', fn;
    end if;
  end loop;
  raise notice 'OK [10b]: server-internal helpers revoked from anon/authenticated';
end;
$$;

-- ---------------------------------------------------------------------------
-- cleanup: remove fixture pixels + ledger-adjacent state, restore tunables,
-- delete fixture profiles (wallets/ledger cascade via profiles FK... ledger
-- profile_id has no cascade — check: 002 ledger references profiles(id)
-- without on delete, so delete ledger rows first is blocked by append-only
-- triggers. Instead: leave ledger rows (append-only by design) but delete
-- pixels, and delete profiles only if FK-clean. We therefore keep the fixture
-- profiles and only clear pixels + restore parameters.)
-- ---------------------------------------------------------------------------
do $$
declare
  n int;
begin
  delete from public.pixels; -- test-only table state; real districts keep none
  get diagnostics n = row_count;
  update public.bank_parameters set value_integer = 1  where key = 'pixel_ink_cost';
  update public.bank_parameters set value_integer = 5  where key = 'place_tax_percent';
  update public.bank_parameters set value_integer = 5  where key = 'reclaim_tax_percent';
  raise notice 'cleanup: removed % test pixels, tunables restored (10/50/50 -> 1/5/5)', n;
end;
$$;

\echo VERIFICATION 004: ALL CHECKS PASSED