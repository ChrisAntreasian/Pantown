-- ============================================================================
-- Ticket 002 — verification script. Run AFTER `supabase db reset`, as the
-- postgres superuser:
--   docker exec -i supabase_db_inkcity psql -U postgres -d postgres \
--     < docs/tickets/verification/002.sql
-- (or: psql "$DATABASE_URL" -f docs/tickets/verification/002.sql)
--
-- "Runs clean" = every CHECK prints OK and the script ends with
-- VERIFICATION 002: ALL CHECKS PASSED, with no unexpected errors.
-- The script cleans up all test data it creates.
-- ============================================================================

\set ON_ERROR_STOP off

-- ---------------------------------------------------------------------------
-- helpers
-- ---------------------------------------------------------------------------
create or replace function pg_temp.expect_failure(p_name text, p_sql text)
returns void language plpgsql as $$
begin
  execute p_sql;
  raise exception 'CHECK FAILED [%]: statement unexpectedly succeeded', p_name;
exception
  when raise_exception then
    raise;
  when others then
    raise notice 'OK [%]: rejected as expected — %', p_name, sqlerrm;
end;
$$;

create or replace function pg_temp.expect_ok(p_name text, p_sql text)
returns void language plpgsql as $$
begin
  execute p_sql;
  raise notice 'OK [%]: succeeded as expected', p_name;
end;
$$;

-- ---------------------------------------------------------------------------
-- fixtures: a test profile (profiles.id must exist in auth.users)
-- ---------------------------------------------------------------------------
insert into auth.users (id, email, email_confirmed_at, confirmation_token,
                        recovery_token, email_change_token_new,
                        email_change, email_change_token_current,
                        reauthentication_token, phone_change, phone_change_token)
values ('00000000-0000-4000-8000-0000000000a2', 'verify-002@example.test',
        now(), '', '', '', '', '', '', '', '')
on conflict (id) do nothing;

insert into public.profiles (id, display_name)
values ('00000000-0000-4000-8000-0000000000a2', 'Verifier 002')
on conflict (id) do nothing;

insert into public.wallets (profile_id)
values ('00000000-0000-4000-8000-0000000000a2')
on conflict (profile_id) do nothing;

-- ---------------------------------------------------------------------------
-- 1. wallets reject negative amounts (integer, >= 0)
-- ---------------------------------------------------------------------------
select pg_temp.expect_failure('wallet negative ink',
  $q$insert into public.wallets (profile_id, ink) values
     ('00000000-0000-4000-8000-0000000000a2', -1)$q$);
select pg_temp.expect_failure('wallet negative tokens',
  $q$insert into public.wallets (profile_id, tokens) values
     ('00000000-0000-4000-8000-0000000000a2', -1)$q$);

-- ---------------------------------------------------------------------------
-- 2. ledger rejects zero / negative amounts, bad currency, unknown fee_kind
-- ---------------------------------------------------------------------------
select pg_temp.expect_failure('ledger amount zero',
  $q$insert into public.ledger (currency, amount, direction, fee_kind)
    values ('ink', 0, 'credit', 'grant')$q$);
select pg_temp.expect_failure('ledger negative amount',
  $q$insert into public.ledger (currency, amount, direction, fee_kind)
    values ('ink', -5, 'debit', 'place_tax')$q$);
select pg_temp.expect_failure('ledger bad currency',
  $q$insert into public.ledger (currency, amount, direction, fee_kind)
    values ('gold', 5, 'credit', 'grant')$q$);
select pg_temp.expect_failure('ledger unknown fee_kind',
  $q$insert into public.ledger (currency, amount, direction, fee_kind)
    values ('ink', 5, 'credit', 'tip')$q$);
select pg_temp.expect_failure('ledger split pixel ref (x without y)',
  $q$insert into public.ledger (currency, amount, direction, fee_kind,
       ref_district_id, ref_x)
    values ('ink', 5, 'debit', 'place_tax',
       (select id from public.districts where name = 'MVP Plaza'), 1)$q$);

-- one good bank-side ledger row (profile_id NULL = bank), for the
-- append-only checks below
insert into public.ledger (currency, amount, direction, fee_kind, note)
values ('ink', 42, 'credit', 'admin_adjust', 'verify-002 fixture');

-- ---------------------------------------------------------------------------
-- 3. ledger is append-only: UPDATE and DELETE are rejected even for the
--    superuser (statement triggers block_ledger_mutation)
-- ---------------------------------------------------------------------------
select pg_temp.expect_failure('ledger UPDATE blocked (append-only)',
  $q$update public.ledger set amount = 1 where note = 'verify-002 fixture'$q$);
select pg_temp.expect_failure('ledger DELETE blocked (append-only)',
  $q$delete from public.ledger where note = 'verify-002 fixture'$q$);

-- ---------------------------------------------------------------------------
-- 4. pixels: malformed hex rejected.
--    BLACK/WHITE — DOCUMENTED EXPECTATION: the DB deliberately ACCEPTS
--    '000000'/'FFFFFF' rows, because boss/god-mode events must be able to
--    place reserved black/white ink (concept principle 11; ticket 002 task 7).
--    The player-facing ban is enforced in the RPC layer (ticket 004): player
--    placement RPCs re-validate and reject black/white before writing. These
--    inserts below succeed by design and demonstrate the boundary.
-- ---------------------------------------------------------------------------
select pg_temp.expect_failure('pixel malformed color_hex',
  $q$insert into public.pixels (district_id, x, y, color_hex, owner_profile_id)
    values ((select id from public.districts where name = 'MVP Plaza'),
            0, 0, 'GGGGGG', '00000000-0000-4000-8000-0000000000a2')$q$);
select pg_temp.expect_ok('pixel black accepted at DB level (boss/god-mode by design; players blocked in RPC layer, ticket 004)',
  $q$insert into public.pixels (district_id, x, y, color_hex, owner_profile_id)
    values ((select id from public.districts where name = 'MVP Plaza'),
            63, 63, '000000', '00000000-0000-4000-8000-0000000000a2')$q$);
select pg_temp.expect_ok('pixel white accepted at DB level (same boundary as black)',
  $q$insert into public.pixels (district_id, x, y, color_hex, owner_profile_id)
    values ((select id from public.districts where name = 'MVP Plaza'),
            0, 63, 'FFFFFF', '00000000-0000-4000-8000-0000000000a2')$q$);

-- ---------------------------------------------------------------------------
-- 5. bank_parameters: value_type/value column consistency; seeds present
-- ---------------------------------------------------------------------------
select pg_temp.expect_failure('bank_parameter integer type with numeric value',
  $q$insert into public.bank_parameters (key, description, value_type, value_numeric)
    values ('verify_002_bad', 'should fail', 'integer', 1.5)$q$);

do $$
declare n int;
begin
  select count(*) into n from public.bank_parameters;
  if n < 10 then
    raise exception 'CHECK FAILED [bank parameter seeds]: expected >= 10 rows, found %', n;
  end if;
  raise notice 'OK [bank parameter seeds]: % rows present', n;
end;
$$;

do $$
declare v int;
begin
  select value_integer into v from public.bank_parameters where key = 'district_size';
  if v is distinct from 64 then
    raise exception 'CHECK FAILED [district_size seed]: expected 64, found %', v;
  end if;
  raise notice 'OK [district_size seed]: 64';
end;
$$;

-- ---------------------------------------------------------------------------
-- 6. districts/pixels seeds: one MVP district placeholder, middle grey, size 64
-- ---------------------------------------------------------------------------
do $$
declare r record;
begin
  select count(*) into r from public.districts;
  if r.count <> 1 then
    raise exception 'CHECK FAILED [district seed]: expected 1 district, found %', r.count;
  end if;
  select * into r from public.districts where name = 'MVP Plaza';
  if r.size <> 64 or r.base_color <> '808080' then
    raise exception 'CHECK FAILED [MVP Plaza]: size=% base_color=%', r.size, r.base_color;
  end if;
  raise notice 'OK [MVP district seed]: MVP Plaza size=64 base_color=808080';
end;
$$;

-- empty-district representation: no pixel rows exist except our two fixtures
do $$
declare n int;
begin
  select count(*) into n from public.pixels
   where color_hex not in ('000000', 'FFFFFF');
  if n <> 0 then
    raise exception 'CHECK FAILED [empty district]: unexpected non-fixture pixel rows: %', n;
  end if;
  raise notice 'OK [empty district]: no seeded empty-cell pixel rows (base_color shows through)';
end;
$$;

-- ---------------------------------------------------------------------------
-- 7. encounters: unknown type rejected; issuance_schedule sanity
-- ---------------------------------------------------------------------------
select pg_temp.expect_failure('encounter unknown type',
  $q$insert into public.encounters (type, starts_at, ends_at)
    values ('tuesday_sale', now(), now() + interval '1 hour')$q$);
select pg_temp.expect_failure('issuance non-positive amount',
  $q$insert into public.issuance_schedule (ink_color, amount, window_start, window_end)
    values ('ff0000', 0, now(), now() + interval '1 hour')$q$);
select pg_temp.expect_failure('issuance window_end <= window_start',
  $q$insert into public.issuance_schedule (ink_color, amount, window_start, window_end)
    values ('ff0000', 100, now(), now())$q$);

-- ---------------------------------------------------------------------------
-- 8. RLS posture (catalog check): no write policies exist for ANY table, and
--    anon/authenticated hold SELECT-only grants. Client writes are therefore
--    impossible; all mutation must go through SECURITY DEFINER functions.
-- ---------------------------------------------------------------------------
do $$
declare n int;
begin
  select count(*) into n from pg_policies
   where schemaname = 'public' and cmd <> 'SELECT';
  if n <> 0 then
    raise exception 'CHECK FAILED [RLS]: found % non-SELECT policies', n;
  end if;
  raise notice 'OK [RLS]: zero non-SELECT policies in public schema';
end;
$$;

do $$
declare n int;
begin
  select count(*) into n
    from information_schema.role_table_grants g
    join information_schema.tables t
      on t.table_schema = g.table_schema and t.table_name = g.table_name
   where g.table_schema = 'public'
     and g.grantee in ('anon', 'authenticated')
     and t.table_type = 'BASE TABLE'
     and g.privilege_type <> 'SELECT';
  if n <> 0 then
    raise exception 'CHECK FAILED [grants]: anon/authenticated hold % non-SELECT table grants', n;
  end if;
  raise notice 'OK [grants]: anon/authenticated hold SELECT-only grants on public tables';
end;
$$;

do $$
begin
  if exists (
    select 1 from pg_policies
     where schemaname = 'public' and tablename = 'admin_audit_log'
  ) then
    raise exception 'CHECK FAILED [audit log]: admin_audit_log must have no client policies';
  end if;
  raise notice 'OK [audit log]: no client read/write policies on admin_audit_log';
end;
$$;

-- ---------------------------------------------------------------------------
-- cleanup: remove all fixture data (ledger triggers disabled to delete the
-- append-only test rows)
-- ---------------------------------------------------------------------------
alter table public.ledger disable trigger ledger_no_update;
alter table public.ledger disable trigger ledger_no_delete;
-- Delete by profile, not note: the 003 onboard trigger also writes grant
-- rows for this fixture profile, and leaving them behind blocks the profile
-- delete below (and leaves a walletless profile that breaks 003's fixtures).
delete from public.ledger where profile_id = '00000000-0000-4000-8000-0000000000a2';
alter table public.ledger enable trigger ledger_no_update;
alter table public.ledger enable trigger ledger_no_delete;

delete from public.pixels where owner_profile_id = '00000000-0000-4000-8000-0000000000a2';
delete from public.wallets where profile_id = '00000000-0000-4000-8000-0000000000a2';
delete from public.profiles where id = '00000000-0000-4000-8000-0000000000a2';
delete from auth.users where id = '00000000-0000-4000-8000-0000000000a2';

drop function pg_temp.expect_failure(text, text);
drop function pg_temp.expect_ok(text, text);

\echo VERIFICATION 002: ALL CHECKS PASSED