-- ============================================================================
-- Ticket 005 — Rent accrual: scheduled, treasury-funded rent on deployed ink.
-- Sources: docs/design/concept.md §2 (principles 4, 5, 10, 13), §3 (rent is
-- an income faucet paid by the bank), §9 decision "Rent payer: agreed" —
-- rent paid from BANK TREASURY at an admin-set yield, NOT the tax-funded
-- pool. Rent proportional to deployed ink value is the built-in Sybil
-- defense (Syil accounts must buy ink at real cost first).
--
-- Ground rules honored here:
--   * Integer math only. Rent = deployed_value * rent_yield_percent / 100
--     (integer floor). Both rates are bank_parameters rows; no literal rate.
--   * Treasury-funded: rent debits public.bank_treasury (single row, tokens)
--     and writes bank-side ledger rows (profile_id NULL = bank-side movement,
--     the 002 convention). The tokens >= 0 CHECK plus a guarded UPDATE make
--     a negative treasury impossible; shortfalls skip + log (RAISE NOTICE +
--     profiles_skipped counter), never go negative.
--   * Idempotent per accrual window: rent_periods.window_start is the PK and
--     accrue_rent() takes a transaction-scoped advisory lock, so re-runs (and
--     concurrent runs) can never double-pay a window.
--   * Deployment state is computed server-side from pixels (owner_profile_id
--     + recorded ink_cost); nothing client-supplied enters the math.
--
-- DESIGN DECISIONS (documented per ticket task 1/3):
--   * Rent is credited in TOKENS, not ink. Tokens are the spendable faucet
--     currency (ink is bought WITH tokens — buy_ink); paying rent in ink
--     would inflate the scarce deployment resource itself and make deployed
--     value compound for free, weakening the Sybil cost the concept relies
--     on. Tokens keep "ink at work" a yield on investment, spendable on more
--     ink. Ledger fee_kind 'rent', currency 'token'.
--   * Deployed value = sum(pixels.ink_cost) per owner — the ink actually
--     consumed to deploy, recorded at place time (004). Repaints count the
--     new charge; reclaimed cells stop earning immediately.
--   * Accrual window: bank parameter `rent_accrual_interval_minutes`
--     (placeholder 60). Window boundaries are aligned epoch buckets of the
--     interval, so a retune can't shift an in-flight window. Each run
--     settles the LAST COMPLETED window [start, end); the partial current
--     window is never paid early.
--   * Scheduling: pg_cron (Supabase-supported extension), job
--     `faucet-rent-accrual` every 5 minutes calling accrue_rent(). The 5-min
--     cadence settles each window within 5 minutes of its boundary; runs
--     inside an already-settled window are no-ops (already_processed).
--     Manual/service invocation is also fine — the window PK makes it safe.
--   * Per-profile aggregate ledger row per window (one `rent` credit each),
--     not per pixel: at 64×64 districts a per-pixel row would drown the
--     ledger and buy nothing — the note carries pixel count + value. Ledger
--     pixel refs (ref_x/ref_y) stay NULL on rent rows; the 002 CHECK keeps
--     refs all-or-nothing, and an aggregate row references no single cell.
--   * Profiles whose rent floors to 0 (tiny deployment, low yield) get no
--     row — the ledger CHECK (amount > 0) forbids zero rows, and a 0 rent is
--     indistinguishable from "not eligible yet". They earn again once their
--     value crosses the floor.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- pg_cron (task 3): Supabase-supported scheduler. Jobs live in cron.job and
-- survive until the database is dropped; `supabase db reset` re-runs this
-- migration and reschedules.
-- NOTE: this pg_cron build installs its SQL surface in the `cron` schema
-- (cron.schedule / cron.unschedule), NOT under `extensions` — `create
-- extension ... with schema extensions` is a no-op for a non-relocatable
-- extension and `extensions.cron.schedule(...)` parses as a three-part
-- (cross-database) name and fails. Schedule via plain `cron.schedule`.
-- ---------------------------------------------------------------------------
create extension if not exists pg_cron;

-- ---------------------------------------------------------------------------
-- bank_treasury — the rent payer (concept §9). Single row by construction:
-- id is a boolean PK that can only ever be true, so a second row is a
-- constraint violation. tokens is the payout reserve; the CHECK makes a
-- negative treasury a schema-level impossibility.
-- ---------------------------------------------------------------------------
create table public.bank_treasury (
  id         boolean primary key not null default true check (id),
  tokens     integer not null default 0 check (tokens >= 0),
  updated_at timestamptz not null default now()
);

create trigger bank_treasury_set_updated_at before update on public.bank_treasury
  for each row execute function public.set_updated_at();

-- PLACEHOLDER seed (banker-tunable via SQL/admin surfaces; rent draws from it).
insert into public.bank_treasury (id, tokens) values (true, 10000000);

-- ---------------------------------------------------------------------------
-- rent_periods — one row per settled accrual window. window_start is the
-- idempotency key: a window is settled exactly once, ever. Also the audit
-- trail for treasury shortfalls (profiles_skipped) and totals.
-- ---------------------------------------------------------------------------
create table public.rent_periods (
  window_start     timestamptz primary key,
  window_end       timestamptz not null check (window_end > window_start),
  processed_at     timestamptz not null default now(),
  total_paid       integer not null default 0 check (total_paid >= 0),
  profiles_paid    integer not null default 0 check (profiles_paid >= 0),
  profiles_skipped integer not null default 0 check (profiles_skipped >= 0),
  check (window_end - window_start > interval '0 seconds')
);

-- ---------------------------------------------------------------------------
-- New banker knob: accrual window length. Data, not code (principle 13).
-- ---------------------------------------------------------------------------
insert into public.bank_parameters (key, description, value_type, value_integer) values
  ('rent_accrual_interval_minutes',
   'PLACEHOLDER: length of one rent accrual window in minutes. pg_cron runs accrue_rent() every 5 minutes; each run settles the last completed window exactly once.',
   'integer', 60);

-- ---------------------------------------------------------------------------
-- accrue_rent() — task 1+2. SECURITY DEFINER, scheduled by pg_cron (also
-- callable by service_role). Settles the last completed accrual window:
--   * advisory xact lock — concurrent runs serialize, no double-pay;
--   * rent_periods PK — a window is never settled twice, even across crashes;
--   * treasury row locked FOR UPDATE for the whole run; payouts are drawn
--     from the locked balance, so the treasury can never go negative;
--   * deterministic order (owner id) so a treasury shortfall skips the same
--     predictable tail every time; skipped profiles are counted + NOTICE-logged.
-- ---------------------------------------------------------------------------
create or replace function public.accrue_rent()
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_interval  integer;
  v_yield     integer;
  v_window_end   timestamptz;
  v_window_start timestamptz;
  v_remaining integer;
  v_total_paid integer := 0;
  v_paid       integer := 0;
  v_skipped    integer := 0;
  v_rent       integer;
  rec          record;
begin
  -- Serialize concurrent runs before anything else (cheap: one lock row).
  perform pg_advisory_xact_lock(hashtext('faucet_rent_accrual'));

  v_interval := public.get_bank_parameter_integer('rent_accrual_interval_minutes');
  v_yield    := public.get_bank_parameter_integer('rent_yield_percent');
  if v_interval <= 0 then
    raise exception 'rent_accrual_interval_minutes must be positive, got %', v_interval;
  end if;
  if v_yield < 0 then
    raise exception 'rent_yield_percent must be non-negative, got %', v_yield;
  end if;

  -- Epoch-aligned window boundaries for the current interval. Settle the
  -- LAST COMPLETED window: [start, end) where end = floor(now) rounded down
  -- to an interval bucket. The partial window in progress is not paid.
  v_window_end   := to_timestamp(
    floor(extract(epoch from now()) / (v_interval * 60)) * (v_interval * 60));
  v_window_start := v_window_end - make_interval(mins => v_interval);

  -- Idempotency (task 1): this window may already be settled — never re-pay.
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
    select p.owner_profile_id as pid,
           count(*)::integer  as pixel_count,
           sum(p.ink_cost)::integer as deployed_value
      from public.pixels p
     group by p.owner_profile_id
     order by p.owner_profile_id -- deterministic, so shortfalls are predictable
  loop
    v_rent := rec.deployed_value * v_yield / 100; -- integer floor (principle 10)

    if v_rent <= 0 then
      continue; -- ledger forbids amount 0; tiny deployments earn nothing yet
    end if;

    if v_rent > v_remaining then
      -- Task 2: prevent negative treasury — skip + log, keep the rest intact.
      v_skipped := v_skipped + 1;
      raise notice 'rent accrual %: treasury short for % (needs %, has %)',
        v_window_start, rec.pid, v_rent, v_remaining;
      continue;
    end if;

    insert into public.wallets (profile_id)
    values (rec.pid) on conflict (profile_id) do nothing;

    update public.wallets
       set tokens = tokens + v_rent
     where profile_id = rec.pid;

    insert into public.ledger
      (profile_id, currency, amount, direction, fee_kind, note)
    values
      (rec.pid, 'token', v_rent, 'credit', 'rent',
       format('rent for window %s..%s: %s pixels, deployed value %s @ %s%%',
              v_window_start, v_window_end, rec.pixel_count,
              rec.deployed_value, v_yield));

    v_remaining  := v_remaining - v_rent;
    v_total_paid := v_total_paid + v_rent;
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
-- get_income_summary(p_user_id) — task 4 backend. "Ink at work" read:
-- deployed count + value, the yield/interval knobs, estimated rent/day,
-- lifetime rent earned, and the recent rent ledger entries.
--
-- SECURITY INVOKER on purpose (003 pattern): pixels are public-read, and the
-- ledger query is RLS-scoped to the caller's own rows for client calls —
-- with the identity binding below, a client can only ever summarize itself.
-- The service role bypasses RLS by design (API-route dev-actor pattern).
-- Parameters are read directly from bank_parameters (public-read by design)
-- rather than via get_bank_parameter_integer, which is revoked from client
-- roles (003 grants) and would fail under INVOKER execution.
--
-- Estimated rent/day mirrors accrue_rent's integer floor math:
--   per window: floor(value * yield / 100)
--   per day:    floor(value * yield * 1440 / (interval * 100))
-- (floor applied once, at the end — the estimate never overstates).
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
    'estimated_rent_per_day', v_value * v_yield * 1440 / (v_interval * 100),
    'lifetime_rent_tokens', v_lifetime,
    'recent_rent', v_recent);
end;
$$;

-- ---------------------------------------------------------------------------
-- RLS for the new tables (002 pattern: reads scoped, writes impossible).
-- bank_treasury: public read (transparency — every rate is player-visible).
-- rent_periods: NO client reads — it is an internal settlement log (the
-- player-visible history is the ledger's rent rows, already own-row scoped).
-- ---------------------------------------------------------------------------
alter table public.bank_treasury enable row level security;
alter table public.rent_periods enable row level security;

revoke all on public.bank_treasury, public.rent_periods from anon, authenticated;
grant select on public.bank_treasury to anon, authenticated;

create policy bank_treasury_public_read on public.bank_treasury
  for select using (true);
-- (rent_periods deliberately gets no policy: not client-readable.)

-- ---------------------------------------------------------------------------
-- Grants (003/004 pattern — Supabase default privileges hand EXECUTE to
-- anon/authenticated/service_role at creation; revoke explicitly):
--   * accrue_rent: server-side only (pg_cron runs as the scheduling
--     superuser; service_role keeps EXECUTE for manual/admin triggers).
--   * get_income_summary: authenticated only, identity-bound inside.
-- ---------------------------------------------------------------------------
revoke all on function public.accrue_rent() from public, anon, authenticated;
grant execute on function public.accrue_rent() to service_role;

revoke all on function public.get_income_summary(uuid) from public, anon;
grant execute on function public.get_income_summary(uuid) to authenticated;

-- ---------------------------------------------------------------------------
-- Schedule (task 3): every 5 minutes. Each window (default 60 min) settles
-- on the first tick after its boundary; later ticks are already_processed
-- no-ops. Cadence is intentionally cheaper than the window — the job is a
-- settlement trigger, not the rent clock (the window math is).
-- ---------------------------------------------------------------------------
select cron.schedule(
  'faucet-rent-accrual',
  '*/5 * * * *',
  $$select public.accrue_rent()$$
);