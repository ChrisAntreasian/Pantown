-- ============================================================================
-- Ticket 002 — Core schema for The Faucet
-- Sources: docs/design/mvp.md §2, concept.md §2–4, architecture.md §E/§G.
--
-- Ground rules baked in here:
--   * Integers only for money. No floats anywhere. One money type per column.
--     No redundant ALTERs of money types (Colors lesson).
--   * fee_kind is TEXT with a CHECK — never a Postgres enum (Colors lesson:
--     enum ADD VALUE cannot run inside Supabase migrations).
--   * Ledger is append-only and the single source of truth; wallets are
--     derived caches mutated only by SECURITY DEFINER RPCs (tickets 003+).
--   * No client writes anywhere: RLS enabled on every table, SELECT policies
--     only (where public/own-row reads are appropriate), all grants revoked
--     from anon/authenticated except those SELECTs. Mutations happen through
--     server-side database functions added in later tickets.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- profiles — 1:1 with auth.users
-- ---------------------------------------------------------------------------
create table public.profiles (
  id               uuid primary key references auth.users (id) on delete cascade,
  display_name     text not null check (char_length(display_name) between 1 and 64),
  home_district_id uuid, -- FK added below, after districts exists (circular ref)
  created_at       timestamptz not null default now()
);

-- ---------------------------------------------------------------------------
-- wallets — one row per profile, one column per currency.
--
-- DESIGN DECISION (ticket 002 task 2): single row per profile with `ink` and
-- `tokens` columns, NOT per-currency rows. Rationale:
--   * A two-currency settlement (buy ink with tokens) touches both currencies
--     in one atomic step; one row makes that a single-row update with no
--     cross-row consistency hazard.
--   * Exactly two currencies exist by design (architecture §G); per-currency
--     rows only pay off if the currency set grows, which is explicitly post-MVP.
--   * Fewer rows = cheaper reads for the hot "your balance" query.
-- The ledger remains the source of truth; wallets are the live cache.
-- ---------------------------------------------------------------------------
create table public.wallets (
  profile_id uuid primary key references public.profiles (id) on delete cascade,
  ink        integer not null default 0 check (ink >= 0),
  tokens     integer not null default 0 check (tokens >= 0),
  updated_at timestamptz not null default now()
);

-- ---------------------------------------------------------------------------
-- ledger — append-only source of truth.
--
-- amount is ALWAYS POSITIVE; direction is explicit (`debit`/`credit`) so a
-- negative amount can never exist (acceptance criterion: constraints reject
-- negative amounts). fee_kind categorizes the flow; direction says which way.
-- profile_id NULL marks bank-side rows (mint/burn/treasury movements).
-- Pixel references use (ref_district_id, ref_x, ref_y); both coords NULL or
-- both NOT NULL. ref_encounter_id links objective/boss payouts to encounters.
-- ---------------------------------------------------------------------------
create table public.ledger (
  id                bigint generated always as identity primary key,
  profile_id        uuid references public.profiles (id),
  currency          text not null check (currency in ('ink', 'token')),
  amount            integer not null check (amount > 0),
  direction         text not null check (direction in ('debit', 'credit')),
  fee_kind          text not null check (fee_kind in (
                      'buy', 'place_tax', 'reclaim_tax', 'rent', 'grant',
                      'auction_bid', 'auction_payout', 'refund',
                      'boss_transform', 'admin_adjust')),
  ref_district_id   uuid,
  ref_x             integer check (ref_x >= 0),
  ref_y             integer check (ref_y >= 0),
  ref_encounter_id  uuid,
  note              text,
  created_at        timestamptz not null default now(),
  check ((ref_x is null) = (ref_y is null)) -- pixel ref is all-or-nothing
);

create index ledger_profile_created_idx on public.ledger (profile_id, created_at);
create index ledger_district_idx on public.ledger (ref_district_id) where ref_district_id is not null;
create index ledger_fee_kind_idx on public.ledger (fee_kind);

-- Append-only enforcement at the trigger level too — blocks UPDATE/DELETE even
-- for roles that hold table grants (defence in depth beyond RLS/grants).
create function public.block_ledger_mutation() returns trigger
language plpgsql
as $$
begin
  raise exception 'ledger is append-only: % not permitted', tg_op
    using errcode = 'check_violation';
end;
$$;

create trigger ledger_no_update
  before update on public.ledger
  for each statement execute function public.block_ledger_mutation();

create trigger ledger_no_delete
  before delete on public.ledger
  for each statement execute function public.block_ledger_mutation();

-- ---------------------------------------------------------------------------
-- bank_parameters — every tunable rate lives here (principle 13: parameters
-- are data, never code). Money parameters MUST use value_type = 'integer';
-- value_numeric exists only for non-money ratios that genuinely need decimals
-- (e.g. a yield fraction) and is exact decimal, never float.
-- Seeds (placeholder values — playtest tuning items) in the next migration.
-- ---------------------------------------------------------------------------
create table public.bank_parameters (
  key           text primary key,
  description   text not null,
  value_type    text not null check (value_type in ('integer', 'numeric')),
  value_integer integer,
  value_numeric numeric(18, 6),
  updated_by    uuid references public.profiles (id), -- NULL = system/seed
  updated_at    timestamptz not null default now(),
  check (
    (value_type = 'integer' and value_integer is not null and value_numeric is null)
    or (value_type = 'numeric' and value_numeric is not null and value_integer is null)
  )
);

-- ---------------------------------------------------------------------------
-- issuance_schedule — objective-driven issuance (principle 12). New instances
-- of existing color/tier shapes are pure data. objective_ref is a nullable
-- text pointer (commission/encounter key) — intentionally not an FK so future
-- schedule entries can precede the objective definition existing.
-- NOTE: ink_color has NO black/white restriction here — boss events legitimately
-- issue reserved black/white ink; the player-facing RPC layer enforces that
-- players never receive it (concept principle 11).
-- ---------------------------------------------------------------------------
create table public.issuance_schedule (
  id            uuid primary key default gen_random_uuid(),
  ink_color     text not null check (ink_color ~ '^[0-9A-Fa-f]{6}$'),
  tier          text not null default 'standard',
  amount        integer not null check (amount > 0),
  window_start  timestamptz not null,
  window_end    timestamptz not null check (window_end > window_start),
  objective_ref text,
  created_at    timestamptz not null default now()
);

-- ---------------------------------------------------------------------------
-- districts — the world registry. size is a per-district parameter defaulting
-- to 64 (MVP default; never a constant in code — architecture §F).
-- base_color is the canvas base tone (middle grey, principle 11).
-- zone_type is an open text discriminator (residential, public, arena, ...):
-- new zone kinds are data, not schema changes (principle 7).
-- ---------------------------------------------------------------------------
create table public.districts (
  id               uuid primary key default gen_random_uuid(),
  name             text not null unique check (char_length(name) between 1 and 120),
  size             integer not null default 64 check (size > 0),
  zone_type        text not null default 'public',
  base_color       text not null default '808080' check (base_color ~ '^[0-9A-Fa-f]{6}$'),
  owner_profile_id uuid references public.profiles (id),
  claim_state      text not null default 'unclaimed'
                   check (claim_state in ('unclaimed', 'pending', 'auction', 'resolved', 'failed')),
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now()
);

-- Close the circular reference: profiles.home_district_id -> districts.id
alter table public.profiles
  add constraint profiles_home_district_fk
  foreign key (home_district_id) references public.districts (id);

-- ---------------------------------------------------------------------------
-- pixels — one row per occupied cell; empty cells simply have no row and the
-- district's base_color shows through. PK (district_id, x, y) per ticket.
--
-- BLACK/WHITE ENFORCEMENT BOUNDARY (ticket 002 task 7): the DB deliberately
-- does NOT check color_hex against ('000000','FFFFFF') — boss/god-mode events
-- must be able to place them (principle 11: "reserved for the banker/god-mode
-- adversary"). Player placements are blocked in the RPC layer (ticket 004),
-- which re-validates everything server-side. This comment is the documented
-- contract; verification/002.sql records the expectation.
-- ---------------------------------------------------------------------------
create table public.pixels (
  district_id      uuid not null references public.districts (id) on delete cascade,
  x                integer not null check (x >= 0),
  y                integer not null check (y >= 0),
  color_hex        text not null check (color_hex ~ '^[0-9A-Fa-f]{6}$'),
  owner_profile_id uuid not null references public.profiles (id),
  placed_at        timestamptz not null default now(),
  version          integer not null default 1 check (version > 0),
  primary key (district_id, x, y)
  -- Bounds check (x,y < district.size) is enforced by the placement RPC
  -- (ticket 004), which reads the district row atomically.
);

create index pixels_owner_idx on public.pixels (owner_profile_id);

-- ---------------------------------------------------------------------------
-- claims — real-estate claim flow (concept §4a). state: pending -> auction |
-- resolved | failed. Multiple rows may exist for one district during a
-- contest; the claims RPC (ticket 007) enforces one live pending/auction
-- chain per district and resolves losers as 'failed' with refunds.
-- ---------------------------------------------------------------------------
create table public.claims (
  id                 uuid primary key default gen_random_uuid(),
  district_id        uuid not null references public.districts (id) on delete cascade,
  claimer_profile_id uuid not null references public.profiles (id),
  state              text not null default 'pending'
                     check (state in ('pending', 'auction', 'resolved', 'failed')),
  window_end         timestamptz, -- set while state = 'pending'
  auction_id         uuid,        -- FK added below, after auctions exists
  created_at         timestamptz not null default now(),
  updated_at         timestamptz not null default now()
);

create index claims_district_idx on public.claims (district_id);
create index claims_claimer_idx on public.claims (claimer_profile_id);

-- ---------------------------------------------------------------------------
-- auctions — conflict-resolution mechanism, not speculation. reserve is in
-- tokens (integer). ends_at is extended on each bid (anti-snipe); the
-- extend_minutes default here is re-initialized from the bank parameter
-- `auction_extend_minutes` by the claims RPC (ticket 007) at auction start.
-- ---------------------------------------------------------------------------
create table public.auctions (
  id                 uuid primary key default gen_random_uuid(),
  claim_id           uuid not null unique references public.claims (id) on delete cascade,
  reserve            integer not null check (reserve >= 0),
  winner_profile_id  uuid references public.profiles (id),
  ends_at            timestamptz not null,
  extend_minutes     integer not null default 10 check (extend_minutes >= 0),
  created_at         timestamptz not null default now()
);

alter table public.claims
  add constraint claims_auction_fk
  foreign key (auction_id) references public.auctions (id);

-- ---------------------------------------------------------------------------
-- encounters — events are data, not code (principle 7). type is a text
-- CHECK listing the encounter types defined in docs/design/encounters.md;
-- params JSONB carries the per-instance payload (target patterns, budgets,
-- boss ink allocations, ...). target_district_ids is an open array — new
-- targets/instances are pure data.
-- ---------------------------------------------------------------------------
create table public.encounters (
  id                  uuid primary key default gen_random_uuid(),
  type                text not null check (type in (
                        'commission', 'boss', 'purge', 'pvp_battle', 'ink_tap')),
  target_district_ids uuid[] not null default '{}',
  starts_at           timestamptz not null,
  ends_at             timestamptz not null check (ends_at > starts_at),
  params              jsonb not null default '{}'::jsonb,
  state               text not null default 'scheduled'
                      check (state in ('scheduled', 'active', 'completed', 'cancelled', 'failed')),
  announcement        text,
  created_at          timestamptz not null default now()
);

create index encounters_state_window_idx on public.encounters (state, starts_at);

-- ---------------------------------------------------------------------------
-- admin_audit_log — every admin action lands here (architecture §G).
-- append-only in spirit; no UPDATE/DELETE policies exist for anyone.
-- ---------------------------------------------------------------------------
create table public.admin_audit_log (
  id          bigint generated always as identity primary key,
  admin_id    uuid not null references public.profiles (id),
  action_type text not null,
  target_type text not null,
  target_id   text not null,
  description text not null default '',
  created_at  timestamptz not null default now()
);

-- ---------------------------------------------------------------------------
-- shared trigger helper: keep updated_at honest
-- ---------------------------------------------------------------------------
create function public.set_updated_at() returns trigger
language plpgsql
as $$
begin
  new.updated_at := now();
  return new;
end;
$$;

create trigger wallets_set_updated_at before update on public.wallets
  for each row execute function public.set_updated_at();
create trigger bank_parameters_set_updated_at before update on public.bank_parameters
  for each row execute function public.set_updated_at();
create trigger districts_set_updated_at before update on public.districts
  for each row execute function public.set_updated_at();
create trigger claims_set_updated_at before update on public.claims
  for each row execute function public.set_updated_at();

-- ---------------------------------------------------------------------------
-- RLS — reads scoped, writes impossible from the client.
-- No INSERT/UPDATE/DELETE policies exist on ANY table: even with grants, a
-- request with no matching policy is rejected. All mutation flows through
-- SECURITY DEFINER functions (tickets 003+).
-- ---------------------------------------------------------------------------
alter table public.profiles         enable row level security;
alter table public.wallets          enable row level security;
alter table public.ledger           enable row level security;
alter table public.bank_parameters  enable row level security;
alter table public.issuance_schedule enable row level security;
alter table public.districts        enable row level security;
alter table public.pixels           enable row level security;
alter table public.claims           enable row level security;
alter table public.auctions         enable row level security;
alter table public.encounters       enable row level security;
alter table public.admin_audit_log  enable row level security;

-- Strip default table grants first, then grant back only SELECTs.
revoke all on all tables in schema public from anon, authenticated;
revoke all on all sequences in schema public from anon, authenticated;
-- Identity sequence for ledger: clients never insert, but keep grant off it.
alter default privileges in schema public revoke all on tables from anon, authenticated;
alter default privileges in schema public revoke all on sequences from anon, authenticated;

-- Public reads (ticket 002 task 12): world state + tunable parameters + schedule.
grant select on public.districts, public.pixels, public.encounters,
                 public.bank_parameters, public.issuance_schedule
  to anon, authenticated;

create policy districts_public_read  on public.districts  for select using (true);
create policy pixels_public_read     on public.pixels     for select using (true);
create policy encounters_public_read on public.encounters for select using (true);
-- Bank parameters are public by design: players can see every rate (transparency).
create policy bank_parameters_public_read on public.bank_parameters for select using (true);
create policy issuance_schedule_public_read on public.issuance_schedule for select using (true);

-- Profiles: display name / home district are public game identity. created_at
-- and the id↔auth mapping are harmless. (Wallets/ledger deliberately NOT here.)
grant select on public.profiles to anon, authenticated;
create policy profiles_public_read on public.profiles for select using (true);

-- Own-row reads: wallets, ledger, own claims/auctions.
grant select on public.wallets, public.ledger, public.claims, public.auctions
  to authenticated;

create policy wallets_own_read on public.wallets
  for select to authenticated using (profile_id = auth.uid());
create policy ledger_own_read on public.ledger
  for select to authenticated using (profile_id = auth.uid());
create policy claims_own_read on public.claims
  for select to authenticated using (claimer_profile_id = auth.uid());
create policy auctions_own_read on public.auctions
  for select to authenticated
  using (exists (
    select 1 from public.claims c
    where c.id = auctions.id and c.claimer_profile_id = auth.uid()
  ) or winner_profile_id = auth.uid());

-- admin_audit_log: NO client read policy. Admin dashboard (ticket 010) reads
-- it via a service-role / SECURITY DEFINER path with an admin check.