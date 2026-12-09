-- ============================================================================
-- Ticket 004 — Canvas core: place/reclaim pixel RPCs + district tile version.
-- Sources: docs/design/concept.md §2 (principles 1, 3, 4, 11), §4/§4a
-- (collision resolution: first commit wins, loser told "occupied", tax
-- refunded), architecture.md §A (raster tiles, one tile = one district,
-- version/ETag polling — no websockets in MVP), mvp.md (server-authoritative).
--
-- Ground rules honored here:
--   * Integer math only. Ink cost and both tax percents are bank_parameters
--     rows (new knob: pixel_ink_cost); no rate literal in any body.
--   * Every mutation writes ledger rows in the same transaction; wallets are
--     mutated ONLY here. Ledger stays the source of truth.
--   * Identity binding (003 pattern): when a client role calls with a JWT,
--     p_user_id must equal auth.uid(). Superuser/service contexts (auth.uid()
--     NULL) bypass — triggers, migrations, verification.
--   * Atomic occupancy: place_pixel's balance guard lives in the UPDATE…WHERE,
--     and the pixel upsert resolves same-cell races by unique constraint +
--     exception handler, so two simultaneous deploys on one cell resolve by
--     transaction order (concept §4a case 1).
--
-- DESIGN NOTES (documented divergences / decisions):
--   * Tile version: the ticket says ETag "from max(pixel.version)". Taken
--     literally that is NOT monotone — reclaim DELETES rows, so max() can
--     stay flat (or go NULL) while the tile changed. Clients would serve a
--     stale tile forever. Instead: districts.pixel_version (bigint) bumped by
--     a trigger on every pixels insert/update/delete. It is monotone, O(1) to
--     read, and matches the architecture §A intent ("poll via version").
--     pixels.version is still maintained (bumped on repaint of own cell) for
--     per-cell history.
--   * pixels.ink_cost: placement consumes `pixel_ink_cost` ink at place time;
--     the amount is RECORDED on the pixel row, and reclaim refunds exactly
--     that recorded amount — not the current parameter. Otherwise a banker
--     retune would let players reclaim at a different value than deployed
--     (exploit surface). Also useful for rent accrual (005).
--   * Ledger fee_kind mapping (the 002 CHECK list has no 'deploy'/'reclaim'
--     kinds, and the constraint is not relitigated here):
--       place:   ink debit + tax debit -> 'place_tax' (notes distinguish)
--       reclaim: tax debit             -> 'reclaim_tax'
--                ink credit            -> 'refund' (ink returned to wallet)
--       failed place (occupied): refund credits -> 'refund'
--     If a richer taxonomy is wanted later it's a CHECK-constraint migration.
--   * Tax ledger rows are written only when tax > 0: the ledger CHECK
--     amount > 0 forbids zero rows. With the seeded 5% percents and cost 1,
--     tax floors to 0 — verification temporarily raises the percents to make
--     tax observable, then restores them.
--   * Repainting your OWN cell is allowed (task 1: "cell empty or self-owned
--     only"). Repaint charges ink + tax again and bumps version; the ink of
--     the previous color is not refunded (ink is fungible and was consumed;
--     reclaim is the way to get ink back).
--   * Black/white: reserved for god mode (principle 11). The 002 schema
--     deliberately has NO color CHECK for this (boss events must place them);
--     the player RPC layer rejects '000000'/'FFFFFF' case-insensitively.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- districts.pixel_version — monotone per-district change counter (tile ETag).
-- ---------------------------------------------------------------------------
alter table public.districts
  add column pixel_version bigint not null default 0;

-- ---------------------------------------------------------------------------
-- pixels.ink_cost — ink consumed when this pixel was placed (see DESIGN NOTES).
-- ---------------------------------------------------------------------------
alter table public.pixels
  add column ink_cost integer not null default 1 check (ink_cost > 0);

-- ---------------------------------------------------------------------------
-- New banker knob: ink consumed per placement. Data, not code (principle 13).
-- ---------------------------------------------------------------------------
insert into public.bank_parameters (key, description, value_type, value_integer) values
  ('pixel_ink_cost',
   'PLACEHOLDER: ink units consumed per cell placement (reclaim refunds the recorded per-pixel cost).',
   'integer', 1);

-- ---------------------------------------------------------------------------
-- Trigger: bump the district version on any pixel change. SECURITY DEFINER so
-- it works regardless of caller role; district_id is taken from the row, so
-- the target is always well-formed.
-- ---------------------------------------------------------------------------
create or replace function public.bump_district_pixel_version()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  update public.districts
     set pixel_version = pixel_version + 1
   where id = coalesce(new.district_id, old.district_id);
  return null;
end;
$$;

create trigger pixels_bump_district_version
  after insert or update or delete on public.pixels
  for each row execute function public.bump_district_pixel_version();

-- ---------------------------------------------------------------------------
-- Helper: refund a failed placement (occupied-by-other race).
-- Server-internal: called only from place_pixel; revoked from every role.
-- Writes credit ledger rows (refund) and returns the updated wallet ink.
-- ---------------------------------------------------------------------------
create or replace function public.refund_failed_placement(
  p_user_id       uuid,
  p_district_id   uuid,
  p_x             integer,
  p_y             integer,
  p_cost          integer,
  p_tax           integer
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
     set ink = ink + p_cost + p_tax
   where profile_id = p_user_id
  returning ink into v_ink;

  insert into public.ledger
    (profile_id, currency, amount, direction, fee_kind, ref_district_id, ref_x, ref_y, note)
  values
    (p_user_id, 'ink', p_cost, 'credit', 'refund',
     p_district_id, p_x, p_y, 'placement failed: cell occupied — ink returned');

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

-- ---------------------------------------------------------------------------
-- place_pixel(user_id, district_id, x, y, color_hex) — task 1.
-- Atomic: validate -> deduct ink+tax (guarded UPDATE) -> ledger -> upsert
-- pixel. Same-cell races resolve by transaction order: first commit wins;
-- the loser is told "cell_occupied" and gets ink + tax refunded (concept §4a).
-- Returns jsonb incl. the new district tile version.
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
  v_district public.districts;
  v_cost     integer;
  v_tax      integer;
  v_needed   integer;
  v_wallet   public.wallets;
  v_existing public.pixels;
  v_version  bigint;
  v_balance  integer;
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

  v_cost   := public.get_bank_parameter_integer('pixel_ink_cost');
  v_tax    := public.compute_tax(v_cost, 'place');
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
     p_district_id, p_x, p_y, format('deployed %s ink at (%s,%s)', v_cost, p_x, p_y));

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
    'ink_balance', v_wallet.ink,
    'version', v_version);
end;
$$;

-- ---------------------------------------------------------------------------
-- reclaim_pixel(user_id, district_id, x, y) — task 2.
-- Validates ownership, refunds the pixel's RECORDED ink cost (not the current
-- parameter — see DESIGN NOTES), charges reclaim tax, clears the cell.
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
  v_pixel  public.pixels;
  v_amount integer;
  v_tax    integer;
  v_wallet public.wallets;
  v_version bigint;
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

  v_amount := v_pixel.ink_cost;
  v_tax    := public.compute_tax(v_amount, 'reclaim');

  -- Guard against a (misconfigured) reclaim tax that eats the whole refund.
  update public.wallets
     set ink = ink + v_amount - v_tax
   where profile_id = p_user_id
     and ink + v_amount - v_tax >= 0
  returning * into v_wallet;

  if not found then
    return jsonb_build_object('success', false,
      'error', 'reclaim_tax_exceeds_value',
      'message', 'reclaim tax exceeds the refunded ink — ask the banker to retune');
  end if;

  -- Ledger: ink back (refund) + reclaim tax (only when > 0).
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

  delete from public.pixels
   where district_id = p_district_id and x = p_x and y = p_y;
  -- (pixels_bump_district_version trigger bumps the tile version)

  select pixel_version into v_version from public.districts where id = p_district_id;

  return jsonb_build_object('success', true,
    'x', p_x, 'y', p_y,
    'ink_received', v_amount, 'tax', v_tax,
    'ink_balance', v_wallet.ink,
    'version', v_version);
end;
$$;

-- ---------------------------------------------------------------------------
-- Grants (003 pattern: Supabase default privileges hand EXECUTE to
-- anon/authenticated/service_role at creation; revoke explicitly per role).
--   * place_pixel / reclaim_pixel: authenticated only — in-SQL identity
--     binding + validation make caller-supplied ids safe; anon gets nothing.
--   * refund_failed_placement + bump trigger fn: server-internal only.
-- ---------------------------------------------------------------------------
revoke all on function public.refund_failed_placement(uuid, uuid, integer, integer, integer, integer)
  from public, anon, authenticated, service_role;
revoke all on function public.bump_district_pixel_version()
  from public, anon, authenticated, service_role;

revoke all on function public.place_pixel(uuid, uuid, integer, integer, text) from public, anon;
revoke all on function public.reclaim_pixel(uuid, uuid, integer, integer) from public, anon;

grant execute on function public.place_pixel(uuid, uuid, integer, integer, text) to authenticated;
grant execute on function public.reclaim_pixel(uuid, uuid, integer, integer) to authenticated;