-- ============================================================================
-- Ticket 009 — Boss events: the dramatic adversary.
-- Sources: docs/design/encounters.md §E2 (boss/god-mode event: transform +
-- allow-rule scoped to the event window; named, scheduled, telegraphed,
-- audit-logged — never arbitrary unilateral edits; reserved black & white),
-- concept.md principle 11 (black/white reserved for banker/god mode),
-- architecture.md §G (admin actions land in admin_audit_log).
--
-- WHAT THIS SHIPS:
--   * a `boss` encounter handler: schedule_boss_event (admin RPC, in-SQL
--     admin check) -> scheduler activates on schedule -> resolve_boss_event
--     applies the transform INSIDE the window -> encounter resolves once;
--   * the allow-rule: god-mode ink may remove/overwrite player pixels ONLY
--     while the boss encounter is active and scoped to its target district(s)
--     — enforced in resolve_boss_event (state + window checked under a row
--     lock before any pixel is touched);
--   * ledger impact rows (fee_kind 'boss_transform', already in 002's CHECK
--     list) + admin_audit_log rows for schedule / apply / resolve;
--   * one authored boss template: "The Grey Tide" on MVP Plaza.
--
-- BOSS TRANSFORM SPEC v1 (encounters.params, type 'boss'):
--
--   {
--     "kind":   "transform",              -- the only spec kind for bosses
--     "ink":    "000000" | "ffffff",      -- RESERVED god-mode ink, case-
--                                         -- insensitive; players can never
--                                         -- place these (004 rule stands)
--     "mode":   "overwrite" | "clear",    -- overwrite: repaint matching
--                                         -- pixels in god ink (ownership ->
--                                         -- the god-mode actor); clear:
--                                         -- delete the pixel rows
--     "stakes": "<stated stakes text>",  -- REQUIRED, non-empty (design rule:
--                                         -- boss events have stated stakes)
--     "affects": {                        -- OPTIONAL filters; absent = every
--       "owners": [ "<profile-uuid>", … ],   pixel in the target district
--       "colors": [ "<6-hex>", … ]        -- owner and/or color filters
--     }                                  -- (AND-ed when both present)
--   }
--
--   Window = encounters.starts_at/ends_at. Announcement = encounters.
--   announcement (required non-empty at scheduling — telegraphed events only).
--   Target districts = encounters.target_district_ids (one or more).
--
-- DESIGN NOTES (documented decisions):
--   * WHO OWNS GOD INK: pixels.owner_profile_id is NOT NULL (002), so
--     overwritten pixels are re-owned by the god-mode actor — the admin who
--     scheduled the event (new encounters.created_by_admin_id column; 008
--     precedent of additive columns only). Fallback: the earliest-created
--     is_admin profile if the encounter's admin no longer qualifies. 'clear'
--     mode needs no pixel owner. If NO admin profile exists at resolution
--     time the encounter is marked 'failed' with a diagnostic result (no
--     audit row is possible — admin_audit_log.admin_id is NOT NULL) and NO
--     pixel is touched.
--   * TIMING: the transform applies at ACTIVATION (first sweep tick after
--     starts_at) — the storm hits when announced. The window still bounds
--     everything: resolve_boss_event refuses (and the sweep expires) once
--     ends_at has passed, so a stalled/late event never applies late.
--   * ALLOW-RULE ENFORCEMENT: god ink touches player pixels only inside
--     resolve_boss_event, only when state='active' AND starts_at <= now() <
--     ends_at, only within target_district_ids, and only on rows matching
--     the affects filters. Pixels owned by the god actor itself are skipped
--     (a boss never eats its own ink). Players still cannot place black/white
--     (004's place_pixel rejection is untouched); outside a window nothing
--     changes because nothing else can write god ink anywhere.
--   * IMPACT LEDGER: every affected pixel that belonged to someone else gets
--     one debit ledger row (fee_kind 'boss_transform', amount = the pixel's
--     recorded ink_cost, pixel-ref coords + ref_encounter_id) written BEFORE
--     the mutation, in the same transaction. No wallet movement — deployed
--     value is derived from pixels (005), so losing the rows/ownership IS
--     the impact; the ledger rows make it auditable per cell.
--   * IDEMPOTENCY: resolved_at is claimed under a FOR UPDATE lock and set in
--     the same transaction as the transform (008 pattern) — a re-run is a
--     no-op, so a double sweep can never transform twice.
--   * AUDIT: schedule_boss_event writes 'schedule_boss_event'; the resolver
--     writes 'boss_event_applied' + 'boss_event_resolved' — the ticket's
--     schedule/apply/resolve trail, all in admin_audit_log.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- encounters.created_by_admin_id — which admin scheduled this encounter
-- (NULL for seeded/authored rows and system events). Additive column only.
-- ---------------------------------------------------------------------------
alter table public.encounters
  add column created_by_admin_id uuid references public.profiles (id);

-- ---------------------------------------------------------------------------
-- validate_boss_params(p_params) — structural spec validation (no table
-- access; pure). Returns NULL when valid, else an error message. Used by
-- schedule_boss_event (fail loud at scheduling) and resolve_boss_event
-- (defence in depth against rows edited behind the RPC).
-- ---------------------------------------------------------------------------
create or replace function public.validate_boss_params(p_params jsonb)
returns text
language plpgsql
immutable
as $$
declare
  v_ink text;
  v_mode text;
  v_kind text;
  v_stakes text;
  v_key text;
  v_val jsonb;
begin
  if jsonb_typeof(p_params) is distinct from 'object' then
    return 'params must be a JSON object';
  end if;

  v_kind := p_params->>'kind';
  if v_kind is distinct from 'transform' then
    return format('unsupported boss spec kind %s', coalesce(v_kind, '(none)'));
  end if;

  v_ink := lower(coalesce(p_params->>'ink', ''));
  if v_ink not in ('000000', 'ffffff') then
    return 'boss ink must be the reserved black (000000) or white (ffffff)';
  end if;

  v_mode := p_params->>'mode';
  if v_mode not in ('overwrite', 'clear') then
    return 'boss mode must be overwrite or clear';
  end if;

  v_stakes := btrim(coalesce(p_params->>'stakes', ''));
  if v_stakes = '' then
    return 'boss events must state their stakes (design rule: never arbitrary)';
  end if;

  -- Optional affects filters.
  if p_params ? 'affects' then
    if jsonb_typeof(p_params->'affects') is distinct from 'object' then
      return 'affects must be a JSON object';
    end if;
    if p_params->'affects' ? 'owners' then
      if jsonb_typeof(p_params->'affects'->'owners') is distinct from 'array' then
        return 'affects.owners must be an array of profile uuids';
      end if;
      for v_val in select * from jsonb_array_elements(p_params->'affects'->'owners') loop
        begin
          perform v_val::uuid;
        exception when others then
          return format('affects.owners has a non-uuid entry: %s', v_val::text);
        end;
      end loop;
    end if;
    if p_params->'affects' ? 'colors' then
      if jsonb_typeof(p_params->'affects'->'colors') is distinct from 'array' then
        return 'affects.colors must be an array of hex colors';
      end if;
      for v_val in select * from jsonb_array_elements(p_params->'affects'->'colors') loop
        if v_val #>> '{}' !~ '^[0-9A-Fa-f]{6}$' then
          return format('affects.colors has a non-hex entry: %s', v_val::text);
        end if;
      end loop;
    end if;
  end if;

  return null;
end;
$$;

-- ---------------------------------------------------------------------------
-- boss_transform_spec(p_encounter_id) — validated spec view of a boss
-- encounter (UI feed + resolver pre-check). Pure read, SECURITY DEFINER
-- (encounters is public-read anyway; single-call read, 007/008 precedent).
-- ---------------------------------------------------------------------------
create or replace function public.boss_transform_spec(p_encounter_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_enc public.encounters;
  v_err text;
begin
  select * into v_enc from public.encounters where id = p_encounter_id;
  if not found then
    return jsonb_build_object('valid', false, 'error', 'encounter_not_found',
      'message', 'no such encounter');
  end if;

  v_err := public.validate_boss_params(v_enc.params);
  if v_err is not null then
    return jsonb_build_object('valid', false, 'error', 'invalid_params',
      'message', v_err);
  end if;

  return jsonb_build_object(
    'valid', true,
    'encounter_id', p_encounter_id,
    'ink', lower(v_enc.params->>'ink'),
    'mode', v_enc.params->>'mode',
    'stakes', btrim(v_enc.params->>'stakes'),
    'affects', coalesce(v_enc.params->'affects', '{}'::jsonb));
end;
$$;

-- ---------------------------------------------------------------------------
-- schedule_boss_event(...) — the admin adversary's scheduling RPC (task 3).
-- Identity binding + in-SQL is_admin check (003 admin_set_parameter
-- pattern: knowing an admin uuid grants nothing; no client can set is_admin).
-- A boss event must be NAMED (announcement), SCHEDULED (starts_at in the
-- future), TIME-BOXED (window) and carry STATED STAKES (spec validation) —
-- the anti-"arbitrary unilateral edit" contract is structural.
-- Writes the 'schedule_boss_event' admin_audit_log row in the same
-- transaction as the encounter insert.
-- ---------------------------------------------------------------------------
create or replace function public.schedule_boss_event(
  p_admin_id           uuid,
  p_target_district_ids uuid[],
  p_starts_at          timestamptz,
  p_ends_at            timestamptz,
  p_params             jsonb,
  p_announcement       text
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_enc    public.encounters;
  v_err    text;
  v_n_dist integer;
begin
  -- Identity binding first (003 rationale).
  if auth.uid() is not null and p_admin_id is distinct from auth.uid() then
    return jsonb_build_object('success', false,
      'error', 'forbidden', 'message', 'may only act as your own profile');
  end if;

  -- In-SQL admin check (no silent admin edits; profiles has no write policies).
  if not exists (
    select 1 from public.profiles where id = p_admin_id and is_admin
  ) then
    return jsonb_build_object('success', false,
      'error', 'permission_denied', 'message', 'caller is not an admin');
  end if;

  if btrim(coalesce(p_announcement, '')) = '' then
    return jsonb_build_object('success', false,
      'error', 'missing_announcement',
      'message', 'boss events must be announced ahead of time');
  end if;

  if p_starts_at is null or p_ends_at is null or p_ends_at <= p_starts_at then
    return jsonb_build_object('success', false,
      'error', 'invalid_window', 'message', 'ends_at must be after starts_at');
  end if;
  if p_starts_at < now() then
    return jsonb_build_object('success', false,
      'error', 'invalid_window',
      'message', 'boss events are scheduled ahead — starts_at is in the past');
  end if;

  if coalesce(array_length(p_target_district_ids, 1), 0) = 0 then
    return jsonb_build_object('success', false,
      'error', 'no_targets', 'message', 'a boss event needs at least one target district');
  end if;
  select count(distinct id) into v_n_dist
    from public.districts
   where id = any (p_target_district_ids);
  if v_n_dist <> array_length(p_target_district_ids, 1) then
    return jsonb_build_object('success', false,
      'error', 'unknown_district',
      'message', 'one or more target districts do not exist');
  end if;

  v_err := public.validate_boss_params(p_params);
  if v_err is not null then
    return jsonb_build_object('success', false,
      'error', 'invalid_params', 'message', v_err);
  end if;

  insert into public.encounters
    (type, target_district_ids, starts_at, ends_at, params, announcement,
     state, created_by_admin_id)
  values
    ('boss', p_target_district_ids, p_starts_at, p_ends_at, p_params,
     btrim(p_announcement), 'scheduled', p_admin_id)
  returning * into v_enc;

  insert into public.admin_audit_log
    (admin_id, action_type, target_type, target_id, description)
  values
    (p_admin_id, 'schedule_boss_event', 'encounter', v_enc.id::text,
     format('boss "%s" -> districts %s, window %s..%s, mode %s ink %s',
            btrim(p_announcement),
            p_target_district_ids::text, p_starts_at, p_ends_at,
            p_params->>'mode', lower(p_params->>'ink')));

  return jsonb_build_object('success', true,
    'encounter_id', v_enc.id,
    'type', v_enc.type,
    'state', v_enc.state,
    'starts_at', v_enc.starts_at,
    'ends_at', v_enc.ends_at,
    'announcement', v_enc.announcement);
end;
$$;

-- ---------------------------------------------------------------------------
-- resolve_boss_event(p_encounter_id) — the boss handler (tasks 2/4).
-- The allow-rule lives HERE: god ink touches player pixels only while the
-- encounter is active AND inside its window AND within its target districts.
-- Server-side only (advance_encounters / service_role call it; the client
-- never does). Idempotent via resolved_at under a FOR UPDATE lock.
-- ---------------------------------------------------------------------------
create or replace function public.resolve_boss_event(p_encounter_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_enc        public.encounters;
  v_spec       jsonb;
  v_ink        text;
  v_mode       text;
  v_stakes     text;
  v_owners     uuid[];
  v_colors     text[];
  v_actor      uuid;
  v_did        uuid;
  v_dname      text;
  v_affected   integer := 0;
  v_ink_lost   integer := 0;
  v_districts  jsonb := '[]'::jsonb;
  v_result     jsonb;
begin
  select * into v_enc
    from public.encounters
   where id = p_encounter_id
     for update;

  if not found then
    return jsonb_build_object('success', false,
      'error', 'encounter_not_found', 'message', 'no such encounter');
  end if;

  -- Idempotency: resolved once, ever (008 pattern).
  if v_enc.resolved_at is not null then
    return jsonb_build_object('success', true, 'already_resolved', true,
      'encounter_id', p_encounter_id, 'state', v_enc.state,
      'resolved_at', v_enc.resolved_at, 'result', v_enc.result);
  end if;

  -- Activate a due encounter in passing (the sweep does this too).
  if v_enc.state = 'scheduled' and v_enc.starts_at <= now() then
    update public.encounters set state = 'active' where id = p_encounter_id;
    v_enc.state := 'active';
  end if;

  if v_enc.state <> 'active' then
    return jsonb_build_object('success', false,
      'error', 'not_active', 'message',
      format('encounter is %s — only active encounters resolve', v_enc.state),
      'state', v_enc.state);
  end if;

  -- THE ALLOW-RULE WINDOW: god ink may alter player ink only inside the
  -- event window. Outside it, nothing happens — the sweep expires the row.
  if now() > v_enc.ends_at then
    return jsonb_build_object('success', false,
      'error', 'not_in_window',
      'message', 'the boss window has ended — the storm has passed',
      'ends_at', v_enc.ends_at);
  end if;

  v_spec := public.boss_transform_spec(p_encounter_id);
  if not (v_spec->>'valid')::boolean then
    -- Bad authored/edited data: fail loudly and stop the sweep from
    -- retrying forever. No pixel is touched.
    update public.encounters
       set state = 'failed',
           resolved_at = now(),
           result = jsonb_build_object('outcome', 'invalid_spec',
             'error', v_spec->>'error', 'message', v_spec->>'message',
             'resolved_at', now())
     where id = p_encounter_id;
    return jsonb_build_object('success', false,
      'error', v_spec->>'error', 'message', v_spec->>'message',
      'state', 'failed');
  end if;

  v_ink    := v_spec->>'ink';
  v_mode   := v_spec->>'mode';
  v_stakes := v_spec->>'stakes';

  -- God-mode actor: the scheduling admin, else the earliest-created admin.
  v_actor := v_enc.created_by_admin_id;
  if v_actor is null or not exists (
       select 1 from public.profiles where id = v_actor and is_admin) then
    select id into v_actor
      from public.profiles
     where is_admin
     order by created_at, id
     limit 1;
  end if;
  if v_actor is null then
    -- No god exists: admin_audit_log cannot record the event (NOT NULL FK).
    -- Mark failed with a diagnostic; the world is untouched.
    update public.encounters
       set state = 'failed',
           resolved_at = now(),
           result = jsonb_build_object('outcome', 'no_god_mode_actor',
             'message', 'no admin profile exists to own the boss event',
             'resolved_at', now())
     where id = p_encounter_id;
    return jsonb_build_object('success', false,
      'error', 'no_god_mode_actor',
      'message', 'no admin profile exists to own the boss event',
      'state', 'failed');
  end if;

  -- Optional affects filters.
  if v_spec->'affects' ? 'owners' then
    select array_agg(distinct (e #>> '{}')::uuid) into v_owners
      from jsonb_array_elements(v_spec->'affects'->'owners') as e;
  end if;
  if v_spec->'affects' ? 'colors' then
    select array_agg(distinct lower(e #>> '{}')) into v_colors
      from jsonb_array_elements(v_spec->'affects'->'colors') as e;
  end if;

  -- Claim the guard NOW; the transform below runs in the SAME transaction.
  update public.encounters set resolved_at = now() where id = p_encounter_id;

  for v_did in select unnest(v_enc.target_district_ids) loop
    select name into v_dname from public.districts where id = v_did;

    -- Impact ledger FIRST (pre-image): one debit row per affected pixel
    -- that belongs to someone other than the god actor. No wallet moves —
    -- losing the rows/ownership IS the impact (deployed value derives from
    -- pixels, 005); the ledger makes it auditable per cell.
    insert into public.ledger
      (profile_id, currency, amount, direction, fee_kind,
       ref_district_id, ref_x, ref_y, ref_encounter_id, note)
    select p.owner_profile_id, 'ink', p.ink_cost, 'debit', 'boss_transform',
           p.district_id, p.x, p.y, p_encounter_id,
           format('boss event "%s": %s mode (%s ink)',
                  coalesce(v_enc.announcement, 'boss event'), v_mode, v_ink)
      from public.pixels p
     where p.district_id = v_did
       and p.owner_profile_id <> v_actor
       and (v_owners is null or p.owner_profile_id = any (v_owners))
       and (v_colors is null or lower(p.color_hex) = any (v_colors));

    get diagnostics v_affected = row_count;

    if v_mode = 'overwrite' then
      update public.pixels
         set color_hex = upper(v_ink),
             owner_profile_id = v_actor,
             version = version + 1
       where district_id = v_did
         and owner_profile_id <> v_actor
         and (v_owners is null or owner_profile_id = any (v_owners))
         and (v_colors is null or lower(color_hex) = any (v_colors));
    else
      delete from public.pixels
       where district_id = v_did
         and owner_profile_id <> v_actor
         and (v_owners is null or owner_profile_id = any (v_owners))
         and (v_colors is null or lower(color_hex) = any (v_colors));
    end if;

    v_districts := v_districts || jsonb_build_object(
      'id', v_did, 'name', v_dname, 'affected', v_affected);
  end loop;

  -- Total ink lost = sum over ALL boss_transform rows for this encounter
  -- (integer; one row per affected non-god pixel, written above).
  select coalesce(sum(amount), 0)::integer into v_ink_lost
    from public.ledger
   where ref_encounter_id = p_encounter_id and fee_kind = 'boss_transform';

  v_result := jsonb_build_object(
    'outcome', 'boss_transform_applied',
    'ink', v_ink, 'mode', v_mode, 'stakes', v_stakes,
    'districts', v_districts,
    'total_affected', coalesce((
      select sum((d->>'affected')::integer) from jsonb_array_elements(v_districts) d), 0),
    'ink_lost', v_ink_lost,
    'resolved_at', now());

  update public.encounters
     set state = 'completed', result = v_result
   where id = p_encounter_id;

  -- Audit trail: apply + resolve rows (the schedule row was written by
  -- schedule_boss_event). Admin actions only — no silent edits.
  insert into public.admin_audit_log
    (admin_id, action_type, target_type, target_id, description)
  values
    (v_actor, 'boss_event_applied', 'encounter', p_encounter_id::text,
     format('%s mode %s ink: %s cell(s) affected, %s ink lost',
            v_mode, v_ink, v_result->>'total_affected', v_ink_lost)),
    (v_actor, 'boss_event_resolved', 'encounter', p_encounter_id::text,
     format('boss event resolved: %s', v_result->>'outcome'));

  return jsonb_build_object('success', true, 'already_resolved', false,
    'outcome', v_result->>'outcome',
    'encounter_id', p_encounter_id,
    'mode', v_mode, 'ink', v_ink,
    'total_affected', v_result->>'total_affected',
    'ink_lost', v_ink_lost,
    'districts', v_districts);
end;
$$;

-- ---------------------------------------------------------------------------
-- advance_encounters() — scheduler sweep body, extended for boss (task 4).
-- Steps (all idempotent, advisory-locked, 008 pattern):
--   1. activate due 'scheduled' rows (any type);
--   2. run commission detection on active commissions;
--   3. run the boss handler on active bosses (the transform applies at
--      activation, inside the window — the storm hits when announced);
--   4. expire active rows whose window passed without resolving.
-- ---------------------------------------------------------------------------
create or replace function public.advance_encounters()
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_id       uuid;
  v_activated integer := 0;
  v_resolved  integer := 0;
  v_expired   integer := 0;
  v_result    jsonb;
begin
  perform pg_advisory_xact_lock(hashtext('faucet_encounters_sweep'));

  update public.encounters
     set state = 'active'
   where state = 'scheduled' and starts_at <= now();
  get diagnostics v_activated = row_count;

  for v_id in
    select id from public.encounters
     where state = 'active' and type = 'commission'
     order by ends_at
  loop
    v_result := public.resolve_commission(v_id);
    if (v_result->>'success')::boolean
       and not coalesce((v_result->>'already_resolved')::boolean, false)
       and (v_result ? 'outcome') then
      v_resolved := v_resolved + 1;
    end if;
  end loop;

  for v_id in
    select id from public.encounters
     where state = 'active' and type = 'boss'
     order by starts_at
  loop
    v_result := public.resolve_boss_event(v_id);
    if (v_result->>'success')::boolean
       and not coalesce((v_result->>'already_resolved')::boolean, false)
       and (v_result ? 'outcome') then
      v_resolved := v_resolved + 1;
    end if;
  end loop;

  update public.encounters
     set state = 'expired',
         result = coalesce(result, jsonb_build_object('outcome', 'expired'))
   where state = 'active' and ends_at <= now() and resolved_at is null;
  get diagnostics v_expired = row_count;

  return jsonb_build_object('success', true,
    'activated', v_activated, 'resolved', v_resolved, 'expired', v_expired);
end;
$$;

-- ---------------------------------------------------------------------------
-- get_active_encounters() — UI feed, extended with the boss block (task 5
-- backend). Same query/shape as 008 plus a 'boss' key on boss rows, so the
-- UI can render the announcement banner, stakes and countdown without
-- re-deriving the spec.
-- ---------------------------------------------------------------------------
create or replace function public.get_active_encounters()
returns jsonb
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_enc   public.encounters;
  v_out   jsonb := '[]'::jsonb;
  v_item  jsonb;
  v_prog  jsonb;
begin
  for v_enc in
    select e.*
      from public.encounters e
     where e.state in ('scheduled', 'active')
        or (e.state in ('completed', 'expired', 'cancelled', 'failed')
            and greatest(coalesce(e.resolved_at, e.ends_at), e.ends_at)
                > now() - interval '7 days')
     order by (e.state in ('scheduled', 'active')) desc, e.starts_at
  loop
    v_item := jsonb_build_object(
      'id', v_enc.id,
      'type', v_enc.type,
      'state', v_enc.state,
      'announcement', v_enc.announcement,
      'starts_at', v_enc.starts_at,
      'ends_at', v_enc.ends_at,
      'resolved_at', v_enc.resolved_at,
      'result', v_enc.result,
      'districts', coalesce((
        select jsonb_agg(jsonb_build_object('id', d.id, 'name', d.name) order by d.name)
          from unnest(v_enc.target_district_ids) as tid
          join public.districts d on d.id = tid), '[]'::jsonb));

    if v_enc.type = 'commission' then
      v_prog := public.commission_progress(v_enc.id);
      if (v_prog->>'valid')::boolean then
        v_item := v_item || jsonb_build_object('commission', v_prog);
      else
        v_item := v_item || jsonb_build_object(
          'commission', jsonb_build_object('valid', false,
            'error', v_prog->>'error', 'message', v_prog->>'message'));
      end if;
    elsif v_enc.type = 'boss' then
      v_prog := public.boss_transform_spec(v_enc.id);
      v_item := v_item || jsonb_build_object('boss', v_prog);
    end if;

    v_out := v_out || v_item;
  end loop;

  return jsonb_build_object('success', true, 'encounters', v_out);
end;
$$;

-- ---------------------------------------------------------------------------
-- Authored boss template (acceptance criterion): "The Grey Tide" on MVP
-- Plaza — clear mode (the storm washes painted cells back to bare canvas),
-- announced a week ahead. Authored content is data (006/008 precedent);
-- retuning means editing THIS row, no code. 'clear' needs no god-mode pixel
-- owner, so the template works on a fresh DB; admins can schedule overwrite
-- storms of their own via schedule_boss_event.
-- ---------------------------------------------------------------------------
insert into public.encounters
  (type, target_district_ids, starts_at, ends_at, params, announcement)
select
  'boss',
  array[(select id from public.districts where name = 'MVP Plaza')],
  now() + interval '7 days',
  now() + interval '8 days',
  jsonb_build_object(
    'kind', 'transform',
    'ink', '000000',
    'mode', 'clear',
    'stakes', 'Every painted cell in the plaza is washed back to bare canvas — '
              || 'ink deployed there is lost.'),
  'The Grey Tide — the banker''s adversary returns. In seven days the Grey Tide '
  || 'sweeps MVP Plaza: every painted cell will be washed away. Paint while you '
  || 'still can.'
where exists (select 1 from public.districts where name = 'MVP Plaza');

-- ---------------------------------------------------------------------------
-- Grants (003/008 pattern — revoke explicitly per role; Supabase default
-- privileges would otherwise hand EXECUTE to anon/authenticated at creation):
--   * validate_boss_params / boss_transform_spec / resolve_boss_event:
--     server-side only (engine internals); service_role keeps EXECUTE on
--     resolve_boss_event for on-demand ops (008 precedent for
--     resolve_commission).
--   * schedule_boss_event: authenticated only (in-SQL identity + admin
--     check, same shape as admin_set_parameter).
--   * advance_encounters / get_active_encounters keep their 008 grants
--     (privileges survive CREATE OR REPLACE).
-- ---------------------------------------------------------------------------
revoke all on function public.validate_boss_params(jsonb)
  from public, anon, authenticated, service_role;
revoke all on function public.boss_transform_spec(uuid)
  from public, anon, authenticated, service_role;
revoke all on function public.resolve_boss_event(uuid)
  from public, anon, authenticated;
grant execute on function public.resolve_boss_event(uuid) to service_role;

revoke all on function public.schedule_boss_event(uuid, uuid[], timestamptz, timestamptz, jsonb, text)
  from public, anon;
grant execute on function public.schedule_boss_event(uuid, uuid[], timestamptz, timestamptz, jsonb, text)
  to authenticated;