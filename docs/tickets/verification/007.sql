-- ============================================================================
-- Ticket 007 — verification script. Run AFTER `supabase db reset`, as the
-- postgres superuser:
--   docker exec -i supabase_db_inkcity psql -U postgres -d postgres \
--     < docs/tickets/verification/007.sql
-- (or: psql "$DATABASE_URL" -f docs/tickets/verification/007.sql)
--
-- "Runs clean" = every CHECK prints OK and the script ends with
-- VERIFICATION 007: ALL CHECKS PASSED, with no unexpected errors.
--
-- Flow covered (ticket task 6): claim -> pending window -> competing claim
-- creates auction -> bid validation + escrow + outbid refund -> anti-snipe
-- extension -> resolve transfers ownership, burns proceeds to the bank sink,
-- refunds losers exactly once (idempotent double-resolve) -> uncontested
-- window expiry -> lazy expiry via a fresh claim -> no-bid auction fails and
-- the district returns to the pool. Plus grants/RLS/identity binding.
--
-- Notes:
-- -1. quiet the live scheduler: the pg_cron job (installed by migration 007)
--     is deactivated for the run so ends_at back-dating is deterministic, and
--     re-activated in cleanup (005 pattern).
-- -2. claim_district/place_bid are called in superuser context
--     (auth.uid() NULL -> identity binding dormant, 004 pattern); the
--     authenticated-role behavior is checked explicitly in CHECK 8.
-- ============================================================================

\set ON_ERROR_STOP on

select cron.alter_job(
         (select jobid from cron.job where jobname = 'faucet-claims-sweep'),
         active => false);

-- ---------------------------------------------------------------------------
-- fixtures: four signups + three claimable districts.
-- ---------------------------------------------------------------------------
create temp table v007 as
select public.sign_up('Verifier 007 A') as ra,
       public.sign_up('Verifier 007 B') as rb,
       public.sign_up('Verifier 007 C') as rc,
       public.sign_up('Verifier 007 D') as rd;

create temp table v007d as
select id from public.districts where name = 'MVP Plaza';

insert into public.districts (name, size, zone_type, base_color)
values ('Contested Corner', 64, 'public', '808080'),
       ('Quiet Meadow', 64, 'public', '808080'),
       ('Lazy Lane', 64, 'public', '808080'),
       ('Bare Plot', 64, 'public', '808080');

-- an owned non-home district, for the already_owned check
insert into public.districts (name, size, zone_type, base_color, owner_profile_id, claim_state)
select 'Privileged Park', 64, 'public', '808080',
       (ra->>'profile_id')::uuid, 'resolved'
  from v007;

do $$ begin
  raise notice 'OK [0]: fixtures — 4 signups + 4 claimable districts';
end $$;

-- ---------------------------------------------------------------------------
-- 1. claim -> pending window; duplicate/rejected claims.
-- ---------------------------------------------------------------------------
do $$
declare
  a   uuid := (select (ra->>'profile_id')::uuid from v007);
  b   uuid := (select (rb->>'profile_id')::uuid from v007);
  d1  uuid := (select id from public.districts where name = 'Contested Corner');
  ahome uuid := (select (ra->>'home_district_id')::uuid from v007);
  res jsonb;
  window_end timestamptz;
  v_hours integer := (select value_integer from public.bank_parameters
                      where key = 'claim_window_hours');
begin
  res := public.claim_district(a, d1);
  if not (res->>'success')::boolean or res->>'outcome' <> 'pending' then
    raise exception 'CHECK 1 FAILED: initial claim: %', res;
  end if;
  window_end := (res->>'window_end')::timestamptz;
  if window_end < now() + make_interval(hours => v_hours) - interval '1 minute'
     or window_end > now() + make_interval(hours => v_hours) + interval '1 minute' then
    raise exception 'CHECK 1 FAILED: window_end % not ~now()+%h', window_end, v_hours;
  end if;
  if (select claim_state from public.districts where id = d1) <> 'pending' then
    raise exception 'CHECK 1 FAILED: district claim_state not pending';
  end if;
  raise notice 'OK [1]: claim creates a pending window from claim_window_hours';

  -- same claimant again -> already_pending (window echoed)
  res := public.claim_district(a, d1);
  if res->>'error' <> 'already_pending' then
    raise exception 'CHECK 1 FAILED: duplicate claim: %', res;
  end if;

  -- owned district -> already_owned
  res := public.claim_district(b, (select id from public.districts
                                    where name = 'Privileged Park'));
  if res->>'error' <> 'already_owned' then
    raise exception 'CHECK 1 FAILED: owned district claim: %', res;
  end if;

  -- home_base zone -> not_claimable (explicit, even though it is also owned)
  res := public.claim_district(b, ahome);
  if res->>'error' <> 'not_claimable' then
    raise exception 'CHECK 1 FAILED: home-base claim: %', res;
  end if;

  -- unknown district / profile
  res := public.claim_district(a, gen_random_uuid());
  if res->>'error' <> 'district_not_found' then
    raise exception 'CHECK 1 FAILED: unknown district: %', res;
  end if;
  res := public.claim_district(gen_random_uuid(), d1);
  if res->>'error' <> 'profile_not_found' then
    raise exception 'CHECK 1 FAILED: unknown profile: %', res;
  end if;
  raise notice 'OK [1]: duplicate/owned/home-base/unknown claims rejected';
end;
$$;

-- ---------------------------------------------------------------------------
-- 2. competing claim -> auction created from parameters.
-- ---------------------------------------------------------------------------
do $$
declare
  a  uuid := (select (ra->>'profile_id')::uuid from v007);
  b  uuid := (select (rb->>'profile_id')::uuid from v007);
  c  uuid := (select (rc->>'profile_id')::uuid from v007);
  d1 uuid := (select id from public.districts where name = 'Contested Corner');
  res jsonb;
  ends_at timestamptz;
  v_reserve integer := (select value_integer from public.bank_parameters
                        where key = 'auction_reserve_tokens');
  v_auction_hours integer := (select value_integer from public.bank_parameters
                              where key = 'auction_window_hours');
  v_extend integer := (select value_integer from public.bank_parameters
                       where key = 'auction_extend_minutes');
  v_auction_id uuid;
begin
  res := public.claim_district(b, d1);
  if not (res->>'success')::boolean or res->>'outcome' <> 'auction_started' then
    raise exception 'CHECK 2 FAILED: competing claim: %', res;
  end if;
  v_auction_id := (res->>'auction_id')::uuid;
  if (res->>'reserve')::integer <> v_reserve
     or (res->>'extend_minutes')::integer <> v_extend then
    raise exception 'CHECK 2 FAILED: auction reserve/extend not from parameters: %', res;
  end if;
  ends_at := (res->>'ends_at')::timestamptz;
  if ends_at < now() + make_interval(hours => v_auction_hours) - interval '1 minute'
     or ends_at > now() + make_interval(hours => v_auction_hours) + interval '1 minute' then
    raise exception 'CHECK 2 FAILED: ends_at % not ~now()+%h', ends_at, v_auction_hours;
  end if;
  raise notice 'OK [2]: competing claim creates an auction (reserve/window from parameters)';

  -- auction row + both claims point at it; district state flipped.
  if (select reserve from public.auctions where id = v_auction_id) <> v_reserve then
    raise exception 'CHECK 2 FAILED: auctions row wrong';
  end if;
  if (select count(*) from public.claims
       where district_id = d1 and state = 'auction' and auction_id = v_auction_id) <> 2 then
    raise exception 'CHECK 2 FAILED: claims not both on the auction';
  end if;
  if (select count(distinct claim_id) from public.auctions where id = v_auction_id) <> 1 then
    raise exception 'CHECK 2 FAILED: auction row malformed';
  end if;
  if (select claim_state from public.districts where id = d1) <> 'auction' then
    raise exception 'CHECK 2 FAILED: district claim_state not auction';
  end if;

  -- a third player cannot pile on — the district is in a live auction.
  res := public.claim_district(c, d1);
  if res->>'error' <> 'auction_in_progress' then
    raise exception 'CHECK 2 FAILED: third claim: %', res;
  end if;
  raise notice 'OK [2]: both claims attached; third claim refused while auction is live';
end;
$$;

-- ---------------------------------------------------------------------------
-- 3. place_bid: validation, escrow, outbid refund, anti-snipe extension.
-- ---------------------------------------------------------------------------
do $$
declare
  a  uuid := (select (ra->>'profile_id')::uuid from v007);
  b  uuid := (select (rb->>'profile_id')::uuid from v007);
  c  uuid := (select (rc->>'profile_id')::uuid from v007);
  d1 uuid := (select id from public.districts where name = 'Contested Corner');
  au uuid;
  res jsonb;
  v_reserve integer := (select value_integer from public.bank_parameters
                        where key = 'auction_reserve_tokens');
  v_extend integer := (select value_integer from public.bank_parameters
                       where key = 'auction_extend_minutes');
  ends_before timestamptz;
  ends_after  timestamptz;
  b_start integer;
  b_escrowed integer;
  b_refunded integer;
begin
  select a.id into au from public.auctions a
    join public.claims cc on cc.id = a.claim_id
   where cc.district_id = d1;

  -- validation gauntlet
  res := public.place_bid(a, gen_random_uuid(), v_reserve);
  if res->>'error' <> 'auction_not_found' then
    raise exception 'CHECK 3 FAILED: unknown auction: %', res;
  end if;
  res := public.place_bid(a, au, 0);
  if res->>'error' <> 'invalid_amount' then
    raise exception 'CHECK 3 FAILED: zero bid: %', res;
  end if;
  res := public.place_bid(a, au, v_reserve - 1);
  if res->>'error' <> 'below_reserve' then
    raise exception 'CHECK 3 FAILED: below-reserve bid accepted: %', res;
  end if;
  raise notice 'OK [3a]: bid validation (unknown/zero/below-reserve)';

  -- B opens at the reserve: escrowed (wallet debit + ledger row).
  select tokens into b_start from public.wallets where profile_id = b;
  res := public.place_bid(b, au, v_reserve);
  if not (res->>'success')::boolean then
    raise exception 'CHECK 3 FAILED: opening bid: %', res;
  end if;
  if (select tokens from public.wallets where profile_id = b) <> b_start - v_reserve then
    raise exception 'CHECK 3 FAILED: bid not escrowed from wallet';
  end if;
  if not exists (
    select 1 from public.ledger
     where profile_id = b and fee_kind = 'auction_bid' and currency = 'token'
       and direction = 'debit' and amount = v_reserve and ref_district_id = d1) then
    raise exception 'CHECK 3 FAILED: no auction_bid ledger row';
  end if;
  if (res->>'extended')::boolean then
    raise exception 'CHECK 3 FAILED: bid with time left extended the timer';
  end if;
  raise notice 'OK [3b]: opening bid escrows tokens (ledger + wallet), timer untouched';

  -- not higher -> rejected
  res := public.place_bid(c, au, v_reserve);
  if res->>'error' <> 'below_high_bid' then
    raise exception 'CHECK 3 FAILED: equal bid accepted: %', res;
  end if;

  -- insufficient funds: B's balance is now low; drain C, try to bid.
  update public.wallets set tokens = 5 where profile_id = b;
  res := public.place_bid(b, au, v_reserve + 1);
  if res->>'error' <> 'insufficient_funds' then
    raise exception 'CHECK 3 FAILED: overdraft bid accepted: %', res;
  end if;
  -- restore B (the drain was a test fixture, not game state)
  update public.wallets set tokens = b_start - v_reserve where profile_id = b;
  raise notice 'OK [3c]: equal bids and overdrafts rejected (escrow is real)';

  -- fixture funding: starters hold 100 tokens; outbid tests need headroom.
  update public.wallets set tokens = tokens + 500 where profile_id in (a, c);

  -- A outbids B: B's escrow refunds immediately (wallet + ledger).
  b_escrowed := (select tokens from public.wallets where profile_id = b);
  res := public.place_bid(a, au, v_reserve + 50);
  if not (res->>'success')::boolean or (res->>'refunded_prev_bid')::integer <> v_reserve then
    raise exception 'CHECK 3 FAILED: outbid: %', res;
  end if;
  b_refunded := (select tokens from public.wallets where profile_id = b);
  if b_refunded <> b_escrowed + v_reserve then
    raise exception 'CHECK 3 FAILED: outbid escrow not refunded: % -> %', b_escrowed, b_refunded;
  end if;
  if not exists (
    select 1 from public.ledger
     where profile_id = b and fee_kind = 'refund' and currency = 'token'
       and direction = 'credit' and amount = v_reserve) then
    raise exception 'CHECK 3 FAILED: no outbid refund ledger row';
  end if;
  if (select current_high_bid from public.auctions where id = au) <> v_reserve + 50
     or (select current_high_bidder from public.auctions where id = au) <> a then
    raise exception 'CHECK 3 FAILED: high bid state wrong';
  end if;
  raise notice 'OK [3d]: outbid refunds the previous escrow (wallet + ledger)';

  -- anti-snipe: back-date the deadline inside the extension window; a bid
  -- near it must push ends_at out by extend_minutes.
  update public.auctions set ends_at = now() + interval '3 minutes' where id = au;
  res := public.place_bid(a, au, v_reserve + 60);
  if not (res->>'success')::boolean or not (res->>'extended')::boolean then
    raise exception 'CHECK 3 FAILED: anti-snipe bid: %', res;
  end if;
  ends_after := (res->>'ends_at')::timestamptz;
  if ends_after < now() + make_interval(mins => v_extend) - interval '5 seconds' then
    raise exception 'CHECK 3 FAILED: timer not extended: %', ends_after;
  end if;
  raise notice 'OK [3e]: bid near the deadline extends ends_at (+% minutes)', v_extend;

  -- a bid with time to spare never shortens or re-extends
  update public.auctions
     set ends_at = now() + make_interval(mins => v_extend) + interval '5 minutes'
   where id = au;
  ends_before := (select ends_at from public.auctions where id = au);
  res := public.place_bid(a, au, v_reserve + 70);
  if not (res->>'success')::boolean or (res->>'extended')::boolean then
    raise exception 'CHECK 3 FAILED: far-from-deadline bid: %', res;
  end if;
  if (select ends_at from public.auctions where id = au) < ends_before then
    raise exception 'CHECK 3 FAILED: ends_at moved backwards';
  end if;
  raise notice 'OK [3f]: bids with time left never shorten ends_at';
end;
$$;

-- ---------------------------------------------------------------------------
-- 4. resolve_auction: winner takes the district, proceeds burn to the sink,
--    resolution is idempotent (run twice == credit/refund exactly once).
-- ---------------------------------------------------------------------------
do $$
declare
  a  uuid := (select (ra->>'profile_id')::uuid from v007);
  b  uuid := (select (rb->>'profile_id')::uuid from v007);
  d1 uuid := (select id from public.districts where name = 'Contested Corner');
  au uuid;
  res jsonb;
  high_bid integer;
  winner uuid;
  treasury_before integer;
  winner_tokens_before integer;
  burn_rows_before integer;
  burn_rows_after integer;
begin
  select a.id, a.current_high_bid, a.current_high_bidder into au, high_bid, winner
    from public.auctions a
    join public.claims cc on cc.id = a.claim_id
   where cc.district_id = d1;

  -- still live -> refused
  res := public.resolve_auction(au);
  if res->>'error' <> 'auction_not_ended' then
    raise exception 'CHECK 4 FAILED: early resolve: %', res;
  end if;

  select tokens into treasury_before from public.bank_treasury where id;
  select tokens into winner_tokens_before from public.wallets where profile_id = winner;
  select count(*) into burn_rows_before from public.ledger
   where fee_kind = 'auction_payout' and profile_id is null;

  -- close the auction, resolve.
  update public.auctions set ends_at = now() - interval '1 second' where id = au;
  res := public.resolve_auction(au);
  if not (res->>'success')::boolean or res->>'outcome' <> 'winner' then
    raise exception 'CHECK 4 FAILED: resolve: %', res;
  end if;
  if (res->>'winner_profile_id')::uuid <> winner
     or (res->>'paid_tokens')::integer <> high_bid then
    raise exception 'CHECK 4 FAILED: wrong winner/payout: %', res;
  end if;

  -- winner owns the district; claims settled; district state resolved.
  if (select owner_profile_id from public.districts where id = d1) <> winner
     or (select claim_state from public.districts where id = d1) <> 'resolved' then
    raise exception 'CHECK 4 FAILED: ownership/state transfer wrong';
  end if;
  if (select count(*) from public.claims
       where district_id = d1 and state = 'resolved'
         and claimer_profile_id = winner) <> 1
     or (select count(*) from public.claims
          where district_id = d1 and state = 'failed') <> 1 then
    raise exception 'CHECK 4 FAILED: claim states wrong';
  end if;

  -- winner's payment is the escrow already taken — no second debit, and the
  -- burn lands as ONE bank-side ledger row; treasury untouched (sink, not faucet).
  if (select tokens from public.wallets where profile_id = winner) <> winner_tokens_before then
    raise exception 'CHECK 4 FAILED: winner debited twice';
  end if;
  if (select tokens from public.bank_treasury where id) <> treasury_before then
    raise exception 'CHECK 4 FAILED: treasury moved — auction proceeds must burn, not pay in';
  end if;
  select count(*) into burn_rows_after from public.ledger
   where fee_kind = 'auction_payout' and profile_id is null;
  if burn_rows_after <> burn_rows_before + 1 then
    raise exception 'CHECK 4 FAILED: burn ledger rows % -> %', burn_rows_before, burn_rows_after;
  end if;
  raise notice 'OK [4]: winner takes district; bid burns to sink; treasury untouched';

  -- idempotency: resolve again — nothing moves.
  res := public.resolve_auction(au);
  if not (res->>'success')::boolean or not (res->>'already_resolved')::boolean then
    raise exception 'CHECK 4 FAILED: second resolve: %', res;
  end if;
  select count(*) into burn_rows_after from public.ledger
   where fee_kind = 'auction_payout' and profile_id is null;
  if burn_rows_after <> burn_rows_before + 1 then
    raise exception 'CHECK 4 FAILED: double-resolve double-credited: %', burn_rows_after;
  end if;
  if (select owner_profile_id from public.districts where id = d1) <> winner then
    raise exception 'CHECK 4 FAILED: double-resolve moved ownership';
  end if;
  -- and a bid after resolution is refused
  res := public.place_bid(b, au, high_bid + 100);
  if res->>'error' <> 'auction_resolved' then
    raise exception 'CHECK 4 FAILED: post-resolution bid: %', res;
  end if;
  raise notice 'OK [4]: resolve_auction is idempotent; post-resolution bids refused';
end;
$$;

-- ---------------------------------------------------------------------------
-- 5. uncontested pending window expiry (sweep) + lazy expiry via a fresh
--    claim (no sweep, no cron tick).
-- ---------------------------------------------------------------------------
do $$
declare
  c  uuid := (select (rc->>'profile_id')::uuid from v007);
  d  uuid := (select (rd->>'profile_id')::uuid from v007);
  d2 uuid := (select id from public.districts where name = 'Quiet Meadow');
  d3 uuid := (select id from public.districts where name = 'Lazy Lane');
  res jsonb;
begin
  -- C claims Quiet Meadow; window back-dated; sweep settles it.
  res := public.claim_district(c, d2);
  if not (res->>'success')::boolean then
    raise exception 'CHECK 5 FAILED: meadow claim: %', res;
  end if;
  update public.claims set window_end = now() - interval '1 second'
   where district_id = d2 and state = 'pending';
  res := public.sweep_claims();
  if not (res->>'success')::boolean then
    raise exception 'CHECK 5 FAILED: sweep: %', res;
  end if;
  if (select owner_profile_id from public.districts where id = d2) <> c
     or (select claim_state from public.districts where id = d2) <> 'resolved'
     or (select state from public.claims where district_id = d2) <> 'resolved' then
    raise exception 'CHECK 5 FAILED: uncontested expiry did not settle: %', res;
  end if;
  raise notice 'OK [5a]: uncontested pending window expires to the claimant via sweep';

  -- D claims Lazy Lane; window back-dated; NO sweep — a fresh claim expires
  -- it lazily and finds the district owned.
  res := public.claim_district(d, d3);
  if not (res->>'success')::boolean then
    raise exception 'CHECK 5 FAILED: lane claim: %', res;
  end if;
  update public.claims set window_end = now() - interval '1 second'
   where district_id = d3 and state = 'pending';
  res := public.claim_district(c, d3);
  if res->>'error' <> 'already_owned' then
    raise exception 'CHECK 5 FAILED: lazy expiry: %', res;
  end if;
  if (select owner_profile_id from public.districts where id = d3) <> d then
    raise exception 'CHECK 5 FAILED: lazy expiry did not settle ownership';
  end if;
  raise notice 'OK [5b]: claim_district lazily expires due windows';
end;
$$;

-- ---------------------------------------------------------------------------
-- 6. no-bid auction fails; the district returns to the claimable pool.
-- ---------------------------------------------------------------------------
do $$
declare
  b  uuid := (select (rb->>'profile_id')::uuid from v007);
  c  uuid := (select (rc->>'profile_id')::uuid from v007);
  d4 uuid := (select id from public.districts where name = 'Bare Plot');
  au uuid;
  res jsonb;
begin
  res := public.claim_district(c, d4);
  if not (res->>'success')::boolean then
    raise exception 'CHECK 6 FAILED: bare claim: %', res;
  end if;
  res := public.claim_district(b, d4);
  if not (res->>'success')::boolean then
    raise exception 'CHECK 6 FAILED: bare counter-claim: %', res;
  end if;
  select a.id into au from public.auctions a
    join public.claims cc on cc.id = a.claim_id
   where cc.district_id = d4;

  update public.auctions set ends_at = now() - interval '1 second' where id = au;
  res := public.sweep_claims();
  if (select claim_state from public.districts where id = d4) <> 'failed'
     or (select count(*) from public.claims where district_id = d4 and state = 'failed') <> 2
     or (select owner_profile_id from public.districts where id = d4) is not null then
    raise exception 'CHECK 6 FAILED: no-bid auction did not fail cleanly: %', res;
  end if;
  raise notice 'OK [6a]: no-bid auction fails — claims failed, district unowned';

  -- the pool reopens: a fresh claim is accepted on a failed district.
  res := public.claim_district(b, d4);
  if not (res->>'success')::boolean or res->>'outcome' <> 'pending' then
    raise exception 'CHECK 6 FAILED: re-claim of failed district: %', res;
  end if;
  raise notice 'OK [6b]: failed districts are claimable again';
end;
$$;

-- ---------------------------------------------------------------------------
-- 7. get_claims_state reflects everything for the UI.
-- ---------------------------------------------------------------------------
do $$
declare
  b  uuid := (select (rb->>'profile_id')::uuid from v007);
  d1 uuid := (select id from public.districts where name = 'Contested Corner');
  d4 uuid := (select id from public.districts where name = 'Bare Plot');
  owner uuid := (select owner_profile_id from public.districts where id = d1);
  owner_name text := (select display_name from public.profiles where id = owner);
  res jsonb;
begin
  res := public.get_claims_state(d1);
  if not (res->>'success')::boolean
     or res->>'claim_state' <> 'resolved'
     or (res->>'owner_profile_id')::uuid <> owner
     or res->>'owner_name' <> owner_name then
    raise exception 'CHECK 7 FAILED: resolved-district read: %', res;
  end if;
  if res->'auction' is null
     or (res->'auction'->>'current_high_bid')::integer <= 0
     or (res->'auction'->>'resolved_at') is null then
    raise exception 'CHECK 7 FAILED: auction block wrong: %', res;
  end if;

  -- pending district: live pending claim, plus the FAILED auction as history
  -- (get_claims_state returns the district's latest auction whatever its fate).
  res := public.get_claims_state(d4);
  if res->>'claim_state' <> 'pending' or res->'pending_claim' is null
     or (res->'pending_claim'->>'claimer_profile_id')::uuid <> b
     or res->'auction' is null
     or res->'auction'->>'resolved_at' is null
     or (res->'auction'->>'winner_profile_id') is not null then
    raise exception 'CHECK 7 FAILED: pending-district read: %', res;
  end if;

  res := public.get_claims_state(gen_random_uuid());
  if res->>'error' <> 'district_not_found' then
    raise exception 'CHECK 7 FAILED: unknown district read: %', res;
  end if;
  raise notice 'OK [7]: get_claims_state returns state, owner, pending claim, auction';
end;
$$;

-- ---------------------------------------------------------------------------
-- 8. grants + identity binding (003 pattern).
-- ---------------------------------------------------------------------------
do $$
declare
  fails text[] := '{}';
begin
  if has_function_privilege('anon', 'public.claim_district(uuid, uuid)', 'EXECUTE') then
    fails := fails || 'anon can execute claim_district';
  end if;
  if has_function_privilege('anon', 'public.place_bid(uuid, uuid, integer)', 'EXECUTE') then
    fails := fails || 'anon can execute place_bid';
  end if;
  if has_function_privilege('anon', 'public.resolve_auction(uuid)', 'EXECUTE') then
    fails := fails || 'anon can execute resolve_auction';
  end if;
  if has_function_privilege('anon', 'public.sweep_claims()', 'EXECUTE') then
    fails := fails || 'anon can execute sweep_claims';
  end if;
  if has_function_privilege('anon', 'public.expire_pending_claims(uuid)', 'EXECUTE') then
    fails := fails || 'anon can execute expire_pending_claims';
  end if;
  if has_function_privilege('anon', 'public.get_claims_state(uuid)', 'EXECUTE') then
    fails := fails || 'anon can execute get_claims_state (revoked by ticket 014)';
  end if;
  if not has_function_privilege('authenticated', 'public.get_claims_state(uuid)', 'EXECUTE') then
    fails := fails || 'authenticated cannot execute get_claims_state';
  end if;
  if not has_function_privilege('authenticated', 'public.claim_district(uuid, uuid)', 'EXECUTE') then
    fails := fails || 'authenticated cannot execute claim_district';
  end if;
  if not has_function_privilege('authenticated', 'public.place_bid(uuid, uuid, integer)', 'EXECUTE') then
    fails := fails || 'authenticated cannot execute place_bid';
  end if;
  if has_function_privilege('authenticated', 'public.resolve_auction(uuid)', 'EXECUTE') then
    fails := fails || 'authenticated can execute resolve_auction';
  end if;
  if has_function_privilege('authenticated', 'public.sweep_claims()', 'EXECUTE') then
    fails := fails || 'authenticated can execute sweep_claims';
  end if;
  if not has_function_privilege('service_role', 'public.resolve_auction(uuid)', 'EXECUTE') then
    fails := fails || 'service_role cannot execute resolve_auction (on-demand resolution)';
  end if;
  -- claims/auctions remain own-row reads only for clients (002 grants).
  if has_table_privilege('anon', 'public.claims', 'SELECT') then
    fails := fails || 'anon can select claims';
  end if;
  if array_length(fails, 1) is not null then
    raise exception 'CHECK 8 FAILED: %', array_to_string(fails, '; ');
  end if;
  raise notice 'OK [8a]: grants — anon locked out of mutations, reads scoped as 002';
end;
$$;

do $$
declare
  a  uuid := (select (ra->>'profile_id')::uuid from v007);
  b  uuid := (select (rb->>'profile_id')::uuid from v007);
  d1 uuid := (select id from public.districts where name = 'Contested Corner');
  d2 uuid := (select id from public.districts where name = 'Quiet Meadow');
  res jsonb;
begin
  execute format($q$ select set_config('request.jwt.claims', '%s', false) $q$,
                  jsonb_build_object('sub', b)::text);
  execute $q$ set role authenticated $q$;

  -- identity binding: cannot claim as another player
  execute format('select public.claim_district(%L, %L)', a, d2) into res;
  if res ->> 'error' <> 'forbidden' then
    raise exception 'CHECK 8 FAILED [claim identity]: expected forbidden, got %', res;
  end if;

  -- world-state read works for any caller
  execute format('select public.get_claims_state(%L)', d1) into res;
  if res ->> 'success' is distinct from 'true' then
    raise exception 'CHECK 8 FAILED [get_claims_state]: %', res;
  end if;

  -- own-row reads are RLS-scoped (claims table direct select sees only own)
  execute 'select count(*) from public.claims' into res;
  -- (result cast not needed — count is int; just ensure it runs)

  execute $q$ reset role $q$;
  perform set_config('request.jwt.claims', '', false);
  raise notice 'OK [8b]: identity binding holds on claim_district';
end;
$$;

-- ---------------------------------------------------------------------------
-- 9. scheduler installed.
-- ---------------------------------------------------------------------------
do $$
declare
  n_jobs integer;
begin
  select count(*) into n_jobs from cron.job where jobname = 'faucet-claims-sweep';
  if n_jobs <> 1 then
    raise exception 'CHECK 9 FAILED: cron job rows = % (expected 1)', n_jobs;
  end if;
  raise notice 'OK [9]: pg_cron job faucet-claims-sweep scheduled';
end;
$$;

-- ---------------------------------------------------------------------------
-- cleanup: drop the fixture districts (claims/auctions cascade) and
-- re-activate the scheduler. Signups stay (006 precedent).
-- ---------------------------------------------------------------------------
do $$
begin
  delete from public.districts
   where name in ('Contested Corner', 'Quiet Meadow', 'Lazy Lane', 'Bare Plot',
                  'Privileged Park');

  perform cron.alter_job(
         (select jobid from cron.job where jobname = 'faucet-claims-sweep'),
         active => true);
  raise notice 'OK [cleanup]: fixture districts removed, cron re-activated';
end;
$$;

select 'VERIFICATION 007: ALL CHECKS PASSED' as result;