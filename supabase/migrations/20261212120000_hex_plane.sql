-- ============================================================================
-- Ticket 018 — Hex plane map.
--
-- Adds plane coordinates to districts (axial q/r — see src/lib/hex.ts for the
-- coordinate-system decision) and one metadata RPC the plane view calls ONCE
-- to draw the whole map. Pixel data stays lazy (viewport-driven, client LRU) —
-- this RPC deliberately returns metadata ONLY: no pixel rows.
--
-- Ground rules honoured (AGENTS.md / design §3):
--   * Plane coords are nullable. The banker places districts (ticket 021's
--     create-districts flow will fill them); the client resolves NULL coords
--     to a deterministic spiral (src/lib/plane.ts resolvePlanePositions) so
--     layout is stable everywhere without a backfill race.
--   * Uniqueness: two districts should not sit on the same hex — partial
--     unique index, NULLs exempt.
--   * Metadata RPC is SECURITY DEFINER (like get_claims_state): the plane's
--     per-district aggregates (owner name, pixel count, lifetime rent) span
--     tables whose RLS is not world-readable (ledger especially), and the
--     data returned is public world info. Read-only, no identity binding.
--   * Grants: revoked from anon/authenticated per 014's hygiene rule — every
--     app call goes through a server route shell with the service_role key.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- districts.plane_q / plane_r — axial hex coordinates on the map plane.
-- ---------------------------------------------------------------------------
alter table public.districts
  add column plane_q integer,
  add column plane_r integer;

-- Sane seed: the earliest district (the MVP plaza) anchors the plane at the
-- origin. Any further districts keep NULL coords — the client resolves those
-- to deterministic spiral slots (src/lib/plane.ts) — so this UPDATE can never
-- force two districts onto the same hex if more than one row exists.
-- (Near-neighbour layout with small even gaps is the plane renderer's job:
-- it draws at a radius smaller than the cell, so adjacent cells keep gaps.)
update public.districts
   set plane_q = 0, plane_r = 0
 where id = (
   select id from public.districts
    order by created_at, id
    limit 1
 );

-- Two districts on one hex would make the plane ambiguous — enforce it where
-- coords exist; NULL (unplaced) districts are exempt.
create unique index districts_plane_coords_key
    on public.districts (plane_q, plane_r)
 where plane_q is not null and plane_r is not null;

-- ---------------------------------------------------------------------------
-- get_plane_metadata() — everything the Navigate-mode plane needs, one call:
-- id, name, size, base colour, pixel_version, plane coords, owner (+name),
-- pixel count and lifetime rent tokens. Ordered created_at,id for a stable
-- spiral fallback order.
-- ---------------------------------------------------------------------------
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

-- 014 hygiene: no anon/authenticated execute — server routes (service_role)
-- are the only callers.
revoke execute on function public.get_plane_metadata() from public, anon, authenticated;
