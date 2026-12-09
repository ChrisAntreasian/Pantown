-- ============================================================================
-- Ticket 009 — verification script. Run AFTER `supabase db reset`, as the
-- postgres superuser:
--   docker exec -i supabase_db_inkcity psql -U postgres -d postgres \
--     < docs/tickets/verification/009.sql
--
-- "Runs clean" = every CHECK prints OK and the script ends with
-- VERIFICATION 009: ALL CHECKS PASSED, with no unexpected errors.
--
-- Flow covered (ticket acceptance criteria):
--   non-admin cannot schedule (permission_denied) -> bad specs rejected ->
--   admin schedules (audit row) -> resolver refuses OUTSIDE the window
--   (future + ended; player pixels immutable both times) -> inside the
--   window it transforms the TARGET district only (overwrite mode), skips
--   god-owned pixels, leaves non-target districts untouched -> ledger
--   boss_transform rows per affected cell -> audit log has schedule + apply
--   + resolve rows -> re-run resolver does not double-apply -> a second
--   (clear-mode, color-filtered) boss applies via the SWEEP -> authored
--   Grey Tide template exists and validates -> feed carries the boss block
--   -> grants: engine internals server-only, scheduling admin-only.
--
-- Notes:
-- -1. quiet the live scheduler: faucet-encounters-sweep is deactivated for
--     the run so back-dated windows are deterministic, re-activated in
--     cleanup (008 pattern).
-- -2. pixels are inserted directly (superuser) — the rule under test is the
--     RESOLVER's allow-rule, not placement (004 verifies placement).
-- ============================================================================

\set ON_ERROR_STOP on

select cron.alter_job(
         (select jobid from cron.job where jobname = 'faucet-encounters-sweep'),
         active => false);

-- ---------------------------------------------------------------------------
-- fixtures: admin + two players, the seeded MVP Plaza, three scratch
-- districts. Promote the admin (003: no client can set is_admin; the
-- verification runs as superuser).
-- ---------------------------------------------------------------------------
create temp table v009 as
select public.sign_up('Verifier 009 Admin') as ra,
       public.sign_up('Verifier 009 Player') as rp,
       public.sign_up('Verifier 009 Bystander') as rb;

update public.profiles set is_admin = true
 where id = (select (ra->>'profile_id')::uuid from v009);

insert into public.districts (name, size, zone_type, base_color)
values ('Boss Target', 64, 'public', '808080'),
       ('Boss Bystander', 64, 'public', '808080'),
       ('Boss Filtered', 64, 'public', '808080');

-- Player pixels: target has 2 red (player, ink_cost 3) + 1 blue (bystander,
-- ink_cost 2) + 1 green owned by the ADMIN (must be skipped — a boss never
-- eats its own ink); bystander keeps 1 yellow that must NEVER be touched;
-- filtered has 2 red + 1 blue (color-filter test).
insert into public.pixels (district_id, x, y, color_hex, owner_profile_id, ink_cost)
select d.id, p.x, p.y, p.color_hex, o.id, p.ink_cost
  from (values ('Boss Target', 0, 0, 'ff2d2d', 'Verifier 009 Player', 3),
               ('Boss Target', 1, 0, 'ff2d2d', 'Verifier 009 Player', 3),
               ('Boss Target', 2, 0, '2d7dd2', 'Verifier 009 Bystander', 2),
               ('Boss Target', 3, 0, '7ac74f', 'Verifier 009 Admin', 1),
               ('Boss Bystander', 0, 0, 'ffd23f', 'Verifier 009 Player', 1),
               ('Boss Filtered', 0, 0, 'ff2d2d', 'Verifier 009 Player', 1),
               ('Boss Filtered', 1, 0, 'ff2d2d', 'Verifier 009 Bystander', 1),
               ('Boss Filtered', 2, 0, '2d7dd2', 'Verifier 009 Player', 1)
       ) as p(district, x, y, color_hex, owner, ink_cost)
  join public.districts d on d.name = p.district
  -- latest profile with the name (earlier failed runs may have left
  -- duplicates behind; the join must yield exactly one row per cell)
  join lateral (
    select pr.id from public.profiles pr
     where pr.display_name = p.owner
     order by pr.created_at desc limit 1) o on true;

do $$ begin
  raise notice 'OK [0]: fixtures — 3 signups (1 admin), 3 scratch districts, 8 pixels';
end $$;

-- ---------------------------------------------------------------------------
-- 1. non-admin cannot schedule a boss event (permission_denied jsonb).
-- ---------------------------------------------------------------------------
do $$
declare
  v_res jsonb;
begin
  select public.schedule_boss_event(
           (select (rb->>'profile_id')::uuid from v009),
           array[(select id from public.districts where name = 'Boss Target')],
           now() + interval '1 hour', now() + interval '2 hours',
           jsonb_build_object('kind', 'transform', 'ink', '000000',
             'mode', 'clear', 'stakes', 'test'),
           'Verification: 009 non-admin storm')
    into v_res;
  if v_res->>'success' is not distinct from 'false'
     and v_res->>'error' = 'permission_denied' then
    raise notice 'OK [1]: non-admin scheduling denied (permission_denied)';
  else
    raise exception 'CHECK 1 FAILED: got %', v_res;
  end if;
end;
$$;

-- ---------------------------------------------------------------------------
-- 2. bad specs are rejected at scheduling: player color as boss ink, missing
--    stakes, blank announcement, past window.
-- ---------------------------------------------------------------------------
do $$
declare
  v_admin uuid := (select (ra->>'profile_id')::uuid from v009);
  v_t     uuid := (select id from public.districts where name = 'Boss Target');
  v_res   jsonb;
begin
  -- player color as "god" ink
  select public.schedule_boss_event(v_admin, array[v_t],
           now() + interval '1 hour', now() + interval '2 hours',
           jsonb_build_object('kind', 'transform', 'ink', 'ff2d2d',
             'mode', 'clear', 'stakes', 'test'),
           'Verification: 009 bad color') into v_res;
  if v_res->>'error' is distinct from 'invalid_params' then
    raise exception 'CHECK 2a FAILED: player color ink accepted: %', v_res;
  end if;

  -- missing stakes (design rule: stated stakes, never arbitrary)
  select public.schedule_boss_event(v_admin, array[v_t],
           now() + interval '1 hour', now() + interval '2 hours',
           jsonb_build_object('kind', 'transform', 'ink', 'ffffff',
             'mode', 'clear'),
           'Verification: 009 no stakes') into v_res;
  if v_res->>'error' is distinct from 'invalid_params' then
    raise exception 'CHECK 2b FAILED: stakes-less spec accepted: %', v_res;
  end if;

  -- blank announcement (telegraphed events only)
  select public.schedule_boss_event(v_admin, array[v_t],
           now() + interval '1 hour', now() + interval '2 hours',
           jsonb_build_object('kind', 'transform', 'ink', '000000',
             'mode', 'clear', 'stakes', 'test'),
           '   ') into v_res;
  if v_res->>'error' is distinct from 'missing_announcement' then
    raise exception 'CHECK 2c FAILED: blank announcement accepted: %', v_res;
  end if;

  -- past start
  select public.schedule_boss_event(v_admin, array[v_t],
           now() - interval '1 hour', now() + interval '1 hour',
           jsonb_build_object('kind', 'transform', 'ink', '000000',
             'mode', 'clear', 'stakes', 'test'),
           'Verification: 009 past start') into v_res;
  if v_res->>'error' is distinct from 'invalid_window' then
    raise exception 'CHECK 2d FAILED: past window accepted: %', v_res;
  end if;

  raise notice 'OK [2]: bad specs rejected (ink/stakes/announcement/window)';
end;
$$;

-- ---------------------------------------------------------------------------
-- 3. admin schedules a valid boss event; encounter row + audit row exist.
-- ---------------------------------------------------------------------------
do $$
declare
  v_admin uuid := (select (ra->>'profile_id')::uuid from v009);
  v_t     uuid := (select id from public.districts where name = 'Boss Target');
  v_b     uuid := (select id from public.districts where name = 'Boss Bystander');
  v_enc   uuid;
  v_res   jsonb;
  v_state text;
  v_n     integer;
begin
  select public.schedule_boss_event(
           v_admin, array[v_t],
           now() + interval '1 hour', now() + interval '25 hours',
           jsonb_build_object('kind', 'transform', 'ink', '000000',
             'mode', 'overwrite', 'stakes', 'the red and blue of the target go black'),
           'Verification: 009 Blackout — the midnight overpaint')
    into v_res;
  if not (v_res->>'success')::boolean then
    raise exception 'CHECK 3 FAILED: scheduling failed: %', v_res;
  end if;
  v_enc := (v_res->>'encounter_id')::uuid;

  select state into v_state from public.encounters where id = v_enc;
  if v_state is distinct from 'scheduled' then
    raise exception 'CHECK 3 FAILED: state = % (expected scheduled)', v_state;
  end if;

  select count(*) into v_n from public.admin_audit_log
   where action_type = 'schedule_boss_event' and target_id = v_enc::text;
  if v_n <> 1 then
    raise exception 'CHECK 3 FAILED: schedule audit rows = % (expected 1)', v_n;
  end if;

  execute format('select 1 where %L is not null', v_enc); -- keep v_enc referenced
  create temp table v009_enc as select v_enc::uuid as id;
  raise notice 'OK [3]: admin scheduled a boss event + audit row';
end;
$$;

-- ---------------------------------------------------------------------------
-- 4. OUTSIDE the window (scheduled, future): resolver refuses and NO pixel
--    moves. Player ink is immutable outside an active boss window.
-- ---------------------------------------------------------------------------
do $$
declare
  v_enc uuid := (select id from v009_enc);
  v_res jsonb;
  v_n   integer;
begin
  select count(*) into v_n from public.pixels;

  select public.resolve_boss_event(v_enc) into v_res;
  if v_res->>'error' is distinct from 'not_active' then
    raise exception 'CHECK 4a FAILED: future-window resolve returned %', v_res;
  end if;
  if (select count(*) from public.pixels) <> v_n then
    raise exception 'CHECK 4b FAILED: pixel count changed outside the window';
  end if;
  if exists (select 1 from public.pixels
              where lower(color_hex) in ('000000', 'ffffff')) then
    raise exception 'CHECK 4c FAILED: god ink appeared outside a window';
  end if;
  raise notice 'OK [4]: outside window (future) — refused, pixels untouched';
end;
$$;

-- ---------------------------------------------------------------------------
-- 5. OUTSIDE the window (already ended): an active boss past ends_at is
--    refused too, then the sweep EXPIRES it. The allow-rule is the window,
--    not just "active".
-- ---------------------------------------------------------------------------
do $$
declare
  v_admin uuid := (select (ra->>'profile_id')::uuid from v009);
  v_t     uuid := (select id from public.districts where name = 'Boss Target');
  v_enc   uuid;
  v_res   jsonb;
  v_n     integer;
  v_state text;
begin
  insert into public.encounters
    (type, target_district_ids, starts_at, ends_at, params, announcement,
     state, created_by_admin_id)
  values
    ('boss', array[v_t],
     now() - interval '3 hours', now() - interval '1 hour',
     jsonb_build_object('kind', 'transform', 'ink', 'ffffff',
       'mode', 'clear', 'stakes', 'test'),
     'Verification: 009 late storm', 'active', v_admin)
  returning id into v_enc;

  select count(*) into v_n from public.pixels;

  select public.resolve_boss_event(v_enc) into v_res;
  if v_res->>'error' is distinct from 'not_in_window' then
    raise exception 'CHECK 5a FAILED: ended-window resolve returned %', v_res;
  end if;
  if (select count(*) from public.pixels) <> v_n then
    raise exception 'CHECK 5b FAILED: ended-window resolve touched pixels';
  end if;

  -- the sweep expires it (resolve refused, so resolved_at is still null)
  perform public.advance_encounters();
  select state into v_state from public.encounters where id = v_enc;
  if v_state is distinct from 'expired' then
    raise exception 'CHECK 5c FAILED: state after sweep = % (expected expired)', v_state;
  end if;
  raise notice 'OK [5]: ended window refused (not_in_window) + sweep expired it';
end;
$$;

-- ---------------------------------------------------------------------------
-- 6. INSIDE the window: backdate the main boss, resolve — overwrite mode
--    transforms the TARGET district only, skips god-owned pixels, leaves the
--    bystander district untouched, writes ledger + audit rows.
-- ---------------------------------------------------------------------------
do $$
declare
  v_enc    uuid := (select id from v009_enc);
  v_admin  uuid := (select (ra->>'profile_id')::uuid from v009);
  v_player uuid := (select (rp->>'profile_id')::uuid from v009);
  v_t      uuid := (select id from public.districts where name = 'Boss Target');
  v_b      uuid := (select id from public.districts where name = 'Boss Bystander');
  v_res   jsonb;
  v_state text;
  v_n_boss_pix integer;
  v_n_yellow   integer;
  v_n_green    integer;
  v_green_owner boolean;
  v_ledger_n   integer;
  v_ledger_sum integer;
  v_audit_n    integer;
  v_black_owner_ok boolean;
begin
  update public.encounters set starts_at = now() - interval '1 minute'
   where id = v_enc;

  select public.resolve_boss_event(v_enc) into v_res;
  if not (v_res->>'success')::boolean
     or v_res->>'outcome' is distinct from 'boss_transform_applied' then
    raise exception 'CHECK 6a FAILED: resolve returned %', v_res;
  end if;
  if (v_res->>'total_affected')::integer <> 3 then
    raise exception 'CHECK 6b FAILED: total_affected = % (expected 3)', v_res->>'total_affected';
  end if;

  select state into v_state from public.encounters where id = v_enc;
  if v_state is distinct from 'completed' then
    raise exception 'CHECK 6c FAILED: state = % (expected completed)', v_state;
  end if;

  -- all 3 player pixels in the target are now black, owned by the admin
  select count(*) into v_n_boss_pix from public.pixels
   where district_id = v_t and lower(color_hex) = '000000';
  if v_n_boss_pix <> 3 then
    raise exception 'CHECK 6d FAILED: black pixels in target = % (expected 3)', v_n_boss_pix;
  end if;
  select bool_and(owner_profile_id = v_admin) into v_black_owner_ok
    from public.pixels
   where district_id = v_t and lower(color_hex) = '000000';
  if not v_black_owner_ok then
    raise exception 'CHECK 6e FAILED: god ink not owned by the god-mode actor';
  end if;

  -- the admin-owned green pixel was NOT re-stamped (boss never eats its own)
  select count(*), bool_and(owner_profile_id = v_admin) into v_n_green, v_green_owner
    from public.pixels where district_id = v_t and lower(color_hex) = '7ac74f';
  if v_n_green <> 1 or not v_green_owner then
    raise exception 'CHECK 6f FAILED: admin green pixel disturbed (% / %)', v_n_green, v_green_owner;
  end if;

  -- bystander district untouched
  select count(*) into v_n_yellow from public.pixels
   where district_id = v_b and lower(color_hex) = 'ffd23f';
  if v_n_yellow <> 1 then
    raise exception 'CHECK 6g FAILED: bystander district was touched';
  end if;
  if exists (select 1 from public.pixels where district_id = v_b
              and owner_profile_id <> v_player) then
    raise exception 'CHECK 6h FAILED: bystander ownership changed';
  end if;

  -- ledger: one boss_transform debit per affected player pixel
  -- (3 ink + 3 ink + 2 ink = 8), pixel refs + encounter link present.
  select count(*), coalesce(sum(amount), 0)::integer
    into v_ledger_n, v_ledger_sum
    from public.ledger
   where fee_kind = 'boss_transform' and ref_encounter_id = v_enc;
  if v_ledger_n <> 3 or v_ledger_sum <> 8 then
    raise exception 'CHECK 6i FAILED: ledger rows = % sum = % (expected 3 / 8)',
      v_ledger_n, v_ledger_sum;
  end if;
  if exists (select 1 from public.ledger
              where fee_kind = 'boss_transform' and ref_encounter_id = v_enc
                and (ref_x is null) <> (ref_y is null)) then
    raise exception 'CHECK 6j FAILED: ledger pixel refs not all-or-nothing';
  end if;

  -- audit: schedule + apply + resolve rows all present
  select count(*) into v_audit_n from public.admin_audit_log
   where target_id = v_enc::text
     and action_type in ('schedule_boss_event', 'boss_event_applied', 'boss_event_resolved');
  if v_audit_n <> 3 then
    raise exception 'CHECK 6k FAILED: audit rows = % (expected 3)', v_audit_n;
  end if;

  raise notice 'OK [6]: in-window transform — target-only overwrite, ledger + full audit trail';
end;
$$;

-- ---------------------------------------------------------------------------
-- 7. idempotency: re-running the resolver is a no-op (no double transform,
--    no double ledger rows).
-- ---------------------------------------------------------------------------
do $$
declare
  v_enc     uuid := (select id from v009_enc);
  v_res     jsonb;
  v_pix     integer;
  v_ledger  integer;
  v_audit   integer;
begin
  select count(*) into v_pix from public.pixels;
  select count(*) into v_ledger from public.ledger where fee_kind = 'boss_transform';
  select count(*) into v_audit from public.admin_audit_log;

  select public.resolve_boss_event(v_enc) into v_res;
  if not (v_res->>'already_resolved')::boolean then
    raise exception 'CHECK 7a FAILED: re-run not a no-op: %', v_res;
  end if;

  if (select count(*) from public.pixels) <> v_pix
     or (select count(*) from public.ledger where fee_kind = 'boss_transform') <> v_ledger
     or (select count(*) from public.admin_audit_log) <> v_audit then
    raise exception 'CHECK 7b FAILED: re-run changed world state';
  end if;
  raise notice 'OK [7]: resolver idempotent — re-run changed nothing';
end;
$$;

-- ---------------------------------------------------------------------------
-- 8. sweep integration + affects filter: a second boss (clear mode, colors
--    filter) applies through advance_encounters() — only the filtered color
--    is cleared in its district.
-- ---------------------------------------------------------------------------
do $$
declare
  v_admin uuid := (select (ra->>'profile_id')::uuid from v009);
  v_f     uuid := (select id from public.districts where name = 'Boss Filtered');
  v_t     uuid := (select id from public.districts where name = 'Boss Target');
  v_enc   uuid;
  v_res   jsonb;
  v_sweep jsonb;
  v_red   integer;
  v_blue  integer;
  v_state text;
begin
  select public.schedule_boss_event(
           v_admin, array[v_f],
           now() + interval '1 hour', now() + interval '2 hours',
           jsonb_build_object('kind', 'transform', 'ink', 'ffffff',
             'mode', 'clear',
             'stakes', 'only the red fades',
             'affects', jsonb_build_object('colors', jsonb_build_array('ff2d2d'))),
           'Verification: 009 selective sweep')
    into v_res;
  if not (v_res->>'success')::boolean then
    raise exception 'CHECK 8 FAILED: scheduling failed: %', v_res;
  end if;
  -- schedule_boss_event requires a future start; backdate directly
  -- (superuser) to simulate the sweep window arriving.
  v_enc := (v_res->>'encounter_id')::uuid;
  update public.encounters set starts_at = now() - interval '1 minute'
   where id = v_enc;

  select public.advance_encounters() into v_sweep;
  if not (v_sweep->>'success')::boolean or (v_sweep->>'resolved')::integer < 1 then
    raise exception 'CHECK 8a FAILED: sweep did not resolve the boss: %', v_sweep;
  end if;

  select state into v_state from public.encounters where id = v_enc::uuid;
  if v_state is distinct from 'completed' then
    raise exception 'CHECK 8b FAILED: state = % (expected completed)', v_state;
  end if;

  -- red (2 cells) cleared; blue (1 cell) survived in the same district
  select count(*) into v_red from public.pixels where district_id = v_f and lower(color_hex) = 'ff2d2d';
  select count(*) into v_blue from public.pixels where district_id = v_f and lower(color_hex) = '2d7dd2';
  if v_red <> 0 or v_blue <> 1 then
    raise exception 'CHECK 8c FAILED: filter applied wrong (red=%, blue=%)', v_red, v_blue;
  end if;

  -- the target district (resolved earlier) was NOT re-touched by the sweep
  if (select count(*) from public.pixels where district_id = v_t) <> 4 then
    raise exception 'CHECK 8d FAILED: sweep touched another district';
  end if;
  raise notice 'OK [8]: sweep activates + applies a color-filtered clear boss';
end;
$$;

-- ---------------------------------------------------------------------------
-- 9. authored template: The Grey Tide exists, targets MVP Plaza, and its
--    spec validates.
-- ---------------------------------------------------------------------------
do $$
declare
  v_enc uuid;
  v_spec jsonb;
begin
  select id into v_enc from public.encounters
   where type = 'boss' and created_by_admin_id is null
     and announcement like 'The Grey Tide%';
  if v_enc is null then
    raise exception 'CHECK 9 FAILED: no authored boss template found';
  end if;
  v_spec := public.boss_transform_spec(v_enc);
  if not (v_spec->>'valid')::boolean then
    raise exception 'CHECK 9 FAILED: authored spec invalid: %', v_spec;
  end if;
  raise notice 'OK [9]: authored boss template (The Grey Tide) exists + valid';
end;
$$;

-- ---------------------------------------------------------------------------
-- 10. feed: get_active_encounters carries the boss block (UI banner data).
-- ---------------------------------------------------------------------------
do $$
declare
  v_enc uuid := (select id from v009_enc);
  v_feed jsonb;
  v_item jsonb;
begin
  v_feed := public.get_active_encounters();
  select e into v_item
    from jsonb_array_elements(v_feed->'encounters') as e
   where e->>'id' = v_enc::text;
  if v_item is null then
    raise exception 'CHECK 10 FAILED: resolved boss missing from feed (7-day window)';
  end if;
  if v_item->'boss'->>'valid' is distinct from 'true' then
    raise exception 'CHECK 10 FAILED: boss block invalid: %', v_item->'boss';
  end if;
  if v_item->'result'->>'outcome' is distinct from 'boss_transform_applied' then
    raise exception 'CHECK 10 FAILED: result missing from feed: %', v_item;
  end if;
  raise notice 'OK [10]: feed carries boss block + post-event result';
end;
$$;

-- ---------------------------------------------------------------------------
-- 11. grants: scheduling is admin-only (authenticated can EXECUTE but the
--     in-SQL check denies non-admins — covered by CHECK 1); engine internals
--     (resolve_boss_event / advance_encounters / validate_boss_params /
--     boss_transform_spec) are server-only for anon + authenticated.
-- ---------------------------------------------------------------------------
do $$
begin
  execute $q$ set role anon $q$;
  begin
    execute $f$select public.schedule_boss_event(gen_random_uuid(), array[]::uuid[], now(), now(), '{}'::jsonb, 'x')$f$;
    raise exception 'CHECK 11 FAILED: anon could execute schedule_boss_event';
  exception when insufficient_privilege then null;
  end;
  begin
    execute $f$select public.resolve_boss_event(gen_random_uuid())$f$;
    raise exception 'CHECK 11 FAILED: anon could execute resolve_boss_event';
  exception when insufficient_privilege then null;
  end;
  begin
    execute $f$select public.boss_transform_spec(gen_random_uuid())$f$;
    raise exception 'CHECK 11 FAILED: anon could execute boss_transform_spec';
  exception when insufficient_privilege then null;
  end;
  perform public.get_active_encounters(); -- public read stays open
  execute $q$ reset role $q$;

  execute $q$ set role authenticated $q$;
  begin
    execute $f$select public.resolve_boss_event(gen_random_uuid())$f$;
    raise exception 'CHECK 11 FAILED: authenticated could execute resolve_boss_event';
  exception when insufficient_privilege then null;
  end;
  begin
    execute $f$select public.advance_encounters()$f$;
    raise exception 'CHECK 11 FAILED: authenticated could execute advance_encounters';
  exception when insufficient_privilege then null;
  end;
  execute $q$ reset role $q$;
  raise notice 'OK [11]: engine internals server-only; schedule admin-gated in-SQL';
end;
$$;

-- ---------------------------------------------------------------------------
-- cleanup: drop the scratch districts (pixels cascade), drop the fixture
-- boss encounters + their audit rows, re-activate the scheduler. Signups
-- and the authored Grey Tide stay (006/007/008 precedent — shipped content).
-- (The 002 ledger is append-only by trigger, so its boss_transform rows
-- stay — same as commission_reward rows from 008's verification.)
-- ---------------------------------------------------------------------------
do $$
begin
  delete from public.districts where name in ('Boss Target', 'Boss Bystander', 'Boss Filtered');
  delete from public.admin_audit_log where target_type = 'encounter'
    and target_id in (select id::text from public.encounters
                       where announcement like 'Verification:%');
  delete from public.encounters where announcement like 'Verification:%';
  -- demote the verifier admin so the demo DB has no stray admins
  update public.profiles set is_admin = false
   where display_name like 'Verifier 009%';

  perform cron.alter_job(
         (select jobid from cron.job where jobname = 'faucet-encounters-sweep'),
         active => true);
  raise notice 'OK [cleanup]: scratch districts + fixture encounters removed, cron re-activated';
end;
$$;

select 'VERIFICATION 009: ALL CHECKS PASSED' as result;