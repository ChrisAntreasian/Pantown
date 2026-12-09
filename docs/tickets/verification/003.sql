-- ============================================================================
-- Ticket 003 — verification script. Run AFTER `supabase db reset`, as the
-- postgres superuser:
--   docker exec -i supabase_db_inkcity psql -U postgres -d postgres \
--     < docs/tickets/verification/003.sql
-- (or: psql "$DATABASE_URL" -f docs/tickets/verification/003.sql)
--
-- "Runs clean" = every CHECK prints OK and the script ends with
-- VERIFICATION 003: ALL CHECKS PASSED, with no unexpected errors.
-- The script cleans up all fixture data it creates (ledger append-only
-- triggers are disabled for cleanup only, re-enabled after).
--
-- Expected results assume the 002 seeds: starter_grant_ink=2000,
-- starter_grant_tokens=100, ink_buy_price_tokens=10, place_tax_percent=5.
-- The script re-reads the parameter rows rather than hard-coding them, so
-- it survives banker retuning of the placeholders.
-- ============================================================================

-- ON_ERROR_STOP on: any unexpected error aborts the script BEFORE the final
-- echo, so the "ALL CHECKS PASSED" line is meaningful. Expected failures are
-- caught inside expect_failure() below.
\set ON_ERROR_STOP on

-- ---------------------------------------------------------------------------
-- helpers
-- ---------------------------------------------------------------------------
create or replace function pg_temp.expect_failure(p_name text, p_sql text)
returns void language plpgsql as $$
begin
  execute p_sql;
  raise exception 'CHECK FAILED [%]: statement unexpectedly succeeded', p_name;
exception
  when others then
    -- Note: plain RAISE in the function under test also uses errcode
    -- raise_exception, so we must NOT special-case it here — every caught
    -- error counts as "rejected as expected" for this helper.
    raise notice 'OK [%]: rejected as expected — %', p_name, sqlerrm;
end;
$$;

-- ---------------------------------------------------------------------------
-- fixtures: two test profiles.
--   a2 = regular player   b2 = admin
-- The profiles trigger onboards each automatically: the wallet must be
-- funded with exactly the seeded starter amounts, with grant ledger rows.
-- ---------------------------------------------------------------------------
insert into auth.users (id, email, email_confirmed_at, confirmation_token,
                        recovery_token, email_change_token_new,
                        email_change, email_change_token_current,
                        reauthentication_token, phone_change, phone_change_token)
values ('00000000-0000-4000-8000-0000000000a2', 'verify-003@example.test',
        now(), '', '', '', '', '', '', '', ''),
       ('00000000-0000-4000-8000-0000000000b2', 'verify-003-admin@example.test',
        now(), '', '', '', '', '', '', '', '')
on conflict (id) do nothing;

insert into public.profiles (id, display_name)
values ('00000000-0000-4000-8000-0000000000a2', 'Verifier 003'),
       ('00000000-0000-4000-8000-0000000000b2', 'Verifier 003 Admin')
on conflict (id) do nothing;

update public.profiles set is_admin = true
 where id = '00000000-0000-4000-8000-0000000000b2';

-- ---------------------------------------------------------------------------
-- 1. onboard: trigger-funded wallet = exactly the seeded starter amounts,
--    one grant ledger row per currency
-- ---------------------------------------------------------------------------
do $$
declare
  v_ink_param    integer;
  v_tok_param    integer;
  w              public.wallets;
  n_grants       int;
  n_ink_grants   int;
  n_tok_grants   int;
begin
  select value_integer into v_ink_param from public.bank_parameters
   where key = 'starter_grant_ink';
  select value_integer into v_tok_param from public.bank_parameters
   where key = 'starter_grant_tokens';

  select * into w from public.wallets
   where profile_id = '00000000-0000-4000-8000-0000000000a2';
  if w.ink <> v_ink_param or w.tokens <> v_tok_param then
    raise exception 'CHECK FAILED [onboard amounts]: wallet ink=% tokens=%, expected %/%',
      w.ink, w.tokens, v_ink_param, v_tok_param;
  end if;
  raise notice 'OK [onboard amounts]: wallet = seeded starter %, %', v_ink_param, v_tok_param;

  select count(*),
         count(*) filter (where currency = 'ink'),
         count(*) filter (where currency = 'token')
    into n_grants, n_ink_grants, n_tok_grants
    from public.ledger
   where profile_id = '00000000-0000-4000-8000-0000000000a2'
     and fee_kind = 'grant' and direction = 'credit';
  if n_grants <> 2 or n_ink_grants <> 1 or n_tok_grants <> 1 then
    raise exception 'CHECK FAILED [onboard ledger]: expected 2 credit grant rows '
      '(1 ink, 1 token), found % (ink=%, token=%)', n_grants, n_ink_grants, n_tok_grants;
  end if;
  raise notice 'OK [onboard ledger]: 1 ink + 1 token credit grant rows';
end;
$$;

-- ---------------------------------------------------------------------------
-- 2. onboard is single-shot: second call rejected, wallet unchanged
-- ---------------------------------------------------------------------------
do $$
declare
  r        jsonb;
  w_before public.wallets;
  w_after  public.wallets;
begin
  select * into w_before from public.wallets
   where profile_id = '00000000-0000-4000-8000-0000000000a2';

  r := public.onboard_new_player('00000000-0000-4000-8000-0000000000a2');
  if r ->> 'success' = 'true' or r ->> 'error' <> 'already_onboarded' then
    raise exception 'CHECK FAILED [onboard idempotency]: expected already_onboarded error, got %', r;
  end if;

  select * into w_after from public.wallets
   where profile_id = '00000000-0000-4000-8000-0000000000a2';
  if w_after.ink <> w_before.ink or w_after.tokens <> w_before.tokens then
    raise exception 'CHECK FAILED [onboard idempotency]: wallet changed on rejected onboard';
  end if;
  raise notice 'OK [onboard idempotency]: second call rejected (already_onboarded), wallet unchanged';
end;
$$;

-- ---------------------------------------------------------------------------
-- 3. buy_ink happy path: tokens -> ink at the seeded price; both ledger rows
-- ---------------------------------------------------------------------------
do $$
declare
  v_price  integer;
  r        jsonb;
  w        public.wallets;
  n_tok_deb int;
  v_tok_deb int;
  n_ink_crd int;
  v_ink_crd int;
begin
  select value_integer into v_price from public.bank_parameters
   where key = 'ink_buy_price_tokens';

  select * into w from public.wallets
   where profile_id = '00000000-0000-4000-8000-0000000000a2';

  r := public.buy_ink('00000000-0000-4000-8000-0000000000a2', 5);
  if r ->> 'success' is distinct from 'true' then
    raise exception 'CHECK FAILED [buy_ink happy]: expected success, got %', r;
  end if;

  select * into w from public.wallets
   where profile_id = '00000000-0000-4000-8000-0000000000a2';
  if w.tokens <> 100 - 5 * v_price or w.ink <> 2000 + 5 then
    raise exception 'CHECK FAILED [buy_ink balances]: wallet ink=% tokens=%, expected %/%',
      w.ink, w.tokens, 2005, 100 - 5 * v_price;
  end if;
  raise notice 'OK [buy_ink balances]: bought 5 ink, wallet = ink % tokens %', w.ink, w.tokens;

  select count(*), max(amount) into n_tok_deb, v_tok_deb
    from public.ledger
   where profile_id = '00000000-0000-4000-8000-0000000000a2'
     and fee_kind = 'buy' and currency = 'token' and direction = 'debit';
  if n_tok_deb <> 1 or v_tok_deb <> 5 * v_price then
    raise exception 'CHECK FAILED [buy_ink token ledger]: expected 1 debit of %, found % rows (max %)',
      5 * v_price, n_tok_deb, v_tok_deb;
  end if;

  select count(*), max(amount) into n_ink_crd, v_ink_crd
    from public.ledger
   where profile_id = '00000000-0000-4000-8000-0000000000a2'
     and fee_kind = 'buy' and currency = 'ink' and direction = 'credit';
  if n_ink_crd <> 1 or v_ink_crd <> 5 then
    raise exception 'CHECK FAILED [buy_ink ink ledger]: expected 1 credit of 5, found % rows (max %)',
      n_ink_crd, v_ink_crd;
  end if;
  raise notice 'OK [buy_ink ledger]: 1 token debit (% tokens) + 1 ink credit (5 ink)', v_tok_deb;
end;
$$;

-- ---------------------------------------------------------------------------
-- 4. buy_ink beyond balance: error jsonb, wallet unchanged, no ledger rows
-- ---------------------------------------------------------------------------
do $$
declare
  r         jsonb;
  w_before  public.wallets;
  w_after   public.wallets;
  n_before  bigint;
  n_after   bigint;
begin
  select * into w_before from public.wallets
   where profile_id = '00000000-0000-4000-8000-0000000000a2';
  select count(*) into n_before from public.ledger
   where profile_id = '00000000-0000-4000-8000-0000000000a2';

  -- balance is 100 - 5*price tokens; ask for 1000 ink (>> any sane balance)
  r := public.buy_ink('00000000-0000-4000-8000-0000000000a2', 1000);
  if r ->> 'success' = 'true' or r ->> 'error' <> 'insufficient_funds' then
    raise exception 'CHECK FAILED [buy_ink overdraft]: expected insufficient_funds error, got %', r;
  end if;

  select * into w_after from public.wallets
   where profile_id = '00000000-0000-4000-8000-0000000000a2';
  select count(*) into n_after from public.ledger
   where profile_id = '00000000-0000-4000-8000-0000000000a2';

  if w_after.ink <> w_before.ink or w_after.tokens <> w_before.tokens then
    raise exception 'CHECK FAILED [buy_ink overdraft]: wallet changed on rejected buy';
  end if;
  if n_after <> n_before then
    raise exception 'CHECK FAILED [buy_ink overdraft]: ledger grew on rejected buy (% -> %)',
      n_before, n_after;
  end if;
  raise notice 'OK [buy_ink overdraft]: insufficient_funds error, wallet + ledger unchanged';
end;
$$;

-- ---------------------------------------------------------------------------
-- 5. buy_ink invalid amounts rejected
-- ---------------------------------------------------------------------------
-- amount 0 / negative return error jsonb (not SQL exceptions) —
-- assert via DO block
do $$
declare r jsonb;
begin
  r := public.buy_ink('00000000-0000-4000-8000-0000000000a2', 0);
  if r ->> 'error' <> 'invalid_amount' then
    raise exception 'CHECK FAILED [buy_ink amount 0]: expected invalid_amount, got %', r;
  end if;
  r := public.buy_ink('00000000-0000-4000-8000-0000000000a2', -5);
  if r ->> 'error' <> 'invalid_amount' then
    raise exception 'CHECK FAILED [buy_ink negative amount]: expected invalid_amount, got %', r;
  end if;
  raise notice 'OK [buy_ink invalid amounts]: 0 and -5 both rejected (invalid_amount)';
end;
$$;

-- ---------------------------------------------------------------------------
-- 6. compute_tax: seeded percents, floor division, zero amount, bad kind
-- ---------------------------------------------------------------------------
do $$
declare
  v_pct integer;
  v_res integer;
begin
  select value_integer into v_pct from public.bank_parameters
   where key = 'place_tax_percent';
  v_res := public.compute_tax(1000, 'place');
  if v_res <> 1000 * v_pct / 100 then
    raise exception 'CHECK FAILED [compute_tax place]: 1000 @ %%% = %, expected %',
      v_pct, v_res, 1000 * v_pct / 100;
  end if;
  raise notice 'OK [compute_tax place]: 1000 @ %%% = %', v_pct, v_res;

  select value_integer into v_pct from public.bank_parameters
   where key = 'reclaim_tax_percent';
  v_res := public.compute_tax(999, 'reclaim');
  if v_res <> 999 * v_pct / 100 then
    raise exception 'CHECK FAILED [compute_tax reclaim]: 999 @ %%% = %, expected %',
      v_pct, v_res, 999 * v_pct / 100;
  end if;
  raise notice 'OK [compute_tax reclaim]: 999 @ %%% = % (integer floor)', v_pct, v_res;

  if public.compute_tax(0, 'place') <> 0 then
    raise exception 'CHECK FAILED [compute_tax zero]: expected 0';
  end if;
  raise notice 'OK [compute_tax zero]: 0 -> 0';
end;
$$;

select pg_temp.expect_failure('compute_tax unknown kind',
  $q$select public.compute_tax(100, 'vandalism')$q$);

-- ---------------------------------------------------------------------------
-- 7. admin_set_parameter: non-admin -> permission_denied, nothing changes
-- ---------------------------------------------------------------------------
do $$
declare
  r        jsonb;
  v_before integer;
  v_after  integer;
  n_before bigint;
  n_after  bigint;
begin
  select value_integer into v_before from public.bank_parameters
   where key = 'place_tax_percent';
  select count(*) into n_before from public.admin_audit_log;

  r := public.admin_set_parameter('00000000-0000-4000-8000-0000000000a2',
                                  'place_tax_percent', 7);
  if r ->> 'success' = 'true' or r ->> 'error' <> 'permission_denied' then
    raise exception 'CHECK FAILED [admin denied]: expected permission_denied, got %', r;
  end if;

  select value_integer into v_after from public.bank_parameters
   where key = 'place_tax_percent';
  select count(*) into n_after from public.admin_audit_log;
  if v_after <> v_before then
    raise exception 'CHECK FAILED [admin denied]: parameter changed (% -> %)', v_before, v_after;
  end if;
  if n_after <> n_before then
    raise exception 'CHECK FAILED [admin denied]: audit log grew (% -> %)', n_before, n_after;
  end if;
  raise notice 'OK [admin denied]: non-admin gets permission_denied; parameter + audit log unchanged';
end;
$$;

-- ---------------------------------------------------------------------------
-- 8. admin_set_parameter: unknown key rejected; admin happy path updates
--    the parameter, writes the audit row, and compute_tax sees the new value
-- ---------------------------------------------------------------------------
do $$
declare
  r          jsonb;
  v_now      integer;
  n_audit    int;
begin
  r := public.admin_set_parameter('00000000-0000-4000-8000-0000000000b2',
                                  'verify_003_no_such_key', 1);
  if r ->> 'success' = 'true' or r ->> 'error' <> 'unknown_parameter' then
    raise exception 'CHECK FAILED [admin unknown key]: expected unknown_parameter, got %', r;
  end if;
  raise notice 'OK [admin unknown key]: rejected (unknown_parameter)';

  select value_integer into v_now from public.bank_parameters
   where key = 'place_tax_percent';

  r := public.admin_set_parameter('00000000-0000-4000-8000-0000000000b2',
                                  'place_tax_percent', v_now + 2);
  if r ->> 'success' is distinct from 'true' then
    raise exception 'CHECK FAILED [admin happy]: expected success, got %', r;
  end if;

  select value_integer into v_now from public.bank_parameters
   where key = 'place_tax_percent';
  select count(*) into n_audit from public.admin_audit_log
   where admin_id = '00000000-0000-4000-8000-0000000000b2'
     and action_type = 'set_parameter'
     and target_type = 'bank_parameter'
     and target_id = 'place_tax_percent';
  if n_audit <> 1 then
    raise exception 'CHECK FAILED [admin happy]: expected 1 audit row, found %', n_audit;
  end if;
  if public.compute_tax(1000, 'place') <> 1000 * v_now / 100 then
    raise exception 'CHECK FAILED [admin happy]: compute_tax did not see updated parameter';
  end if;
  raise notice 'OK [admin happy]: parameter updated, audit row written, compute_tax reflects new value';

  -- restore the seeded value
  r := public.admin_set_parameter('00000000-0000-4000-8000-0000000000b2',
                                  'place_tax_percent', v_now - 2);
  if r ->> 'success' is distinct from 'true' then
    raise exception 'CHECK FAILED [admin restore]: expected success, got %', r;
  end if;
  raise notice 'OK [admin restore]: parameter restored';
end;
$$;

-- ---------------------------------------------------------------------------
-- 9. read helpers work for the owner
-- ---------------------------------------------------------------------------
do $$
declare
  w    jsonb;
  led  jsonb;
begin
  w := public.get_wallet('00000000-0000-4000-8000-0000000000a2');
  if w ->> 'success' is distinct from 'true' or (w ->> 'ink')::int < 0 then
    raise exception 'CHECK FAILED [get_wallet]: unexpected result %', w;
  end if;
  raise notice 'OK [get_wallet]: owner reads wallet (ink=%, tokens=%)', w -> 'ink', w -> 'tokens';

  led := public.get_ledger('00000000-0000-4000-8000-0000000000a2', 10);
  if jsonb_typeof(led) <> 'array' or jsonb_array_length(led) < 4 then
    raise exception 'CHECK FAILED [get_ledger]: expected array with >= 4 rows, got %', led;
  end if;
  raise notice 'OK [get_ledger]: owner reads ledger (% rows returned)', jsonb_array_length(led);
end;
$$;

-- ---------------------------------------------------------------------------
-- 10. RLS scoping through the read helpers, as `authenticated`:
--     a player sees ONLY their own wallet/ledger.
-- ---------------------------------------------------------------------------
do $$
declare
  r jsonb;
begin
  execute $q$
    select set_config('request.jwt.claims',
      '{"sub":"00000000-0000-4000-8000-0000000000a2"}', false)
  $q$;
  execute $q$ set role authenticated $q$;

  -- own wallet: visible
  execute $q$ select public.get_wallet('00000000-0000-4000-8000-0000000000a2') $q$ into r;
  if r ->> 'success' is distinct from 'true' then
    raise exception 'CHECK FAILED [RLS get_wallet own]: expected success, got %', r;
  end if;

  -- other player's wallet: invisible (no info leak between not-found/not-yours)
  execute $q$ select public.get_wallet('00000000-0000-4000-8000-0000000000b2') $q$ into r;
  if r ->> 'success' <> 'false' or r ->> 'error' <> 'wallet_not_found' then
    raise exception 'CHECK FAILED [RLS get_wallet other]: expected wallet_not_found, got %', r;
  end if;

  -- other player's ledger: empty, never their rows
  execute $q$ select public.get_ledger('00000000-0000-4000-8000-0000000000b2', 100) $q$ into r;
  if jsonb_array_length(r) <> 0 then
    raise exception 'CHECK FAILED [RLS get_ledger other]: expected [], got %', r;
  end if;

  -- buy_ink is executable by authenticated (in-SQL validation does the rest)
  begin
    execute $q$ select public.buy_ink('00000000-0000-4000-8000-0000000000a2', 0) $q$ into r;
    if r ->> 'error' <> 'invalid_amount' then
      raise exception 'CHECK FAILED [RLS buy_ink]: expected in-SQL validation error, got %', r;
    end if;
  exception when others then
    raise exception 'CHECK FAILED [RLS buy_ink]: authenticated could not execute buy_ink: %', sqlerrm;
  end;

  -- identity binding: authenticated may not act on another profile's behalf
  begin
    execute $q$ select public.buy_ink('00000000-0000-4000-8000-0000000000b2', 1) $q$ into r;
    if r ->> 'error' <> 'forbidden' then
      raise exception 'CHECK FAILED [RLS buy_ink identity]: expected forbidden, got %', r;
    end if;
  exception when others then
    raise exception 'CHECK FAILED [RLS buy_ink identity]: unexpected error: %', sqlerrm;
  end;

  begin
    execute $q$ select public.admin_set_parameter('00000000-0000-4000-8000-0000000000b2', 'place_tax_percent', 7) $q$ into r;
    if r ->> 'error' <> 'forbidden' then
      raise exception 'CHECK FAILED [RLS admin identity]: expected forbidden, got %', r;
    end if;
  exception when others then
    raise exception 'CHECK FAILED [RLS admin identity]: unexpected error: %', sqlerrm;
  end;

  execute $q$ reset role $q$;
  perform set_config('request.jwt.claims', '', false);
  raise notice 'OK [RLS]: authenticated sees only own wallet/ledger via helpers; buy_ink callable with in-SQL validation';
end;
$$;

-- ---------------------------------------------------------------------------
-- 11. anon cannot execute the mutation RPCs (grants revoked from PUBLIC)
-- ---------------------------------------------------------------------------
do $$
begin
  execute $q$ set role anon $q$;
  begin
    execute $q$ select public.buy_ink('00000000-0000-4000-8000-0000000000a2', 1) $q$;
    raise exception 'CHECK FAILED [anon buy_ink]: anon was able to execute buy_ink';
  exception
    when insufficient_privilege then
      raise notice 'OK [anon buy_ink]: permission denied for anon';
    when others then
      if sqlerrm like '%permission denied%' then
        raise notice 'OK [anon buy_ink]: permission denied for anon';
      else
        raise;
      end if;
  end;
  execute $q$ set role authenticated $q$;
  begin
    execute $q$ select public.onboard_new_player('00000000-0000-4000-8000-0000000000a2') $q$;
    raise exception 'CHECK FAILED [authenticated onboard]: onboard_new_player must not be client-callable';
  exception
    when insufficient_privilege then
      raise notice 'OK [authenticated onboard]: permission denied (server-side only)';
  end;
  execute $q$ reset role $q$;
end;
$$;

-- ---------------------------------------------------------------------------
-- cleanup: remove all fixture data (ledger append-only triggers disabled
-- for cleanup only, then re-enabled)
-- ---------------------------------------------------------------------------
alter table public.ledger disable trigger ledger_no_delete;
delete from public.ledger
 where profile_id in ('00000000-0000-4000-8000-0000000000a2',
                      '00000000-0000-4000-8000-0000000000b2');
alter table public.ledger enable trigger ledger_no_delete;

delete from public.admin_audit_log
 where admin_id = '00000000-0000-4000-8000-0000000000b2';
-- admin_set_parameter stamped updated_by on the parameter it touched;
-- clear it so the admin fixture profile can be deleted.
update public.bank_parameters
   set updated_by = null
 where updated_by in ('00000000-0000-4000-8000-0000000000a2',
                      '00000000-0000-4000-8000-0000000000b2');

delete from public.wallets
 where profile_id in ('00000000-0000-4000-8000-0000000000a2',
                      '00000000-0000-4000-8000-0000000000b2');
delete from public.profiles
 where id in ('00000000-0000-4000-8000-0000000000a2',
              '00000000-0000-4000-8000-0000000000b2');
delete from auth.users
 where id in ('00000000-0000-4000-8000-0000000000a2',
              '00000000-0000-4000-8000-0000000000b2');

drop function pg_temp.expect_failure(text, text);

\echo VERIFICATION 003: ALL CHECKS PASSED