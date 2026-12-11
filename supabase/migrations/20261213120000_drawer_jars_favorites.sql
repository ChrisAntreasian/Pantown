-- Ticket 020 — right drawer, ink jars, favourites. Colour-hex convention
-- (ticket 023): storage is lowercase; every hex read here goes through lower().

-- district_favorites — one row per (profile, district). No write policies:
-- every star/unstar goes through the set_district_favorite RPC below.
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

-- get_ink_jars: per-colour {total, deployed} (design §5: fill = deployed/total).
-- Identity binding (003 pattern): clients may only read their own jars; service
-- contexts bypass. plpgsql on purpose — LANGUAGE SQL fails to parse the aggregates.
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
          select lower(color_hex) as color_hex from public.wallet_ink where profile_id = p_user_id
          union
          select lower(color_hex) as color_hex from public.pixels
           where owner_profile_id = p_user_id
        ) colors
        left join public.wallet_ink t
          on t.profile_id = p_user_id and lower(t.color_hex) = colors.color_hex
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

revoke all on function public.get_ink_jars(uuid) from public;
grant execute on function public.get_ink_jars(uuid) to authenticated, service_role;

-- set_district_favorite — star/unstar for the CALLER (identity from
-- auth.uid() only; no actor parameter). Idempotent both ways. SECURITY
-- DEFINER because district_favorites has no write policies.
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

revoke all on function public.set_district_favorite(uuid, boolean) from public;
grant execute on function public.set_district_favorite(uuid, boolean) to authenticated;
