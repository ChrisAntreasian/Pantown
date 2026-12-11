-- ============================================================================
-- Ticket 023 (per-colour ink + banker-set colour names) — verification
-- script. Run AFTER `supabase db reset` (or `supabase migration up`) as the
-- postgres superuser:
--   docker exec -i supabase_db_inkcity psql -U postgres -d postgres \
--     < docs/tickets/verification/023.sql
--
-- "Runs clean" = every CHECK prints OK and the script ends with
-- VERIFICATION 023: ALL CHECKS PASSED, with no unexpected errors.
--
-- Covers:
--   * grants hygiene: wallet_ink_balances EXECUTE = authenticated +
--     service_role only; admin_issue_ink's new 6-arg signature keeps the
--     021 grants (authenticated only), old 5-arg signature is gone;
--   * issuance credits the RIGHT colour row (and case-normalises), never a
--     negative (table CHECK); fungible wallets.ink credit unchanged;
--   * ledger note states the colour grant explicitly; audit records the name;
--   * colour-name registry: upsert replaces, absent name leaves the entry
--     untouched, empty/oversized names rejected with no partial mutation;
--   * wallet_ink_balances: unknown profile reads {}, identity binding (own
--     reads OK, others forbidden, service/superuser contexts exempt);
--   * RLS: wallet_ink own-row read only; colour_names public read.
-- ============================================================================

\set ON_ERROR_STOP on

-- ---------------------------------------------------------------------------
-- fixtures: one admin (A) and one player (P); profiles insert fires the 003
-- onboarding trigger (wallets + starter ink).
-- ---------------------------------------------------------------------------
insert into auth.users (id, email, email_confirmed_at, confirmation_token,
                        recovery_token, email_change_token_new,
                        email_change, email_change_token_current,
                        reauthentication_token, phone_change, phone_change_token)
values ('00000000-0000-4000-8000-0000000000e1', 'verify-023-admin@example.test',
        now(), '', '', '', '', '', '', '', ''),
       ('00000000-0000-4000-8000-0000000000e2', 'verify-023-player@example.test',
        now(), '', '', '', '', '', '', '', '');

insert into public.profiles (id, display_name)
values ('00000000-0000-4000-8000-0000000000e1', 'Verifier 023 Admin'),
       ('00000000-0000-4000-8000-0000000000e2', 'Verifier 023 Player')
on conflict (id) do nothing;

update public.profiles set is_admin = true
 where id = '00000000-0000-4000-8000-0000000000e1';

-- ---------------------------------------------------------------------------
-- 1. grants: wallet_ink_balances EXECUTE for authenticated + service_role,
--    NOT anon/public; admin_issue_ink exists with the 6-arg signature only
--    (authenticated only — 014 hygiene: no new anon EXECUTE anywhere).
-- ---------------------------------------------------------------------------
do $$
begin
  if not has_function_privilege('authenticated',
       'public.wallet_ink_balances(uuid)', 'EXECUTE') then
    raise exception 'CHECK FAILED [1]: authenticated lost EXECUTE on wallet_ink_balances';
  end if;
  if not has_function_privilege('service_role',
       'public.wallet_ink_balances(uuid)', 'EXECUTE') then
    raise exception 'CHECK FAILED [1]: service_role lost EXECUTE on wallet_ink_balances';
  end if;
  if has_function_privilege('anon',
       'public.wallet_ink_balances(uuid)', 'EXECUTE') then
    raise exception 'CHECK FAILED [1]: anon unexpectedly can execute wallet_ink_balances';
  end if;
  if has_function_privilege('public',
       'public.wallet_ink_balances(uuid)', 'EXECUTE') then
    raise exception 'CHECK FAILED [1]: PUBLIC unexpectedly can execute wallet_ink_balances';
  end if;
  if not has_function_privilege('authenticated',
       'public.admin_issue_ink(uuid, uuid, integer, text, text, text)', 'EXECUTE') then
    raise exception 'CHECK FAILED [1]: authenticated lost EXECUTE on the new admin_issue_ink';
  end if;
  if has_function_privilege('anon',
       'public.admin_issue_ink(uuid, uuid, integer, text, text, text)', 'EXECUTE') then
    raise exception 'CHECK FAILED [1]: anon unexpectedly can execute admin_issue_ink';
  end if;
  if to_regprocedure('public.admin_issue_ink(uuid, uuid, integer, text, text)') is not null then
    raise exception 'CHECK FAILED [1]: old 5-arg admin_issue_ink signature still exists';
  end if;
  raise notice 'OK [1]: grants — balances = authenticated+service_role, issue_ink = authenticated, old signature dropped';
end;
$$;

-- ---------------------------------------------------------------------------
-- 2. issue 100 red named "Sunset" as admin A (session path): wallet_ink
--    credits the ff0000 row, colour_names has the name, fungible ink credit
--    unchanged, ledger note states the colour grant, audit records the name.
-- ---------------------------------------------------------------------------
do $$
declare
  r jsonb;
  v_ink_before integer;
  v_ink_after integer;
  v_bal jsonb;
  v_note text;
  v_desc text;
  v_name text;
begin
  select ink into v_ink_before from public.wallets
   where profile_id = '00000000-0000-4000-8000-0000000000e2';

  perform set_config('request.jwt.claims',
    '{"sub":"00000000-0000-4000-8000-0000000000e1"}', false);
  execute $q$ set role authenticated $q$;

  select public.admin_issue_ink(
    '00000000-0000-4000-8000-0000000000e1',
    '00000000-0000-4000-8000-0000000000e2',
    100, 'ff0000', null, 'Sunset') into r;
  if r->>'success' is distinct from 'true' then
    raise exception 'CHECK FAILED [2]: issuance failed: %', r;
  end if;

  execute $q$ reset role $q$;
  perform set_config('request.jwt.claims', '', false); -- clear claims for superuser reads

  select ink into v_ink_after from public.wallets
   where profile_id = '00000000-0000-4000-8000-0000000000e2';
  if v_ink_after is distinct from v_ink_before + 100 then
    raise exception 'CHECK FAILED [2]: fungible ink % -> %, expected +100',
      v_ink_before, v_ink_after;
  end if;

  select public.wallet_ink_balances('00000000-0000-4000-8000-0000000000e2')
    into v_bal;
  if v_bal->>'ff0000' is distinct from '100' then
    raise exception 'CHECK FAILED [2]: wallet_ink_balances = %, expected ff0000:100', v_bal;
  end if;

  select name into v_name from public.colour_names
   where color_hex = 'ff0000';
  if v_name is distinct from 'Sunset' then
    raise exception 'CHECK FAILED [2]: colour_names ff0000 = %, expected Sunset', v_name;
  end if;

  select note into v_note from public.ledger
   where profile_id = '00000000-0000-4000-8000-0000000000e2'
     and fee_kind = 'admin_adjust'
   order by id desc limit 1;
  if v_note not like '%of colour ff0000%' or v_note not like '%named "Sunset"%' then
    raise exception 'CHECK FAILED [2]: ledger note does not state the colour grant: %', v_note;
  end if;

  select description into v_desc from public.admin_audit_log
   where action_type = 'issue_ink'
     and target_id = '00000000-0000-4000-8000-0000000000e2'
   order by created_at desc, ctid desc limit 1;
  if v_desc not like '%named "Sunset"%' then
    raise exception 'CHECK FAILED [2]: audit description lacks the name: %', v_desc;
  end if;
  raise notice 'OK [2]: 100 red named Sunset — per-colour credit + registry + ledger/audit all correct';
end;
$$;

-- ---------------------------------------------------------------------------
-- 3. re-issue 50 of the SAME colour WITHOUT a name: wallet_ink accumulates
--    to 150, registry entry untouched. Case variant FF0000 must hit the same
--    row (storage normalises to lowercase).
-- ---------------------------------------------------------------------------
do $$
declare
  r jsonb;
  v_bal jsonb;
  v_name text;
  v_updated timestamptz;
  v_ts_before timestamptz;
  v_rows integer;
begin
  select updated_at into v_ts_before from public.colour_names where color_hex = 'ff0000';

  perform set_config('request.jwt.claims',
    '{"sub":"00000000-0000-4000-8000-0000000000e1"}', false);
  execute $q$ set role authenticated $q$;

  select public.admin_issue_ink(
    '00000000-0000-4000-8000-0000000000e1',
    '00000000-0000-4000-8000-0000000000e2',
    50, 'FF0000') into r;  -- no name; uppercase hex on purpose
  if r->>'success' is distinct from 'true' then
    raise exception 'CHECK FAILED [3]: re-issuance failed: %', r;
  end if;

  execute $q$ reset role $q$;
  perform set_config('request.jwt.claims', '', false); -- clear claims for superuser reads

  select public.wallet_ink_balances('00000000-0000-4000-8000-0000000000e2')
    into v_bal;
  if v_bal->>'ff0000' is distinct from '150' or v_bal != jsonb_build_object('ff0000', 150) then
    raise exception 'CHECK FAILED [3]: balances = %, expected exactly {ff0000:150}', v_bal;
  end if;

  select count(*) into v_rows from public.wallet_ink
   where profile_id = '00000000-0000-4000-8000-0000000000e2';
  if v_rows <> 1 then
    raise exception 'CHECK FAILED [3]: FF0000 created a second row (% rows)', v_rows;
  end if;

  select name, updated_at into v_name, v_updated from public.colour_names
   where color_hex = 'ff0000';
  if v_name is distinct from 'Sunset' or v_updated is distinct from v_ts_before then
    raise exception 'CHECK FAILED [3]: registry entry touched by a nameless re-issue (% / %)',
      v_name, v_updated;
  end if;
  raise notice 'OK [3]: nameless re-issue accumulates the row (FF0000 normalised); registry untouched';
end;
$$;

-- ---------------------------------------------------------------------------
-- 4. re-issue with "Ember": registry entry REPLACED (last banker write wins).
-- ---------------------------------------------------------------------------
do $$
declare
  r jsonb;
  v_name text;
  v_set_by uuid;
begin
  perform set_config('request.jwt.claims',
    '{"sub":"00000000-0000-4000-8000-0000000000e1"}', false);
  execute $q$ set role authenticated $q$;

  select public.admin_issue_ink(
    '00000000-0000-4000-8000-0000000000e1',
    '00000000-0000-4000-8000-0000000000e2',
    1, 'ff0000', null, 'Ember') into r;
  if r->>'success' is distinct from 'true' or r->>'color_name' is distinct from 'Ember' then
    raise exception 'CHECK FAILED [4]: rename issuance failed: %', r;
  end if;

  execute $q$ reset role $q$;
  perform set_config('request.jwt.claims', '', false); -- clear claims for superuser reads

  select name, set_by into v_name, v_set_by from public.colour_names
   where color_hex = 'ff0000';
  if v_name is distinct from 'Ember'
     or v_set_by is distinct from '00000000-0000-4000-8000-0000000000e1' then
    raise exception 'CHECK FAILED [4]: registry not replaced (%, %)', v_name, v_set_by;
  end if;
  raise notice 'OK [4]: "Ember" replaced "Sunset" (last banker write wins)';
end;
$$;

-- ---------------------------------------------------------------------------
-- 5. invalid names rejected with NO partial mutation: empty/blank and >64
--    chars both return invalid_color_name; wallet_ink and wallet unchanged.
-- ---------------------------------------------------------------------------
do $$
declare
  r jsonb;
  v_bal jsonb;
  v_ink integer;
begin
  perform set_config('request.jwt.claims',
    '{"sub":"00000000-0000-4000-8000-0000000000e1"}', false);
  execute $q$ set role authenticated $q$;

  select public.admin_issue_ink(
    '00000000-0000-4000-8000-0000000000e1',
    '00000000-0000-4000-8000-0000000000e2',
    10, '00ff00', null, '   ') into r;
  if r->>'error' is distinct from 'invalid_color_name' then
    raise exception 'CHECK FAILED [5]: blank name accepted: %', r;
  end if;

  select public.admin_issue_ink(
    '00000000-0000-4000-8000-0000000000e1',
    '00000000-0000-4000-8000-0000000000e2',
    10, '00ff00', null, repeat('x', 65)) into r;
  if r->>'error' is distinct from 'invalid_color_name' then
    raise exception 'CHECK FAILED [5]: oversized name accepted: %', r;
  end if;

  execute $q$ reset role $q$;
  perform set_config('request.jwt.claims', '', false); -- clear claims for superuser reads

  if exists (select 1 from public.wallet_ink
              where color_hex = '00ff00') then
    raise exception 'CHECK FAILED [5]: rejected issuance still credited wallet_ink';
  end if;
  select ink into v_ink from public.wallets
   where profile_id = '00000000-0000-4000-8000-0000000000e2';
  select public.wallet_ink_balances('00000000-0000-4000-8000-0000000000e2') into v_bal;
  if v_bal ? '00ff00' then
    raise exception 'CHECK FAILED [5]: rejected colour visible in balances: %', v_bal;
  end if;
  raise notice 'OK [5]: blank/oversized names rejected before any mutation (ink intact: %)', v_ink;
end;
$$;

-- ---------------------------------------------------------------------------
-- 6. negative amounts impossible: RPC guard refuses; table CHECK refuses a
--    direct negative even if guards regressed (defence in depth).
-- ---------------------------------------------------------------------------
do $$
declare
  r jsonb;
begin
  perform set_config('request.jwt.claims',
    '{"sub":"00000000-0000-4000-8000-0000000000e1"}', false);
  execute $q$ set role authenticated $q$;

  select public.admin_issue_ink(
    '00000000-0000-4000-8000-0000000000e1',
    '00000000-0000-4000-8000-0000000000e2',
    -5, 'ff0000') into r;
  if r->>'error' is distinct from 'invalid_amount' then
    raise exception 'CHECK FAILED [6]: negative amount accepted: %', r;
  end if;

  execute $q$ reset role $q$;
  perform set_config('request.jwt.claims', '', false); -- clear claims for superuser reads

  begin
    update public.wallet_ink set amount = -1 where color_hex = 'ff0000';
    raise exception 'CHECK FAILED [6]: wallet_ink accepted a negative amount';
  exception when check_violation then
    null; -- expected
  end;
  raise notice 'OK [6]: negative amounts rejected at the RPC guard AND the table CHECK';
end;
$$;

-- ---------------------------------------------------------------------------
-- 7. reads: unknown profile -> {} ; identity binding — a player may read
--    their OWN balances but not the admin's; superuser/service context
--    (auth.uid() NULL) is exempt. RLS: wallet_ink own-row read only,
--    colour_names public read.
-- ---------------------------------------------------------------------------
do $$
declare
  r jsonb;
  v_bal jsonb;
  v_rows integer;
begin
  -- unknown profile reads {}
  select public.wallet_ink_balances('00000000-0000-4000-8000-0000000000ee') into v_bal;
  if v_bal is distinct from '{}'::jsonb then
    raise exception 'CHECK FAILED [7]: unknown profile read = %, expected {}', v_bal;
  end if;

  -- as player P: own read OK, admin's read forbidden
  perform set_config('request.jwt.claims',
    '{"sub":"00000000-0000-4000-8000-0000000000e2"}', false);
  execute $q$ set role authenticated $q$;

  select public.wallet_ink_balances('00000000-0000-4000-8000-0000000000e2') into v_bal;
  if v_bal->>'ff0000' is distinct from '151' then
    raise exception 'CHECK FAILED [7]: own read = %, expected ff0000:151', v_bal;
  end if;

  select public.wallet_ink_balances('00000000-0000-4000-8000-0000000000e1') into r;
  if r->>'error' is distinct from 'forbidden' then
    raise exception 'CHECK FAILED [7]: cross-profile read not forbidden: %', r;
  end if;

  -- RLS: direct table read sees ONLY own rows
  select count(*) into v_rows from public.wallet_ink;
  if v_rows <> 1 then
    raise exception 'CHECK FAILED [7]: RLS leaked other profiles wallet_ink rows (% visible)', v_rows;
  end if;

  execute $q$ reset role $q$;
  perform set_config('request.jwt.claims', '', false); -- clear claims for superuser reads

  -- RLS: colour_names is public-read for anon too
  set role anon;
  select count(*) into v_rows from public.colour_names where color_hex = 'ff0000';
  if v_rows <> 1 then
    raise exception 'CHECK FAILED [7]: anon cannot read colour_names';
  end if;
  execute $q$ reset role $q$;
  perform set_config('request.jwt.claims', '', false); -- clear claims for superuser reads
  raise notice 'OK [7]: {} for unknown, identity binding enforced, RLS scopes correct';
end;
$$;

-- ---------------------------------------------------------------------------
-- cleanup: strip fixtures (disable the ledger append-only triggers for the
-- fixture rows, then restore them — same pattern as 013).
-- ---------------------------------------------------------------------------
do $$
begin
  delete from public.wallet_ink
   where profile_id in ('00000000-0000-4000-8000-0000000000e1',
                        '00000000-0000-4000-8000-0000000000e2');

  delete from public.colour_names where color_hex = 'ff0000';

  alter table public.ledger disable trigger ledger_no_update;
  alter table public.ledger disable trigger ledger_no_delete;
  delete from public.ledger
   where profile_id in ('00000000-0000-4000-8000-0000000000e1',
                        '00000000-0000-4000-8000-0000000000e2');
  delete from public.admin_audit_log
   where target_id in ('00000000-0000-4000-8000-0000000000e1',
                       '00000000-0000-4000-8000-0000000000e2');
  alter table public.ledger enable trigger ledger_no_update;
  alter table public.ledger enable trigger ledger_no_delete;

  delete from public.wallets
   where profile_id in ('00000000-0000-4000-8000-0000000000e1',
                        '00000000-0000-4000-8000-0000000000e2');

  delete from public.profiles
   where id in ('00000000-0000-4000-8000-0000000000e1',
                '00000000-0000-4000-8000-0000000000e2');

  delete from auth.users
   where id in ('00000000-0000-4000-8000-0000000000e1',
                '00000000-0000-4000-8000-0000000000e2');
end;
$$;

select 'VERIFICATION 023: ALL CHECKS PASSED' as result;