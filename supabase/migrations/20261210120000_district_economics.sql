-- ============================================================================
-- Ticket 021 — District economics: bank-managed per-district rules.
-- Sources: docs/design/ui-and-map-direction.md §10–§11 (authoritative),
-- concept.md principle 13 (banker controls are parameters — here, per district).
--
-- Decision locked 2026-12-10: EVERY economic parameter is district-bound and
-- edited from the bank panel. NULL on a district column = "inherit the global
-- bank_parameters fallback" (constraint: keep existing globals as fallbacks).
--
-- Ground rules honored here:
--   * Integer math only — every new column is an integer or a jsonb tiers
--     list of integers; discount/tax math stays floor-integer, never float.
--   * Server-authoritative: place/reclaim/rent read the district row inside
--     their existing SECURITY DEFINER RPCs; the bank edits through a new
--     audited admin RPC (admin_set_district_econ) — no client writes.
--   * Extend, don't rewrite: the 003 two-arg compute_tax stays for callers
--     without a district; a new three-arg overload resolves district rates
--     with global fallback. place_pixel/reclaim_pixel/accrue_rent are
--     create-or-replace rewrites keeping their contracts + result shapes
--     (additive fields only).
--
-- COLUMN SEMANTICS:
--   pixel_cost       ink charged per placement (fallback: pixel_ink_cost)
--   reclaim_cost     flat ink fee charged on reclaim, on top of reclaim tax
--                    (fallback: none — NULL means no fee; reclaim still
--                    refunds the pixel's recorded ink cost per 004)
--   place_tax_pct    percent tax on placement cost  (fallback: place_tax_percent)
--   reclaim_tax_pct  percent tax on the reclaimed ink (fallback: reclaim_tax_percent)
--   rent_yield_pct   percent yield on deployed ink value per window
--                    (fallback: rent_yield_percent)
--   volume_discount  jsonb { "tiers": [ { "at_least": N, "discount_pct": P } ] }
--                    or NULL = off (the decided default). Tier applies when the
--                    player already owns >= N pixels IN THIS DISTRICT; the
--                    discount reduces the pixel cost by floor-integer math and
--                    never takes the cost below 1 (paid pixels are never free).
--
-- SEED NUMBERS (documented per ticket task 1; all still banker-tunable rows):
--   * MVP Plaza (the only seeded district, zone_type 'public' — the "mid/
--     downtown" case): pixel_cost 2, place_tax_pct 5, reclaim_tax_pct 5,
--     rent_yield_pct 1, reclaim_cost NULL (fee off), volume_discount NULL
--     (off by default — locked decision).
--   * Home-base districts are generated at signup with NULL economics, so
--     they inherit the globals: pixel cost 1 (cheap), place/reclaim tax 5%,
--     rent yield 1% — "home cheap, others mid" holds via fallback vs override
--     without hard-coding rates in sign_up code (principle 13).
-- ============================================================================

-- ---------------------------------------------------------------------------
-- Per-district economic columns (NULL = inherit global fallback).
-- ---------------------------------------------------------------------------
alter table public.districts
  add column pixel_cost      integer check (pixel_cost is null or pixel_cost >= 0),
  add column reclaim_cost    integer check (reclaim_cost is null or reclaim_cost >= 0),
  add column place_tax_pct   integer check (place_tax_pct is null or place_tax_pct between 0 and 100),
  add column reclaim_tax_pct integer check (reclaim_tax_pct is null or reclaim_tax_pct between 0 and 100),
  add column rent_yield_pct  integer check (rent_yield_pct is null or rent_yield_pct >= 0),
  add column volume_discount jsonb;

-- Shape guard for volume_discount: NULL (off) or
-- { tiers: [ { at_least: int >= 1, discount_pct: int 0..100 }, ... ] },
-- 1..10 tiers. CHECK constraints cannot contain subqueries, so the shape
-- lives in an immutable helper — the constraint and admin_set_district_econ
-- both call it (single source of truth; the RPC re-validates authoritatively,
-- the constraint keeps the invariant at the schema level — defence in depth).
create or replace function public.valid_volume_discount_shape(p jsonb)
returns boolean
language plpgsql
immutable
set search_path = public, pg_temp
as $$
declare
  tier jsonb;
begin
  if p is null then
    return true; -- off
  end if;
  if jsonb_typeof(p) <> 'object' then
    return false;
  end if;
  if jsonb_typeof(p -> 'tiers') <> 'array' then
    return false;
  end if;
  if jsonb_array_length(p -> 'tiers') not between 1 and 10 then
    return false;
  end if;
  for tier in
    select * from jsonb_array_elements(p -> 'tiers')
  loop
    if jsonb_typeof(tier) <> 'object' then
      return false;
    end if;
    if tier ->> 'at_least' is null or tier ->> 'at_least' !~ '^[0-9]+$' then
      return false;
    end if;
    if (tier ->> 'at_least')::bigint < 1 or (tier ->> 'at_least')::bigint > 2147483647 then
      return false;
    end if;
    if tier ->> 'discount_pct' is null or tier ->> 'discount_pct' !~ '^[0-9]+$' then
      return false;
    end if;
    if (tier ->> 'discount_pct')::integer not between 0 and 100 then
      return false;
    end if;
  end loop;
  return true;
end;
$$;

alter table public.districts
  add constraint districts_volume_discount_shape
  check (public.valid_volume_discount_shape(volume_discount));

-- 014 hygiene: anon gets no EXECUTE on new public functions. The constraint
-- is evaluated for writers only — districts are written by SECURITY DEFINER
-- RPCs owned by postgres (and migrations), never by anon.
revoke execute on function public.valid_volume_discount_shape(jsonb) from public, anon;

-- ---------------------------------------------------------------------------
-- Seeds (see header): MVP Plaza gets explicit mid-tier economics; home bases
-- (generated at signup) stay NULL = cheap global fallback.
-- ---------------------------------------------------------------------------
update public.districts
   set pixel_cost      = 2,
       place_tax_pct   = 5,
       reclaim_tax_pct = 5,
       rent_yield_pct  = 1
 where name = 'MVP Plaza';

-- ---------------------------------------------------------------------------
-- district_rates(p_district_id) — resolved per-district rates for reads:
-- the bank panel, commit previews and tooltips all show these. SECURITY
-- INVOKER on purpose (005 pattern): districts + bank_parameters are public-
-- read by design (transparency), RLS does the scoping; bank parameters are
-- read directly (get_bank_parameter_integer is revoked from client roles).
-- ---------------------------------------------------------------------------
create or replace function public.district_rates(p_district_id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = public, pg_temp
as $$
declare
  v_d            public.districts;
  v_g_pixel      integer;
  v_g_place      integer;
  v_g_reclaim    integer;
  v_g_yield      integer;
begin
  select * into v_d from public.districts where id = p_district_id;
  if not found then
    return jsonb_build_object('success', false,
      'error', 'district_not_found', 'message', 'no such district');
  end if;

  select value_integer into v_g_pixel
    from public.bank_parameters
   where key = 'pixel_ink_cost' and value_type = 'integer';
  select value_integer into v_g_place
    from public.bank_parameters
   where key = 'place_tax_percent' and value_type = 'integer';
  select value_integer into v_g_reclaim
    from public.bank_parameters
   where key = 'reclaim_tax_percent' and value_type = 'integer';
  select value_integer into v_g_yield
    from public.bank_parameters
   where key = 'rent_yield_percent' and value_type = 'integer';

  return jsonb_build_object(
    'success', true,
    'district_id', p_district_id,
    'name', v_d.name,
    -- effective (district value when set, else global fallback)
    'pixel_cost',      coalesce(v_d.pixel_cost, v_g_pixel),
    'reclaim_cost',    coalesce(v_d.reclaim_cost, 0),
    'place_tax_pct',   coalesce(v_d.place_tax_pct, v_g_place),
    'reclaim_tax_pct', coalesce(v_d.reclaim_tax_pct, v_g_reclaim),
    'rent_yield_pct',  coalesce(v_d.rent_yield_pct, v_g_yield),
    'volume_discount', v_d.volume_discount, -- null = off
    -- which fields the district sets itself (bank panel display)
    'district_set', jsonb_build_object(
      'pixel_cost',      v_d.pixel_cost is not null,
      'reclaim_cost',    v_d.reclaim_cost is not null,
      'place_tax_pct',   v_d.place_tax_pct is not null,
      'reclaim_tax_pct', v_d.reclaim_tax_pct is not null,
      'rent_yield_pct',  v_d.rent_yield_pct is not null,
      'volume_discount', v_d.volume_discount is not null),
    -- the global fallbacks, for "inheriting" display
    'global', jsonb_build_object(
      'pixel_ink_cost', v_g_pixel,
      'place_tax_percent', v_g_place,
      'reclaim_tax_percent', v_g_reclaim,
      'rent_yield_percent', v_g_yield));
end;
$$;

-- CR fix (2026-12-11): anon revoked — the RPC also exposes the global
-- fallback values, which are bank-side data. Session-scoped callers
-- (authenticated) and the service role keep access for commit previews.
revoke all on function public.district_rates(uuid) from public;
grant execute on function public.district_rates(uuid) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- compute_tax(amount, kind, district_id) — ticket 021 overload.
-- Percent resolution: district column when set, else the global parameter
-- (the 003 two-arg function keeps working for district-less callers).
-- Same integer floor division, same error behavior. SECURITY DEFINER (012
-- pattern): the global fallback goes through get_bank_parameter_integer,
-- which is revoked from client roles.
-- ---------------------------------------------------------------------------
create or replace function public.compute_tax(
  p_amount       integer,
  p_kind         text,
  p_district_id  uuid
)
returns integer
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_percent integer;
begin
  if p_amount < 0 then
    raise exception 'compute_tax: amount must be non-negative, got %', p_amount;
  end if;

  select case p_kind
           when 'place'   then place_tax_pct
           when 'reclaim' then reclaim_tax_pct
         end
    into v_percent
    from public.districts
   where id = p_district_id;

  if not found then
    raise exception 'compute_tax: no such district %', p_district_id;
  end if;
  if v_percent is null then
    if p_kind = 'place' then
      v_percent := public.get_bank_parameter_integer('place_tax_percent');
    elsif p_kind = 'reclaim' then
      v_percent := public.get_bank_parameter_integer('reclaim_tax_percent');
    else
      raise exception 'compute_tax: unknown tax kind %', p_kind;
    end if;
  end if;

  return p_amount * v_percent / 100; -- integer floor division
end;
$$;

revoke all on function public.compute_tax(integer, text, uuid) from public, anon;
grant execute on function public.compute_tax(integer, text, uuid) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- place_pixel — rewrite: reads the district's pixel_cost (global fallback),
-- applies the district volume-discount rule (tier by pixels the owner already
-- holds IN THIS DISTRICT), and taxes at the district place_tax_pct.
-- Contract and result shape unchanged; additive fields: 'base_pixel_cost'
-- and 'discount_pct' (null when no tier applied).
-- ---------------------------------------------------------------------------
create or replace function public.place_pixel(
  p_user_id     uuid,
  p_district_id uuid,
  p_x           integer,
  p_y           integer,
  p_color_hex   text
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_district   public.districts;
  v_base_cost  integer;
  v_cost       integer;
  v_disc_pct   integer;
  v_placed     integer;
  v_tax        integer;
  v_needed     integer;
  v_wallet     public.wallets;
  v_existing   public.pixels;
  v_version    bigint;
  v_balance    integer;
begin
  -- Identity binding (003 pattern): a client may only place as itself.
  if auth.uid() is not null and p_user_id is distinct from auth.uid() then
    return jsonb_build_object('success', false,
      'error', 'forbidden', 'message', 'may only place pixels for your own profile');
  end if;

  -- Color: well-formed hex, and never black/white for players (principle 11).
  if p_color_hex is null or p_color_hex !~ '^[0-9A-Fa-f]{6}$' then
    return jsonb_build_object('success', false,
      'error', 'invalid_color', 'message', 'color_hex must be 6 hex characters');
  end if;
  if lower(p_color_hex) in ('000000', 'ffffff') then
    return jsonb_build_object('success', false,
      'error', 'reserved_color', 'message', 'black and white are reserved for the banker');
  end if;

  select * into v_district from public.districts where id = p_district_id;
  if not found then
    return jsonb_build_object('success', false,
      'error', 'district_not_found', 'message', 'no such district');
  end if;

  -- Bounds: grid size is a district row value, never a code constant (§4).
  if p_x is null or p_y is null or p_x < 0 or p_y < 0
     or p_x >= v_district.size or p_y >= v_district.size then
    return jsonb_build_object('success', false,
      'error', 'out_of_bounds',
      'message', format('cell (%s,%s) is outside the %sx%s district',
                        p_x, p_y, v_district.size, v_district.size));
  end if;

  -- Per-district cost: district column when set, else the global parameter.
  v_base_cost := coalesce(
    v_district.pixel_cost,
    public.get_bank_parameter_integer('pixel_ink_cost'));

  -- Volume discount (district rule, default off): the best eligible tier is
  -- the one with the highest discount_pct whose at_least the owner has
  -- already met WITHIN THIS DISTRICT. Integer floor reduction, and a paid
  -- pixel never drops below 1 ink (pixels.ink_cost > 0 invariant).
  select count(*) into v_placed
    from public.pixels
   where district_id = p_district_id and owner_profile_id = p_user_id;

  -- Overlapping tiers resolve to the highest applicable discount.
  select max((tier ->> 'discount_pct')::integer) into v_disc_pct
    from jsonb_array_elements(coalesce(v_district.volume_discount -> 'tiers', '[]'::jsonb)) as tier
   where (tier ->> 'at_least')::bigint <= v_placed;

  v_cost := v_base_cost;
  if v_disc_pct is not null and v_disc_pct > 0 and v_base_cost >= 1 then
    v_cost := v_base_cost - v_base_cost * v_disc_pct / 100;
    if v_cost < 1 then
      v_cost := 1;
    end if;
  end if;

  -- District tax rate (global fallback inside the overload).
  v_tax    := public.compute_tax(v_cost, 'place', p_district_id);
  v_needed := v_cost + v_tax;

  -- Atomic balance guard: concurrent deploys serialize on the wallet row.
  update public.wallets
     set ink = ink - v_needed
   where profile_id = p_user_id
     and ink >= v_needed
  returning * into v_wallet;

  if not found then
    if not exists (select 1 from public.wallets where profile_id = p_user_id) then
      return jsonb_build_object('success', false,
        'error', 'wallet_not_found', 'message', 'no wallet for this profile');
    end if;
    return jsonb_build_object('success', false,
      'error', 'insufficient_ink',
      'message', format('need %s ink (%s cost + %s tax)', v_needed, v_cost, v_tax));
  end if;

  -- Ledger: ink deployment + tax (tax row only when > 0 — ledger forbids 0).
  insert into public.ledger
    (profile_id, currency, amount, direction, fee_kind, ref_district_id, ref_x, ref_y, note)
  values
    (p_user_id, 'ink', v_cost, 'debit', 'place_tax',
     p_district_id, p_x, p_y,
     format('deployed %s ink at (%s,%s)', v_cost, p_x, p_y));

  if v_tax > 0 then
    insert into public.ledger
      (profile_id, currency, amount, direction, fee_kind, ref_district_id, ref_x, ref_y, note)
    values
      (p_user_id, 'ink', v_tax, 'debit', 'place_tax',
       p_district_id, p_x, p_y, 'placement tax on deployment');
  end if;

  -- Occupancy: empty cell, or self-owned (repaint). Other-owned -> refund.
  select * into v_existing
    from public.pixels
   where district_id = p_district_id and x = p_x and y = p_y
     for update;

  if found and v_existing.owner_profile_id <> p_user_id then
    v_balance := public.refund_failed_placement(
      p_user_id, p_district_id, p_x, p_y, v_cost, v_tax);
    select pixel_version into v_version from public.districts where id = p_district_id;
    return jsonb_build_object('success', false,
      'error', 'cell_occupied',
      'message', 'that cell belongs to another player — ink and tax refunded',
      'refunded_ink', v_cost, 'refunded_tax', v_tax, 'ink_balance', v_balance);
  elsif found then
    -- Own cell: repaint — charge again, bump the per-cell version.
    update public.pixels
       set color_hex  = p_color_hex,
           owner_profile_id = p_user_id,
           version    = version + 1,
           placed_at  = now()
     where district_id = p_district_id and x = p_x and y = p_y;
  else
    begin
      insert into public.pixels
        (district_id, x, y, color_hex, owner_profile_id, ink_cost)
      values
        (p_district_id, p_x, p_y, p_color_hex, p_user_id, v_cost);
    exception when unique_violation then
      -- Lost the race: another transaction committed this cell first
      -- (concept §4a case 1). Ourselves? repaint; otherwise refund.
      select owner_profile_id into v_existing.owner_profile_id
        from public.pixels
       where district_id = p_district_id and x = p_x and y = p_y;
      if v_existing.owner_profile_id <> p_user_id then
        v_balance := public.refund_failed_placement(
          p_user_id, p_district_id, p_x, p_y, v_cost, v_tax);
        select pixel_version into v_version from public.districts where id = p_district_id;
        return jsonb_build_object('success', false,
          'error', 'cell_occupied',
          'message', 'that cell belongs to another player — ink and tax refunded',
          'refunded_ink', v_cost, 'refunded_tax', v_tax, 'ink_balance', v_balance);
      end if;
      update public.pixels
         set color_hex  = p_color_hex,
             owner_profile_id = p_user_id,
             version    = version + 1,
             placed_at  = now()
       where district_id = p_district_id and x = p_x and y = p_y;
    end;
  end if;

  select pixel_version into v_version from public.districts where id = p_district_id;

  return jsonb_build_object('success', true,
    'x', p_x, 'y', p_y, 'color_hex', p_color_hex,
    'ink_spent', v_cost, 'tax', v_tax,
    'base_pixel_cost', v_base_cost,
    'discount_pct', v_disc_pct,
    'ink_balance', v_wallet.ink,
    'version', v_version);
end;
$$;

-- ---------------------------------------------------------------------------
-- reclaim_pixel — rewrite: district reclaim_tax_pct (global fallback via the
-- compute_tax overload) plus the district's flat reclaim_cost fee when set.
-- The refund itself is still the pixel's RECORDED ink cost (004 anti-exploit
-- invariant, unchanged). Contract unchanged; additive result field 'fee'.
-- ---------------------------------------------------------------------------
create or replace function public.reclaim_pixel(
  p_user_id     uuid,
  p_district_id uuid,
  p_x           integer,
  p_y           integer
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_pixel    public.pixels;
  v_district public.districts;
  v_amount   integer;
  v_tax      integer;
  v_fee      integer;
  v_wallet   public.wallets;
  v_version  bigint;
begin
  -- Identity binding (003 pattern).
  if auth.uid() is not null and p_user_id is distinct from auth.uid() then
    return jsonb_build_object('success', false,
      'error', 'forbidden', 'message', 'may only reclaim from your own profile');
  end if;

  select * into v_pixel
    from public.pixels
   where district_id = p_district_id and x = p_x and y = p_y
     for update;

  if not found then
    return jsonb_build_object('success', false,
      'error', 'pixel_not_found', 'message', 'that cell is empty');
  end if;
  if v_pixel.owner_profile_id <> p_user_id then
    return jsonb_build_object('success', false,
      'error', 'not_your_pixel', 'message', 'that pixel belongs to another player');
  end if;

  select * into v_district from public.districts where id = p_district_id;

  v_amount := v_pixel.ink_cost;
  v_tax    := public.compute_tax(v_amount, 'reclaim', p_district_id);
  v_fee    := coalesce(v_district.reclaim_cost, 0);

  -- Guard against a (misconfigured) district reclaim tax/fee that eats the
  -- whole refund.
  update public.wallets
     set ink = ink + v_amount - v_tax - v_fee
   where profile_id = p_user_id
     and ink + v_amount - v_tax - v_fee >= 0
  returning * into v_wallet;

  if not found then
    return jsonb_build_object('success', false,
      'error', 'reclaim_tax_exceeds_value',
      'message', 'reclaim tax/fee exceeds the refunded ink — ask the banker to retune');
  end if;

  -- Ledger: ink back (refund) + reclaim tax + district fee (rows only when
  -- > 0 — the ledger CHECK forbids zero amounts).
  insert into public.ledger
    (profile_id, currency, amount, direction, fee_kind, ref_district_id, ref_x, ref_y, note)
  values
    (p_user_id, 'ink', v_amount, 'credit', 'refund',
     p_district_id, p_x, p_y, format('reclaimed %s ink from (%s,%s)', v_amount, p_x, p_y));

  if v_tax > 0 then
    insert into public.ledger
      (profile_id, currency, amount, direction, fee_kind, ref_district_id, ref_x, ref_y, note)
    values
      (p_user_id, 'ink', v_tax, 'debit', 'reclaim_tax',
       p_district_id, p_x, p_y, 'reclaim tax on returned ink');
  end if;

  if v_fee > 0 then
    insert into public.ledger
      (profile_id, currency, amount, direction, fee_kind, ref_district_id, ref_x, ref_y, note)
    values
      (p_user_id, 'ink', v_fee, 'debit', 'reclaim_tax',
       p_district_id, p_x, p_y, format('district reclaim fee on (%s,%s)', p_x, p_y));
  end if;

  delete from public.pixels
   where district_id = p_district_id and x = p_x and y = p_y;
  -- (pixels_bump_district_version trigger bumps the tile version)

  select pixel_version into v_version from public.districts where id = p_district_id;

  return jsonb_build_object('success', true,
    'x', p_x, 'y', p_y,
    'ink_received', v_amount, 'tax', v_tax, 'fee', v_fee,
    'ink_balance', v_wallet.ink,
    'version', v_version);
end;
$$;

-- ---------------------------------------------------------------------------
-- accrue_rent — rewrite of the settlement loop only: rent is now computed
-- PER DISTRICT at that district's rent_yield_pct (global fallback), then
-- summed per owner. Everything else (window idempotency, advisory lock,
-- treasury guard, per-profile aggregate ledger rows, skip-and-log shortfalls)
-- is unchanged from 005. The floor is applied per district per window — the
-- same granularity the bank panel edits.
-- ---------------------------------------------------------------------------
create or replace function public.accrue_rent()
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_interval  integer;
  v_window_end   timestamptz;
  v_window_start timestamptz;
  v_remaining integer;
  v_total_paid integer := 0;
  v_paid       integer := 0;
  v_skipped    integer := 0;
  rec          record;
begin
  -- Serialize concurrent runs before anything else (cheap: one lock row).
  perform pg_advisory_xact_lock(hashtext('faucet_rent_accrual'));

  v_interval := public.get_bank_parameter_integer('rent_accrual_interval_minutes');
  if v_interval <= 0 then
    raise exception 'rent_accrual_interval_minutes must be positive, got %', v_interval;
  end if;

  -- Epoch-aligned window boundaries for the current interval. Settle the
  -- LAST COMPLETED window: [start, end) where end = floor(now) rounded down
  -- to an interval bucket. The partial window in progress is not paid.
  v_window_end   := to_timestamp(
    floor(extract(epoch from now()) / (v_interval * 60)) * (v_interval * 60));
  v_window_start := v_window_end - make_interval(mins => v_interval);

  -- Idempotency (005): this window may already be settled — never re-pay.
  if exists (select 1 from public.rent_periods where window_start = v_window_start) then
    return jsonb_build_object('success', true, 'already_processed', true,
      'window_start', v_window_start, 'window_end', v_window_end);
  end if;

  -- Lock the treasury for the whole run: v_remaining is authoritative until
  -- commit, and the guarded UPDATE below can therefore never overdraw.
  select tokens into v_remaining
    from public.bank_treasury where id
    for update;

  for rec in
    -- Per (owner, district): deployed value and that district's yield.
    -- Per district: integer floor rent, THEN summed per owner — the district
    -- is the settlement unit the banker edits; the ledger row stays the 005
    -- per-owner aggregate (ledger noise invariant, 005 DESIGN NOTES).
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
      v_skipped := v_skipped + 1;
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

    v_remaining  := v_remaining - rec.rent;
    v_total_paid := v_total_paid + rec.rent;
    v_paid       := v_paid + 1;
  end loop;

  if v_total_paid > 0 then
    -- Treasury drawdown — guard re-asserted even though the lock makes it
    -- provably safe (defence in depth; the CHECK forbids negative anyway).
    update public.bank_treasury
       set tokens = tokens - v_total_paid
     where id and tokens >= v_total_paid;

    -- Bank-side ledger row (profile_id NULL = bank-side movement, 002
    -- convention): rent rows "reference the treasury" via this payout row.
    insert into public.ledger
      (profile_id, currency, amount, direction, fee_kind, note)
    values
      (null, 'token', v_total_paid, 'debit', 'rent',
       format('treasury rent payout for window %s..%s (%s profiles paid)',
              v_window_start, v_window_end, v_paid));
  end if;

  insert into public.rent_periods
    (window_start, window_end, total_paid, profiles_paid, profiles_skipped)
  values
    (v_window_start, v_window_end, v_total_paid, v_paid, v_skipped);

  return jsonb_build_object('success', true, 'already_processed', false,
    'window_start', v_window_start, 'window_end', v_window_end,
    'total_paid', v_total_paid, 'profiles_paid', v_paid,
    'profiles_skipped', v_skipped, 'treasury_remaining', v_remaining);
end;
$$;

-- ---------------------------------------------------------------------------
-- get_income_summary — estimate is now district-aware: sum over the player's
-- districts of floor(value_d * yield_d * 1440 / (interval * 100)). 'rent_yield_
-- percent' in the response stays the GLOBAL fallback for display compat.
-- ---------------------------------------------------------------------------
create or replace function public.get_income_summary(p_user_id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = public, pg_temp
as $$
declare
  v_pixels   bigint;
  v_value    integer;
  v_yield    integer;
  v_interval integer;
  v_lifetime integer;
  v_recent   jsonb;
  v_estimate integer;
begin
  -- Identity binding (003 pattern): a client may only summarize its own
  -- income. Superuser/service contexts (auth.uid() NULL) bypass.
  if auth.uid() is not null and p_user_id is distinct from auth.uid() then
    return jsonb_build_object('success', false,
      'error', 'forbidden', 'message', 'may only view your own income');
  end if;

  select count(*), coalesce(sum(ink_cost), 0)
    into v_pixels, v_value
    from public.pixels
   where owner_profile_id = p_user_id;

  select value_integer into v_yield
    from public.bank_parameters
   where key = 'rent_yield_percent' and value_type = 'integer';
  select value_integer into v_interval
    from public.bank_parameters
   where key = 'rent_accrual_interval_minutes' and value_type = 'integer';

  if v_yield is null or v_interval is null or v_interval <= 0 then
    return jsonb_build_object('success', false,
      'error', 'rent_not_configured',
      'message', 'rent yield/interval parameters are missing or invalid');
  end if;

  -- District-aware estimate: per district the effective yield (district
  -- column, else the global parameter read directly — public-read by design).
  select coalesce(sum(t.per_day), 0)::integer into v_estimate
    from (
      select floor(
               sum(p.ink_cost)
               * coalesce(dist.rent_yield_pct,
                          (select value_integer from public.bank_parameters
                            where key = 'rent_yield_percent' and value_type = 'integer'))
               * 1440 / (v_interval * 100)
             )::integer as per_day
        from public.pixels p
        join public.districts dist on dist.id = p.district_id
       where p.owner_profile_id = p_user_id
       group by p.district_id, dist.rent_yield_pct
    ) t;

  select coalesce(sum(amount), 0) into v_lifetime
    from public.ledger
   where profile_id = p_user_id and fee_kind = 'rent' and direction = 'credit';

  select coalesce(jsonb_agg(jsonb_build_object(
              'id', l.id,
              'amount', l.amount,
              'note', l.note,
              'created_at', l.created_at) order by l.id desc), '[]'::jsonb)
    into v_recent
    from (select * from public.ledger
           where profile_id = p_user_id and fee_kind = 'rent'
             and direction = 'credit'
           order by id desc limit 10) l;

  return jsonb_build_object('success', true,
    'profile_id', p_user_id,
    'deployed_pixels', v_pixels,
    'deployed_value', v_value,
    'rent_yield_percent', v_yield,
    'accrual_interval_minutes', v_interval,
    'estimated_rent_per_day', v_estimate,
    'lifetime_rent_tokens', v_lifetime,
    'recent_rent', v_recent);
end;
$$;

-- ---------------------------------------------------------------------------
-- admin_set_district_econ — the bank panel's per-district rule editor.
-- In-SQL admin check + identity binding (003 pattern), full validation
-- (integer-only, ranges, tiers shape), audit-log row, NULL clears a field
-- back to the global fallback. Integer columns accept null = clear.
-- ---------------------------------------------------------------------------
create or replace function public.admin_set_district_econ(
  p_admin_id        uuid,
  p_district_id     uuid,
  p_pixel_cost      integer,
  p_reclaim_cost    integer,
  p_place_tax_pct   integer,
  p_reclaim_tax_pct integer,
  p_rent_yield_pct  integer,
  p_volume_discount jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_old public.districts;
  v_new public.districts;
begin
  -- Identity binding first (003 rationale): knowing an admin uuid grants
  -- nothing.
  if auth.uid() is not null and p_admin_id is distinct from auth.uid() then
    return jsonb_build_object('success', false,
      'error', 'forbidden', 'message', 'may only act as your own profile');
  end if;

  -- In-SQL admin check (003 pattern).
  if not exists (
    select 1 from public.profiles
     where id = p_admin_id and is_admin
  ) then
    return jsonb_build_object('success', false,
      'error', 'permission_denied', 'message', 'caller is not an admin');
  end if;

  select * into v_old from public.districts where id = p_district_id;
  if not found then
    return jsonb_build_object('success', false,
      'error', 'district_not_found', 'message', 'no such district');
  end if;

  -- Validation: integer columns are null (clear -> global fallback) or in
  -- range; money/percents must be integers (they are, by column type).
  if p_pixel_cost is not null and p_pixel_cost < 0 then
    return jsonb_build_object('success', false,
      'error', 'invalid_value', 'message', 'pixel_cost must be null or a non-negative integer');
  end if;
  if p_reclaim_cost is not null and p_reclaim_cost < 0 then
    return jsonb_build_object('success', false,
      'error', 'invalid_value', 'message', 'reclaim_cost must be null or a non-negative integer');
  end if;
  if p_place_tax_pct is not null and p_place_tax_pct not between 0 and 100 then
    return jsonb_build_object('success', false,
      'error', 'invalid_value', 'message', 'place_tax_pct must be null or 0-100');
  end if;
  if p_reclaim_tax_pct is not null and p_reclaim_tax_pct not between 0 and 100 then
    return jsonb_build_object('success', false,
      'error', 'invalid_value', 'message', 'reclaim_tax_pct must be null or 0-100');
  end if;
  if p_rent_yield_pct is not null and p_rent_yield_pct < 0 then
    return jsonb_build_object('success', false,
      'error', 'invalid_value', 'message', 'rent_yield_pct must be null or a non-negative integer');
  end if;

  -- Volume discount: null = off; otherwise { tiers: [ {at_least, discount_pct} ] }
  -- via the shared shape helper (the schema CHECK enforces the same function —
  -- authoritative re-validation before the write, with a friendly error).
  if not public.valid_volume_discount_shape(p_volume_discount) then
    return jsonb_build_object('success', false,
      'error', 'invalid_volume_discount',
      'message', 'volume_discount must be null or { tiers: [1-10 entries of at_least >= 1, discount_pct 0-100] }');
  end if;

  update public.districts
     set pixel_cost      = p_pixel_cost,
         reclaim_cost    = p_reclaim_cost,
         place_tax_pct   = p_place_tax_pct,
         reclaim_tax_pct = p_reclaim_tax_pct,
         rent_yield_pct  = p_rent_yield_pct,
         volume_discount = p_volume_discount
   where id = p_district_id
  returning * into v_new;

  insert into public.admin_audit_log
    (admin_id, action_type, target_type, target_id, description)
  values
    (p_admin_id, 'set_district_econ', 'district', p_district_id::text,
     format('%s: pixel_cost %s->%s, reclaim_cost %s->%s, place_tax %s->%s, '
            || 'reclaim_tax %s->%s, rent_yield %s->%s, volume_discount %s->%s',
            v_old.name,
            v_old.pixel_cost, v_new.pixel_cost,
            v_old.reclaim_cost, v_new.reclaim_cost,
            v_old.place_tax_pct, v_new.place_tax_pct,
            v_old.reclaim_tax_pct, v_new.reclaim_tax_pct,
            v_old.rent_yield_pct, v_new.rent_yield_pct,
            v_old.volume_discount, v_new.volume_discount));

  return jsonb_build_object('success', true,
    'district_id', p_district_id,
    'pixel_cost', v_new.pixel_cost,
    'reclaim_cost', v_new.reclaim_cost,
    'place_tax_pct', v_new.place_tax_pct,
    'reclaim_tax_pct', v_new.reclaim_tax_pct,
    'rent_yield_pct', v_new.rent_yield_pct,
    'volume_discount', v_new.volume_discount);
end;
$$;

-- ---------------------------------------------------------------------------
-- admin_issue_ink(admin_id, profile_id, amount, color_hex, note) — the bank
-- panel's ink issuance with an ARBITRARY colour (decided 2026-12-10: any
-- colour, not just palette entries; the colour-properties registry is phase
-- 2, so the colour rides in the ledger note for now). Banker may issue
-- black/white too (the reserved-colour rule binds PLAYERS only, principle 11).
-- Credits the wallet, writes an 'admin_adjust' ledger row (fee kind already
-- in the 005 CHECK list), audited.
-- ---------------------------------------------------------------------------
create or replace function public.admin_issue_ink(
  p_admin_id   uuid,
  p_profile_id uuid,
  p_amount     integer,
  p_color_hex  text,
  p_note       text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_wallet public.wallets;
begin
  -- Identity binding (003 pattern).
  if auth.uid() is not null and p_admin_id is distinct from auth.uid() then
    return jsonb_build_object('success', false,
      'error', 'forbidden', 'message', 'may only act as your own profile');
  end if;

  -- In-SQL admin check (003 pattern).
  if not exists (
    select 1 from public.profiles
     where id = p_admin_id and is_admin
  ) then
    return jsonb_build_object('success', false,
      'error', 'permission_denied', 'message', 'caller is not an admin');
  end if;

  if p_profile_id is null
     or not exists (select 1 from public.profiles where id = p_profile_id) then
    return jsonb_build_object('success', false,
      'error', 'profile_not_found', 'message', 'no such profile');
  end if;

  if p_amount is null or p_amount <= 0 then
    return jsonb_build_object('success', false,
      'error', 'invalid_amount', 'message', 'amount must be a positive integer');
  end if;

  if p_color_hex is null or p_color_hex !~ '^[0-9A-Fa-f]{6}$' then
    return jsonb_build_object('success', false,
      'error', 'invalid_color', 'message', 'color_hex must be 6 hex characters');
  end if;

  update public.wallets
     set ink = ink + p_amount
   where profile_id = p_profile_id
  returning * into v_wallet;

  if not found then
    return jsonb_build_object('success', false,
      'error', 'wallet_not_found', 'message', 'no wallet for this profile');
  end if;

  insert into public.ledger
    (profile_id, currency, amount, direction, fee_kind, note)
  values
    (p_profile_id, 'ink', p_amount, 'credit', 'admin_adjust',
     format('banker issued %s %s-colour ink%s',
            p_amount, lower(p_color_hex),
            coalesce(' — ' || btrim(p_note), '')));

  insert into public.admin_audit_log
    (admin_id, action_type, target_type, target_id, description)
  values
    (p_admin_id, 'issue_ink', 'profile', p_profile_id::text,
     format('issued %s ink (colour %s)%s',
            p_amount, lower(p_color_hex),
            coalesce(' — ' || btrim(p_note), '')));

  return jsonb_build_object('success', true,
    'profile_id', p_profile_id,
    'ink_issued', p_amount,
    'color_hex', lower(p_color_hex),
    'ink_balance', v_wallet.ink);
end;
$$;

-- ---------------------------------------------------------------------------
-- Grants (003/012 pattern — Supabase default privileges hand EXECUTE to
-- anon/authenticated/service_role at creation; revoke explicitly per role):
--   * admin_set_district_econ / admin_issue_ink: in-SQL identity + admin
--     checks make caller-supplied ids safe — authenticated only, anon denied.
--   * district_rates: public transparency (rates are player-visible data).
--   * compute_tax 3-arg: same surface as the 2-arg (authenticated).
-- ---------------------------------------------------------------------------
revoke all on function public.admin_set_district_econ(uuid, uuid, integer, integer, integer, integer, integer, jsonb)
  from public, anon;
grant execute on function public.admin_set_district_econ(uuid, uuid, integer, integer, integer, integer, integer, jsonb)
  to authenticated;

revoke all on function public.admin_issue_ink(uuid, uuid, integer, text, text) from public, anon;
grant execute on function public.admin_issue_ink(uuid, uuid, integer, text, text) to authenticated;