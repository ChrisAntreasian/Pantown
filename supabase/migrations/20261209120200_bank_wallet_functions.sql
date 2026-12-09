-- ============================================================================
-- Ticket 003 — Bank & wallet RPCs.
-- Sources: docs/design/mvp.md §2, concept.md §2 (bank is the only faucet),
-- architecture.md §E/§G (all mutation via server-side functions).
--
-- Shape follows the Color Registry pattern (Sites/Colors 002_marketplace_
-- functions.sql): RETURNS JSONB, SECURITY DEFINER, inline validation,
-- jsonb success/error objects — reused shape, not code.
--
-- Ground rules honored here:
--   * Integer math only. Every rate is a bank_parameters row; no rate
--     literal appears in any function body.
--   * Wallets are mutated ONLY here; every movement writes ledger rows in
--     the same transaction (ledger is the source of truth).
--   * buy_ink's balance guard lives inside the UPDATE ... WHERE clause, so
--     concurrent buys serialize on the wallet row and can never overdraft.
--
-- DESIGN NOTES (documented divergences / decisions):
--   * Admin identity: ticket 002 shipped no admin mechanism, but
--     admin_set_parameter needs an in-SQL check. Added
--     profiles.is_admin (boolean, default false). Promotion is a
--     service-role action (ticket 010 territory); no one is admin at seed.
--   * onboard_new_player hangs off an AFTER INSERT trigger on public.profiles
--     (not auth.users) because ledger.profile_id / wallets.profile_id FK to
--     profiles — an auth.users trigger would fire before the profile row
--     exists and the FK would fail. Signup (ticket 006) creates the profile;
--     the trigger funds the wallet.
--   * get_wallet / get_ledger are deliberately SECURITY INVOKER, not
--     DEFINER: RLS policies from 002 already scope both tables to the own
--     row (profile_id = auth.uid()). A DEFINER wrapper would either bypass
--     RLS (leaking every player's wallet/ledger) or need a hand-rolled
--     auth.uid() check duplicating RLS. Invoker = RLS does the scoping,
--     which is what "RLS-friendly reads" means in practice.
--   * buy_ink takes color_tier for forward compatibility (tiered pricing /
--     issuance tiers); MVP prices every tier at the single
--     ink_buy_price_tokens parameter. The tier is recorded in the ledger
--     note, not used in math.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- admin identity (see DESIGN NOTES above)
-- ---------------------------------------------------------------------------
alter table public.profiles
  add column is_admin boolean not null default false;

-- ---------------------------------------------------------------------------
-- Helper: parameter lookup. Reads the INTEGER value of a bank parameter.
-- Raises if the parameter is missing or is a numeric-typed row — callers of
-- money math must never silently receive NULL (integer-money rule).
-- ---------------------------------------------------------------------------
create or replace function public.get_bank_parameter_integer(p_key text)
returns integer
language plpgsql
stable
set search_path = public, pg_temp
as $$
declare
  v_type  text;
  v_value integer;
begin
  select value_type, value_integer
    into v_type, v_value
    from public.bank_parameters
   where key = p_key;

  if not found then
    raise exception 'bank parameter % is not configured', p_key;
  end if;
  if v_type <> 'integer' then
    raise exception 'bank parameter % must be integer-typed for money math', p_key;
  end if;
  return v_value;
end;
$$;

-- ---------------------------------------------------------------------------
-- Helper: compute_tax(amount, kind) — ticket 003 task 5.
-- kind: 'place' | 'reclaim'. Integer floor division (amount * pct / 100):
-- the bank never rounds in its own favor beyond the floor. Used by the
-- placement RPC (ticket 004); defined + unit-verified now.
-- ---------------------------------------------------------------------------
create or replace function public.compute_tax(p_amount integer, p_kind text)
returns integer
language plpgsql
stable
set search_path = public, pg_temp
as $$
declare
  v_percent integer;
begin
  if p_amount < 0 then
    raise exception 'compute_tax: amount must be non-negative, got %', p_amount;
  end if;

  if p_kind = 'place' then
    v_percent := public.get_bank_parameter_integer('place_tax_percent');
  elsif p_kind = 'reclaim' then
    v_percent := public.get_bank_parameter_integer('reclaim_tax_percent');
  else
    raise exception 'compute_tax: unknown tax kind %', p_kind;
  end if;

  return p_amount * v_percent / 100; -- integer floor division
end;
$$;

-- ---------------------------------------------------------------------------
-- onboard_new_player(user_id) — task 1.
-- Credits starter ink + tokens from bank parameters; writes one ledger
-- `grant` row per currency. Rejects if the profile is already funded
-- (ledger grant rows are the source of truth, checked before the wallet).
-- ---------------------------------------------------------------------------
create or replace function public.onboard_new_player(p_user_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_ink    integer;
  v_tokens integer;
begin
  if not exists (select 1 from public.profiles where id = p_user_id) then
    return jsonb_build_object('success', false,
      'error', 'profile_not_found', 'message', 'no such profile');
  end if;

  -- Idempotency: a funded wallet has grant ledger rows. The ledger (not the
  -- wallet cache) is the source of truth for "already onboarded".
  if exists (
    select 1 from public.ledger
     where profile_id = p_user_id and fee_kind = 'grant'
  ) then
    return jsonb_build_object('success', false,
      'error', 'already_onboarded', 'message', 'starter grant already paid');
  end if;

  v_ink    := public.get_bank_parameter_integer('starter_grant_ink');
  v_tokens := public.get_bank_parameter_integer('starter_grant_tokens');

  -- Ensure the wallet row exists (002 schema defaults it to 0/0), then fund.
  insert into public.wallets (profile_id)
  values (p_user_id)
  on conflict (profile_id) do nothing;

  update public.wallets
     set ink    = ink + v_ink,
         tokens = tokens + v_tokens
   where profile_id = p_user_id;

  insert into public.ledger (profile_id, currency, amount, direction, fee_kind, note)
  values
    (p_user_id, 'ink',   v_ink,    'credit', 'grant', 'starter grant: ink'),
    (p_user_id, 'token', v_tokens, 'credit', 'grant', 'starter grant: tokens');

  return jsonb_build_object('success', true,
    'ink', v_ink, 'tokens', v_tokens);
end;
$$;

-- Trigger wiring: profiles insert -> onboard. Errors propagate: a missing
-- bank parameter is a hard configuration failure at signup, not a silent skip.
create or replace function public.handle_new_profile_onboard()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  perform public.onboard_new_player(new.id);
  return new;
end;
$$;

create trigger profiles_onboard_new_player
  after insert on public.profiles
  for each row execute function public.handle_new_profile_onboard();

-- ---------------------------------------------------------------------------
-- buy_ink(user_id, amount, color_tier) — task 2.
-- Debits tokens at the bank price, credits ink, writes two `buy` ledger rows.
-- Balance guard lives inside the UPDATE (atomic, race-safe). Integer math:
-- total = amount * ink_buy_price_tokens.
-- ---------------------------------------------------------------------------
create or replace function public.buy_ink(
  p_user_id   uuid,
  p_amount    integer,
  p_color_tier text default 'standard'
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_price integer;
  v_total integer;
  v_wallet public.wallets%rowtype;
begin
  -- Identity binding: when a client role calls (auth.uid() set from the JWT),
  -- p_user_id must be the caller's own profile — no client-trusted ownership.
  -- Superuser/service contexts (auth.uid() NULL) bypass this (triggers,
  -- migrations, verification).
  if auth.uid() is not null and p_user_id is distinct from auth.uid() then
    return jsonb_build_object('success', false,
      'error', 'forbidden', 'message', 'may only buy ink for your own profile');
  end if;

  if p_amount is null or p_amount <= 0 then
    return jsonb_build_object('success', false,
      'error', 'invalid_amount', 'message', 'amount must be a positive integer');
  end if;
  if p_color_tier is null or char_length(p_color_tier) not between 1 and 32 then
    return jsonb_build_object('success', false,
      'error', 'invalid_tier', 'message', 'color_tier must be 1-32 characters');
  end if;

  v_price := public.get_bank_parameter_integer('ink_buy_price_tokens');
  v_total := p_amount * v_price;

  -- Atomic balance guard: the WHERE clause is the check; concurrent buyers
  -- serialize on the row lock, so no overdraft is possible.
  update public.wallets
     set tokens = tokens - v_total,
         ink    = ink + p_amount
   where profile_id = p_user_id
     and tokens >= v_total
  returning * into v_wallet;

  if not found then
    -- Distinguish "no wallet" from "insufficient funds" for the error message;
    -- either way nothing changed (the UPDATE matched no rows).
    if not exists (select 1 from public.wallets where profile_id = p_user_id) then
      return jsonb_build_object('success', false,
        'error', 'wallet_not_found', 'message', 'no wallet for this profile');
    end if;
    return jsonb_build_object('success', false,
      'error', 'insufficient_funds', 'message', 'token balance too low');
  end if;

  insert into public.ledger (profile_id, currency, amount, direction, fee_kind, note)
  values
    (p_user_id, 'token', v_total,   'debit',  'buy',
     format('bought %s ink (%s tier) @ %s tokens each', p_amount, p_color_tier, v_price)),
    (p_user_id, 'ink',   p_amount,  'credit', 'buy',
     format('bought %s ink (%s tier) from the bank', p_amount, p_color_tier));

  return jsonb_build_object('success', true,
    'ink_bought', p_amount,
    'tokens_spent', v_total,
    'price_per_ink', v_price,
    'ink_balance', v_wallet.ink,
    'tokens_balance', v_wallet.tokens);
end;
$$;

-- ---------------------------------------------------------------------------
-- Read helpers — task 3. SECURITY INVOKER on purpose (see DESIGN NOTES):
-- 002's RLS policies already scope wallets/ledger to the caller's own row.
-- ---------------------------------------------------------------------------
create or replace function public.get_wallet(p_user_id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = public, pg_temp
as $$
declare
  v_row public.wallets;
begin
  select * into v_row from public.wallets where profile_id = p_user_id;
  if not found then
    -- Under RLS this covers both "no wallet" and "not yours" identically —
    -- the function never reveals which (no information leak).
    return jsonb_build_object('success', false,
      'error', 'wallet_not_found', 'message', 'no wallet visible for this profile');
  end if;
  return jsonb_build_object('success', true,
    'profile_id', v_row.profile_id,
    'ink', v_row.ink,
    'tokens', v_row.tokens,
    'updated_at', v_row.updated_at);
end;
$$;

create or replace function public.get_ledger(p_user_id uuid, p_limit integer default 50)
returns jsonb
language plpgsql
stable
security invoker
set search_path = public, pg_temp
as $$
begin
  if p_limit is null then
    p_limit := 50;
  end if;
  p_limit := least(greatest(p_limit, 1), 500); -- clamp; never unbounded

  return coalesce(
    (select jsonb_agg(jsonb_build_object(
              'id', l.id,
              'currency', l.currency,
              'amount', l.amount,
              'direction', l.direction,
              'fee_kind', l.fee_kind,
              'ref_district_id', l.ref_district_id,
              'ref_x', l.ref_x,
              'ref_y', l.ref_y,
              'ref_encounter_id', l.ref_encounter_id,
              'note', l.note,
              'created_at', l.created_at
            ) order by l.id desc)
       from public.ledger l
      where l.profile_id = p_user_id
      limit p_limit),
    '[]'::jsonb);
end;
$$;

-- ---------------------------------------------------------------------------
-- admin_set_parameter(admin_id, key, value) — task 4.
-- In-SQL admin check; updates the integer-typed parameter; writes the audit
-- log. Rejects unknown keys and numeric-typed parameters (this RPC is
-- integer-only by design — no floats through the admin surface).
-- ---------------------------------------------------------------------------
create or replace function public.admin_set_parameter(
  p_admin_id uuid,
  p_key      text,
  p_value    integer
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_old      public.bank_parameters;
  v_new      public.bank_parameters;
begin
  -- Identity binding first (same rationale as buy_ink): a client may only act
  -- as itself, so knowing an admin's uuid grants nothing.
  if auth.uid() is not null and p_admin_id is distinct from auth.uid() then
    return jsonb_build_object('success', false,
      'error', 'forbidden', 'message', 'may only act as your own profile');
  end if;

  -- In-SQL admin check (is_admin added in this migration; no client can set
  -- it — profiles has no write policies).
  if not exists (
    select 1 from public.profiles
     where id = p_admin_id and is_admin
  ) then
    return jsonb_build_object('success', false,
      'error', 'permission_denied', 'message', 'caller is not an admin');
  end if;

  if p_value is null or p_value < 0 then
    return jsonb_build_object('success', false,
      'error', 'invalid_value', 'message', 'value must be a non-negative integer');
  end if;

  select * into v_old from public.bank_parameters where key = p_key;
  if not found then
    return jsonb_build_object('success', false,
      'error', 'unknown_parameter', 'message', format('no parameter named %s', p_key));
  end if;
  if v_old.value_type <> 'integer' then
    return jsonb_build_object('success', false,
      'error', 'wrong_value_type',
      'message', format('parameter % is numeric-typed; integer-only admin RPC', p_key));
  end if;

  update public.bank_parameters
     set value_integer = p_value,
         updated_by    = p_admin_id
   where key = p_key
  returning * into v_new;

  insert into public.admin_audit_log
    (admin_id, action_type, target_type, target_id, description)
  values
    (p_admin_id, 'set_parameter', 'bank_parameter', p_key,
     format('%s: %s -> %s', p_key, v_old.value_integer, v_new.value_integer));

  return jsonb_build_object('success', true,
    'key', p_key,
    'old_value', v_old.value_integer,
    'new_value', v_new.value_integer);
end;
$$;

-- ---------------------------------------------------------------------------
-- Grants — Supabase's default privileges grant EXECUTE on public functions
-- directly to anon/authenticated/service_role at creation time, so
-- "revoke from public" alone does NOT lock anything down: the anon grant
-- survives and anon can execute the RPCs. Revoke explicitly per role.
--   * onboard + its trigger wrapper + parameter helper: server-side only
--     (profiles trigger / signup flow), never client-callable. Trigger
--     execution doesn't need caller EXECUTE; service_role keeps nothing it
--     doesn't use.
--   * buy_ink, admin_set_parameter (in-SQL identity + admin check), read
--     helpers, compute_tax: authenticated only. anon gets nothing.
-- ---------------------------------------------------------------------------
revoke all on function public.onboard_new_player(uuid) from public, anon, authenticated, service_role;
revoke all on function public.handle_new_profile_onboard() from public, anon, authenticated, service_role;
revoke all on function public.get_bank_parameter_integer(text) from public, anon, authenticated, service_role;

revoke all on function public.buy_ink(uuid, integer, text) from public, anon;
revoke all on function public.admin_set_parameter(uuid, text, integer) from public, anon;
revoke all on function public.get_wallet(uuid) from public, anon;
revoke all on function public.get_ledger(uuid, integer) from public, anon;
revoke all on function public.compute_tax(integer, text) from public, anon;

grant execute on function public.buy_ink(uuid, integer, text) to authenticated;
grant execute on function public.admin_set_parameter(uuid, text, integer) to authenticated;
grant execute on function public.get_wallet(uuid) to authenticated;
grant execute on function public.get_ledger(uuid, integer) to authenticated;
grant execute on function public.compute_tax(integer, text) to authenticated;
-- get_bank_parameter_integer stays server-side only (helpers only).