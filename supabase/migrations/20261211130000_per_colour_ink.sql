-- ============================================================================
-- Ticket 023 — Per-colour ink balances + banker-set colour names.
-- Decision locked 2026-12-11: players own ink PER COLOUR, and when the
-- banker mints a colour they can also set its name.
--
-- SCOPE (manager, 2026-12-11): FOUNDATION only. Placement keeps spending the
-- fungible `wallets.ink` exactly as ticket 021 built it — this ticket adds
-- the per-colour credit table + the colour-name registry; switching placement
-- to spend per-colour ink is a phase-2 economy change (follow-up ticket).
--
-- Colour-hex convention: storage is ALWAYS lowercase 6-hex. The check allows
-- mixed case (matching admin_issue_ink's input validation), but every writer
-- lower-cases before storing so 'FF0000' and 'ff0000' can never become two
-- rows / two registry entries.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- wallet_ink — per-colour balance rows. One row per (profile, colour);
-- amount is a positive-integer credit cache like wallets.ink (ledger remains
-- the source of truth; only SECURITY DEFINER RPCs write here).
-- ---------------------------------------------------------------------------
create table public.wallet_ink (
  profile_id uuid not null references public.profiles (id) on delete cascade,
  color_hex  text not null check (color_hex ~ '^[0-9A-Fa-f]{6}$'),
  amount     integer not null check (amount >= 0),
  primary key (profile_id, color_hex)
);

-- RLS: own-row reads only (mirrors wallets_own_read); no write policies —
-- issuance credits via the SECURITY DEFINER admin_issue_ink below.
alter table public.wallet_ink enable row level security;
grant select on public.wallet_ink to authenticated;
create policy wallet_ink_own_read on public.wallet_ink
  for select to authenticated using (profile_id = auth.uid());

-- ---------------------------------------------------------------------------
-- wallet_ink_balances(p_profile_id) -> jsonb map {color_hex: amount}.
-- SECURITY DEFINER with a fixed search_path (003/021 pattern) and identity
-- binding: a signed-in caller may only read their OWN balances; server-side
-- service contexts (auth.uid() NULL, e.g. service_role) are exempt.
-- Success returns a plain {color: amount} map (jars-ready for ticket 020:
-- jar fill % = deployed / total per colour; total = 0 simply has no row);
-- a profile with no per-colour rows reads '{}'. Identity violations return
-- {success:false, error:'forbidden'} — the 003-pattern refusal object.
-- ---------------------------------------------------------------------------
create or replace function public.wallet_ink_balances(p_profile_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
begin
  -- Identity binding (003 pattern): own balances only. Superuser/service
  -- contexts (auth.uid() NULL) bypass.
  if auth.uid() is not null and p_profile_id is distinct from auth.uid() then
    return jsonb_build_object('success', false,
      'error', 'forbidden', 'message', 'may only read your own ink balances');
  end if;

  return coalesce(
    (select jsonb_object_agg(color_hex, amount)
       from public.wallet_ink
      where profile_id = p_profile_id),
    '{}'::jsonb);
end;
$$;

-- Grants (014 hygiene): nothing new for anon. authenticated + service_role
-- only (ticket 020's session path calls it with the user's access token).
revoke all on function public.wallet_ink_balances(uuid) from public, anon;
grant execute on function public.wallet_ink_balances(uuid) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- colour_names — GLOBAL (not per-profile) registry of banker-set colour
-- names, for jar labels / pixel tooltips for everyone (harmless game data,
-- public read like district names). Writes ONLY via admin RPCs (no write
-- policies; RLS blocks everything else). Last banker write wins.
-- ---------------------------------------------------------------------------
create table public.colour_names (
  color_hex  text primary key check (color_hex ~ '^[0-9A-Fa-f]{6}$'),
  name       text not null check (char_length(name) between 1 and 64),
  set_by     uuid not null references public.profiles (id), -- every write is an admin RPC
  updated_at timestamptz not null default now()
);

alter table public.colour_names enable row level security;
grant select on public.colour_names to anon, authenticated;
create policy colour_names_public_read on public.colour_names
  for select using (true);

-- ---------------------------------------------------------------------------
-- admin_issue_ink — create-or-replace of PR #2's function, signature extended
-- with optional p_color_name (banker-set colour name, requirement locked
-- 2026-12-11). Guards from PR #2 kept verbatim; ADDITIONS:
--   * upsert-credit wallet_ink for the issued colour (the fungible
--     wallets.ink credit + ledger + audit rows stay unchanged — the fungible
--     column remains the spendable balance until the phase-2 switch),
--   * when p_color_name is present: validate (non-empty after trim, <= 64
--     chars) and upsert colour_names (last banker write wins; the audit row
--     records the name). When absent, an existing registry entry is untouched.
-- The old 5-arg signature is dropped so callers only ever see the 6-arg one
-- (p_note and p_color_name both default null; named-arg calls of the old
-- shape keep working).
-- ---------------------------------------------------------------------------
drop function if exists public.admin_issue_ink(uuid, uuid, integer, text, text);

create or replace function public.admin_issue_ink(
  p_admin_id   uuid,
  p_profile_id uuid,
  p_amount     integer,
  p_color_hex  text,
  p_note       text default null,
  p_color_name text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_wallet public.wallets;
  v_name   text := btrim(p_color_name);
begin
  -- Identity binding (003 pattern).
  if auth.uid() is not null and p_admin_id is distinct from auth.uid() then
    return jsonb_build_object('success', false,
      'error', 'forbidden', 'message', 'may only act as your own profile');
  end if;

  -- In-SQL admin check (003 pattern).
  if not exists (
    select 1 from public.profiles
     where id = p_admin_id and is_admin
  ) then
    return jsonb_build_object('success', false,
      'error', 'permission_denied', 'message', 'caller is not an admin');
  end if;

  if p_profile_id is null
     or not exists (select 1 from public.profiles where id = p_profile_id) then
    return jsonb_build_object('success', false,
      'error', 'profile_not_found', 'message', 'no such profile');
  end if;

  if p_amount is null or p_amount <= 0 then
    return jsonb_build_object('success', false,
      'error', 'invalid_amount', 'message', 'amount must be a positive integer');
  end if;

  if p_color_hex is null or p_color_hex !~ '^[0-9A-Fa-f]{6}$' then
    return jsonb_build_object('success', false,
      'error', 'invalid_color', 'message', 'color_hex must be 6 hex characters');
  end if;

  -- Colour-name validation (ticket 023): non-empty after trim, <= 64 chars.
  -- Checked BEFORE any mutation so a bad name can never half-apply.
  if p_color_name is not null and (v_name = '' or char_length(v_name) > 64) then
    return jsonb_build_object('success', false,
      'error', 'invalid_color_name',
      'message', 'colour name must be 1-64 characters');
  end if;

  -- Fungible credit (unchanged from PR #2 — still the spendable balance).
  update public.wallets
     set ink = ink + p_amount
   where profile_id = p_profile_id
  returning * into v_wallet;

  if not found then
    return jsonb_build_object('success', false,
      'error', 'wallet_not_found', 'message', 'no wallet for this profile');
  end if;

  -- Per-colour credit (ticket 023). Stored lowercase; amount check >= 0 in
  -- the table makes a negative credit impossible even if guards regressed.
  insert into public.wallet_ink (profile_id, color_hex, amount)
  values (p_profile_id, lower(p_color_hex), p_amount)
  on conflict (profile_id, color_hex)
    do update set amount = public.wallet_ink.amount + excluded.amount;

  -- Ledger row: note states the colour grant explicitly (and the name when
  -- the banker set one). Append-only; amount stays a positive integer.
  insert into public.ledger
    (profile_id, currency, amount, direction, fee_kind, note)
  values
    (p_profile_id, 'ink', p_amount, 'credit', 'admin_adjust',
     format('banker issued %s ink of colour %s%s%s',
            p_amount, lower(p_color_hex),
            coalesce(' named "' || v_name || '"', ''),
            coalesce(' — ' || btrim(p_note), '')));

  -- Colour-name registry (ticket 023): last banker write wins. Absent name
  -- leaves an existing entry untouched.
  if p_color_name is not null then
    insert into public.colour_names (color_hex, name, set_by, updated_at)
    values (lower(p_color_hex), v_name, p_admin_id, now())
    on conflict (color_hex) do update
       set name       = excluded.name,
           set_by     = excluded.set_by,
           updated_at = now();
  end if;

  insert into public.admin_audit_log
    (admin_id, action_type, target_type, target_id, description)
  values
    (p_admin_id, 'issue_ink', 'profile', p_profile_id::text,
     format('issued %s ink (colour %s%s)%s',
            p_amount, lower(p_color_hex),
            coalesce(' — named "' || v_name || '"', ''),
            coalesce(' — ' || btrim(p_note), '')));

  return jsonb_build_object('success', true,
    'profile_id', p_profile_id,
    'ink_issued', p_amount,
    'color_hex', lower(p_color_hex),
    'color_name', (select name from public.colour_names
                    where color_hex = lower(p_color_hex)),
    'ink_balance', v_wallet.ink);
end;
$$;

-- Grants (003/012/021 pattern): in-SQL identity + admin checks make
-- caller-supplied ids safe — authenticated only, anon denied (014 hygiene:
-- no new anon EXECUTE anywhere).
revoke all on function public.admin_issue_ink(uuid, uuid, integer, text, text, text)
  from public, anon;
grant execute on function public.admin_issue_ink(uuid, uuid, integer, text, text, text)
  to authenticated;