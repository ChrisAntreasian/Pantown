-- ============================================================================
-- Ticket 020 — Right drawer, ink jars, favourites.
-- Adds the minimal server-authoritative pieces the drawer needs:
--   * district_favorites — user-starred districts (own-row RLS; mutations
--     only via the SECURITY DEFINER set_district_favorite RPC),
--   * get_ink_jars(p_user_id) — per-colour {total, deployed} for the jar
--     fill % = deployed / total (design brief §5, decision #2). total = 0
--     simply reports deployed-only; the client renders an empty jar (no
--     divide-by-zero),
--   * set_district_favorite(p_district_id, p_favorited) — star/unstar,
--     identity bound to auth.uid() (no client-supplied actor).
-- Colour-hex convention (ticket 023): storage is lowercase; pixel colours
-- are lower-cased here so 'FF0000' and 'ff0000' can never become two jars.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- district_favorites — one row per (profile, district). No amounts, so no
-- integer-math concerns; RLS own-row reads only, no write policies — every
-- star/unstar goes through the RPC below.
-- ---------------------------------------------------------------------------
create table public.district_favorites (
  profile_id  uuid not null references public.profiles (id) on delete cascade,
  district_id uuid not null references public.districts (id) on delete cascade,
  created_at  timestamptz not null default now(),
  primary key (profile_id, district_id)
);

create index district_favorites_district_idx on public.district_favorites (district_id);

alter table public.district_favorites enable row level security;
grant select on public.district_favorites to authenticated;
create policy district_favorites_own_read on public.district_favorites
  for select to authenticated using (profile_id = auth.uid());

-- ---------------------------------------------------------------------------
-- get_ink_jars(p_user_id) -> {success, jars: {color_hex: {total, deployed}}}.
-- total = wallet_ink balance (ticket 023's per-colour credit cache);
-- deployed = count of the user's pixels in that colour (pixels table is the
-- record of what is out in the city). Colours appear if they hold a balance
-- OR any deployed pixel, so an over-deployed/under-cached colour still shows
-- (jar renders empty at fill 0 when total = 0 — §5).
-- Identity binding (003 pattern): a client may only read its own jars;
-- service contexts (auth.uid() NULL) bypass. Security invoker is enough —
-- wallet_ink allows own-row reads and pixels is world-readable. plpgsql
-- (get_income_summary pattern) with a guard clause — the one-shot
-- LANGUAGE SQL CASE form does not parse the nested aggregates cleanly.
-- ---------------------------------------------------------------------------
create or replace function public.get_ink_jars(p_user_id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = public, pg_temp
as $$
declare
  v_jars jsonb;
begin
  if auth.uid() is not null and p_user_id is distinct from auth.uid() then
    return jsonb_build_object('success', false,
      'error', 'forbidden', 'message', 'may only view your own ink jars');
  end if;

  select coalesce(
           jsonb_object_agg(c.color_hex,
             jsonb_build_object('total', c.total, 'deployed', c.deployed)),
           '{}'::jsonb)
    into v_jars
    from (
      select colors.color_hex,
             coalesce(t.amount, 0)   as total,
             coalesce(d.deployed, 0) as deployed
        from (
          select color_hex from public.wallet_ink where profile_id = p_user_id
          union
          select lower(color_hex) from public.pixels
           where owner_profile_id = p_user_id
        ) colors
        left join public.wallet_ink t
          on t.profile_id = p_user_id and t.color_hex = colors.color_hex
        left join (
          select lower(color_hex) as color_hex, count(*)::integer as deployed
            from public.pixels
           where owner_profile_id = p_user_id
           group by lower(color_hex)
        ) d on d.color_hex = colors.color_hex
    ) c;

  return jsonb_build_object('success', true,
    'profile_id', p_user_id, 'jars', v_jars);
end;
$$;

revoke all on function public.get_ink_jars(uuid) from public, anon;
grant execute on function public.get_ink_jars(uuid) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- set_district_favorite(p_district_id, p_favorited) — star/unstar a district
-- for the CALLER. Identity comes from auth.uid() only (no actor parameter —
-- there is nothing to impersonate). Idempotent both ways. SECURITY DEFINER
-- because district_favorites has no write policies; the district-exists check
-- keeps favourites pointing at real districts.
-- ---------------------------------------------------------------------------
create or replace function public.set_district_favorite(
  p_district_id uuid,
  p_favorited   boolean
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
begin
  -- RPCs run with the user's access token (013 pattern): no session, no
  -- starring. (Service contexts have no business favouriting either.)
  if v_uid is null then
    return jsonb_build_object('success', false,
      'error', 'unauthenticated', 'message', 'sign in required');
  end if;

  if p_district_id is null
     or not exists (select 1 from public.districts where id = p_district_id) then
    return jsonb_build_object('success', false,
      'error', 'district_not_found', 'message', 'no such district');
  end if;

  if p_favorited then
    insert into public.district_favorites (profile_id, district_id)
    values (v_uid, p_district_id)
    on conflict (profile_id, district_id) do nothing;
  else
    delete from public.district_favorites
     where profile_id = v_uid and district_id = p_district_id;
  end if;

  return jsonb_build_object('success', true,
    'district_id', p_district_id, 'favorited', p_favorited);
end;
$$;

revoke all on function public.set_district_favorite(uuid, boolean) from public, anon;
grant execute on function public.set_district_favorite(uuid, boolean) to authenticated;