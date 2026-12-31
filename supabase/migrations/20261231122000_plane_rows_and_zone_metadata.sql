-- Plane row layout + zone metadata in map payload.
-- - Expose districts.zone_type via get_plane_metadata() so the client can
--   style shared regions and future zone rows.
-- - Persist plane_q/plane_r into stable rows for this playtest pass:
--     home_base -> row 0
--     fallback  -> row 1 (unknown zone types)
--     public    -> row 2 (shared area, includes MVP Plaza)
--   Left-to-right order within each row is created_at,id.

create or replace function public.get_plane_metadata()
returns jsonb
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select coalesce(
    jsonb_agg(jsonb_build_object(
      'id',                  d.id,
      'name',                d.name,
      'size',                d.size,
      'zone_type',           d.zone_type,
      'base_color',          d.base_color,
      'pixel_version',       d.pixel_version,
      'plane_q',             d.plane_q,
      'plane_r',             d.plane_r,
      'owner_profile_id',    d.owner_profile_id,
      'owner_name',          o.display_name,
      'pixel_count',         pc.n,
      'lifetime_rent_tokens', lr.n
    ) order by d.created_at, d.id),
    '[]'::jsonb)
  from public.districts d
  left join public.profiles o on o.id = d.owner_profile_id
  left join lateral (
    select count(*)::bigint as n
    from public.pixels p
    where p.district_id = d.id
  ) pc on true
  left join lateral (
    select coalesce(sum(l.amount), 0)::bigint as n
    from public.ledger l
    where l.ref_district_id = d.id
      and l.fee_kind = 'rent'
      and l.direction = 'credit'
  ) lr on true;
$$;

update public.districts
set plane_q = null, plane_r = null;

with ranked as (
  select
    d.id,
    case
      when d.zone_type = 'home_base' then 0
      when d.zone_type = 'public' then 2
      else 1
    end as zone_row,
    row_number() over (
      partition by
        case
          when d.zone_type = 'home_base' then 'home_base'
          when d.zone_type = 'public' then 'public'
          else 'fallback'
        end
      order by d.created_at, d.id
    ) - 1 as q
  from public.districts d
)
update public.districts d
set
  plane_q = ranked.q,
  plane_r = ranked.zone_row * 2
from ranked
where ranked.id = d.id;
