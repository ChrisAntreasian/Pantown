-- ============================================================================
-- Ticket 008 — Encounter engine v1: lifecycle scheduler + commission primitive.
-- Sources: docs/design/encounters.md §1 (extensibility: type + params +
-- schedule + target; state scheduled -> active -> resolved; server-side
-- resolution; idempotent + replayable), §3 (engineering note), concept
-- principle 7 (events are data), principle 13 (knobs are parameters).
--
-- GROUND RULES HONORED HERE:
--   * Encounters are DATA. The engine dispatches on encounters.type to a
--     handler; adding a new INSTANCE of an existing type (a second
--     commission) is a pure INSERT — demonstrated in verification/008.sql.
--   * Server-authoritative detection: commission progress is recomputed from
--     pixels server-side on every check; the client contributes nothing but
--     the encounter id. No client-trusted completion anywhere.
--   * Rewards pay through the ledger (new fee_kind 'commission_reward' —
--     deliberately NOT 'grant', which 003's onboarding idempotency check
--     keys on; a commission payout would otherwise make a player look
--     "already onboarded" and block their starter grant). Wallets + ledger
--     move in the same transaction (003/005/006 pattern). Integer amounts
--     only; reward values live in the encounter's params JSONB (authored
--     content is data, per the 006 objectives precedent).
--   * Idempotent resolution: encounters.resolved_at is the once-only payout
--     guard, set in the same transaction as the payment, under a FOR UPDATE
--     row lock. Re-running the resolver can never double-grant.
--
-- PATTERN SPEC v1 (the declarative commission format — ticket task 3):
--   encounters.params for type 'commission' is a JSONB object:
--
--     {
--       "kind":   "composition",          -- the only spec kind in MVP
--       "zones":  [                        -- non-empty array of zone specs
--         { "zone": "nw" | "ne" | "sw" | "se" | "anywhere",
--           "min_cells": { "<6-hex-color>": <positive integer>, ... } }
--       ],
--       "reward": { "ink": <int >= 0>, "tokens": <int >= 0> },
--       "payout": "contributors" | "owner"   -- default "contributors"
--     }
--
--   Semantics: the district grid (districts.size, square) splits into four
--   quadrants — nw/ne/sw/se — with the boundary at floor(size/2) (cell (x,y)
--   is in the left half iff x*2 < size, top half iff y*2 < size). A zone with
--   "anywhere" counts across the whole district. The commission matches when
--   EVERY listed color in EVERY zone has at least min_cells pixels of that
--   color anywhere in the district's pixels table (any owner — the pattern is
--   cooperative; E5 is a cooperative/puzzle category). Verifiable, bounded,
--   no free-form shapes: one aggregate query per check.
--
--   payout: "contributors" splits the reward EQUALLY among the distinct
--   players who placed at least one pixel of any commission color in the
--   target district (integer floor; the remainder units go one-each to the
--   lowest profile ids — deterministic); zero-share players get no ledger
--   row (amount > 0 CHECK). "owner" pays the district owner in full; if the
--   district has no owner at detection time the encounter stays ACTIVE
--   (no one is paid, nothing is resolved) until an owner exists or the
--   window ends.
--
-- DESIGN NOTES (documented decisions):
--   * 002's state CHECK has no 'expired'; unresolved windows ending need a
--     name. 'expired' is ADDED to the text CHECK (drop/re-add — never an
--     enum, 002 lesson). Ticket wording "scheduled -> active -> resolved"
--     maps to 002's existing 'completed' (kept — schema is locked); the
--     negative terminal is 'expired' (window ended, pattern unmatched).
--   * encounters gains resolved_at (idempotency guard) + result (JSONB
--     resolution record: what paid, whom, or why it expired). Adding columns
--     only — no money-type ALTERs.
--   * Scheduling: pg_cron job `faucet-encounters-sweep` (every minute) runs
--     advance_encounters(): activate due 'scheduled' rows, run commission
--     detection on every 'active' commission (last chance at the deadline),
--     then expire active rows whose window passed. Same idempotent-body +
--     advisory-lock shape as sweep_claims (007).
--   * Detection branches on encounters.type INSIDE THE ENGINE (the handler
--     dispatch encounters.md §3 describes). The app/UI never switches on
--     encounter names; get_active_encounters computes progress generically
--     from params (presence of a valid commission spec).
--   * One authored commission ships (task 4): "Founders' Fountain" on MVP
--     Plaza, contributors payout. The 006 home-base objectives stay as they
--     are (006's migration says authored objectives MAY migrate to
--     commissions later; this ticket coordinates by NOT forking detection —
--     check_objectives and commission_progress are independent and the
--     payout ledger shapes stay distinct per fee_kind).
-- ============================================================================

-- ---------------------------------------------------------------------------
-- encounters: 'expired' terminal state + resolution bookkeeping.
-- ---------------------------------------------------------------------------
alter table public.encounters drop constraint encounters_state_check;
alter table public.encounters
  add constraint encounters_state_check check (state in (
    'scheduled', 'active', 'completed', 'cancelled', 'failed', 'expired'));

alter table public.encounters
  add column resolved_at timestamptz,   -- once-only payout guard
  add column result      jsonb;         -- resolution record (paid/expired/...)

-- ---------------------------------------------------------------------------
-- ledger: new fee kind for commission payouts. NOT 'grant' (see header).
-- Drop/re-add of the TEXT CHECK — never an enum (002/006 lesson).
-- ---------------------------------------------------------------------------
alter table public.ledger drop constraint ledger_fee_kind_check;
alter table public.ledger
  add constraint ledger_fee_kind_check check (fee_kind in (
    'buy', 'place_tax', 'reclaim_tax', 'rent', 'grant',
    'auction_bid', 'auction_payout', 'refund',
    'boss_transform', 'admin_adjust', 'objective_reward', 'commission_reward'));

-- ---------------------------------------------------------------------------
-- commission_progress(p_encounter_id) — the detection core (ticket task 2/3).
-- Validates the params spec, aggregates pixels per quadrant x color in ONE
-- query, and reports per-zone/per-color have-vs-need + the overall match.
-- Pure read: SECURITY DEFINER (public world data — pixels/districts are
-- public-read by 002), stable, no side effects.
-- ---------------------------------------------------------------------------
create or replace function public.commission_progress(p_encounter_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_enc         public.encounters;
  v_district_id uuid;
  v_size        integer;
  v_zones       jsonb;
  v_zone        jsonb;
  v_min_cells   jsonb;
  v_color       text;
  v_need        integer;
  v_have        integer;
  v_counts      jsonb;
  v_reward      jsonb;
  v_payout      text;
  v_matched     boolean := true;
  v_zones_out   jsonb := '[]'::jsonb;
  v_colors_out  jsonb;
  v_owner       uuid;
begin
  select * into v_enc from public.encounters where id = p_encounter_id;
  if not found then
    return jsonb_build_object('valid', false, 'error', 'encounter_not_found',
      'message', 'no such encounter');
  end if;

  -- MVP: exactly one target district (multi-district is reserved, 008 scope).
  if coalesce(array_length(v_enc.target_district_ids, 1), 0) <> 1 then
    return jsonb_build_object('valid', false, 'error', 'invalid_params',
      'message', 'a commission targets exactly one district');
  end if;
  v_district_id := v_enc.target_district_ids[1];

  select size, owner_profile_id into v_size, v_owner
    from public.districts where id = v_district_id;
  if v_size is null then
    return jsonb_build_object('valid', false, 'error', 'district_not_found',
      'message', 'the target district no longer exists');
  end if;

  -- Spec validation (fail loud on bad authored data — never guess).
  if v_enc.params->>'kind' is distinct from 'composition' then
    return jsonb_build_object('valid', false, 'error', 'invalid_params',
      'message', format('unsupported commission spec kind %s',
                        coalesce(v_enc.params->>'kind', '(none)')));
  end if;
  v_zones := v_enc.params->'zones';
  if jsonb_typeof(v_zones) <> 'array' or coalesce(jsonb_array_length(v_zones), 0) = 0 then
    return jsonb_build_object('valid', false, 'error', 'invalid_params',
      'message', 'zones must be a non-empty array');
  end if;
  v_payout := coalesce(v_enc.params->>'payout', 'contributors');
  if v_payout not in ('owner', 'contributors') then
    return jsonb_build_object('valid', false, 'error', 'invalid_params',
      'message', format('unsupported payout %s', v_payout));
  end if;
  v_reward := v_enc.params->'reward';
  if jsonb_typeof(v_reward) <> 'object'
     or coalesce((v_reward->>'ink')::integer, -1) < 0
     or coalesce((v_reward->>'tokens')::integer, -1) < 0
     or coalesce((v_reward->>'ink')::integer, 0)
        + coalesce((v_reward->>'tokens')::integer, 0) = 0 then
    return jsonb_build_object('valid', false, 'error', 'invalid_params',
      'message', 'reward must name positive integer ink and/or tokens');
  end if;

  -- One aggregate: counts keyed "<quadrant>|<color>" AND "anywhere|<color>"
  -- (the whole-district key matches the zone name the lookup uses).
  select coalesce(jsonb_object_agg(k, c), '{}'::jsonb) into v_counts
    from (
      select case
               when p.x * 2 < v_size and p.y * 2 < v_size then 'nw'
               when p.x * 2 >= v_size and p.y * 2 < v_size then 'ne'
               when p.x * 2 < v_size then 'sw'
               else 'se'
             end || '|' || lower(p.color_hex) as k,
             count(*)::integer as c
        from public.pixels p
       where p.district_id = v_district_id
       group by 1
      union all
      select 'anywhere|' || lower(p.color_hex), count(*)::integer
        from public.pixels p
       where p.district_id = v_district_id
       group by 1
    ) t;

  for v_zone in select * from jsonb_array_elements(v_zones) loop
    if (v_zone->>'zone') not in ('nw', 'ne', 'sw', 'se', 'anywhere')
       or jsonb_typeof(v_zone->'min_cells') <> 'object' then
      return jsonb_build_object('valid', false, 'error', 'invalid_params',
        'message', format('bad zone spec %s', v_zone::text));
    end if;

    v_colors_out := '[]'::jsonb;
    for v_color, v_need in
      select jk.key, (jk.value #>> '{}')::integer
        from jsonb_each(v_zone->'min_cells') as jk
    loop
      if v_color !~ '^[0-9A-Fa-f]{6}$' or v_need is null or v_need <= 0 then
        return jsonb_build_object('valid', false, 'error', 'invalid_params',
          'message', format('min_cells entries need hex colors and positive '
                            || 'integer counts (got %s)', v_color));
      end if;

      v_have := coalesce(
        (v_counts ->> ((v_zone->>'zone') || '|' || lower(v_color)))::integer, 0);

      if v_have < v_need then
        v_matched := false;
      end if;

      v_colors_out := v_colors_out || jsonb_build_object(
        'color', lower(v_color), 'have', v_have, 'need', v_need,
        'satisfied', v_have >= v_need);
    end loop;

    v_zones_out := v_zones_out || jsonb_build_object(
      'zone', v_zone->>'zone', 'colors', v_colors_out);
  end loop;

  return jsonb_build_object(
    'valid', true,
    'matched', v_matched,
    'encounter_id', p_encounter_id,
    'district_id', v_district_id,
    'district_owner_profile_id', v_owner,
    'payout', v_payout,
    'reward', v_reward,
    'zone_count', jsonb_array_length(v_zones),
    'zones', v_zones_out);
end;
$$;

-- ---------------------------------------------------------------------------
-- resolve_commission(p_encounter_id) — the commission handler's payout step
-- (ticket task 2). Activates a due encounter, runs detection, and on match
-- pays the reward and marks the encounter completed. Idempotent:
-- resolved_at is claimed under a FOR UPDATE lock and set in the SAME
-- transaction as the payment — a second run is a no-op. Server-side only
-- (advance_encounters / check_encounter call it; clients never do directly).
-- ---------------------------------------------------------------------------
create or replace function public.resolve_commission(p_encounter_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_enc         public.encounters;
  v_progress    jsonb;
  v_district_id uuid;
  v_owner       uuid;
  v_payout      text;
  v_reward      jsonb;
  v_ink         integer;
  v_tokens      integer;
  v_contributors uuid[];
  v_n           integer;
  v_share_ink   integer;
  v_share_tokens integer;
  v_rem_ink     integer;
  v_rem_tokens  integer;
  v_amt_ink     integer;
  v_amt_tokens  integer;
  v_i           integer;
  v_pid         uuid;
  v_paid        jsonb := '[]'::jsonb;
  v_colors      text[];
begin
  select * into v_enc
    from public.encounters
   where id = p_encounter_id
     for update;

  if not found then
    return jsonb_build_object('success', false,
      'error', 'encounter_not_found', 'message', 'no such encounter');
  end if;

  -- Idempotency: resolved once, ever.
  if v_enc.resolved_at is not null then
    return jsonb_build_object('success', true, 'already_resolved', true,
      'encounter_id', p_encounter_id, 'state', v_enc.state,
      'resolved_at', v_enc.resolved_at, 'result', v_enc.result);
  end if;

  -- Activate a due encounter in passing (the sweep does this too; being
  -- called early on a scheduled row simply starts it).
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

  v_progress := public.commission_progress(p_encounter_id);
  if not (v_progress->>'valid')::boolean then
    return jsonb_build_object('success', false,
      'error', v_progress->>'error', 'message', v_progress->>'message');
  end if;

  if not (v_progress->>'matched')::boolean then
    return jsonb_build_object('success', true, 'already_resolved', false,
      'matched', false, 'encounter_id', p_encounter_id,
      'state', 'active', 'progress', v_progress);
  end if;

  v_district_id := (v_progress->>'district_id')::uuid;
  v_owner       := (v_progress->>'district_owner_profile_id')::uuid;
  v_payout      := v_progress->>'payout';
  v_reward      := v_progress->'reward';
  v_ink         := coalesce((v_reward->>'ink')::integer, 0);
  v_tokens      := coalesce((v_reward->>'tokens')::integer, 0);

  if v_payout = 'owner' and v_owner is null then
    -- Authored payout targets the owner; nobody to pay yet. Stay active —
    -- the next sweep re-checks (or the window expires it). DESIGN NOTES.
    return jsonb_build_object('success', true, 'already_resolved', false,
      'matched', true, 'outcome', 'awaiting_owner',
      'encounter_id', p_encounter_id, 'district_id', v_district_id);
  end if;

  -- Claim the guard NOW (same transaction as the payment below; the row lock
  -- above serializes concurrent resolvers).
  update public.encounters
     set resolved_at = now()
   where id = p_encounter_id;

  if v_payout = 'owner' then
    v_contributors := array[v_owner];
  else
    -- Contributors: distinct owners of any pixel in a commission color.
    select array_agg(distinct lower(color_key)) into v_colors
      from jsonb_array_elements(v_enc.params->'zones') as z,
           jsonb_object_keys(z->'min_cells') as color_key;

    select array_agg(distinct p.owner_profile_id order by p.owner_profile_id)
      into v_contributors
      from public.pixels p
     where p.district_id = v_district_id
       and lower(p.color_hex) = any (v_colors);
  end if;

  v_n := coalesce(array_length(v_contributors, 1), 0);
  if v_n = 0 then
    -- Unreachable when matched (a match implies pixels exist), but never
    -- pay into the void: record and move on.
    update public.encounters
       set state = 'completed',
           result = jsonb_build_object('outcome', 'matched_no_contributors',
             'matched', true, 'resolved_at', now())
     where id = p_encounter_id;
    return jsonb_build_object('success', true, 'already_resolved', false,
      'matched', true, 'outcome', 'matched_no_contributors',
      'encounter_id', p_encounter_id);
  end if;

  -- Integer split: floor per contributor, remainder one-each to the lowest
  -- profile ids (deterministic order above). No fractions anywhere.
  v_share_ink    := v_ink / v_n;
  v_rem_ink      := v_ink - v_share_ink * v_n;
  v_share_tokens := v_tokens / v_n;
  v_rem_tokens   := v_tokens - v_share_tokens * v_n;

  for v_i in 1..v_n loop
    v_pid := v_contributors[v_i];
    v_amt_ink    := v_share_ink    + (case when v_i <= v_rem_ink    then 1 else 0 end);
    v_amt_tokens := v_share_tokens + (case when v_i <= v_rem_tokens then 1 else 0 end);

    if v_amt_ink > 0 or v_amt_tokens > 0 then
      insert into public.wallets (profile_id)
      values (v_pid) on conflict (profile_id) do nothing;

      if v_amt_ink > 0 then
        update public.wallets set ink = ink + v_amt_ink where profile_id = v_pid;
        insert into public.ledger
          (profile_id, currency, amount, direction, fee_kind,
           ref_district_id, ref_encounter_id, note)
        values
          (v_pid, 'ink', v_amt_ink, 'credit', 'commission_reward',
           v_district_id, p_encounter_id,
           format('commission payout (%s share, %s contributors)',
                  v_amt_ink, v_n));
      end if;

      if v_amt_tokens > 0 then
        update public.wallets set tokens = tokens + v_amt_tokens
         where profile_id = v_pid;
        insert into public.ledger
          (profile_id, currency, amount, direction, fee_kind,
           ref_district_id, ref_encounter_id, note)
        values
          (v_pid, 'token', v_amt_tokens, 'credit', 'commission_reward',
           v_district_id, p_encounter_id,
           format('commission payout (%s share, %s contributors)',
                  v_amt_tokens, v_n));
      end if;

      v_paid := v_paid || jsonb_build_object(
        'profile_id', v_pid,
        'display_name', (select display_name from public.profiles where id = v_pid),
        'ink', v_amt_ink, 'tokens', v_amt_tokens);
    end if;
  end loop;

  update public.encounters
     set state = 'completed',
         result = jsonb_build_object(
           'outcome', 'commission_paid', 'matched', true,
           'payout', v_payout, 'contributors', v_n,
           'reward', v_reward, 'paid', v_paid,
           'resolved_at', now())
   where id = p_encounter_id;

  return jsonb_build_object('success', true, 'already_resolved', false,
    'matched', true, 'outcome', 'commission_paid',
    'encounter_id', p_encounter_id, 'payout', v_payout,
    'contributors', v_n, 'paid', v_paid);
end;
$$;

-- ---------------------------------------------------------------------------
-- check_encounter(p_encounter_id) — client-facing trigger (ticket task 5
-- backend): activate-if-due, then attempt resolution. Returns the payout
-- record on a match, or live progress when the pattern is not (yet) matched.
-- Server-authoritative: the only input is the encounter id.
-- ---------------------------------------------------------------------------
create or replace function public.check_encounter(p_encounter_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_result jsonb;
begin
  v_result := public.resolve_commission(p_encounter_id);
  if (v_result->>'success')::boolean and not coalesce((v_result->>'matched')::boolean, false)
     and v_result ? 'progress' then
    -- Not matched: hand back the progress detail for the UI.
    return v_result || jsonb_build_object('progress', v_result->'progress');
  end if;
  return v_result;
end;
$$;

-- ---------------------------------------------------------------------------
-- advance_encounters() — the scheduler sweep body (ticket task 1).
-- pg_cron, every minute. Three idempotent steps:
--   1. activate: scheduled -> active once starts_at has passed;
--   2. detect:   run commission resolution on every active commission
--                (gives the pattern a last chance at the deadline — the
--                sweep resolves before expiring);
--   3. expire:   active rows whose window passed and that did not resolve
--                become 'expired'.
-- Other encounter types only activate/expire here — their handlers arrive
-- with their own tickets (boss=009, auction=007 already exists as claims).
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
-- get_active_encounters() — UI read (ticket task 5 backend). Scheduled +
-- active encounters, plus anything resolved/expired in the last 7 days so
-- completion feedback survives a page refresh. Progress is computed
-- generically from params (no branch on encounter NAMES anywhere): the
-- commission block appears exactly when params carry a commission spec.
-- SECURITY DEFINER like get_claims_state (007): encounters/pixels/districts
-- are public-read anyway; this keeps the read a single call.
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

    -- Generic commission block: present iff the params validate as a spec.
    if v_enc.type = 'commission' then
      v_prog := public.commission_progress(v_enc.id);
      if (v_prog->>'valid')::boolean then
        v_item := v_item || jsonb_build_object('commission', v_prog);
      else
        v_item := v_item || jsonb_build_object(
          'commission', jsonb_build_object('valid', false,
            'error', v_prog->>'error', 'message', v_prog->>'message'));
      end if;
    end if;

    v_out := v_out || v_item;
  end loop;

  return jsonb_build_object('success', true, 'encounters', v_out);
end;
$$;

-- ---------------------------------------------------------------------------
-- Authored commission v1 (ticket task 4): "Founders' Fountain" on MVP Plaza —
-- a cooperative recipe the city paints together; the reward splits among
-- everyone who contributed a commission color. Amounts are authored content
-- (data rows), not bank rates — retuning means editing THIS row, no code.
-- ---------------------------------------------------------------------------
insert into public.encounters
  (type, target_district_ids, starts_at, ends_at, params, announcement)
select
  'commission',
  array[(select id from public.districts where name = 'MVP Plaza')],
  now(),
  now() + interval '30 days',
  jsonb_build_object(
    'kind', 'composition',
    'zones', jsonb_build_array(
      jsonb_build_object('zone', 'nw',
        'min_cells', jsonb_build_object('7ac74f', 10)),
      jsonb_build_object('zone', 'se',
        'min_cells', jsonb_build_object('2d7dd2', 10)),
      jsonb_build_object('zone', 'anywhere',
        'min_cells', jsonb_build_object('ffd23f', 6))),
    'reward', jsonb_build_object('ink', 300, 'tokens', 150),
    'payout', 'contributors'),
  'Founders'' Fountain — the plaza asks for a founding gift: 10 green cells '
  || 'in the north-west quarter, 10 blue cells in the south-east, and 6 yellow '
  || 'cells anywhere. Paint it and the bank splits the reward among the '
  || 'contributors.'
where exists (select 1 from public.districts where name = 'MVP Plaza');

-- ---------------------------------------------------------------------------
-- ADJACENT REGRESSION FIX (ticket 006 bug, found while verifying 008):
-- track_base_ink_drawn() is a BEFORE DELETE row trigger that ended with
-- `return null` — on PostgreSQL a NULL return from a row-level BEFORE
-- trigger SKIPS the row's operation, so since 006 NO pixel could ever be
-- deleted: reclaim kept the cell, refunded the ink, and still incremented
-- home_base_ink_drawn. This is the root cause of the 004 CHECK 8c failure
-- ("cell not cleared") recorded as pre-existing in the progress log.
-- Fix: return OLD (the return value is unused for DELETE; OLD simply does
-- not cancel the row). Tracking logic unchanged.
-- ---------------------------------------------------------------------------
create or replace function public.track_base_ink_drawn()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_threshold integer;
begin
  if old.district_id = (
    select home_district_id from public.profiles where id = old.owner_profile_id
  ) then
    update public.profiles
       set home_base_ink_drawn = home_base_ink_drawn + old.ink_cost
     where id = old.owner_profile_id;

    select value_integer into v_threshold
      from public.bank_parameters
     where key = 'home_base_forfeit_ink_threshold' and value_type = 'integer';

    if v_threshold is not null then
      update public.profiles
         set home_base_benefits_forfeited = true
       where id = old.owner_profile_id
         and not home_base_benefits_forfeited
         and home_base_ink_drawn >= v_threshold;
    end if;
  end if;
  return old; -- NULL here would CANCEL the delete (006 bug); OLD is inert.
end;
$$;

-- ---------------------------------------------------------------------------
-- Schedule: the encounter sweep runs every minute (005/007 pattern —
-- cron.schedule, NOT extensions.cron; minute granularity is when "the
-- commission just resolved" should feel true; every step is idempotent).
-- ---------------------------------------------------------------------------
select cron.schedule(
  'faucet-encounters-sweep',
  '* * * * *',
  $$select public.advance_encounters()$$
);

-- ---------------------------------------------------------------------------
-- Grants (003/005/007 pattern — revoke explicitly per role):
--   * commission_progress / resolve_commission / advance_encounters:
--     server-side only (engine + pg_cron). service_role keeps EXECUTE on
--     resolve_commission/advance_encounters for on-demand ops; the progress
--     reader stays internal.
--   * check_encounter / get_active_encounters: anon + authenticated
--     (public world actions/reads, server-authoritative — 007 precedent).
-- ---------------------------------------------------------------------------
revoke all on function public.commission_progress(uuid)
  from public, anon, authenticated, service_role;
revoke all on function public.resolve_commission(uuid)
  from public, anon, authenticated;
revoke all on function public.advance_encounters()
  from public, anon, authenticated;

grant execute on function public.resolve_commission(uuid) to service_role;
grant execute on function public.advance_encounters() to service_role;

revoke all on function public.check_encounter(uuid) from public;
grant execute on function public.check_encounter(uuid) to anon, authenticated;

revoke all on function public.get_active_encounters() from public;
grant execute on function public.get_active_encounters() to anon, authenticated;