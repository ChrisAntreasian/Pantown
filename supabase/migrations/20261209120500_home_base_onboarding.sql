-- ============================================================================
-- Ticket 006 — Home base & onboarding.
-- Sources: docs/design/concept.md principle 9 (home bases: starter ink seeds a
-- home base district; single-player objectives improve it; ink drawn FROM the
-- base forfeits its benefits), §9 decision "Home base model", principle 12
-- (starter grant), principle 13 (banker controls are parameters).
--
-- Ground rules honored here:
--   * Server-authoritative: every write path here is a SECURITY DEFINER RPC
--     or a server-side trigger; no client table writes (002 RLS unchanged).
--   * Integer math only. Reward amounts live as integer columns on the
--     objective rows (authored content is DATA, per the encounters model —
--     principle 7); the forfeiture threshold is a bank_parameters row. No
--     literals in function bodies.
--   * Rewards pay through the ledger (fee_kind 'objective_reward', added to
--     the 002 CHECK below) and wallets in the same transaction.
--
-- DESIGN NOTES (documented divergences / decisions):
--   * "Signup" here is profile creation. Real email auth (magic links, the
--     account model from concept §9) has no ticket yet; sign_up() creates a
--     minimal auth.users row (id + placeholder email only — the only
--     NOT NULL column beyond id is satisfied by its default) so profiles.id's
--     FK holds. When real auth lands, sign_up() is replaced by the auth
--     flow creating the profile; the trigger + home-base assignment move with
--     it. Until then this is the dev signup surface, reached only through the
--     server-side /api/signup route (service key).
--   * Home base districts are GENERATED per signup, not drawn from a pool:
--     a pool needs reclaim/rotation mechanics that belong to ticket 007
--     (claims), and generation has no exhaustion or race surface. The
--     district is zone_type 'home_base', owned by the player, claim_state
--     'resolved' (it was never contested). Name is derived from the profile
--     id to satisfy the districts.name UNIQUE constraint.
--   * Starter grant (ticket 003) needs no work here: the profiles-insert
--     trigger already funds the wallet. sign_up() just creates the profile.
--   * Objectives are base-scoped checks, not the 008 commission primitive
--     (008 not built yet — ticket says "reuse if available, else
--     lightweight"). check_objectives() recomputes progress from pixels
--     server-side (nothing client-supplied) and pays each objective at most
--     once (player_objectives.completed_at guard). When 008 lands, authored
--     single-player objectives can migrate to commission rows; the payout
--     ledger shape ('objective_reward' + ref_district_id) is what 008 should
--     reuse rather than fork.
--   * Objective kinds are an open CHECK list — new kinds are data + handler
--     branches, existing rows unaffected (same rationale as zone_type).
--   * Forfeiture (principle 9): "ink drawn FROM the base" is minimally
--     enforced as ink reclaimed from the player's own home-base district.
--     A pixels-DELETE trigger accumulates profiles.home_base_ink_drawn; once
--     it reaches the `home_base_forfeit_ink_threshold` parameter,
--     profiles.home_base_benefits_forfeited flips true and stays true
--     (reversal is follow-up work; full mechanical forfeiture is out of
--     scope per the ticket). The UI surfaces the flag; nothing else yet
--     consumes it.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- ledger: add the 'objective_reward' fee kind. TEXT CHECK list, so this is a
-- drop/re-add of ledger_fee_kind_check (never an enum — 002 lesson). The
-- 003 onboarding idempotency check keys on fee_kind = 'grant' only, so
-- objective payouts can never be confused with a starter grant.
-- ---------------------------------------------------------------------------
alter table public.ledger drop constraint ledger_fee_kind_check;
alter table public.ledger
  add constraint ledger_fee_kind_check check (fee_kind in (
    'buy', 'place_tax', 'reclaim_tax', 'rent', 'grant',
    'auction_bid', 'auction_payout', 'refund',
    'boss_transform', 'admin_adjust', 'objective_reward'));

-- ---------------------------------------------------------------------------
-- profiles: base-forfeiture tracking (principle 9, minimal enforcement).
-- ---------------------------------------------------------------------------
alter table public.profiles
  add column home_base_ink_drawn integer not null default 0 check (home_base_ink_drawn >= 0),
  add column home_base_benefits_forfeited boolean not null default false;

-- ---------------------------------------------------------------------------
-- objectives — authored single-player improvement objectives (ticket 006
-- task 3). Content is data: title/description/kind/target/rewards are rows,
-- so adding or retuning an objective never touches code (principle 7/13).
-- Rewards: at least one of ink/tokens > 0; paid via ledger 'objective_reward'
-- rows. Placeholder amounts below are playtest tuning items.
-- ---------------------------------------------------------------------------
create table public.objectives (
  id            uuid primary key default gen_random_uuid(),
  slug          text not null unique check (slug ~ '^[a-z0-9-]{1,64}$'),
  title         text not null check (char_length(title) between 1 and 120),
  description   text not null check (char_length(description) between 1 and 280),
  kind          text not null check (kind in (
                  'paint_cells_in_base',        -- own pixels in the home base
                  'single_color_cells_in_base', -- own same-colored pixels in base
                  'deploy_value_in_base')),     -- sum(pixels.ink_cost) in base
  target        integer not null check (target > 0),
  reward_ink    integer not null default 0 check (reward_ink >= 0),
  reward_tokens integer not null default 0 check (reward_tokens >= 0),
  check (reward_ink > 0 or reward_tokens > 0),
  display_order integer not null default 0,
  enabled       boolean not null default true,
  created_at    timestamptz not null default now()
);

-- ---------------------------------------------------------------------------
-- player_objectives — per-player progress + the once-only payout guard.
-- completed_at set = objective done; the reward is paid in the same
-- transaction, so "completed" and "rewarded" are atomic together.
-- ---------------------------------------------------------------------------
create table public.player_objectives (
  profile_id    uuid not null references public.profiles (id) on delete cascade,
  objective_id  uuid not null references public.objectives (id) on delete cascade,
  progress      integer not null default 0 check (progress >= 0),
  completed_at  timestamptz,
  primary key (profile_id, objective_id)
);

-- ---------------------------------------------------------------------------
-- New banker knob: forfeiture threshold (principle 9). Data, not code.
-- ---------------------------------------------------------------------------
insert into public.bank_parameters (key, description, value_type, value_integer) values
  ('home_base_forfeit_ink_threshold',
   'PLACEHOLDER: total ink reclaimed from your own home base before its benefits are forfeited (concept principle 9). Once crossed, the forfeited flag stays set.',
   'integer', 20);

-- ---------------------------------------------------------------------------
-- Authored objectives v1 (ticket 006 task 3). Small, onboarding-scale set.
-- Reward amounts are PLACEHOLDERS (playtest tuning items), stored as data.
-- ---------------------------------------------------------------------------
insert into public.objectives
  (slug, title, description, kind, target, reward_ink, reward_tokens, display_order) values
  ('first-strokes', 'First strokes',
   'Paint 5 cells in your home base. Tap a cell on the canvas, pick a color, press Place.',
   'paint_cells_in_base', 5, 50, 0, 1),
  ('foundation', 'Foundation',
   'Paint 20 cells in your home base — a real plot, not a doodle.',
   'paint_cells_in_base', 20, 0, 75, 2),
  ('monochrome-heart', 'Monochrome heart',
   'Paint 12 cells in your home base in a single color — commit to a motif.',
   'single_color_cells_in_base', 12, 100, 0, 3),
  ('homestead', 'Homestead',
   'Deploy 100 ink worth of cells in your home base (cost counts, not cell count).',
   'deploy_value_in_base', 100, 0, 150, 4);

-- ---------------------------------------------------------------------------
-- sign_up(p_display_name) — ticket 006 task 1.
-- Creates: auth.users stub -> profile (the 003 trigger funds the starter
-- grant) -> generated home-base district -> profiles.home_district_id.
-- Returns the new profile + home district ids. No identity binding: signup
-- has no caller yet; the route is server-side (service key) until real auth
-- replaces it (see DESIGN NOTES).
-- ---------------------------------------------------------------------------
create or replace function public.sign_up(p_display_name text)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_user_id  uuid := gen_random_uuid();
  v_district uuid;
  v_size     integer;
  v_name     text;
begin
  v_name := btrim(coalesce(p_display_name, ''));
  if char_length(v_name) not between 1 and 64 then
    return jsonb_build_object('success', false,
      'error', 'invalid_display_name',
      'message', 'display_name must be 1-64 characters');
  end if;

  -- District grid size is the bank parameter, never a code constant (§4/§F).
  v_size := public.get_bank_parameter_integer('district_size');

  -- auth.users stub: placeholder email, unverified. Real auth replaces this
  -- (see DESIGN NOTES). Generated uuid keeps the email unique.
  insert into auth.users (id, email, email_confirmed_at)
  values (v_user_id, 'signup-' || v_user_id || '@signup.invalid', now());

  -- Profile insert fires handle_new_profile_onboard (003): starter ink +
  -- tokens land in the wallet via ledger grant rows, same transaction.
  insert into public.profiles (id, display_name)
  values (v_user_id, v_name);

  -- Generated home base (see DESIGN NOTES): owned, never contested.
  insert into public.districts
    (name, size, zone_type, owner_profile_id, claim_state)
  values
    (format('Home of %s', substr(v_user_id::text, 1, 8)),
     v_size, 'home_base', v_user_id, 'resolved')
  returning id into v_district;

  update public.profiles
     set home_district_id = v_district
   where id = v_user_id;

  return jsonb_build_object('success', true,
    'profile_id', v_user_id,
    'display_name', v_name,
    'home_district_id', v_district);
end;
$$;

-- ---------------------------------------------------------------------------
-- check_objectives(p_user_id) — ticket 006 task 3.
-- Recomputes base-scoped progress from pixels (server-side authority) for
-- every not-yet-completed enabled objective; completes + pays any that reach
-- target. Idempotent: completed objectives are skipped, and completed_at is
-- the once-only payout guard (set in the same transaction as the payment).
-- ---------------------------------------------------------------------------
create or replace function public.check_objectives(p_user_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_home      uuid;
  v_cells     integer;
  v_value     integer;
  v_max_color integer;
  rec         record;
  v_progress  integer;
  rewarded    jsonb := '[]'::jsonb;
  v_wallet    public.wallets;
begin
  -- Identity binding (003/004 pattern): a client may only check its own
  -- objectives. Superuser/service contexts (auth.uid() NULL) bypass.
  if auth.uid() is not null and p_user_id is distinct from auth.uid() then
    return jsonb_build_object('success', false,
      'error', 'forbidden', 'message', 'may only check your own objectives');
  end if;

  select home_district_id into v_home
    from public.profiles where id = p_user_id;
  if v_home is null then
    return jsonb_build_object('success', false,
      'error', 'no_home_base', 'message', 'this profile has no home base');
  end if;

  -- Base-scoped metrics, computed once per call.
  select count(*)::integer, coalesce(sum(ink_cost), 0)::integer
    into v_cells, v_value
    from public.pixels
   where district_id = v_home and owner_profile_id = p_user_id;

  select coalesce(max(c), 0)::integer into v_max_color
    from (select count(*) as c
            from public.pixels
           where district_id = v_home and owner_profile_id = p_user_id
           group by color_hex) per_color;

  for rec in
    select o.id, o.kind, o.target, o.reward_ink, o.reward_tokens, o.title
      from public.objectives o
      where o.enabled
        and not exists (
          select 1 from public.player_objectives po
           where po.objective_id = o.id and po.profile_id = p_user_id
             and po.completed_at is not null)
    loop
      v_progress := case rec.kind
        when 'paint_cells_in_base' then v_cells
        when 'single_color_cells_in_base' then v_max_color
        when 'deploy_value_in_base' then v_value
        else 0
      end;

      insert into public.player_objectives (profile_id, objective_id, progress)
      values (p_user_id, rec.id, v_progress)
      on conflict (profile_id, objective_id)
        do update set progress = excluded.progress;

      if v_progress < rec.target then
        continue;
      end if;

      -- Complete + pay atomically: completed_at is the payout guard.
      update public.player_objectives
         set completed_at = now(), progress = v_progress
       where profile_id = p_user_id and objective_id = rec.id;

      insert into public.wallets (profile_id)
      values (p_user_id) on conflict (profile_id) do nothing;

      if rec.reward_ink > 0 then
        update public.wallets
           set ink = ink + rec.reward_ink
         where profile_id = p_user_id;
        insert into public.ledger
          (profile_id, currency, amount, direction, fee_kind, ref_district_id, note)
        values
          (p_user_id, 'ink', rec.reward_ink, 'credit', 'objective_reward', v_home,
           format('objective reward: %s', rec.title));
      end if;

      if rec.reward_tokens > 0 then
        update public.wallets
           set tokens = tokens + rec.reward_tokens
         where profile_id = p_user_id;
        insert into public.ledger
          (profile_id, currency, amount, direction, fee_kind, ref_district_id, note)
        values
          (p_user_id, 'token', rec.reward_tokens, 'credit', 'objective_reward', v_home,
           format('objective reward: %s', rec.title));
      end if;

      select * into v_wallet from public.wallets where profile_id = p_user_id;

      rewarded := rewarded || jsonb_build_object(
        'objective_id', rec.id, 'title', rec.title,
        'reward_ink', rec.reward_ink, 'reward_tokens', rec.reward_tokens,
        'ink_balance', v_wallet.ink, 'tokens_balance', v_wallet.tokens);
    end loop;

  return jsonb_build_object('success', true,
    'profile_id', p_user_id,
    'home_district_id', v_home,
    'cells_in_base', v_cells,
    'value_in_base', v_value,
    'max_color_cells_in_base', v_max_color,
    'rewarded', rewarded);
end;
$$;

-- ---------------------------------------------------------------------------
-- get_onboarding(p_user_id) — ticket 006 task 2 backend.
-- Everything the onboarding/home-base panel needs in one read: home district,
-- wallet, objectives with progress, forfeiture state.
--
-- SECURITY INVOKER on purpose (003/005 pattern): RLS from 002 + the new
-- player_objectives policy below already scope every table this reads, and
-- the identity binding keeps clients to their own profile. Bank parameters
-- are read directly (public-read by design) rather than via
-- get_bank_parameter_integer, which is revoked from client roles (003).
-- ---------------------------------------------------------------------------
create or replace function public.get_onboarding(p_user_id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = public, pg_temp
as $$
declare
  v_profile   public.profiles;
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

  select * into v_profile from public.profiles where id = p_user_id;
  if not found then
    return jsonb_build_object('success', false,
      'error', 'profile_not_found', 'message', 'no such profile');
  end if;

  select value_integer into v_threshold
    from public.bank_parameters
   where key = 'home_base_forfeit_ink_threshold' and value_type = 'integer';

  if v_profile.home_district_id is not null then
    select * into v_district from public.districts where id = v_profile.home_district_id;

    select count(*)::integer, coalesce(sum(ink_cost), 0)::integer
      into v_cells, v_value
      from public.pixels
     where district_id = v_profile.home_district_id
       and owner_profile_id = p_user_id;

    select coalesce(max(c), 0)::integer into v_max_color
      from (select count(*) as c
              from public.pixels
             where district_id = v_profile.home_district_id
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
    'display_name', v_profile.display_name,
    'home_district', case when v_district is not null then jsonb_build_object(
        'id', v_district.id, 'name', v_district.name,
        'size', v_district.size, 'zone_type', v_district.zone_type) end,
    'wallet', case when v_wallet is not null then jsonb_build_object(
        'ink', v_wallet.ink, 'tokens', v_wallet.tokens) end,
    'base_ink_drawn', v_profile.home_base_ink_drawn,
    'forfeit_threshold', v_threshold,
    'benefits_forfeited', v_profile.home_base_benefits_forfeited,
    'objectives', objectives);
end;
$$;

-- ---------------------------------------------------------------------------
-- Forfeiture trigger (ticket 006 task 4, principle 9): ink reclaimed FROM a
-- player's own home base accumulates on profiles.home_base_ink_drawn; at the
-- threshold parameter the benefits-forfeited flag flips (and stays — reversal
-- is follow-up work). Pixels DELETE only: reclaim is the only way ink leaves
-- the canvas, so reclaiming from the base is exactly "ink drawn from base".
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
  return null;
end;
$$;

create trigger pixels_track_base_ink_drawn
  before delete on public.pixels
  for each row execute function public.track_base_ink_drawn();

-- ---------------------------------------------------------------------------
-- RLS + grants (002/003 pattern).
--   * objectives: authored content — public read (like districts/parameters).
--   * player_objectives: own-row read only (RLS policy + grant).
--   * sign_up: NOT client-callable — signup goes through the server-side
--     /api/signup route (service key) until real auth lands; anon and
--     authenticated get nothing.
--   * check_objectives / get_onboarding: authenticated only, with in-SQL
--     identity binding (003 pattern). anon gets nothing.
-- ---------------------------------------------------------------------------
alter table public.objectives        enable row level security;
alter table public.player_objectives enable row level security;

-- Targeted revokes only — a blanket `revoke all on all tables` here would
-- also strip the 002 grants (profiles/wallets/ledger/...) from the client
-- roles. 002's default-privileges revokes already cover future tables.
revoke all on public.objectives, public.player_objectives from anon, authenticated;

grant select on public.objectives to anon, authenticated;
create policy objectives_public_read on public.objectives for select using (true);

grant select on public.player_objectives to authenticated;
create policy player_objectives_own_read on public.player_objectives
  for select to authenticated using (profile_id = auth.uid());

-- sign_up keeps its default service_role EXECUTE grant (the server-side
-- /api/signup route calls it through PostgREST); clients get nothing.
revoke all on function public.sign_up(text) from public, anon, authenticated;

revoke all on function public.check_objectives(uuid) from public, anon;
revoke all on function public.get_onboarding(uuid) from public, anon;
grant execute on function public.check_objectives(uuid) to authenticated;
grant execute on function public.get_onboarding(uuid) to authenticated;

revoke all on function public.track_base_ink_drawn() from public, anon, authenticated, service_role;