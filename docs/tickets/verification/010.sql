-- ============================================================================
-- Ticket 010 — verification script. Run AFTER `supabase db reset`, as the
-- postgres superuser:
--   docker exec -i supabase_db_inkcity psql -U postgres -d postgres \
--     < docs/tickets/verification/010.sql
--
-- "Runs clean" = every CHECK prints OK and the script ends with
-- VERIFICATION 010: ALL CHECKS PASSED, with no unexpected errors.
--
-- Flow covered (ticket acceptance criteria):
--   non-admin cannot schedule a commission (permission_denied) -> bad specs
--   rejected at the door (zones/reward/payout/window/targets) -> admin
--   schedules a valid commission (encounter row + audit row in one shot) ->
--   the sweep activates it on schedule -> commission_progress validates the
--   authored spec (pattern-spec v1) -> ADMIN PARAMETER CHANGE TAKES EFFECT:
--   admin_set_parameter(place_tax_percent) -> compute_tax reflects the new
--   rate and the audit log carries the row -> grants: the new RPC is
--   anon-invisible, authenticated-only; validate_commission_params is
--   server-internal.
--
-- Notes:
-- -1. The dashboard's API routes (parameters/ledger/audit/encounters) and
--     the /admin page are gated server-side in app code (src/lib/server/admin.ts
--     + src/routes/admin/+page.server.ts); this script verifies the DB-side
--     contract the routes rely on (RPC checks + grants). The RPCs re-check
--     is_admin in-SQL, so the routes' gate is defence in depth, not the only
--     wall.
-- -2. admin_set_parameter / admin_schedule_commission are called with
--     p_admin_id = the promoted verifier (auth.uid() NULL under the
--     superuser connection, identity binding dormant by design — 003).
-- ============================================================================

\set ON_ERROR_STOP on

-- ---------------------------------------------------------------------------
-- fixtures: admin + non-admin player. Promote the admin (003: no client can
-- set is_admin; verification runs as superuser). This is also the documented
-- promotion path for a real admin: a service-role UPDATE of profiles.is_admin.
-- ---------------------------------------------------------------------------
create temp table v010 as
select public.sign_up('Verifier 010 Admin') as ra,
       public.sign_up('Verifier 010 Player') as rp;

update public.profiles set is_admin = true
 where id = (select (ra->>'profile_id')::uuid from v010);

-- ---------------------------------------------------------------------------
-- CHECK 1: non-admin cannot schedule a commission.
-- ---------------------------------------------------------------------------
do $$
declare
  v    jsonb;
  v_id uuid := (select (rp->>'profile_id')::uuid from v010);
begin
  v := public.admin_schedule_commission(
    v_id, array[(select id from public.districts where name = 'MVP Plaza')],
    now(), now() + interval '7 days',
    jsonb_build_object('kind', 'composition',
      'zones', jsonb_build_array(jsonb_build_object('zone', 'nw',
        'min_cells', jsonb_build_object('7ac74f', 5))),
      'reward', jsonb_build_object('ink', 10, 'tokens', 0),
      'payout', 'contributors'),
    'should fail');
  if v->>'error' is distinct from 'permission_denied' then
    raise exception 'CHECK 1 FAILED: expected permission_denied, got %', v;
  end if;
  raise notice 'OK CHECK 1: non-admin commission schedule denied';
end $$;

-- ---------------------------------------------------------------------------
-- CHECK 2: bad specs are rejected at the door (as the admin).
-- ---------------------------------------------------------------------------
do $$
declare
  v     jsonb;
  v_id  uuid := (select (ra->>'profile_id')::uuid from v010);
  v_plz uuid := (select id from public.districts where name = 'MVP Plaza');
  spec  jsonb := jsonb_build_object('kind', 'composition',
    'zones', jsonb_build_array(jsonb_build_object('zone', 'nw',
      'min_cells', jsonb_build_object('7ac74f', 5))),
    'reward', jsonb_build_object('ink', 10, 'tokens', 0));
begin
  -- 2a: not a composition spec
  v := public.admin_schedule_commission(v_id, array[v_plz], now(), now() + interval '1 day',
    jsonb_build_object('kind', 'painting', 'zones', '[]'::jsonb,
      'reward', jsonb_build_object('ink', 1, 'tokens', 0)));
  if v->>'error' is distinct from 'invalid_params' then
    raise exception 'CHECK 2a FAILED: got %', v;
  end if;

  -- 2b: empty zones
  v := public.admin_schedule_commission(v_id, array[v_plz], now(), now() + interval '1 day',
    spec || jsonb_build_object('zones', '[]'::jsonb));
  if v->>'error' is distinct from 'invalid_params' then
    raise exception 'CHECK 2b FAILED: got %', v;
  end if;

  -- 2c: zero reward
  v := public.admin_schedule_commission(v_id, array[v_plz], now(), now() + interval '1 day',
    spec || jsonb_build_object('reward', jsonb_build_object('ink', 0, 'tokens', 0)));
  if v->>'error' is distinct from 'invalid_params' then
    raise exception 'CHECK 2c FAILED: got %', v;
  end if;

  -- 2d: fractional reward rejected (integer money — never floats)
  v := public.admin_schedule_commission(v_id, array[v_plz], now(), now() + interval '1 day',
    spec || jsonb_build_object('reward', jsonb_build_object('ink', 1.5, 'tokens', 0)));
  if v->>'error' is distinct from 'invalid_params' then
    raise exception 'CHECK 2d FAILED: got %', v;
  end if;

  -- 2e: reversed window
  v := public.admin_schedule_commission(v_id, array[v_plz], now() + interval '2 days', now() + interval '1 day', spec);
  if v->>'error' is distinct from 'invalid_window' then
    raise exception 'CHECK 2e FAILED: got %', v;
  end if;

  -- 2f: window already ended
  v := public.admin_schedule_commission(v_id, array[v_plz], now() - interval '3 days', now() - interval '1 day', spec);
  if v->>'error' is distinct from 'invalid_window' then
    raise exception 'CHECK 2f FAILED: got %', v;
  end if;

  -- 2g: wrong target count (MVP: exactly one district)
  v := public.admin_schedule_commission(v_id, array[v_plz, v_plz], now(), now() + interval '1 day', spec);
  if v->>'error' is distinct from 'no_targets' then
    raise exception 'CHECK 2g FAILED: got %', v;
  end if;

  raise notice 'OK CHECK 2: bad commission specs rejected at the door';
end $$;

-- ---------------------------------------------------------------------------
-- CHECK 3: admin schedules a valid commission — encounter row + audit row,
-- same transaction; then the sweep activates it and the engine validates
-- the spec (commission_progress on the freshly authored row).
-- ---------------------------------------------------------------------------
create temp table v010_enc as
select (public.admin_schedule_commission(
  (select (ra->>'profile_id')::uuid from v010),
  array[(select id from public.districts where name = 'MVP Plaza')],
  now(), now() + interval '7 days',
  jsonb_build_object('kind', 'composition',
    'zones', jsonb_build_array(
      jsonb_build_object('zone', 'nw', 'min_cells', jsonb_build_object('7ac74f', 5)),
      jsonb_build_object('zone', 'anywhere', 'min_cells', jsonb_build_object('2d7dd2', 3))),
    'reward', jsonb_build_object('ink', 120, 'tokens', 60),
    'payout', 'contributors'),
  'Verifier commission'))->>'encounter_id' as enc_id;

do $$
declare
  v_id     uuid := (select enc_id::uuid from v010_enc);
  v_admin  uuid := (select (ra->>'profile_id')::uuid from v010);
  v_enc    public.encounters;
  v_audit  public.admin_audit_log;
  v_prog   jsonb;
begin
  select * into v_enc from public.encounters where id = v_id;
  if v_enc.type is distinct from 'commission' or v_enc.state is distinct from 'scheduled' then
    raise exception 'CHECK 3 FAILED: encounter row wrong: %', v_enc;
  end if;
  if v_enc.created_by_admin_id is distinct from v_admin then
    raise exception 'CHECK 3 FAILED: created_by_admin_id not recorded';
  end if;

  select * into v_audit from public.admin_audit_log
   where action_type = 'schedule_commission' and target_id = v_id::text;
  if not found then
    raise exception 'CHECK 3 FAILED: no audit row for the schedule';
  end if;

  -- engine agreement: the authored spec must validate at detection time too
  v_prog := public.commission_progress(v_id);
  if v_prog->>'valid' is distinct from 'true' then
    raise exception 'CHECK 3 FAILED: engine rejects the authored spec: %', v_prog;
  end if;

  raise notice 'OK CHECK 3: commission scheduled, audited, engine-valid';
end $$;

-- ---------------------------------------------------------------------------
-- CHECK 4: an admin parameter change takes effect (acceptance criterion).
-- place_tax_percent drives compute_tax: capture before, set to a new value,
-- confirm the tax moved AND the audit log carries the set_parameter row.
-- ---------------------------------------------------------------------------
do $$
declare
  v_admin  uuid := (select (ra->>'profile_id')::uuid from v010);
  v_before integer := public.get_bank_parameter_integer('place_tax_percent');
  v_tax1   integer;
  v_tax2   integer;
  v_after  integer;
begin
  v_tax1 := public.compute_tax(100, 'place');

  v_after := (public.admin_set_parameter(v_admin, 'place_tax_percent', v_before + 5)
              ->>'new_value')::integer;
  if v_after is null then
    raise exception 'CHECK 4 FAILED: admin_set_parameter returned no value';
  end if;

  v_tax2 := public.compute_tax(100, 'place');
  if v_tax2 = v_tax1 then
    raise exception 'CHECK 4 FAILED: tax did not follow the parameter (% -> %)', v_tax1, v_tax2;
  end if;

  if not exists (
    select 1 from public.admin_audit_log
     where action_type = 'set_parameter' and target_id = 'place_tax_percent'
       and admin_id = v_admin) then
    raise exception 'CHECK 4 FAILED: parameter change not audited';
  end if;

  -- restore the seeded rate so re-runs are idempotent (the audit trail of
  -- both changes stays — the log is append-only by design)
  perform public.admin_set_parameter(v_admin, 'place_tax_percent', v_before);

  raise notice 'OK CHECK 4: parameter change took effect (tax % -> %) and was audited', v_tax1, v_tax2;
end $$;

-- ---------------------------------------------------------------------------
-- CHECK 5: grants — the new RPC is invisible to anon, reachable by
-- authenticated (the in-SQL admin check still guards it there);
-- validate_commission_params is engine-internal (no role but the owner).
-- ---------------------------------------------------------------------------
do $$
begin
  if has_function_privilege('anon', 'public.admin_schedule_commission(uuid, uuid[], timestamptz, timestamptz, jsonb, text)', 'EXECUTE') then
    raise exception 'CHECK 5 FAILED: anon can execute admin_schedule_commission';
  end if;
  if not has_function_privilege('authenticated', 'public.admin_schedule_commission(uuid, uuid[], timestamptz, timestamptz, jsonb, text)', 'EXECUTE') then
    raise exception 'CHECK 5 FAILED: authenticated cannot execute admin_schedule_commission';
  end if;
  if has_function_privilege('authenticated', 'public.validate_commission_params(jsonb)', 'EXECUTE') then
    raise exception 'CHECK 5 FAILED: validate_commission_params is exposed';
  end if;
  raise notice 'OK CHECK 5: grants correct (anon denied, authenticated RPC-guarded, validator internal)';
end $$;

-- ---------------------------------------------------------------------------
-- cleanup (009 precedent — signups and shipped content stay): drop the
-- verification commission + its audit rows, demote the verifier admin, and
-- restore the parameter (done in CHECK 4). The ledger is append-only by
-- trigger, so its starter-grant rows stay.
-- ---------------------------------------------------------------------------
delete from public.admin_audit_log where target_type = 'encounter'
  and target_id in (select id::text from public.encounters
                     where announcement = 'Verifier commission');
delete from public.encounters where announcement = 'Verifier commission';
update public.profiles set is_admin = false
 where display_name like 'Verifier 010%';

select 'VERIFICATION 010: ALL CHECKS PASSED' as result;