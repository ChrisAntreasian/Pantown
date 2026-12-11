-- ============================================================================
-- Ticket 022 — MVP hardening: fix three database races found by the
-- initial-work code review (docs/reviews/2026-12-11-mvp-initial-work.md).
-- Migration history is append-only: existing migrations are NOT touched;
-- every fix here is a `create or replace` of the affected function.
--
--   1. check_objectives — the completion UPDATE had no `and completed_at is
--      null` in its WHERE, so two concurrent calls could BOTH pay wallet +
--      ledger ("completed_at is the payout guard" was only enforced by a
--      pre-filter, not by the guarded statement itself). Now the UPDATE is
--      the race-proof guard and the payout is rowcount-gated (GET
--      DIAGNOSTICS pattern from 008) — a lost race pays nothing.
--   2. expire_pending_claims — every due claim was marked 'resolved' even
--      when the districts UPDATE (`where owner_profile_id is null`) no-oped
--      (phantom winners when several pending claims expired together). Now
--      resolution is rowcount-gated: the claimant who actually took the
--      district is 'resolved'; later claimants whose window expired without
--      ownership are 'failed' — the schema-honest loss state (claims.state
--      check constraint already allows it; auction losers use it the same
--      way; claimants are never charged for claiming, so there is nothing to
--      refund).
--   3. claim_district — a raw unique_violation escaped on concurrent auction
--      inserts (auctions.claim_id is UNIQUE). Now caught around the block
--      with a clean jsonb error; the failed attempt rolls back to the block's
--      savepoint so no half-started auction or stray claim row survives.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- expire_pending_claims(p_district_id) — replace of 007's version.
-- Same contract (returns true when something changed), but ownership is
-- decided by the districts UPDATE's rowcount, not assumed.
-- ---------------------------------------------------------------------------
create or replace function public.expire_pending_claims(p_district_id uuid)
returns boolean
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_claim public.claims;
  v_changed boolean := false;
  v_rows    integer;
begin
  for v_claim in
    select c.*
      from public.claims c
     where c.district_id = p_district_id
       and c.state = 'pending'
       and c.window_end is not null
       and c.window_end <= now()
     order by c.created_at
     for update of c
  loop
    -- Ownership first: only one expiry in this pass can take the district
    -- (the UPDATE is guarded by `owner_profile_id is null`).
    update public.districts
       set owner_profile_id = v_claim.claimer_profile_id,
           claim_state      = 'resolved'
     where id = p_district_id
       and owner_profile_id is null;

    get diagnostics v_rows = row_count;

    -- Rowcount-gated resolution (022 hardening): the claimant whose UPDATE
    -- changed a row wins ('resolved'); everyone else whose window expired
    -- on an already-owned district loses ('failed' — the schema-honest loss
    -- state; claims are free, so no refund path applies). Claims are no
    -- longer marked resolved on a no-op district UPDATE.
    update public.claims
       set state = case when v_rows = 1 then 'resolved' else 'failed' end,
           updated_at = now()
     where id = v_claim.id
       and state = 'pending';

    v_changed := true;
  end loop;

  return v_changed;
end;
$$;

-- ---------------------------------------------------------------------------
-- check_objectives(p_user_id) — replace of 005's version.
-- Only change: the completion UPDATE is race-proof (completed_at guard IN the
-- WHERE) and the payout is rowcount-gated. Everything else is identical.
-- ---------------------------------------------------------------------------
create or replace function public.check_objectives(p_user_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_home      uuid;
  v_cells     integer;
  v_value     integer;
  v_max_color integer;
  rec         record;
  v_progress  integer;
  rewarded    jsonb := '[]'::jsonb;
  v_wallet    public.wallets;
  v_paid      integer;
begin
  -- Identity binding (003/004 pattern): a client may only check its own
  -- objectives. Superuser/service contexts (auth.uid() NULL) bypass.
  if auth.uid() is not null and p_user_id is distinct from auth.uid() then
    return jsonb_build_object('success', false,
      'error', 'forbidden', 'message', 'may only check your own objectives');
  end if;

  select home_district_id into v_home
    from public.profiles where id = p_user_id;
  if v_home is null then
    return jsonb_build_object('success', false,
      'error', 'no_home_base', 'message', 'this profile has no home base');
  end if;

  -- Base-scoped metrics, computed once per call.
  select count(*)::integer, coalesce(sum(ink_cost), 0)::integer
    into v_cells, v_value
    from public.pixels
   where district_id = v_home and owner_profile_id = p_user_id;

  select coalesce(max(c), 0)::integer into v_max_color
    from (select count(*) as c
            from public.pixels
           where district_id = v_home and owner_profile_id = p_user_id
           group by color_hex) per_color;

  for rec in
    select o.id, o.kind, o.target, o.reward_ink, o.reward_tokens, o.title
      from public.objectives o
      where o.enabled
        and not exists (
          select 1 from public.player_objectives po
           where po.objective_id = o.id and po.profile_id = p_user_id
             and po.completed_at is not null)
    loop
      v_progress := case rec.kind
        when 'paint_cells_in_base' then v_cells
        when 'single_color_cells_in_base' then v_max_color
        when 'deploy_value_in_base' then v_value
        else 0
      end;

      insert into public.player_objectives (profile_id, objective_id, progress)
      values (p_user_id, rec.id, v_progress)
      on conflict (profile_id, objective_id)
        do update set progress = excluded.progress;

      if v_progress < rec.target then
        continue;
      end if;

      -- Complete + pay atomically: completed_at is the payout guard. The
      -- `and completed_at is null` in the WHERE makes the guard race-proof
      -- (022 hardening): two concurrent check_objectives calls can no longer
      -- both pass it, so only one pays. Rowcount gates the payout (the 008
      -- GET DIAGNOSTICS pattern) — a caller that changed 0 rows lost the race
      -- and must not credit wallet or ledger again.
      update public.player_objectives
         set completed_at = now(), progress = v_progress
       where profile_id = p_user_id and objective_id = rec.id
         and completed_at is null;

      get diagnostics v_paid = row_count;
      if v_paid = 0 then
        -- Already completed + paid by a concurrent caller: skip the payout.
        continue;
      end if;

      insert into public.wallets (profile_id)
      values (p_user_id) on conflict (profile_id) do nothing;

      if rec.reward_ink > 0 then
        update public.wallets
           set ink = ink + rec.reward_ink
         where profile_id = p_user_id;
        insert into public.ledger
          (profile_id, currency, amount, direction, fee_kind, ref_district_id, note)
        values
          (p_user_id, 'ink', rec.reward_ink, 'credit', 'objective_reward', v_home,
           format('objective reward: %s', rec.title));
      end if;

      if rec.reward_tokens > 0 then
        update public.wallets
           set tokens = tokens + rec.reward_tokens
         where profile_id = p_user_id;
        insert into public.ledger
          (profile_id, currency, amount, direction, fee_kind, ref_district_id, note)
        values
          (p_user_id, 'token', rec.reward_tokens, 'credit', 'objective_reward', v_home,
           format('objective reward: %s', rec.title));
      end if;

      select * into v_wallet from public.wallets where profile_id = p_user_id;

      rewarded := rewarded || jsonb_build_object(
        'objective_id', rec.id, 'title', rec.title,
        'reward_ink', rec.reward_ink, 'reward_tokens', rec.reward_tokens,
        'ink_balance', v_wallet.ink, 'tokens_balance', v_wallet.tokens);
    end loop;

  return jsonb_build_object('success', true,
    'profile_id', p_user_id,
    'home_district_id', v_home,
    'cells_in_base', v_cells,
    'value_in_base', v_value,
    'max_color_cells_in_base', v_max_color,
    'rewarded', rewarded);
end;
$$;

-- ---------------------------------------------------------------------------
-- claim_district(p_user_id, p_district_id) — replace of 007's version.
-- Only change: the auction-start block is wrapped in a savepointed BEGIN
-- that catches unique_violation and returns a clean jsonb error.
-- ---------------------------------------------------------------------------
create or replace function public.claim_district(
  p_user_id     uuid,
  p_district_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_district public.districts;
  v_pending  public.claims;
  v_hours    integer;
  v_reserve  integer;
  v_auction_hours integer;
  v_extend   integer;
  v_auction_id uuid;
  v_window_end timestamptz;
begin
  -- Identity binding (003 pattern): a client may only claim as itself.
  if auth.uid() is not null and p_user_id is distinct from auth.uid() then
    return jsonb_build_object('success', false,
      'error', 'forbidden', 'message', 'may only claim as your own profile');
  end if;

  if not exists (select 1 from public.profiles where id = p_user_id) then
    return jsonb_build_object('success', false,
      'error', 'profile_not_found', 'message', 'no such profile');
  end if;

  select * into v_district from public.districts where id = p_district_id;
  if not found then
    return jsonb_build_object('success', false,
      'error', 'district_not_found', 'message', 'no such district');
  end if;
  if v_district.zone_type = 'home_base' then
    return jsonb_build_object('success', false,
      'error', 'not_claimable', 'message', 'home bases are generated, not claimed');
  end if;
  if v_district.owner_profile_id is not null then
    return jsonb_build_object('success', false,
      'error', 'already_owned', 'message', 'this district already has an owner');
  end if;

  -- Lazy hygiene: settle anything that came due while nobody called, then
  -- re-read the district — expiry can flip its state out from under us.
  perform public.expire_pending_claims(p_district_id);
  if exists (
    select 1 from public.auctions a
      join public.claims c on c.id = a.claim_id
     where c.district_id = p_district_id
       and a.resolved_at is null
       and a.ends_at <= now()
  ) then
    -- resolve each due auction for this district (idempotent by design).
    for v_auction_id in
      select a.id
        from public.auctions a
        join public.claims c on c.id = a.claim_id
       where c.district_id = p_district_id
         and a.resolved_at is null
         and a.ends_at <= now()
    loop
      perform public.resolve_auction(v_auction_id);
    end loop;
  end if;

  select * into v_district from public.districts where id = p_district_id;
  if v_district.owner_profile_id is not null then
    return jsonb_build_object('success', false,
      'error', 'already_owned', 'message', 'this district already has an owner');
  end if;

  -- Route on the (settled) district state.
  if v_district.claim_state = 'auction' then
    return jsonb_build_object('success', false,
      'error', 'auction_in_progress',
      'message', 'this district is in a live auction — bid instead of claiming');
  end if;

  if v_district.claim_state = 'pending' then
    select * into v_pending
      from public.claims
     where district_id = p_district_id and state = 'pending'
     order by created_at
     limit 1
     for update;

    -- Race note (022 hardening): between the district re-read above and this
    -- locked fetch, a concurrent challenger can convert the pending claim(s)
    -- into an auction. The locked fetch then finds nothing (the row we would
    -- have locked is no longer 'pending'), and proceeding with a NULL
    -- claim_id would leak a raw not-null violation. Route the caller to the
    -- auction instead.
    if not found then
      return jsonb_build_object('success', false,
        'error', 'auction_in_progress',
        'message', 'this district just went to auction — try again to bid');
    end if;

    if v_pending.claimer_profile_id = p_user_id then
      return jsonb_build_object('success', false,
        'error', 'already_pending',
        'message', 'your claim is already pending on this district',
        'window_end', v_pending.window_end);
    end if;

    -- Competing claim -> auction (task 2). Every rate is a parameter row.
    v_reserve       := public.get_bank_parameter_integer('auction_reserve_tokens');
    v_auction_hours := public.get_bank_parameter_integer('auction_window_hours');
    v_extend        := public.get_bank_parameter_integer('auction_extend_minutes');
    if v_auction_hours <= 0 then
      return jsonb_build_object('success', false,
        'error', 'misconfigured', 'message', 'auction_window_hours must be positive');
    end if;

    -- The auction row attaches to the FIRST claim (auctions.claim_id is
    -- NOT NULL UNIQUE by 002's schema); both claims point at it. The
    -- challenger's own claim row is inserted first (as pending), then every
    -- pending claim on the district — both sides — flips to 'auction'.
    -- Race-proof auction start (022 hardening): auctions.claim_id is UNIQUE,
    -- so two concurrent challengers both inserting an auction for the same
    -- first claim raise unique_violation. Catch it, roll this attempt back to
    -- the block's savepoint (the challenger's own claim insert rides along),
    -- and return a clean jsonb error instead of a raw Postgres violation.
    begin
      insert into public.claims (district_id, claimer_profile_id, state)
      values (p_district_id, p_user_id, 'pending');

      insert into public.auctions (claim_id, reserve, ends_at, extend_minutes)
      values (v_pending.id, v_reserve, now() + make_interval(hours => v_auction_hours), v_extend)
      returning id into v_auction_id;

      update public.claims
         set state = 'auction', auction_id = v_auction_id, updated_at = now()
       where district_id = p_district_id and state = 'pending';

      update public.districts
         set claim_state = 'auction'
       where id = p_district_id;
    exception when unique_violation then
      return jsonb_build_object('success', false,
        'error', 'auction_in_progress',
        'message', 'an auction is already starting on this district — try again to bid');
    end;

    return jsonb_build_object('success', true,
      'outcome', 'auction_started',
      'district_id', p_district_id,
      'auction_id', v_auction_id,
      'reserve', v_reserve,
      'extend_minutes', v_extend,
      'ends_at', (select ends_at from public.auctions where id = v_auction_id),
      'claimants', (select jsonb_agg(jsonb_build_object(
                       'profile_id', c.claimer_profile_id,
                       'claim_id', c.id) order by c.created_at)
                      from public.claims c
                     where c.auction_id = v_auction_id));
  end if;

  -- 'unclaimed' or 'failed' -> fresh pending claim.
  v_hours := public.get_bank_parameter_integer('claim_window_hours');
  if v_hours <= 0 then
    return jsonb_build_object('success', false,
      'error', 'misconfigured', 'message', 'claim_window_hours must be positive');
  end if;

  v_window_end := now() + make_interval(hours => v_hours);

  insert into public.claims (district_id, claimer_profile_id, state, window_end)
  values (p_district_id, p_user_id, 'pending', v_window_end);

  update public.districts
     set claim_state = 'pending'
   where id = p_district_id;

  return jsonb_build_object('success', true,
    'outcome', 'pending',
    'district_id', p_district_id,
    'window_end', v_window_end,
    'window_hours', v_hours);
end;
$$;
