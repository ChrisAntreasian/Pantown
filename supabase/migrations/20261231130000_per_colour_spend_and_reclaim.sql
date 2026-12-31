-- Per-colour spend/reclaim model for painting:
-- - place spends from the selected colour jar (wallet_ink) and wallet total.
-- - reclaim refunds to the reclaimed pixel's original colour jar.
-- - failed placements refund both spend and tax to the selected colour jar.
-- Migration policy chosen in playtest: split each wallet's shared ink evenly
-- across colours that profile already owns/uses.

-- One-time migration: redistribute fungible wallet ink across known colours
-- for each profile (existing wallet_ink colours + colours in owned pixels).
create temporary table tmp_wallet_colour_alloc (
  profile_id uuid not null,
  color_hex text not null,
  amount integer not null
) on commit drop;

insert into tmp_wallet_colour_alloc (profile_id, color_hex, amount)
with colour_pool as (
  select p.id as profile_id, c.color_hex
  from public.profiles p
  join lateral (
    select color_hex
    from (
      select lower(wi.color_hex) as color_hex
      from public.wallet_ink wi
      where wi.profile_id = p.id
      union
      select lower(px.color_hex) as color_hex
      from public.pixels px
      where px.owner_profile_id = p.id
    ) u
  ) c on true
),
ranked as (
  select
    cp.profile_id,
    cp.color_hex,
    row_number() over (partition by cp.profile_id order by cp.color_hex) as rn,
    count(*) over (partition by cp.profile_id) as cnt
  from colour_pool cp
),
alloc as (
  select
    w.profile_id,
    r.color_hex,
    (w.ink / r.cnt) + case when r.rn <= (w.ink % r.cnt) then 1 else 0 end as amount
  from public.wallets w
  join ranked r on r.profile_id = w.profile_id
)
select profile_id, color_hex, amount
from alloc;

delete from public.wallet_ink wi
using (select distinct profile_id from tmp_wallet_colour_alloc) rp
where wi.profile_id = rp.profile_id;

insert into public.wallet_ink (profile_id, color_hex, amount)
select profile_id, color_hex, amount
from tmp_wallet_colour_alloc
where amount > 0;

-- Internal helper: refund failed placement back to wallet + selected colour.
create or replace function public.refund_failed_placement_color(
  p_user_id     uuid,
  p_district_id uuid,
  p_x           integer,
  p_y           integer,
  p_ink         integer,
  p_tax         integer,
  p_color_hex   text
)
returns integer
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_ink integer;
begin
  update public.wallets
     set ink = ink + p_ink + p_tax
   where profile_id = p_user_id
  returning ink into v_ink;

  insert into public.wallet_ink (profile_id, color_hex, amount)
  values (p_user_id, lower(p_color_hex), p_ink + p_tax)
  on conflict (profile_id, color_hex)
    do update set amount = public.wallet_ink.amount + excluded.amount;

  insert into public.ledger
    (profile_id, currency, amount, direction, fee_kind, ref_district_id, ref_x, ref_y, note)
  values
    (p_user_id, 'ink', p_ink, 'credit', 'refund',
     p_district_id, p_x, p_y, 'failed placement refunded: cell occupied');

  if p_tax > 0 then
    insert into public.ledger
      (profile_id, currency, amount, direction, fee_kind, ref_district_id, ref_x, ref_y, note)
    values
      (p_user_id, 'ink', p_tax, 'credit', 'refund',
       p_district_id, p_x, p_y, 'placement tax refunded: cell occupied');
  end if;

  return v_ink;
end;
$$;

revoke all on function public.refund_failed_placement_color(uuid, uuid, integer, integer, integer, integer, text)
  from public, anon, authenticated, service_role;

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
  v_color      text;
  v_color_amt  integer;
begin
  if auth.uid() is not null and p_user_id is distinct from auth.uid() then
    return jsonb_build_object('success', false,
      'error', 'forbidden', 'message', 'may only place pixels for your own profile');
  end if;

  if p_color_hex is null or p_color_hex !~ '^[0-9A-Fa-f]{6}$' then
    return jsonb_build_object('success', false,
      'error', 'invalid_color', 'message', 'color_hex must be 6 hex characters');
  end if;
  if lower(p_color_hex) in ('000000', 'ffffff') then
    return jsonb_build_object('success', false,
      'error', 'reserved_color', 'message', 'black and white are reserved for the banker');
  end if;
  v_color := lower(p_color_hex);

  select * into v_district from public.districts where id = p_district_id;
  if not found then
    return jsonb_build_object('success', false,
      'error', 'district_not_found', 'message', 'no such district');
  end if;

  if p_x is null or p_y is null or p_x < 0 or p_y < 0
     or p_x >= v_district.size or p_y >= v_district.size then
    return jsonb_build_object('success', false,
      'error', 'out_of_bounds',
      'message', format('cell (%s,%s) is outside the %sx%s district',
                        p_x, p_y, v_district.size, v_district.size));
  end if;

  v_base_cost := coalesce(
    v_district.pixel_cost,
    public.get_bank_parameter_integer('pixel_ink_cost'));

  select count(*) into v_placed
    from public.pixels
   where district_id = p_district_id and owner_profile_id = p_user_id;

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

  v_tax    := public.compute_tax(v_cost, 'place', p_district_id);
  v_needed := v_cost + v_tax;

  select * into v_wallet
    from public.wallets
   where profile_id = p_user_id
   for update;

  if not found then
    return jsonb_build_object('success', false,
      'error', 'wallet_not_found', 'message', 'no wallet for this profile');
  end if;

  select amount into v_color_amt
    from public.wallet_ink
   where profile_id = p_user_id and lower(color_hex) = v_color
   for update;

  if not found or v_color_amt < v_needed then
    return jsonb_build_object('success', false,
      'error', 'insufficient_color_ink',
      'message', format('need %s ink in colour #%s', v_needed, v_color));
  end if;

  if v_wallet.ink < v_needed then
    return jsonb_build_object('success', false,
      'error', 'insufficient_ink',
      'message', format('need %s ink (%s cost + %s tax)', v_needed, v_cost, v_tax));
  end if;

  update public.wallets
     set ink = ink - v_needed
   where profile_id = p_user_id
  returning * into v_wallet;

  update public.wallet_ink
     set amount = amount - v_needed
   where profile_id = p_user_id and lower(color_hex) = v_color;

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

  select * into v_existing
    from public.pixels
   where district_id = p_district_id and x = p_x and y = p_y
     for update;

  if found and v_existing.owner_profile_id <> p_user_id then
    v_balance := public.refund_failed_placement_color(
      p_user_id, p_district_id, p_x, p_y, v_cost, v_tax, v_color);
    select pixel_version into v_version from public.districts where id = p_district_id;
    return jsonb_build_object('success', false,
      'error', 'cell_occupied',
      'message', 'that cell belongs to another player — ink and tax refunded',
      'refunded_ink', v_cost, 'refunded_tax', v_tax, 'ink_balance', v_balance);
  elsif found then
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
      select owner_profile_id into v_existing.owner_profile_id
        from public.pixels
       where district_id = p_district_id and x = p_x and y = p_y;
      if v_existing.owner_profile_id <> p_user_id then
        v_balance := public.refund_failed_placement_color(
          p_user_id, p_district_id, p_x, p_y, v_cost, v_tax, v_color);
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
  v_pixel      public.pixels;
  v_district   public.districts;
  v_amount     integer;
  v_tax        integer;
  v_fee        integer;
  v_net        integer;
  v_wallet     public.wallets;
  v_version    bigint;
  v_color      text;
  v_color_amt  integer;
begin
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
  v_net    := v_amount - v_tax - v_fee;
  v_color  := lower(v_pixel.color_hex);

  select * into v_wallet
    from public.wallets
   where profile_id = p_user_id
   for update;

  if not found then
    return jsonb_build_object('success', false,
      'error', 'wallet_not_found', 'message', 'no wallet for this profile');
  end if;

  select amount into v_color_amt
    from public.wallet_ink
   where profile_id = p_user_id and lower(color_hex) = v_color
   for update;

  if not found then
    v_color_amt := 0;
  end if;

  if v_wallet.ink + v_net < 0 or v_color_amt + v_net < 0 then
    return jsonb_build_object('success', false,
      'error', 'reclaim_tax_exceeds_value',
      'message', 'reclaim tax/fee exceeds the refunded ink — ask the banker to retune');
  end if;

  update public.wallets
     set ink = ink + v_net
   where profile_id = p_user_id
  returning * into v_wallet;

  if v_color_amt = 0 and v_net > 0 then
    insert into public.wallet_ink (profile_id, color_hex, amount)
    values (p_user_id, v_color, v_net)
    on conflict (profile_id, color_hex)
      do update set amount = public.wallet_ink.amount + excluded.amount;
  else
    update public.wallet_ink
       set amount = amount + v_net
     where profile_id = p_user_id and lower(color_hex) = v_color;
  end if;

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

  select pixel_version into v_version from public.districts where id = p_district_id;

  return jsonb_build_object('success', true,
    'x', p_x, 'y', p_y,
    'ink_received', v_amount, 'tax', v_tax, 'fee', v_fee,
    'ink_balance', v_wallet.ink,
    'version', v_version);
end;
$$;
