-- ============================================================================
-- Ticket 013 (session auth) — verification script. Run AFTER
-- `supabase db reset` (or `supabase migration up`) as the postgres superuser:
--   docker exec -i supabase_db_inkcity psql -U postgres -d postgres \
--     < docs/tickets/verification/013.sql
--
-- "Runs clean" = every CHECK prints OK and the script ends with
-- VERIFICATION 013: ALL CHECKS PASSED, with no unexpected errors.
--
-- Covers the two SQL-visible halves of ticket 013:
--   * sign_up session binding (migration 20261209150000): with auth.uid() set,
--     the profile binds to the signed-in auth user; double sign-up is refused;
--     the service-key path (auth.uid() NULL) keeps the legacy stub behavior;
--     grants are EXECUTE-for-authenticated (nothing broader).
--   * the pre-existing RPC identity-binding checks (003/004 pattern) that were
--     dormant while routes used the service key: exercised here with
--     request.jwt.claims + `set role authenticated`, exactly how a user-token
--     call arrives.
--
-- auth.uid() simulation follows docs/tickets/verification/003.sql:
--   select set_config('request.jwt.claims', '{"sub":"<uuid>"}', false);
--   set role authenticated;
-- ============================================================================

\set ON_ERROR_STOP on

-- ---------------------------------------------------------------------------
-- fixtures: two auth users (profiles created below via their own paths), one
-- fresh auth user WITHOUT a profile (the sign_up binding case).
-- ---------------------------------------------------------------------------
insert into auth.users (id, email, email_confirmed_at, confirmation_token,
                        recovery_token, email_change_token_new,
                        email_change, email_change_token_current,
                        reauthentication_token, phone_change, phone_change_token)
values ('00000000-0000-4000-8000-0000000000d1', 'verify-013-a@example.test',
        now(), '', '', '', '', '', '', '', ''),
       ('00000000-0000-4000-8000-0000000000d2', 'verify-013-b@example.test',
        now(), '', '', '', '', '', '', '', ''),
       ('00000000-0000-4000-8000-0000000000d3', 'verify-013-new@example.test',
        now(), '', '', '', '', '', '', '', '');

-- A and B exist as profiles (003 trigger funds their wallets via onboarding).
insert into public.profiles (id, display_name)
values ('00000000-0000-4000-8000-0000000000d1', 'Verifier 013 A'),
       ('00000000-0000-4000-8000-0000000000d2', 'Verifier 013 B')
on conflict (id) do nothing;

-- ---------------------------------------------------------------------------
-- 1. grants: sign_up is EXECUTE for authenticated, NOT for anon or public.
-- ---------------------------------------------------------------------------
do $$
begin
  if not has_function_privilege('authenticated', 'public.sign_up(text)', 'EXECUTE') then
    raise exception 'CHECK FAILED [1]: authenticated lost EXECUTE on sign_up';
  end if;
  if has_function_privilege('anon', 'public.sign_up(text)', 'EXECUTE') then
    raise exception 'CHECK FAILED [1]: anon unexpectedly can execute sign_up';
  end if;
  if has_function_privilege('public', 'public.sign_up(text)', 'EXECUTE') then
    raise exception 'CHECK FAILED [1]: PUBLIC unexpectedly can execute sign_up';
  end if;
  raise notice 'OK [1]: sign_up grants = authenticated only (005 revocations intact elsewhere)';
end;
$$;

-- ---------------------------------------------------------------------------
-- 2. sign_up binds to the session user: as auth user d3 (no profile yet),
--    sign_up must create the profile with id = auth.uid(), fund the starter
--    grant (003 trigger), and generate the owned home base.
-- ---------------------------------------------------------------------------
do $$
declare
  r jsonb;
  v_district uuid;
  v_owner uuid;
  v_ink integer;
begin
  perform set_config('request.jwt.claims',
    '{"sub":"00000000-0000-4000-8000-0000000000d3"}', false);
  execute $q$ set role authenticated $q$;

  select public.sign_up('Verifier 013 New') into r;
  if r->>'success' is distinct from 'true' then
    raise exception 'CHECK FAILED [2]: sign_up as d3 failed: %', r;
  end if;
  if r->>'profile_id' is distinct from '00000000-0000-4000-8000-0000000000d3' then
    raise exception 'CHECK FAILED [2]: profile_id % <> session uid', r->>'profile_id';
  end if;

  -- the profile really belongs to the auth user
  if not exists (select 1 from public.profiles
                 where id = '00000000-0000-4000-8000-0000000000d3') then
    raise exception 'CHECK FAILED [2]: no profile row for the session user';
  end if;

  -- home base generated and owned by the session user
  select home_district_id into v_district from public.profiles
   where id = '00000000-0000-4000-8000-0000000000d3';
  select owner_profile_id into v_owner from public.districts where id = v_district;
  if v_owner is distinct from '00000000-0000-4000-8000-0000000000d3' then
    raise exception 'CHECK FAILED [2]: home base not owned by the session user';
  end if;

  -- starter grant landed (003 trigger fired through the session path too)
  select ink into v_ink from public.wallets
   where profile_id = '00000000-0000-4000-8000-0000000000d3';
  if v_ink is null or v_ink <= 0 then
    raise exception 'CHECK FAILED [2]: session sign_up got no starter ink (ink=%)', v_ink;
  end if;
  raise notice 'OK [2]: sign_up bound to auth.uid(), starter grant + home base intact';
end;
$$;

-- ---------------------------------------------------------------------------
-- 3. double sign-up refused: the same session user calling sign_up again gets
--    profile_exists (no second profile, no second starter grant).
-- ---------------------------------------------------------------------------
do $$
declare
  r jsonb;
  v_rows integer;
begin
  perform set_config('request.jwt.claims',
    '{"sub":"00000000-0000-4000-8000-0000000000d3"}', false);
  execute $q$ set role authenticated $q$;

  select public.sign_up('Verifier 013 New Again') into r;
  if r->>'error' is distinct from 'profile_exists' then
    raise exception 'CHECK FAILED [3]: second sign_up returned %', r;
  end if;
  select count(*) into v_rows from public.profiles
   where id = '00000000-0000-4000-8000-0000000000d3';
  if v_rows <> 1 then
    raise exception 'CHECK FAILED [3]: profile count % <> 1 after refusal', v_rows;
  end if;
  raise notice 'OK [3]: second sign_up for the same auth user refused (profile_exists)';
end;
$$;

-- ---------------------------------------------------------------------------
-- 4. service-key path unchanged: superuser context (auth.uid() NULL) keeps the
--    legacy stub behavior — a fresh uuid + auth.users stub row, no error.
--    The stub's id (random per run) is recorded for cleanup.
-- ---------------------------------------------------------------------------
create temp table fixture_auth_ids (id uuid);

do $$
declare
  r jsonb;
  v_stub integer;
begin
  perform set_config('request.jwt.claims', '', false);
  reset role;

  select public.sign_up('Legacy Tooling 013') into r;
  if r->>'success' is distinct from 'true' then
    raise exception 'CHECK FAILED [4]: service-key sign_up failed: %', r;
  end if;
  select count(*) into v_stub from auth.users
   where id = (r->>'profile_id')::uuid;
  if v_stub <> 1 then
    raise exception 'CHECK FAILED [4]: legacy stub auth.users row not created';
  end if;
  insert into fixture_auth_ids values ((r->>'profile_id')::uuid);
  raise notice 'OK [4]: service-key (auth.uid() NULL) sign_up keeps legacy stub behavior';
end;
$$;

-- ---------------------------------------------------------------------------
-- 5. RPC identity binding (the dormant 003/004 checks), as `authenticated`:
--    5a. user A acting as B (p_user_id = B) -> forbidden.
--    5b. user A acting as itself, placing on the unowned seeded district ->
--        success, and the pixel is owned by A.
--    5c. user B reclaiming A's pixel -> forbidden (not the owner).
--    5d. user A reclaiming their own pixel -> success.
--    Role/claims persist between statements; cleanup at the end.
-- ---------------------------------------------------------------------------
select set_config('request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000d1"}', false);
set role authenticated;

do $$
declare
  r jsonb;
  v_district uuid;
  v_owner uuid;
begin
  -- 5a: cross-user placement refused
  select id into v_district from public.districts where name = 'MVP Plaza';
  r := public.place_pixel('00000000-0000-4000-8000-0000000000d2', v_district, 0, 0, 'ff2d2d');
  if r->>'error' is distinct from 'forbidden' then
    raise exception 'CHECK FAILED [5a]: place_pixel as A with p_user_id=B returned %', r;
  end if;

  -- 5b: self placement succeeds on the unowned seeded district
  r := public.place_pixel('00000000-0000-4000-8000-0000000000d1', v_district, 0, 0, 'ff2d2d');
  if r->>'success' is distinct from 'true' then
    raise exception 'CHECK FAILED [5b]: place_pixel as A (self) failed: %', r;
  end if;
  select owner_profile_id into v_owner from public.pixels
   where district_id = v_district and x = 0 and y = 0;
  if v_owner is distinct from '00000000-0000-4000-8000-0000000000d1' then
    raise exception 'CHECK FAILED [5b]: pixel owner % <> A', v_owner;
  end if;
  raise notice 'OK [5a/5b]: cross-user place refused (forbidden); self place succeeded + owned';
end;
$$;

-- 5c/5d need separate sessions per user; claims are per-statement here.
select set_config('request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000d2"}', false);

do $$
declare
  r jsonb;
  v_district uuid;
begin
  select id into v_district from public.districts where name = 'MVP Plaza';
  r := public.reclaim_pixel('00000000-0000-4000-8000-0000000000d2', v_district, 0, 0);
  if r->>'error' is distinct from 'not_your_pixel' then
    raise exception 'CHECK FAILED [5c]: reclaim as B of A''s pixel returned %', r;
  end if;
  raise notice 'OK [5c]: reclaiming another player''s pixel refused (not_your_pixel)';
end;
$$;

select set_config('request.jwt.claims',
  '{"sub":"00000000-0000-4000-8000-0000000000d1"}', false);

do $$
declare
  r jsonb;
  v_district uuid;
begin
  select id into v_district from public.districts where name = 'MVP Plaza';
  r := public.reclaim_pixel('00000000-0000-4000-8000-0000000000d1', v_district, 0, 0);
  if r->>'success' is distinct from 'true' then
    raise exception 'CHECK FAILED [5d]: reclaim of own pixel failed: %', r;
  end if;
  raise notice 'OK [5d]: reclaiming own pixel succeeded';
end;
$$;

-- ---------------------------------------------------------------------------
-- cleanup: drop fixtures so the script can be re-run. Order matters:
-- FKs first (pixels -> home districts -> profiles), and the ledger is
-- append-only, so its delete trigger is disabled for cleanup only
-- (same pattern as 002/003 verification).
-- ---------------------------------------------------------------------------
reset role;
select set_config('request.jwt.claims', '', false);

delete from public.pixels
 where district_id in (select id from public.districts
                        where owner_profile_id in (
                          '00000000-0000-4000-8000-0000000000d1',
                          '00000000-0000-4000-8000-0000000000d2',
                          '00000000-0000-4000-8000-0000000000d3'));

update public.profiles set home_district_id = null
 where id in ('00000000-0000-4000-8000-0000000000d3')
    or display_name = 'Legacy Tooling 013';

delete from public.districts
 where owner_profile_id in ('00000000-0000-4000-8000-0000000000d3')
    or owner_profile_id = (select id from public.profiles
                            where display_name = 'Legacy Tooling 013');

alter table public.ledger disable trigger ledger_no_delete;
delete from public.ledger
 where profile_id in ('00000000-0000-4000-8000-0000000000d1',
                      '00000000-0000-4000-8000-0000000000d2',
                      '00000000-0000-4000-8000-0000000000d3')
    or profile_id = (select id from public.profiles
                      where display_name = 'Legacy Tooling 013');
alter table public.ledger enable trigger ledger_no_delete;

delete from public.player_objectives
 where profile_id in ('00000000-0000-4000-8000-0000000000d1',
                      '00000000-0000-4000-8000-0000000000d2',
                      '00000000-0000-4000-8000-0000000000d3');

delete from public.wallets
 where profile_id in ('00000000-0000-4000-8000-0000000000d1',
                      '00000000-0000-4000-8000-0000000000d2',
                      '00000000-0000-4000-8000-0000000000d3');

delete from public.profiles
 where id in ('00000000-0000-4000-8000-0000000000d1',
              '00000000-0000-4000-8000-0000000000d2',
              '00000000-0000-4000-8000-0000000000d3')
    or id in (select id from fixture_auth_ids);

delete from auth.users
 where id in ('00000000-0000-4000-8000-0000000000d1',
              '00000000-0000-4000-8000-0000000000d2',
              '00000000-0000-4000-8000-0000000000d3')
    or id in (select id from fixture_auth_ids);

drop table fixture_auth_ids;

select 'VERIFICATION 013: ALL CHECKS PASSED' as result;
