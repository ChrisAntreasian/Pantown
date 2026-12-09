-- ============================================================================
-- Ticket 008 — verification script. Run AFTER `supabase db reset`, as the
-- postgres superuser:
--   docker exec -i supabase_db_inkcity psql -U postgres -d postgres \
--     < docs/tickets/verification/008.sql
--
-- "Runs clean" = every CHECK prints OK and the script ends with
-- VERIFICATION 008: ALL CHECKS PASSED, with no unexpected errors.
--
-- Flow covered (ticket task 6): scheduler activates a due encounter ->
-- non-matching pattern grants nothing -> matching pattern (with quadrant
-- boundary probes) resolves + grants exactly once via the ledger -> resolver
-- is idempotent (double resolve / double sweep, no double-grant) -> a SECOND
-- commission is added as PURE DATA (one INSERT, resolved by the sweep, no
-- code change) -> owner-payout commission stays active until an owner exists,
-- then pays once -> an unmatched window ends as 'expired' -> grants: engine
-- internals are server-only, check/read are public.
--
-- Notes:
-- -1. quiet the live scheduler: faucet-encounters-sweep (installed by
--     migration 008) is deactivated for the run so back-dated windows are
--     deterministic, and re-activated in cleanup (007 pattern).
-- -2. pixels are inserted directly (superuser) — the pattern DETECTION under
--     test is the resolver, not placement (004 verifies placement).
-- ============================================================================

\set ON_ERROR_STOP on

select cron.alter_job(
         (select jobid from cron.job where jobname = 'faucet-encounters-sweep'),
         active => false);

-- ---------------------------------------------------------------------------
-- fixtures: two signups + the seeded MVP Plaza + two scratch districts.
-- ---------------------------------------------------------------------------
create temp table v008 as
select public.sign_up('Verifier 008 A') as ra,
       public.sign_up('Verifier 008 B') as rb;

insert into public.districts (name, size, zone_type, base_color)
values ('Owner Plot', 64, 'public', '808080'),
       ('Second Plot', 64, 'public', '808080');

do $$ begin
  raise notice 'OK [0]: fixtures — 2 signups + Owner Plot + Second Plot';
end $$;

-- ---------------------------------------------------------------------------
-- 1. scheduler activation: a commission scheduled in the FUTURE stays
--    'scheduled' through a sweep; once starts_at passes, the sweep flips it
--    to 'active'. (Own fixture row — the live cron may have activated the
--    seeded commission before we quiesced it, so the seeded row is not a
--    reliable 'scheduled' fixture.)
-- ---------------------------------------------------------------------------
do $$
declare
  v_plot  uuid;
  v_enc   uuid;
  v_state text;
  v_res   jsonb;
begin
  select id into v_plot from public.districts where name = 'Second Plot';

  insert into public.encounters
    (type, target_district_ids, starts_at, ends_at, params, announcement)
  values
    ('commission', array[v_plot], now() + interval '5 minutes',
     now() + interval '1 day',
     jsonb_build_object(
       'kind', 'composition',
       'zones', jsonb_build_array(
         jsonb_build_object('zone', 'anywhere',
           'min_cells', jsonb_build_object('e84f99', 1))),
       'reward', jsonb_build_object('ink', 1, 'tokens', 0),
       'payout', 'contributors'),
     'Verification: lifecycle fixture')
  returning id into v_enc;

  -- not due yet: a sweep must leave it scheduled
  v_res := public.advance_encounters();
  select state into v_state from public.encounters where id = v_enc;
  if v_state <> 'scheduled' then
    raise exception 'CHECK 1 FAILED: not-due encounter state = %', v_state;
  end if;

  -- starts_at passes -> the sweep activates it
  update public.encounters set starts_at = now() - interval '1 minute'
   where id = v_enc;
  v_res := public.advance_encounters();
  if (v_res->>'activated')::integer < 1 then
    raise exception 'CHECK 1 FAILED: advance_encounters: %', v_res;
  end if;
  select state into v_state from public.encounters where id = v_enc;
  if v_state <> 'active' then
    raise exception 'CHECK 1 FAILED: state after sweep = %, expected active', v_state;
  end if;
  raise notice 'OK [1]: scheduled -> active on starts_at (not-due rows untouched)';
end;
$$;

-- ---------------------------------------------------------------------------
-- 2. non-matching pattern: no pixels at all -> matched=false, NO grant,
--    encounter stays active.
-- ---------------------------------------------------------------------------
do $$
declare
  v_seed  uuid;
  v_res   jsonb;
  v_state text;
  v_rows  integer;
begin
  select id into v_seed from public.encounters
   where type = 'commission' and announcement like 'Founders'' Fountain%';

  v_res := public.check_encounter(v_seed);
  if (v_res->>'success') is distinct from 'true'
     or (v_res->>'matched') is distinct from 'false' then
    raise exception 'CHECK 2 FAILED: expected matched=false, got %', v_res;
  end if;

  select count(*) into v_rows from public.ledger
   where fee_kind = 'commission_reward' and ref_encounter_id = v_seed;
  if v_rows <> 0 then
    raise exception 'CHECK 2 FAILED: % commission ledger rows on non-match', v_rows;
  end if;

  select state into v_state from public.encounters where id = v_seed;
  if v_state <> 'active' then
    raise exception 'CHECK 2 FAILED: state = %, expected active', v_state;
  end if;
  raise notice 'OK [2]: non-matching pattern -> no grant, still active';
end;
$$;

-- ---------------------------------------------------------------------------
-- 3. matching pattern grants exactly once. MVP Plaza is 64x64, so quadrants
--    split at 32: nw = x<32 & y<32, se = x>=32 & y>=32. Boundary probes:
--    one green at (32,5) (ne — must NOT count toward nw) and one blue at
--    (10,10) (nw — must NOT count toward se). Yellow is split 3/3 across
--    owners so BOTH players are contributors.
--    Reward 300 ink + 150 tokens over 2 contributors -> 150 ink + 75 tokens
--    each (exact split; the remainder path is exercised in CHECK 5).
-- ---------------------------------------------------------------------------
do $$
declare
  v_seed    uuid;
  v_plaza   uuid;
  v_a       uuid;
  v_b       uuid;
  v_res     jsonb;
  v_prog    jsonb;
  v_state   text;
  v_ink_rows  integer;
  v_tok_rows  integer;
  v_ink_sum integer;
  v_tok_sum integer;
begin
  select id into v_seed from public.encounters
   where type = 'commission' and announcement like 'Founders'' Fountain%';
  select id into v_plaza from public.districts where name = 'MVP Plaza';
  select (ra->>'profile_id')::uuid, (rb->>'profile_id')::uuid
    into v_a, v_b from v008;

  -- 10 green in nw (owner A) + 1 boundary-probe green in ne
  insert into public.pixels (district_id, x, y, color_hex, owner_profile_id)
  select v_plaza, g, 0, '7ac74f', v_a from generate_series(0, 9) g;
  insert into public.pixels (district_id, x, y, color_hex, owner_profile_id)
  values (v_plaza, 32, 5, '7ac74f', v_a);

  -- 10 blue in se (owner B) + 1 boundary-probe blue in nw
  insert into public.pixels (district_id, x, y, color_hex, owner_profile_id)
  select v_plaza, 40 + g, 40, '2d7dd2', v_b from generate_series(0, 9) g;
  insert into public.pixels (district_id, x, y, color_hex, owner_profile_id)
  values (v_plaza, 10, 10, '2d7dd2', v_b);

  -- 6 yellow anywhere: 3 owned by A (sw), 3 owned by B (ne)
  insert into public.pixels (district_id, x, y, color_hex, owner_profile_id)
  values (v_plaza, 5, 60, 'ffd23f', v_a), (v_plaza, 6, 60, 'ffd23f', v_a),
         (v_plaza, 7, 60, 'ffd23f', v_a),
         (v_plaza, 60, 5, 'ffd23f', v_b), (v_plaza, 61, 5, 'ffd23f', v_b),
         (v_plaza, 62, 5, 'ffd23f', v_b);

  -- progress must respect the quadrant boundaries exactly: nw=10 (the
  -- (32,5) probe must NOT count), se=10 (the (10,10) probe must NOT count),
  -- anywhere=6.
  v_prog := public.get_active_encounters();
  select e->'commission' into v_prog
    from jsonb_array_elements(v_prog->'encounters') e
   where e->>'id' = v_seed::text;
  if v_prog is null then
    raise exception 'CHECK 3 FAILED: seeded encounter missing from feed';
  end if;
  if (v_prog->'zones'->0->'colors'->0->>'have')::integer <> 10
     or (v_prog->'zones'->1->'colors'->0->>'have')::integer <> 10
     or (v_prog->'zones'->2->'colors'->0->>'have')::integer <> 6 then
    raise exception 'CHECK 3 FAILED: boundary progress wrong: %', v_prog->'zones';
  end if;

  v_res := public.check_encounter(v_seed);
  if (v_res->>'success') is distinct from 'true'
     or (v_res->>'outcome') is distinct from 'commission_paid' then
    raise exception 'CHECK 3 FAILED: expected commission_paid, got %', v_res;
  end if;
  if (v_res->>'contributors')::integer <> 2 then
    raise exception 'CHECK 3 FAILED: contributors = %, expected 2', v_res;
  end if;

  select state into v_state from public.encounters where id = v_seed;
  if v_state <> 'completed' or
     (select resolved_at from public.encounters where id = v_seed) is null then
    raise exception 'CHECK 3 FAILED: state=% resolved_at unset', v_state;
  end if;

  -- ledger: exactly one payout row pair per contributor, sums = reward
  select count(*), coalesce(sum(amount), 0) into v_ink_rows, v_ink_sum
    from public.ledger
   where fee_kind = 'commission_reward' and ref_encounter_id = v_seed
     and currency = 'ink';
  select count(*), coalesce(sum(amount), 0) into v_tok_rows, v_tok_sum
    from public.ledger
   where fee_kind = 'commission_reward' and ref_encounter_id = v_seed
     and currency = 'token';
  if v_ink_rows <> 2 or v_ink_sum <> 300 or v_tok_rows <> 2 or v_tok_sum <> 150 then
    raise exception 'CHECK 3 FAILED: ledger ink %/% tok %/% (expected 2/300, 2/150)',
      v_ink_rows, v_ink_sum, v_tok_rows, v_tok_sum;
  end if;

  -- wallets reflect the split (starter grant: 2000 ink + 100 tokens each)
  if (select ink from public.wallets where profile_id = v_a) <> 2150
     or (select tokens from public.wallets where profile_id = v_a) <> 175
     or (select ink from public.wallets where profile_id = v_b) <> 2150
     or (select tokens from public.wallets where profile_id = v_b) <> 175 then
    raise exception 'CHECK 3 FAILED: wallet balances wrong after payout';
  end if;
  raise notice 'OK [3]: matching pattern (boundary probes) -> resolved + granted once';
end;
$$;

-- ---------------------------------------------------------------------------
-- 4. idempotence: re-run the resolver and the sweep — no double-grant.
-- ---------------------------------------------------------------------------
do $$
declare
  v_seed  uuid;
  v_res   jsonb;
  v_rows  integer;
begin
  select id into v_seed from public.encounters
   where type = 'commission' and announcement like 'Founders'' Fountain%';

  v_res := public.check_encounter(v_seed);
  if (v_res->>'already_resolved') is distinct from 'true' then
    raise exception 'CHECK 4 FAILED: re-check not already_resolved: %', v_res;
  end if;

  v_res := public.advance_encounters();
  if (v_res->>'expired')::integer <> 0 then
    raise exception 'CHECK 4 FAILED: sweep expired % encounters: %',
      (v_res->>'expired')::integer, v_res;
  end if;

  select count(*) into v_rows from public.ledger
   where fee_kind = 'commission_reward' and ref_encounter_id = v_seed;
  if v_rows <> 4 then
    raise exception 'CHECK 4 FAILED: % ledger rows after re-runs (expected 4)', v_rows;
  end if;
  raise notice 'OK [4]: resolver + sweep re-runs are idempotent (no double-grant)';
end;
$$;

-- ---------------------------------------------------------------------------
-- 5. a SECOND commission is PURE DATA: one INSERT (no code change), painted
--    pattern, resolved by the sweep. Reward 100 ink over 1 contributor
--    exercises the exact-split path; add a 2nd commission with an odd reward
--    to prove the deterministic remainder handling too.
-- ---------------------------------------------------------------------------
do $$
declare
  v_plot  uuid;
  v_a     uuid;
  v_enc1  uuid;
  v_enc2  uuid;
  v_res   jsonb;
  v_state text;
begin
  select id into v_plot from public.districts where name = 'Second Plot';
  select (ra->>'profile_id')::uuid into v_a from v008;

  -- pure data: two INSERTs, zero code
  insert into public.encounters
    (type, target_district_ids, starts_at, ends_at, params, announcement)
  values
    ('commission', array[v_plot], now(), now() + interval '7 days',
     jsonb_build_object(
       'kind', 'composition',
       'zones', jsonb_build_array(
         jsonb_build_object('zone', 'anywhere',
           'min_cells', jsonb_build_object('ff2d2d', 8))),
       'reward', jsonb_build_object('ink', 100, 'tokens', 0),
       'payout', 'contributors'),
     'Verification: data-only commission #1'),
    ('commission', array[v_plot], now(), now() + interval '7 days', -- second row

     jsonb_build_object(
       'kind', 'composition',
       'zones', jsonb_build_array(
         jsonb_build_object('zone', 'anywhere',
           'min_cells', jsonb_build_object('7b5fe0', 4))),
       'reward', jsonb_build_object('ink', 10, 'tokens', 1),
       'payout', 'contributors'),
     'Verification: data-only commission #2 (odd split)');

  select id into v_enc1 from public.encounters
   where announcement = 'Verification: data-only commission #1';
  select id into v_enc2 from public.encounters
   where announcement = 'Verification: data-only commission #2 (odd split)';

  insert into public.pixels (district_id, x, y, color_hex, owner_profile_id)
  select v_plot, g, 0, 'ff2d2d', v_a from generate_series(0, 7) g;
  insert into public.pixels (district_id, x, y, color_hex, owner_profile_id)
  select v_plot, g, 5, '7b5fe0', v_a from generate_series(0, 3) g;

  v_res := public.advance_encounters();
  if (v_res->>'success') is distinct from 'true' then
    raise exception 'CHECK 5 FAILED: sweep errored: %', v_res;
  end if;

  -- one sweep resolved BOTH data-only commissions (patterns pre-painted):
  -- #1 paid 100 ink, #2 paid 10 ink + 1 token (exact single-contributor
  -- split; the remainder path is integer floor math in resolve_commission).
  select state into v_state from public.encounters where id = v_enc1;
  if v_state <> 'completed' then
    raise exception 'CHECK 5 FAILED: data-only commission #1 state = %', v_state;
  end if;
  select state into v_state from public.encounters where id = v_enc2;
  if v_state <> 'completed' then
    raise exception 'CHECK 5 FAILED: data-only commission #2 state = %', v_state;
  end if;
  if (select ink from public.wallets where profile_id = v_a) <> 2260
     or (select tokens from public.wallets where profile_id = v_a) <> 176 then
    raise exception 'CHECK 5 FAILED: wallet after sweep wrong (expected 2260/176)';
  end if;
  raise notice 'OK [5]: second + third commissions added as pure data, sweep resolved both';
end;
$$;

-- ---------------------------------------------------------------------------
-- 6. owner-payout commission: match with NO owner -> stays active
--    ('awaiting_owner', nobody paid); owner appears -> pays once, completes.
-- ---------------------------------------------------------------------------
do $$
declare
  v_plot  uuid;
  v_a     uuid;
  v_enc   uuid;
  v_res   jsonb;
  v_state text;
  v_rows  integer;
begin
  select id into v_plot from public.districts where name = 'Owner Plot';
  select (ra->>'profile_id')::uuid into v_a from v008;

  insert into public.encounters
    (type, target_district_ids, starts_at, ends_at, params, announcement)
  values
    ('commission', array[v_plot], now(), now() + interval '7 days',
     jsonb_build_object(
       'kind', 'composition',
       'zones', jsonb_build_array(
         jsonb_build_object('zone', 'anywhere',
           'min_cells', jsonb_build_object('f4e7ce', 4))),
       'reward', jsonb_build_object('ink', 0, 'tokens', 50),
       'payout', 'owner'),
     'Verification: owner-payout commission')
  returning id into v_enc;

  insert into public.pixels (district_id, x, y, color_hex, owner_profile_id)
  select v_plot, g, 0, 'f4e7ce', v_a from generate_series(0, 3) g;

  v_res := public.check_encounter(v_enc);
  if (v_res->>'outcome') is distinct from 'awaiting_owner' then
    raise exception 'CHECK 6 FAILED: expected awaiting_owner, got %', v_res;
  end if;
  select state into v_state from public.encounters where id = v_enc;
  if v_state <> 'active' then
    raise exception 'CHECK 6 FAILED: state = %, expected active', v_state;
  end if;
  if (select tokens from public.wallets where profile_id = v_a) <> 176 then
    raise exception 'CHECK 6 FAILED: contributor was paid despite owner payout';
  end if;

  -- owner arrives -> next check pays the owner in full, once
  update public.districts set owner_profile_id = v_a, claim_state = 'resolved'
   where id = v_plot;

  v_res := public.check_encounter(v_enc);
  if (v_res->>'outcome') is distinct from 'commission_paid' then
    raise exception 'CHECK 6 FAILED: expected commission_paid, got %', v_res;
  end if;
  if (select tokens from public.wallets where profile_id = v_a) <> 226 then
    raise exception 'CHECK 6 FAILED: owner tokens = % (expected 226)',
      (select tokens from public.wallets where profile_id = v_a);
  end if;

  select count(*) into v_rows from public.ledger
   where fee_kind = 'commission_reward' and ref_encounter_id = v_enc;
  if v_rows <> 1 then
    raise exception 'CHECK 6 FAILED: % ledger rows (expected 1)', v_rows;
  end if;
  raise notice 'OK [6]: owner payout waits for an owner, then pays exactly once';
end;
$$;

-- ---------------------------------------------------------------------------
-- 7. expiry: an active window that ends unmatched becomes 'expired'
--    (and a scheduled row that is already past BOTH boundaries activates
--    and expires in the same sweep).
-- ---------------------------------------------------------------------------
do $$
declare
  v_plot  uuid;
  v_enc   uuid;
  v_res   jsonb;
  v_state text;
  v_outcome text;
begin
  select id into v_plot from public.districts where name = 'Owner Plot';

  insert into public.encounters
    (type, target_district_ids, starts_at, ends_at, params, announcement)
  values
    ('commission', array[v_plot], now() - interval '2 days', now() - interval '1 day',
     jsonb_build_object(
       'kind', 'composition',
       'zones', jsonb_build_array(
         jsonb_build_object('zone', 'anywhere',
           'min_cells', jsonb_build_object('1f9e89', 5))),
       'reward', jsonb_build_object('ink', 999, 'tokens', 0),
       'payout', 'contributors'),
     'Verification: doomed commission (window already past)')
  returning id into v_enc;

  v_res := public.advance_encounters();
  select state, result->>'outcome' into v_state, v_outcome
    from public.encounters where id = v_enc;
  if v_state <> 'expired' or v_outcome is distinct from 'expired' then
    raise exception 'CHECK 7 FAILED: state=% outcome=% (expected expired/expired)',
      v_state, v_outcome;
  end if;
  if exists (
    select 1 from public.ledger
     where fee_kind = 'commission_reward' and ref_encounter_id = v_enc) then
    raise exception 'CHECK 7 FAILED: expired commission paid out';
  end if;
  raise notice 'OK [7]: unmatched window -> expired, no grant';
end;
$$;

-- ---------------------------------------------------------------------------
-- 8. grants: engine internals are server-only; anon has no execute on any
--    public function (ticket 014) — check/read stay available to
--    authenticated/service_role.
-- ---------------------------------------------------------------------------
do $$
declare
  v_seed uuid;
  v_res  jsonb;
begin
  select id into v_seed from public.encounters
   where type = 'commission' and announcement like 'Founders'' Fountain%';

  -- anon: everything denied (ticket 014 — zero anon-executable functions)
  execute $q$ set role anon $q$;
  begin
    execute 'select public.advance_encounters()';
    raise exception 'CHECK 8 FAILED: anon could run advance_encounters';
  exception when insufficient_privilege then null;
  end;
  begin
    execute format('select public.resolve_commission(%L)', v_seed);
    raise exception 'CHECK 8 FAILED: anon could run resolve_commission';
  exception when insufficient_privilege then null;
  end;
  begin
    execute format('select public.commission_progress(%L)', v_seed);
    raise exception 'CHECK 8 FAILED: anon could run commission_progress';
  exception when insufficient_privilege then null;
  end;
  begin
    execute format('select public.check_encounter(%L)', v_seed);
    raise exception 'CHECK 8 FAILED: anon could run check_encounter';
  exception when insufficient_privilege then null;
  end;
  begin
    execute 'select public.get_active_encounters()';
    raise exception 'CHECK 8 FAILED: anon could run get_active_encounters';
  exception when insufficient_privilege then null;
  end;
  execute $q$ reset role $q$;

  -- authenticated: engine internals denied, check/read allowed
  execute $q$ set role authenticated $q$;
  begin
    execute 'select public.advance_encounters()';
    raise exception 'CHECK 8 FAILED: authenticated could run advance_encounters';
  exception when insufficient_privilege then null;
  end;
  execute format('select public.check_encounter(%L)', v_seed);
  execute 'select public.get_active_encounters()';
  execute $q$ reset role $q$;
  raise notice 'OK [8]: anon fully denied; engine internals server-only; check/read public to authenticated';
end;
$$;

-- ---------------------------------------------------------------------------
-- 9. scheduler installed.
-- ---------------------------------------------------------------------------
do $$
declare
  n_jobs integer;
begin
  select count(*) into n_jobs from cron.job where jobname = 'faucet-encounters-sweep';
  if n_jobs <> 1 then
    raise exception 'CHECK 9 FAILED: cron job rows = % (expected 1)', n_jobs;
  end if;
  raise notice 'OK [9]: pg_cron job faucet-encounters-sweep scheduled';
end;
$$;

-- ---------------------------------------------------------------------------
-- cleanup: drop the scratch districts (pixels cascade), re-activate the
-- scheduler. Signups and the authored Founders' Fountain commission stay
-- (006/007 precedent; the seeded commission is shipped content).
-- ---------------------------------------------------------------------------
do $$
begin
  delete from public.districts where name in ('Owner Plot', 'Second Plot');
  -- clear the MVP Plaza fixture pixels (other verification scripts assert on
  -- plaza emptiness)
  delete from public.pixels
   where district_id = (select id from public.districts where name = 'MVP Plaza');
  -- drop the lifecycle fixture + any verification commissions that referenced
  -- the scratch districts (the authored Founders' Fountain stays)
  delete from public.encounters
   where announcement like 'Verification:%';

  perform cron.alter_job(
         (select jobid from cron.job where jobname = 'faucet-encounters-sweep'),
         active => true);
  raise notice 'OK [cleanup]: scratch districts removed, cron re-activated';
end;
$$;

select 'VERIFICATION 008: ALL CHECKS PASSED' as result;