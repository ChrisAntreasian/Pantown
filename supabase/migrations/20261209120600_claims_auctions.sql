-- ============================================================================
-- Ticket 007 — Claims & auctions: real-estate conflict resolution.
-- Sources: docs/design/concept.md §4a (pending window -> competing claim ->
-- auction with bank reserve, token bids, anti-snipe extension, loser refunds,
-- bank-controlled sink), principle 13 (window/reserve/extension are
-- bank_parameters rows), mvp.md §5 (server-authoritative, integer math).
--
-- Ground rules honored here:
--   * Integer math only. Reserve, window lengths and the anti-snipe extension
--     are bank_parameters rows; no rate literal in any function body.
--   * Every money movement writes ledger rows in the same transaction; wallets
--     are mutated ONLY here (003 pattern). Bids are ESCROWED by debiting the
--     wallet at bid time — an escrowed bid is by construction not spendable
--     elsewhere while the auction is live.
--   * Identity binding (003/004 pattern): client-role calls must pass their
--     own p_user_id; superuser/service contexts (auth.uid() NULL) bypass.
--   * Idempotent resolution: auctions.resolved_at is the once-only guard —
--     resolve_auction() run twice credits/refunds exactly once.
--
-- FLOW (concept §4a):
--   claim_district on an unclaimed district -> claims row 'pending' with
--   window_end = now() + claim_window_hours; district.claim_state 'pending'.
--   A SECOND claim during the window -> auction: one auctions row per
--   contested district (attached to the first claim; all pending claims on
--   the district switch to 'auction' and point at it), reserve from
--   auction_reserve_tokens, ends_at = now() + auction_window_hours.
--   place_bid: validates >= reserve and > current high bid, escrows the bid,
--   refunds the outbid high bid immediately, and applies the anti-snipe rule
--   ends_at := greatest(ends_at, now() + auction_extend_minutes) — a bid that
--   lands near the deadline pushes it out; a bid with time left never
--   shortens it.
--   resolve_auction (pg_cron sweep, service_role on demand, or lazily when a
--   new claim arrives on the district): winner takes the district (their
--   escrowed bid BURNS to the bank sink — a bank-side ledger row records the
--   burn; nothing is credited to the treasury, the sink is a sink), losing
--   claims go 'failed' (their escrows were already refunded on outbid).
--   An UNCONTESTED pending claim that expires wins the district outright —
--   the window exists to attract competition, not to charge a toll (DESIGN
--   NOTE below).
--
-- DESIGN NOTES (documented decisions):
--   * Auction length had no seeded parameter; the ticket requires window +
--     reserve + extension as parameters, and an auction needs a length. Added
--     `auction_window_hours` (PLACEHOLDER 24) as a new knob — data, not code.
--   * Bidders are any authenticated players, not just the competing
--     claimants: the concept frames the auction as attracting bids to resolve
--     the conflict; restricting to claimants would add a gate with no economy
--     behind it. Claimants are not charged for claiming or losing.
--   * No-bid auctions FAIL: the reserve is the minimum bid, not a standing
--     buy price. All claims go 'failed' and the district returns to the
--     claimable pool (claim_state 'failed', which claim_district accepts).
--   * Outbid refunds are immediate (ledger 'refund' rows) rather than held to
--     resolution: at resolve time the only live escrow is the winning bid, so
--     "losers' escrows refund" reduces to outbid refunds + the resolved_at
--     idempotency guard. Simpler, and refund-on-outbid keeps loser wallets
--     liquid for the next auction.
--   * Pending-window expiry is handled three ways so nothing can strand:
--     lazily inside claim_district (re-claim/re-audit), inside resolve via
--     sweep, and by the pg_cron job `faucet-claims-sweep` (every minute).
--   * Home-base districts are never claimable (generated, owned, zone_type
--     'home_base') — rejected explicitly, not just via the owned check.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- auctions: live-bid state + resolution guard. (current_high_bid/bidder/bid_count
-- keep place_bid's anti-snipe + outbid logic off the ledger; resolved_at is
-- the idempotency key. Adding columns — no money-type ALTERs.)
-- ---------------------------------------------------------------------------
alter table public.auctions
  add column current_high_bid  integer not null default 0 check (current_high_bid >= 0),
  add column current_high_bidder uuid references public.profiles (id),
  add column bid_count         integer not null default 0 check (bid_count >= 0),
  add column resolved_at       timestamptz;

-- ---------------------------------------------------------------------------
-- New banker knob: auction length (see DESIGN NOTES). Data, not code.
-- ---------------------------------------------------------------------------
insert into public.bank_parameters (key, description, value_type, value_integer) values
  ('auction_window_hours',
   'PLACEHOLDER: hours an auction stays open from creation; each bid extends ends_at by auction_extend_minutes (anti-snipe).',
   'integer', 24);

-- ---------------------------------------------------------------------------
-- expire_pending_claims(p_district_id) — server-internal helper.
-- Expires pending claims whose window has passed WITHOUT an auction (a
-- competing claim would have converted them on the spot): the claimant wins
-- the district outright (concept §4a — the window attracts competition, there
-- is no toll). Returns true when something changed.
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
    update public.claims
       set state = 'resolved', updated_at = now()
     where id = v_claim.id;

    update public.districts
       set owner_profile_id = v_claim.claimer_profile_id,
           claim_state      = 'resolved'
     where id = p_district_id
       and owner_profile_id is null;

    v_changed := true;
  end loop;

  return v_changed;
end;
$$;

-- ---------------------------------------------------------------------------
-- resolve_auction(p_auction_id) — ticket task 4. Scheduled (pg_cron sweep),
-- on demand (service_role), and lazily (claim_district / sweep_claims).
-- Idempotent via auctions.resolved_at. Requires the deadline to have passed;
-- early calls are refused (never resolve a live auction).
-- ---------------------------------------------------------------------------
create or replace function public.resolve_auction(p_auction_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_auction public.auctions;
  v_claim   public.claims;
  v_district_id uuid;
begin
  select * into v_auction
    from public.auctions
   where id = p_auction_id
     for update;

  if not found then
    return jsonb_build_object('success', false,
      'error', 'auction_not_found', 'message', 'no such auction');
  end if;

  -- Idempotency: resolved once, ever — the second run changes nothing.
  if v_auction.resolved_at is not null then
    return jsonb_build_object('success', true, 'already_resolved', true,
      'auction_id', p_auction_id, 'resolved_at', v_auction.resolved_at,
      'winner_profile_id', v_auction.winner_profile_id);
  end if;

  if v_auction.ends_at > now() then
    return jsonb_build_object('success', false,
      'error', 'auction_not_ended',
      'message', 'the auction is still live — bid or wait for ends_at');
  end if;

  select district_id into v_district_id
    from public.claims where id = v_auction.claim_id;

  -- Claim the resolution right now (set the guard in the same transaction;
  -- the row lock above serializes concurrent resolvers).
  update public.auctions
     set resolved_at = now(),
         winner_profile_id = v_auction.current_high_bidder
   where id = p_auction_id;

  if v_auction.current_high_bidder is null then
    -- No bids: the auction fails (DESIGN NOTES — reserve is a floor, not a
    -- standing price). District returns to the claimable pool.
    update public.claims
       set state = 'failed', updated_at = now()
     where auction_id = p_auction_id and state = 'auction';

    update public.districts
       set claim_state = 'failed'
     where id = v_district_id;

    return jsonb_build_object('success', true, 'already_resolved', false,
      'auction_id', p_auction_id, 'outcome', 'no_bids_failed',
      'district_id', v_district_id);
  end if;

  -- Winner pays: the bid was escrowed (wallet-debited) at bid time, so the
  -- payment is the burn — tokens leave circulation; nothing enters the
  -- treasury. Bank-side ledger row records the sink (profile_id NULL =
  -- bank-side movement, 002 convention; fee_kind 'auction_payout').
  insert into public.ledger
    (profile_id, currency, amount, direction, fee_kind, ref_district_id, note)
  values
    (null, 'token', v_auction.current_high_bid, 'debit', 'auction_payout', v_district_id,
     format('auction proceeds burned to bank sink: %s tokens (winner %s)',
            v_auction.current_high_bid, v_auction.current_high_bidder));

  update public.claims
     set state = case when claimer_profile_id = v_auction.current_high_bidder
                      then 'resolved' else 'failed' end,
         updated_at = now()
   where auction_id = p_auction_id and state = 'auction';

  update public.districts
     set owner_profile_id = v_auction.current_high_bidder,
         claim_state      = 'resolved'
   where id = v_district_id;

  return jsonb_build_object('success', true, 'already_resolved', false,
    'auction_id', p_auction_id, 'outcome', 'winner',
    'district_id', v_district_id,
    'winner_profile_id', v_auction.current_high_bidder,
    'paid_tokens', v_auction.current_high_bid);
end;
$$;

-- ---------------------------------------------------------------------------
-- claim_district(p_user_id, p_district_id) — ticket task 1+2.
-- Creates a pending claim (window from claim_window_hours) or converts an
-- active pending window into an auction when a SECOND claimant arrives.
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

-- ---------------------------------------------------------------------------
-- place_bid(p_user_id, p_auction_id, p_amount) — ticket task 3.
-- Escrows the bid (wallet debit + 'auction_bid' ledger row), refunds the
-- outbid high bid ('refund' row), and applies anti-snipe:
--   ends_at := greatest(ends_at, now() + auction_extend_minutes)
-- so a bid near the deadline pushes the timer out; a bid with time to spare
-- never shortens it (and never ends early).
-- ---------------------------------------------------------------------------
create or replace function public.place_bid(
  p_user_id    uuid,
  p_auction_id uuid,
  p_amount     integer
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_auction public.auctions;
  v_wallet  public.wallets;
  v_extend  integer;
  v_new_ends timestamptz;
  v_extended boolean := false;
  v_prev_bidder uuid;
  v_prev_bid   integer;
begin
  -- Identity binding (003 pattern).
  if auth.uid() is not null and p_user_id is distinct from auth.uid() then
    return jsonb_build_object('success', false,
      'error', 'forbidden', 'message', 'may only bid as your own profile');
  end if;

  if p_amount is null or p_amount <= 0 then
    return jsonb_build_object('success', false,
      'error', 'invalid_amount', 'message', 'bid must be a positive integer');
  end if;

  -- Lock first; all checks below re-run against the locked row.
  select * into v_auction
    from public.auctions
   where id = p_auction_id
     for update;

  if not found then
    return jsonb_build_object('success', false,
      'error', 'auction_not_found', 'message', 'no such auction');
  end if;
  if v_auction.resolved_at is not null then
    return jsonb_build_object('success', false,
      'error', 'auction_resolved', 'message', 'this auction has resolved');
  end if;
  if v_auction.ends_at <= now() then
    return jsonb_build_object('success', false,
      'error', 'auction_ended',
      'message', 'the auction deadline passed — the sweep will resolve it');
  end if;
  if p_amount < v_auction.reserve then
    return jsonb_build_object('success', false,
      'error', 'below_reserve',
      'message', format('bids must be at least the %s-token reserve', v_auction.reserve));
  end if;
  if p_amount <= v_auction.current_high_bid then
    return jsonb_build_object('success', false,
      'error', 'below_high_bid',
      'message', format('the current high bid is %s tokens — outbid it', v_auction.current_high_bid));
  end if;
  if not exists (select 1 from public.profiles where id = p_user_id) then
    return jsonb_build_object('success', false,
      'error', 'profile_not_found', 'message', 'no such profile');
  end if;

  -- Escrow: the wallet debit IS the escrow (constraint: an escrowed bid is
  -- not spendable elsewhere while the auction is live). Atomic balance guard.
  insert into public.wallets (profile_id)
  values (p_user_id) on conflict (profile_id) do nothing;

  update public.wallets
     set tokens = tokens - p_amount
   where profile_id = p_user_id
     and tokens >= p_amount
  returning * into v_wallet;

  if not found then
    return jsonb_build_object('success', false,
      'error', 'insufficient_funds',
      'message', 'token balance too low to escrow this bid');
  end if;

  insert into public.ledger
    (profile_id, currency, amount, direction, fee_kind, ref_district_id, note)
  values
    (p_user_id, 'token', p_amount, 'debit', 'auction_bid',
     (select district_id from public.claims where id = v_auction.claim_id),
     format('auction bid escrowed: %s tokens (reserve %s)', p_amount, v_auction.reserve));

  -- Outbid: refund the previous high bidder immediately (DESIGN NOTES).
  v_prev_bidder := v_auction.current_high_bidder;
  v_prev_bid    := v_auction.current_high_bid;
  if v_prev_bidder is not null then
    update public.wallets
       set tokens = tokens + v_prev_bid
     where profile_id = v_prev_bidder;

    insert into public.ledger
      (profile_id, currency, amount, direction, fee_kind, ref_district_id, note)
    values
      (v_prev_bidder, 'token', v_prev_bid, 'credit', 'refund',
       (select district_id from public.claims where id = v_auction.claim_id),
       format('outbid: escrow refunded (%s tokens)', v_prev_bid));
  end if;

  -- Anti-snipe: every bid that lands inside the extension window pushes the
  -- deadline out; earlier bids leave ends_at untouched (never shorten).
  v_extend := v_auction.extend_minutes;
  if now() + make_interval(mins => v_extend) > v_auction.ends_at then
    v_new_ends := now() + make_interval(mins => v_extend);
    v_extended := true;
  else
    v_new_ends := v_auction.ends_at;
  end if;

  update public.auctions
     set current_high_bid   = p_amount,
         current_high_bidder = p_user_id,
         bid_count          = bid_count + 1,
         ends_at            = v_new_ends
   where id = p_auction_id;

  return jsonb_build_object('success', true,
    'auction_id', p_auction_id,
    'amount', p_amount,
    'extended', v_extended,
    'ends_at', v_new_ends,
    'extend_minutes', v_extend,
    'refunded_prev_bid', v_prev_bid,
    'tokens_balance', v_wallet.tokens);
end;
$$;

-- ---------------------------------------------------------------------------
-- sweep_claims() — server-internal scheduler body (pg_cron, every minute):
-- expires due pending claims (uncontested -> claimant wins) and resolves due
-- auctions. Each step is idempotent, so overlap with on-demand calls is safe.
-- ---------------------------------------------------------------------------
create or replace function public.sweep_claims()
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_district uuid;
  v_auction  uuid;
  v_expired  integer := 0;
  v_resolved integer := 0;
begin
  perform pg_advisory_xact_lock(hashtext('faucet_claims_sweep'));

  for v_district in
    select distinct district_id
      from public.claims
     where state = 'pending' and window_end is not null and window_end <= now()
  loop
    if public.expire_pending_claims(v_district) then
      v_expired := v_expired + 1;
    end if;
  end loop;

  for v_auction in
    select id from public.auctions where resolved_at is null and ends_at <= now()
  loop
    perform public.resolve_auction(v_auction);
    v_resolved := v_resolved + 1;
  end loop;

  return jsonb_build_object('success', true,
    'districts_expired', v_expired, 'auctions_resolved', v_resolved);
end;
$$;

-- ---------------------------------------------------------------------------
-- get_claims_state(p_district_id) — UI read (ticket task 5).
-- SECURITY DEFINER on purpose: claims/auctions RLS from 002 is own-row only,
-- but a contested district's STATE is public world information (who is
-- claiming, the deadline, the high bid — display names are public by 002).
-- Read-only; no identity binding needed.
-- GOTCHA (measured on this stack, PG 17.12): `if record_var is not null`
-- always takes the ELSE branch for rowtype variables even when a row WAS
-- found; `if not (record_var is null)` evaluates correctly. Used below.
-- ---------------------------------------------------------------------------
create or replace function public.get_claims_state(p_district_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_district public.districts;
  v_pending  public.claims;
  v_auction  public.auctions;
  v_owner_name text;
  v_result jsonb;
begin
  select * into v_district from public.districts where id = p_district_id;
  if not found then
    return jsonb_build_object('success', false,
      'error', 'district_not_found', 'message', 'no such district');
  end if;

  if v_district.owner_profile_id is not null then
    select display_name into v_owner_name
      from public.profiles where id = v_district.owner_profile_id;
  end if;

  select c.* into v_pending
    from public.claims c
   where c.district_id = p_district_id and c.state = 'pending'
   order by c.created_at
   limit 1;

  select a.* into v_auction
    from public.auctions a
    join public.claims c on c.id = a.claim_id
   where c.district_id = p_district_id
   order by a.created_at desc
   limit 1;

  v_result := jsonb_build_object(
    'success', true,
    'district_id', p_district_id,
    'claim_state', v_district.claim_state,
    'owner_profile_id', v_district.owner_profile_id,
    'owner_name', v_owner_name);

  if not (v_pending is null) then
    v_result := v_result || jsonb_build_object(
      'pending_claim', jsonb_build_object(
        'claim_id', v_pending.id,
        'claimer_profile_id', v_pending.claimer_profile_id,
        'claimer_name', (select display_name from public.profiles
                          where id = v_pending.claimer_profile_id),
        'window_end', v_pending.window_end));
  else
    v_result := v_result || jsonb_build_object('pending_claim', null);
  end if;

  if not (v_auction is null) then
    v_result := v_result || jsonb_build_object(
      'auction', jsonb_build_object(
        'auction_id', v_auction.id,
        'reserve', v_auction.reserve,
        'current_high_bid', v_auction.current_high_bid,
        'current_high_bidder', v_auction.current_high_bidder,
        'current_high_bidder_name',
          (select display_name from public.profiles
            where id = v_auction.current_high_bidder),
        'bid_count', v_auction.bid_count,
        'ends_at', v_auction.ends_at,
        'extend_minutes', v_auction.extend_minutes,
        'resolved_at', v_auction.resolved_at,
        'winner_profile_id', v_auction.winner_profile_id));
  else
    v_result := v_result || jsonb_build_object('auction', null);
  end if;

  return v_result;
end;
$$;

-- ---------------------------------------------------------------------------
-- RLS: claims/auctions keep 002's own-row policies (reads of OTHER players'
-- claims go through get_claims_state, which is deliberately public). Nothing
-- new to expose at the table level.
-- ---------------------------------------------------------------------------

-- ---------------------------------------------------------------------------
-- Grants (003/005 pattern — Supabase default privileges hand EXECUTE to
-- anon/authenticated/service_role at creation; revoke explicitly per role).
--   * claim_district / place_bid: authenticated only (identity-bound).
--   * get_claims_state: anon + authenticated (public world state).
--   * resolve_auction / sweep_claims / expire_pending_claims: server-side
--     only (pg_cron + service_role on-demand resolution).
-- ---------------------------------------------------------------------------
revoke all on function public.expire_pending_claims(uuid)
  from public, anon, authenticated, service_role;
revoke all on function public.resolve_auction(uuid) from public, anon, authenticated;
revoke all on function public.sweep_claims() from public, anon, authenticated;

grant execute on function public.resolve_auction(uuid) to service_role;
grant execute on function public.sweep_claims() to service_role;

revoke all on function public.claim_district(uuid, uuid) from public, anon;
revoke all on function public.place_bid(uuid, uuid, integer) from public, anon;
revoke all on function public.get_claims_state(uuid) from public;

grant execute on function public.claim_district(uuid, uuid) to authenticated;
grant execute on function public.place_bid(uuid, uuid, integer) to authenticated;
grant execute on function public.get_claims_state(uuid) to anon, authenticated;

-- ---------------------------------------------------------------------------
-- Schedule: settle due claims/auctions every minute. Concept §4a windows are
-- measured in HOURS; a minute is the granularity at which "your claim just
-- won/lost" should feel true. Runs are idempotent (resolved_at / state
-- guards), so overlap with on-demand calls is safe.
-- ---------------------------------------------------------------------------
select cron.schedule(
  'faucet-claims-sweep',
  '* * * * *',
  $$select public.sweep_claims()$$
);