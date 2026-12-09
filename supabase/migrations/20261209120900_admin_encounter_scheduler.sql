-- ============================================================================
-- Ticket 010 — admin encounter scheduler: admin_schedule_commission.
-- Sources: ticket 010 task 4 (schedule encounters from the dashboard),
-- 008 pattern-spec v1 (composition specs), 009 schedule_boss_event pattern
-- (in-SQL is_admin check + identity binding + audit row in the same
-- transaction), architecture §G (admin actions land in admin_audit_log).
--
-- WHY THIS RPC EXISTS: 008 shipped commissions as authored INSERTs only;
-- the dashboard must be able to schedule one without a migration. The
-- dashboard adds no privileged writes of its own — every mutation flows
-- through an audited SECURITY DEFINER RPC with an in-SQL admin check, the
-- exact 003/009 contract. Reading bank_parameters / ledger / audit log
-- needs no new RPC: those are service-role reads gated server-side in the
-- API routes (002 noted "admin dashboard reads admin_audit_log via a
-- service-role path with an admin check").
--
-- GROUND RULES HONORED HERE:
--   * Encounters remain DATA (principle 7): this RPC inserts an
--     encounters row with a composition params spec — same shape 008's
--     authored seed used, now admin-reachable.
--   * Integer money only: reward ink/tokens are positive-integer JSON
--     numbers; no decimals accepted (regex-guarded, 009 lesson: ::integer
--     would raise on '3.5' — fail with a clean message instead).
--   * The spec is validated HERE (fail loud at schedule time), mirroring
--     commission_progress's runtime checks, so a bad spec can never sit in
--     the table waiting to be discovered at resolution.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- validate_commission_params(p_params jsonb) — spec validation shared by the
-- scheduling RPC (authored at the door) and available for future tooling.
-- Returns null when valid, else the reason. Mirrors pattern-spec v1
-- (008 header): kind 'composition', non-empty zones (nw/ne/sw/se/anywhere,
-- hex colors, positive-integer min_cells), integer reward (ink+tokens >= 0,
-- not both zero), payout owner|contributors (default contributors).
-- Engine-internal: server-side only (validate_boss_params precedent).
-- ---------------------------------------------------------------------------
create or replace function public.validate_commission_params(p_params jsonb)
returns text
language plpgsql
immutable
as $$
declare
  v_kind    text;
  v_zones   jsonb;
  v_zone    jsonb;
  v_reward  jsonb;
  v_payout  text;
  v_key     text;
  v_val     text;
  v_mc      jsonb;
begin
  if jsonb_typeof(p_params) is distinct from 'object' then
    return 'params must be a JSON object';
  end if;

  v_kind := p_params->>'kind';
  if v_kind is distinct from 'composition' then
    return format('unsupported commission spec kind %s', coalesce(v_kind, '(none)'));
  end if;

  v_zones := p_params->'zones';
  if jsonb_typeof(v_zones) is distinct from 'array'
     or coalesce(jsonb_array_length(v_zones), 0) = 0 then
    return 'zones must be a non-empty array';
  end if;
  for v_zone in select * from jsonb_array_elements(v_zones) loop
    if jsonb_typeof(v_zone) is distinct from 'object' then
      return 'each zone must be a JSON object';
    end if;
    if v_zone->>'zone' not in ('nw', 'ne', 'sw', 'se', 'anywhere') then
      return format('unknown zone %s', coalesce(v_zone->>'zone', '(none)'));
    end if;
    v_mc := v_zone->'min_cells';
    if jsonb_typeof(v_mc) is distinct from 'object' then
      return format('zone %s: min_cells must be a non-empty object', v_zone->>'zone');
    end if;
    if not exists (select 1 from jsonb_object_keys(v_mc)) then
      return format('zone %s: min_cells must be a non-empty object', v_zone->>'zone');
    end if;
    for v_key, v_val in select * from jsonb_each_text(v_mc) loop
      if v_key !~ '^[0-9A-Fa-f]{6}$' then
        return format('zone %s: min_cells key %s is not a 6-hex color',
                      v_zone->>'zone', v_key);
      end if;
      if v_val !~ '^[0-9]+$'::text or v_val::integer <= 0 then
        return format('zone %s: min_cells for %s must be a positive integer',
                      v_zone->>'zone', v_key);
      end if;
    end loop;
  end loop;

  v_reward := p_params->'reward';
  if jsonb_typeof(v_reward) is distinct from 'object' then
    return 'reward must be a JSON object';
  end if;
  if (v_reward ? 'ink' and (jsonb_typeof(v_reward->'ink') is distinct from 'number'
        or (v_reward->>'ink') !~ '^[0-9]+$'))
     or (v_reward ? 'tokens' and (jsonb_typeof(v_reward->'tokens') is distinct from 'number'
        or (v_reward->>'tokens') !~ '^[0-9]+$')) then
    return 'reward ink/tokens must be non-negative integers';
  end if;
  if coalesce((v_reward->>'ink')::integer, 0)
     + coalesce((v_reward->>'tokens')::integer, 0) = 0 then
    return 'reward must pay something (ink + tokens > 0)';
  end if;

  v_payout := coalesce(p_params->>'payout', 'contributors');
  if v_payout not in ('owner', 'contributors') then
    return format('unsupported payout %s', v_payout);
  end if;

  return null;
end;
$$;

-- ---------------------------------------------------------------------------
-- admin_schedule_commission(...) — the dashboard's commission scheduler.
-- Same contract as 009's schedule_boss_event: identity binding first (knowing
-- an admin uuid grants nothing), in-SQL is_admin check, structural validation,
-- encounter INSERT + admin_audit_log row in ONE transaction.
-- Differences from the boss RPC (documented, deliberate):
--   * announcement is OPTIONAL (commissions announce via their feed block,
--     not a telegraph; 008's authored seed carried one but nothing requires it)
--   * starts_at may be in the (very recent) past — the sweep activates due
--     rows on its next tick, so "start now" is expressible; the window must
--     still still end in the future-relative ordering (ends_at > starts_at).
--     Boss events stay strictly future (009 rule untouched).
--   * MVP: exactly ONE target district — commission_progress (008) rejects
--     multi-district specs at runtime; fail at the door instead.
-- ---------------------------------------------------------------------------
create or replace function public.admin_schedule_commission(
  p_admin_id            uuid,
  p_target_district_ids uuid[],
  p_starts_at           timestamptz,
  p_ends_at             timestamptz,
  p_params              jsonb,
  p_announcement        text default null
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
  -- Identity binding first (003/009 rationale).
  if auth.uid() is not null and p_admin_id is distinct from auth.uid() then
    return jsonb_build_object('success', false,
      'error', 'forbidden', 'message', 'may only act as your own profile');
  end if;

  -- In-SQL admin check (no client can set is_admin — 002/003).
  if not exists (
    select 1 from public.profiles where id = p_admin_id and is_admin
  ) then
    return jsonb_build_object('success', false,
      'error', 'permission_denied', 'message', 'caller is not an admin');
  end if;

  if p_starts_at is null or p_ends_at is null or p_ends_at <= p_starts_at then
    return jsonb_build_object('success', false,
      'error', 'invalid_window', 'message', 'ends_at must be after starts_at');
  end if;
  if p_ends_at <= now() then
    return jsonb_build_object('success', false,
      'error', 'invalid_window',
      'message', 'the window has already ended — ends_at must be in the future');
  end if;
  if p_starts_at < now() - interval '1 day' then
    return jsonb_build_object('success', false,
      'error', 'invalid_window',
      'message', 'starts_at is more than a day in the past');
  end if;

  -- MVP: commissions target exactly one district, and it must exist.
  if coalesce(array_length(p_target_district_ids, 1), 0) <> 1 then
    return jsonb_build_object('success', false,
      'error', 'no_targets',
      'message', 'a commission targets exactly one district (MVP rule)');
  end if;
  select count(distinct id) into v_n_dist
    from public.districts
   where id = any (p_target_district_ids);
  if v_n_dist <> 1 then
    return jsonb_build_object('success', false,
      'error', 'unknown_district',
      'message', 'the target district does not exist');
  end if;

  v_err := public.validate_commission_params(p_params);
  if v_err is not null then
    return jsonb_build_object('success', false,
      'error', 'invalid_params', 'message', v_err);
  end if;

  insert into public.encounters
    (type, target_district_ids, starts_at, ends_at, params, announcement,
     state, created_by_admin_id)
  values
    ('commission', p_target_district_ids, p_starts_at, p_ends_at, p_params,
     nullif(btrim(coalesce(p_announcement, '')), ''), 'scheduled', p_admin_id)
  returning * into v_enc;

  insert into public.admin_audit_log
    (admin_id, action_type, target_type, target_id, description)
    values
    (p_admin_id, 'schedule_commission', 'encounter', v_enc.id::text,
     format('commission -> district %s, window %s..%s, reward ink %s tokens %s',
            p_target_district_ids[1], p_starts_at, p_ends_at,
            coalesce(p_params->'reward'->>'ink', '0'),
            coalesce(p_params->'reward'->>'tokens', '0')));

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
-- Grants (003/009 pattern — revoke explicitly per role; Supabase default
-- privileges would otherwise hand EXECUTE to anon/authenticated at creation):
--   * validate_commission_params: engine-internal, server-side only
--     (validate_boss_params precedent — revoked from everyone).
--   * admin_schedule_commission: authenticated only (in-SQL identity +
--     admin check; service_role keeps EXECUTE for on-demand ops, 009
--     precedent). The dashboard's API routes call it with the service key.
-- ---------------------------------------------------------------------------
revoke all on function public.validate_commission_params(jsonb)
  from public, anon, authenticated, service_role;

revoke all on function public.admin_schedule_commission(uuid, uuid[], timestamptz, timestamptz, jsonb, text)
  from public, anon;
grant execute on function public.admin_schedule_commission(uuid, uuid[], timestamptz, timestamptz, jsonb, text)
  to authenticated, service_role;