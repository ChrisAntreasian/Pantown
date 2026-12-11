-- ============================================================================
-- Ticket 024 — MVP hardening II: the deferred minors/nits from the
-- 2026-12-11 initial-work CR (docs/reviews/2026-12-11-mvp-initial-work.md).
-- Append-only: nothing here edits an applied migration; every function is
-- recreated at its CURRENT signature (or dropped+recreated when the signature
-- changes), so grants made by earlier migrations carry over except where a
-- grant block below explicitly restates them.
--
-- Items covered (DB slice of the ticket):
--   1. commission_progress casts authored JSONB unsafely — one bad row could
--      abort the every-minute sweep for ALL encounters.
--   2. Boss 'clear' deletes ran through the forfeiture trigger — boss storms
--      permanently forfeited victims' home-base benefits (undesigned).
--   3. Rent accrual settled only the last-completed window; missed windows
--      never paid, and an interval retune could double-pay overlapping
--      buckets.
--   4. Treasury `select ... for update` had no not-found check — a missing
--      treasury row produced silent NULL shortfalls.
--   5. Commission spec was validated twice (008 engine vs 010 door) with
--      drift — now ONE shared validator.
--   6. profiles_public_read exposed is_admin publicly — admin enumeration.
--   7. buy_ink unbounded amount → raw int4 overflow error.
--   8. get_ledger clamped at 500 rows with no cursor.
--
-- The 2026-12-15 CR (PR #10) fix pass is folded in here — look for
-- "CR PR #10" markers inline. Migration not yet merged/applied anywhere but
-- local, so in-place edits are safe (nothing shipped to main).
-- ============================================================================

-- ---------------------------------------------------------------------------
-- CR PR #10 round-2 R3: per-parameter integer floor as DATA. admin_set_
-- parameter used to hard-code which keys reject 0; now every knob carries a
-- min_value_integer (default 0 = the old non-negative rule) and the function
-- enforces it generically — a future strict-positive knob is a seed edit,
-- not a code edit (banker controls stay parameters, principle 13).
-- ---------------------------------------------------------------------------
alter table public.bank_parameters
  add column min_value_integer integer not null default 0;

-- ---------------------------------------------------------------------------
-- Item 5 (+1): ONE shared commission-spec validator — 010's door function,
-- hardened (item 1) so no ::integer cast can raise. commission_progress now
-- calls it, so the door and the engine cannot drift.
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
      -- Regex first, then NUMERIC compares: no cast can raise, and the
      -- int4 ceiling is enforced here so downstream ::integer is safe (024).
      if v_val !~ '^[0-9]+$' or v_val::numeric <= 0 or v_val::numeric > 2147483647 then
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
  -- int4 ceilings, numeric-compared (024): per-field AND the combined
  -- ink+tokens sum — {2147483647, 1} passes per-field but overflowed the
  -- downstream int4 add (CR PR #10 f1).
  if coalesce((v_reward->>'ink')::numeric, 0) > 2147483647
     or coalesce((v_reward->>'tokens')::numeric, 0) > 2147483647 then
    return 'reward ink/tokens must fit in a 32-bit integer';
  end if;
  if coalesce((v_reward->>'ink')::numeric, 0)
     + coalesce((v_reward->>'tokens')::numeric, 0) > 2147483647 then
    return 'reward ink + tokens combined must fit in a 32-bit integer';
  end if;
  if coalesce((v_reward->>'ink')::numeric, 0)
     + coalesce((v_reward->>'tokens')::numeric, 0) = 0 then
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
-- Item 1+5: commission_progress rebuilt on the shared validator; everything
-- after validation is cast-safe by construction, so a bad authored row can
-- no longer abort advance_encounters for the whole city.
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
  v_err         text;
  v_district_id uuid;
  v_size        integer;
  v_zones       jsonb;
  v_zone        jsonb;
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

  -- ONE VALIDATOR (024 item 5): door (010) and engine agree by construction.
  -- Returns a reason or null; never raises (024 item 1).
  v_err := public.validate_commission_params(v_enc.params);
  if v_err is not null then
    return jsonb_build_object('valid', false, 'error', 'invalid_params',
      'message', v_err);
  end if;

  v_zones  := v_enc.params->'zones';
  v_reward := v_enc.params->'reward';
  v_payout := coalesce(v_enc.params->>'payout', 'contributors');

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
    -- Shape already validated; zone name and min_cells are trustworthy.
    v_colors_out := '[]'::jsonb;
    for v_color, v_need in
      select jk.key, (jk.value #>> '{}')::integer
        from jsonb_each(v_zone->'min_cells') as jk
    loop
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
-- Item 3+4: accrue_rent — bounded catch-up over unsettled windows (knob
-- rent_catchup_max_windows), overlap guard against interval-retune
-- double-pay, and a missing treasury row raises instead of NULL accrual.
-- Per-window settlement math is unchanged from 20261210120000.
-- ---------------------------------------------------------------------------
insert into public.bank_parameters (key, description, value_type, value_integer, min_value_integer) values
  ('rent_catchup_max_windows',
   'How many past accrual windows one accrue_rent() run walks back over when it finds unsettled gaps. Must be >= 1 — min_value_integer = 1, enforced by admin_set_parameter (banker knob, ticket 024).',
   'integer', 24, 1)
on conflict (key) do nothing;

create or replace function public.accrue_rent()
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_interval  integer;
  v_catchup   integer;
  v_window_end   timestamptz;
  v_window_start timestamptz;
  v_last_start   timestamptz;
  v_last_end     timestamptz;
  v_remaining integer;
  v_total_paid integer := 0;
  v_paid       integer := 0;
  v_skipped    integer := 0;
  v_windows    integer := 0;
  v_iter       integer := 0;
  v_w_total    integer;
  v_w_paid     integer;
  v_w_skipped  integer;
  v_upd        integer;
  rec          record;
begin
  -- Serialize concurrent runs before anything else (cheap: one lock row).
  perform pg_advisory_xact_lock(hashtext('faucet_rent_accrual'));

  v_interval := public.get_bank_parameter_integer('rent_accrual_interval_minutes');
  if v_interval <= 0 then
    raise exception 'rent_accrual_interval_minutes must be positive, got %', v_interval;
  end if;
  v_catchup := public.get_bank_parameter_integer('rent_catchup_max_windows');
  if v_catchup is null or v_catchup <= 0 then
    raise exception 'rent_catchup_max_windows must be positive, got %', v_catchup;
  end if;

  -- Lock the treasury for the whole run: v_remaining is authoritative until
  -- commit, and the guarded UPDATE below can therefore never overdraw. A
  -- MISSING row is a configuration fault — fail loudly (024 item 4).
  -- bank_treasury is a single-row table keyed by a boolean PK (002), always
  -- true; `id = true` stated plainly instead of a bare boolean predicate
  -- (CR PR #10 nit 10).
  select tokens into v_remaining
    from public.bank_treasury where id = true
    for update;
  if not found then
    raise exception 'bank_treasury row missing — rent cannot accrue';
  end if;

  -- Epoch-aligned window boundaries for the current interval. The partial
  -- window in progress is not paid.
  v_last_end := to_timestamp(
    floor(extract(epoch from now()) / (v_interval * 60)) * (v_interval * 60));
  v_last_start := v_last_end - make_interval(mins => v_interval);
  v_window_end := v_last_end;

  loop
    v_window_start := v_window_end - make_interval(mins => v_interval);
    v_iter := v_iter + 1;

    -- Contiguous history: this window is settled, so everything below it
    -- (older sweeps settle newest-first) is settled too.
    if exists (select 1 from public.rent_periods where window_start = v_window_start) then
      exit;
    end if;

    -- Interval-retune guard (024 item 3): never settle a bucket that
    -- OVERLAPS an already-settled window — retuned intervals re-cut the
    -- epoch grid, and paying an overlapping bucket would double-pay rent.
    if not exists (
      select 1 from public.rent_periods rp
       where tstzrange(rp.window_start, rp.window_end)
             && tstzrange(v_window_start, v_window_end)
    ) then
      v_w_total := 0;
      v_w_paid  := 0;
      v_w_skipped := 0;

      for rec in
        -- Per (owner, district): deployed value and that district's yield.
        -- Per district: integer floor rent, THEN summed per owner — the 021
        -- settlement unit; the ledger row stays the per-owner aggregate.
        with deployed as (
          select p.owner_profile_id as pid,
                 p.district_id      as did,
                 count(*)::integer  as pixel_count,
                 sum(p.ink_cost)::integer as deployed_value
            from public.pixels p
           group by p.owner_profile_id, p.district_id
        ),
        rated as (
          select d.pid, d.did, d.pixel_count, d.deployed_value,
                 coalesce(dist.rent_yield_pct,
                          public.get_bank_parameter_integer('rent_yield_percent')) as yld
            from deployed d
            join public.districts dist on dist.id = d.did
        )
        select pid,
               sum(pixel_count)::integer    as pixel_count,
               sum(deployed_value)::integer as deployed_value,
               count(*)::integer            as district_count,
               sum(deployed_value * yld / 100)::integer as rent
          from rated
         group by pid
         order by pid -- deterministic, so shortfalls are predictable
        loop
          if rec.rent <= 0 then
            continue; -- ledger forbids amount 0; tiny deployments earn nothing yet
          end if;

          if rec.rent > v_remaining then
            -- Treasury guard (005): prevent negative treasury — skip + log.
            v_w_skipped := v_w_skipped + 1;
            raise notice 'rent accrual %: treasury short for % (needs %, has %)',
              v_window_start, rec.pid, rec.rent, v_remaining;
            continue;
          end if;

          insert into public.wallets (profile_id)
          values (rec.pid) on conflict (profile_id) do nothing;

          update public.wallets
             set tokens = tokens + rec.rent
           where profile_id = rec.pid;

          insert into public.ledger
            (profile_id, currency, amount, direction, fee_kind, note)
          values
            (rec.pid, 'token', rec.rent, 'credit', 'rent',
             format('rent for window %s..%s: %s pixels, deployed value %s across %s district(s), per-district yields',
                    v_window_start, v_window_end, rec.pixel_count,
                    rec.deployed_value, rec.district_count));

          v_remaining := v_remaining - rec.rent;
          v_w_total   := v_w_total + rec.rent;
          v_w_paid    := v_w_paid + 1;
        end loop;

      if v_w_total > 0 then
        -- Treasury drawdown — guard re-asserted under the lock (provably safe
        -- today) but made LOUD if it ever misses (CR PR #10 nit 11).
        update public.bank_treasury
           set tokens = tokens - v_w_total
         where id = true and tokens >= v_w_total;

        get diagnostics v_upd = row_count;
        if v_upd = 0 then
          raise exception 'treasury drawdown guard tripped: % tokens requested, row missing or short', v_w_total;
        end if;

        -- Bank-side ledger row (profile_id NULL = bank-side movement, 002
        -- convention): rent rows "reference the treasury" via this payout row.
        insert into public.ledger
          (profile_id, currency, amount, direction, fee_kind, note)
        values
          (null, 'token', v_w_total, 'debit', 'rent',
           format('treasury rent payout for window %s..%s (%s profiles paid)',
                  v_window_start, v_window_end, v_w_paid));
      end if;

      insert into public.rent_periods
        (window_start, window_end, total_paid, profiles_paid, profiles_skipped)
      values
        (v_window_start, v_window_end, v_w_total, v_w_paid, v_w_skipped);

      v_total_paid := v_total_paid + v_w_total;
      v_paid       := v_paid + v_w_paid;
      v_skipped    := v_skipped + v_w_skipped;
      v_windows    := v_windows + 1;
    end if;

    if v_iter >= v_catchup then
      exit; -- bounded walk (024 item 3): gaps deeper than the knob are ops debt
    end if;
    v_window_end := v_window_start;
  end loop;

  return jsonb_build_object('success', true, 'already_processed', v_windows = 0,
    'window_start', v_last_start, 'window_end', v_last_end,
    'windows_settled', v_windows,
    'total_paid', v_total_paid, 'profiles_paid', v_paid,
    'profiles_skipped', v_skipped, 'treasury_remaining', v_remaining);
end;
$$;

-- ---------------------------------------------------------------------------
-- Item 2 (DECISION, recorded): boss-event pixel deletes are attacks, not
-- reclaims — they do NOT trigger forfeiture accounting. Mechanism:
-- resolve_boss_event sets a transaction-local GUC (faucet.boss_event = 'on')
-- and track_base_ink_drawn skips while it is set; reclaim is untouched.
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
  -- Ticket 024 decision: boss-event deletes carry faucet.boss_event = 'on'
  -- (transaction-local GUC set by resolve_boss_event). They do not count as
  -- ink drawn from the home base and cannot flip the forfeit flag.
  -- CR PR #10 round-2 R13 (recorded): custom GUCs are role-settable by design
  -- — this flag is a CONVENTION between our own functions, not a security
  -- boundary. Only admin-path code sets it; a client poking the GUC changes
  -- nothing it could not already do (no forfeiture accounting is a reward
  -- nobody can spend, and the ledger still records every delete).
  if coalesce(current_setting('faucet.boss_event', true), 'off') = 'on' then
    return old;
  end if;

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
-- Item 6: profiles.is_admin was publicly readable (RLS policy + table
-- SELECT) — admin enumeration. Table SELECT revoked; column grants expose
-- only (id, display_name, home_district_id). The forfeit-state columns are
-- dropped from the public grant too (CR PR #10 f3) — get_onboarding reads
-- them under SECURITY DEFINER. RLS policy kept as defence in depth.
-- ---------------------------------------------------------------------------
revoke select on public.profiles from anon, authenticated;
grant select (id, display_name, home_district_id)
  on public.profiles to anon, authenticated;

-- ---------------------------------------------------------------------------
-- Item 7: buy_ink — banker-parameterized amount cap + int4-overflow guard.
-- An absurd amount used to raise a raw 22003 numeric_out_of_range from
-- `amount * price`; now the bank answers with a clean invalid_amount error.
-- The cap is data (bank_parameters), per the banker-controls rule.
-- ---------------------------------------------------------------------------
insert into public.bank_parameters (key, description, value_type, value_integer, min_value_integer) values
  ('buy_ink_max_amount',
   'Largest single buy_ink amount the bank will sell. Must be >= 1 — min_value_integer = 1, enforced by admin_set_parameter (ticket 024 overflow guard; the amount*price product is additionally int4-guarded).',
   'integer', 1000000, 1)
on conflict (key) do nothing;

create or replace function public.buy_ink(
  p_user_id   uuid,
  p_amount    integer,
  p_color_tier text default 'standard'
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_price integer;
  v_max   integer;
  v_total integer;
  v_wallet public.wallets%rowtype;
begin
  -- Identity binding: when a client role calls (auth.uid() set from the JWT),
  -- p_user_id must be the caller's own profile — no client-trusted ownership.
  -- Superuser/service contexts (auth.uid() NULL) bypass this (triggers,
  -- migrations, verification).
  if auth.uid() is not null and p_user_id is distinct from auth.uid() then
    return jsonb_build_object('success', false,
      'error', 'forbidden', 'message', 'may only buy ink for your own profile');
  end if;

  if p_amount is null or p_amount <= 0 then
    return jsonb_build_object('success', false,
      'error', 'invalid_amount', 'message', 'amount must be a positive integer');
  end if;
  if p_color_tier is null or char_length(p_color_tier) not between 1 and 32 then
    return jsonb_build_object('success', false,
      'error', 'invalid_tier', 'message', 'color_tier must be 1-32 characters');
  end if;

  v_price := public.get_bank_parameter_integer('ink_buy_price_tokens');

  -- Ticket 024 item 7: bounded amount (banker knob) + int4-overflow guard on
  -- the product, computed in bigint so the guard itself cannot raise.
  v_max := public.get_bank_parameter_integer('buy_ink_max_amount');
  if v_max is null or p_amount > v_max then
    return jsonb_build_object('success', false,
      'error', 'invalid_amount',
      'message', format('amount exceeds the bank purchase limit (%s)', coalesce(v_max::text, 'unset')));
  end if;
  if v_price is null or v_price <= 0 or p_amount::bigint * v_price::bigint > 2147483647 then
    return jsonb_build_object('success', false,
      'error', 'invalid_amount',
      'message', 'amount too large for the current ink price');
  end if;
  v_total := p_amount * v_price;

  -- Atomic balance guard: the WHERE clause is the check; concurrent buyers
  -- serialize on the row lock, so no overdraft is possible.
  update public.wallets
     set tokens = tokens - v_total,
         ink    = ink + p_amount
   where profile_id = p_user_id
     and tokens >= v_total
  returning * into v_wallet;

  if not found then
    -- Distinguish "no wallet" from "insufficient funds" for the error message;
    -- either way nothing changed (the UPDATE matched no rows).
    if not exists (select 1 from public.wallets where profile_id = p_user_id) then
      return jsonb_build_object('success', false,
        'error', 'wallet_not_found', 'message', 'no wallet for this profile');
    end if;
    return jsonb_build_object('success', false,
      'error', 'insufficient_funds', 'message', 'token balance too low');
  end if;

  insert into public.ledger (profile_id, currency, amount, direction, fee_kind, note)
  values
    (p_user_id, 'token', v_total,   'debit',  'buy',
     format('bought %s ink (%s tier) @ %s tokens each', p_amount, p_color_tier, v_price)),
    (p_user_id, 'ink',   p_amount,  'credit', 'buy',
     format('bought %s ink (%s tier) from the bank', p_amount, p_color_tier));

  return jsonb_build_object('success', true,
    'ink_bought', p_amount,
    'tokens_spent', v_total,
    'price_per_ink', v_price,
    'ink_balance', v_wallet.ink,
    'tokens_balance', v_wallet.tokens);
end;
$$;

-- ---------------------------------------------------------------------------
-- Item 8: get_ledger gains a p_before_id cursor. The 500-row clamp stays (it
-- bounds the response), but pages now walk: pass the smallest id seen so far
-- as p_before_id for the next page. Signature change -> the old
-- (uuid, integer) function is dropped and the new one re-granted (002 grants;
-- authenticated only, identity bound by the RLS-scoped profile_id filter).
-- ---------------------------------------------------------------------------
drop function if exists public.get_ledger(uuid, integer);

create or replace function public.get_ledger(
  p_user_id    uuid,
  p_limit      integer default 50,
  p_before_id  bigint  default null
)
returns jsonb
language plpgsql
stable
security invoker
set search_path = public, pg_temp
as $$
begin
  if p_limit is null then
    p_limit := 50;
  end if;
  p_limit := least(greatest(p_limit, 1), 500); -- clamp; never unbounded

  -- NOTE (ticket 024): the limit must apply to the ROWS, not to the single
  -- aggregate row — 005's `select jsonb_agg(...) ... limit p_limit` never
  -- actually limited anything (the aggregate is one row). Subquery first.
  return coalesce(
    (select jsonb_agg(jsonb_build_object(
              'id', l.id,
              'currency', l.currency,
              'amount', l.amount,
              'direction', l.direction,
              'fee_kind', l.fee_kind,
              'ref_district_id', l.ref_district_id,
              'ref_x', l.ref_x,
              'ref_y', l.ref_y,
              'ref_encounter_id', l.ref_encounter_id,
              'note', l.note,
              'created_at', l.created_at
            ) order by l.id desc)
       from (
         select *
           from public.ledger l
          where l.profile_id = p_user_id
            and (p_before_id is null or l.id < p_before_id) -- cursor page (024)
          order by l.id desc
          limit p_limit
       ) l),
    '[]'::jsonb);
end;
$$;

revoke all on function public.get_ledger(uuid, integer, bigint) from public, anon;
grant execute on function public.get_ledger(uuid, integer, bigint) to authenticated;

-- get_onboarding reads the forfeit-state columns that are no longer publicly
-- granted (CR PR #10 f3): SECURITY DEFINER, with the same in-function
-- identity binding as before. Same response shape; explicit column list.
create or replace function public.get_onboarding(p_user_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  -- Scalars, not a profiles record: INTO-record assigns BY POSITION.
  v_profile_id      uuid;
  v_display_name    text;
  v_home_district   uuid;
  v_base_drawn      integer;
  v_benefits_gone   boolean;
  v_district  public.districts;
  v_wallet    public.wallets;
  v_threshold integer;
  v_cells     integer;
  v_value     integer;
  v_max_color integer;
  rec         record;
  v_progress  integer;
  objectives  jsonb := '[]'::jsonb;
begin
  -- Identity binding (003 pattern); service/superuser contexts bypass.
  if auth.uid() is not null and p_user_id is distinct from auth.uid() then
    return jsonb_build_object('success', false,
      'error', 'forbidden', 'message', 'may only view your own onboarding');
  end if;

  -- Explicit columns: profiles is only column-granted to client roles
  -- (ticket 024 item 6); `select *` would be refused.
  select p.id, p.display_name, p.home_district_id,
         p.home_base_ink_drawn, p.home_base_benefits_forfeited
    into v_profile_id, v_display_name, v_home_district, v_base_drawn, v_benefits_gone
    from public.profiles p
   where p.id = p_user_id;
  if not found then
    return jsonb_build_object('success', false,
      'error', 'profile_not_found', 'message', 'no such profile');
  end if;

  select value_integer into v_threshold
    from public.bank_parameters
   where key = 'home_base_forfeit_ink_threshold' and value_type = 'integer';

  if v_home_district is not null then
    select * into v_district from public.districts where id = v_home_district;

    select count(*)::integer, coalesce(sum(ink_cost), 0)::integer
      into v_cells, v_value
      from public.pixels
     where district_id = v_home_district
       and owner_profile_id = p_user_id;

    select coalesce(max(c), 0)::integer into v_max_color
      from (select count(*) as c
              from public.pixels
             where district_id = v_home_district
               and owner_profile_id = p_user_id
             group by color_hex) per_color;

    for rec in
      select o.id, o.slug, o.title, o.description, o.kind, o.target,
             o.reward_ink, o.reward_tokens, o.display_order,
             po.completed_at
        from public.objectives o
        left join public.player_objectives po
          on po.objective_id = o.id and po.profile_id = p_user_id
       where o.enabled
       order by o.display_order, o.slug
    loop
      v_progress := case rec.kind
        when 'paint_cells_in_base' then v_cells
        when 'single_color_cells_in_base' then v_max_color
        when 'deploy_value_in_base' then v_value
        else 0
      end;

      objectives := objectives || jsonb_build_object(
        'objective_id', rec.id,
        'slug', rec.slug,
        'title', rec.title,
        'description', rec.description,
        'kind', rec.kind,
        'target', rec.target,
        'progress', least(v_progress, rec.target),
        'completed', rec.completed_at is not null,
        'completed_at', rec.completed_at,
        'reward_ink', rec.reward_ink,
        'reward_tokens', rec.reward_tokens);
    end loop;
  end if;

  select * into v_wallet from public.wallets where profile_id = p_user_id;

  return jsonb_build_object('success', true,
    'profile_id', p_user_id,
    'display_name', v_display_name,
    'home_district', case when v_district is not null then jsonb_build_object(
        'id', v_district.id, 'name', v_district.name,
        'size', v_district.size, 'zone_type', v_district.zone_type) end,
    'wallet', case when v_wallet is not null then jsonb_build_object(
        'ink', v_wallet.ink, 'tokens', v_wallet.tokens) end,
    'base_ink_drawn', v_base_drawn,
    'forfeit_threshold', v_threshold,
    'benefits_forfeited', v_benefits_gone,
    'objectives', objectives);
end;
$$;
-- ---------------------------------------------------------------------------
-- Item 2 (cont.): resolve_boss_event, unchanged from 009 except the GUC set
-- above the transform (recreated verbatim otherwise).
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

  -- Ticket 024 item 2 (decision recorded in the track_base_ink_drawn block above): boss deletes/repaints are an attack, not a player reclaim — suppress the home-base forfeiture accounting for this transaction. Transaction-local GUC; reclaim and every other delete path are untouched.
  perform set_config('faucet.boss_event', 'on', true);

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

  -- CR PR #10 f2: the GUC is transaction-local, so turn it back off once the
  -- transform is done — later pixel deletions in the SAME transaction must
  -- still count as forfeitures.
  perform set_config('faucet.boss_event', 'off', true);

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
-- Item 1 (cont.): advance_encounters, unchanged from 009 except each
-- per-encounter resolve is wrapped in an exception handler (defence in depth
-- under the cast-safe commission_progress).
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
    begin
      v_result := public.resolve_commission(v_id);
      if (v_result->>'success')::boolean
         and not coalesce((v_result->>'already_resolved')::boolean, false)
         and (v_result ? 'outcome') then
        v_resolved := v_resolved + 1;
      end if;
    exception when others then
      -- Ticket 024 item 1: one bad encounter must never abort the sweep for
      -- ALL encounters — log and move on; the row stays active and retries.
      raise warning 'encounter sweep: resolve_commission failed for %: %', v_id, sqlerrm;
    end;
  end loop;

  for v_id in
    select id from public.encounters
     where state = 'active' and type = 'boss'
     order by starts_at
  loop
    begin
      v_result := public.resolve_boss_event(v_id);
      if (v_result->>'success')::boolean
         and not coalesce((v_result->>'already_resolved')::boolean, false)
         and (v_result ? 'outcome') then
        v_resolved := v_resolved + 1;
      end if;
    exception when others then
      -- Ticket 024 item 1: one bad encounter must never abort the sweep for
      -- ALL encounters — log and move on; the row stays active and retries.
      raise warning 'encounter sweep: resolve_boss_event failed for %: %', v_id, sqlerrm;
    end;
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
-- CR PR #10 f8 + round-2 R3/R8: admin_set_parameter recreated. (The function
-- ORIGINATES in 003, 20261209120200_bank_wallet_functions.sql — not 005 —
-- and the body DOES change here.) 0 would make accrue_rent raise every sweep
-- or reject all buys, so the two ticket-024 knobs must be >= 1 — enforced
-- generically via the new min_value_integer column (R3), not a hard-coded key
-- list. Same signature, so grants carry.
-- ---------------------------------------------------------------------------
create or replace function public.admin_set_parameter(
  p_admin_id uuid,
  p_key      text,
  p_value    integer
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_old      public.bank_parameters;
  v_new      public.bank_parameters;
begin
  -- Identity binding first (same rationale as buy_ink): a client may only act
  -- as itself, so knowing an admin's uuid grants nothing.
  if auth.uid() is not null and p_admin_id is distinct from auth.uid() then
    return jsonb_build_object('success', false,
      'error', 'forbidden', 'message', 'may only act as your own profile');
  end if;

  -- In-SQL admin check (no client can set is_admin — profiles has no writes).
  if not exists (
    select 1 from public.profiles
     where id = p_admin_id and is_admin
  ) then
    return jsonb_build_object('success', false,
      'error', 'permission_denied', 'message', 'caller is not an admin');
  end if;

  if p_value is null or p_value < 0 then
    return jsonb_build_object('success', false,
      'error', 'invalid_value', 'message', 'value must be a non-negative integer');
  end if;

  select * into v_old from public.bank_parameters where key = p_key;
  if not found then
    return jsonb_build_object('success', false,
      'error', 'unknown_parameter', 'message', format('no parameter named %s', p_key));
  end if;
  if v_old.value_type <> 'integer' then
    return jsonb_build_object('success', false,
      'error', 'wrong_value_type',
      'message', format('parameter % is numeric-typed; integer-only admin RPC', p_key));
  end if;

  -- CR PR #10 f8 + round-2 R3: per-knob integer floor, as data. The two 024
  -- knobs are consumed as strict positives (0 is a configuration fault, not an
  -- "off" switch); min_value_integer defaults to 0 for every other knob, so
  -- the old non-negative rule is just floor = 0. Future strict-positive knobs
  -- need a seed edit, not a code edit.
  if p_value < v_old.min_value_integer then
    return jsonb_build_object('success', false,
      'error', 'invalid_value',
      'message', format('parameter %s must be at least %s', p_key, v_old.min_value_integer));
  end if;

  update public.bank_parameters
     set value_integer = p_value,
         updated_by    = p_admin_id
   where key = p_key
  returning * into v_new;

  insert into public.admin_audit_log
    (admin_id, action_type, target_type, target_id, description)
  values
    (p_admin_id, 'set_parameter', 'bank_parameter', p_key,
     format('%s: %s -> %s', p_key, v_old.value_integer, v_new.value_integer));

  return jsonb_build_object('success', true,
    'key', p_key,
    'old_value', v_old.value_integer,
    'new_value', v_new.value_integer);
end;
$$;
