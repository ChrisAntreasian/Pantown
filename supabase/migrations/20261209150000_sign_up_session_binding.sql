-- ============================================================================
-- Ticket 013 (session auth) — bind sign_up to the session user. Additive only.
--
-- Before: sign_up(p_display_name) generated a fresh uuid, inserted an
-- auth.users stub, and created the profile — no caller binding (the route was
-- server-side with the service key; see 005 DESIGN NOTES).
--
-- Now (ticket 013 task 3): magic-link sign-in creates the auth.users row, so
-- when sign_up runs with a user token (auth.uid() non-NULL) it binds the new
-- profile to THAT auth user instead of generating an id — the identity
-- equivalent of the 003/004 "p_user_id is distinct from auth.uid()" pattern
-- (there is no target parameter to compare; the session user IS the target).
-- A session user who already has a profile is refused (profile_exists) —
-- no double starter grants. The service-key path (auth.uid() NULL, used by
-- seeds/cron/dev tooling) keeps the old stub behavior unchanged.
--
-- Grants: EXECUTE to authenticated is added so the route can call sign_up
-- with the user's token. Nothing revoked in 014 is re-granted.
-- ============================================================================

create or replace function public.sign_up(p_display_name text)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_user_id  uuid := auth.uid();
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

  -- Session binding: the profile belongs to the signed-in auth user. A second
  -- profile for the same auth user would double-fund the starter grant.
  if v_user_id is not null and exists (select 1 from public.profiles where id = v_user_id) then
    return jsonb_build_object('success', false,
      'error', 'profile_exists',
      'message', 'this account already has a profile');
  end if;

  -- Service-key path (no session): keep the historical stub behavior.
  if v_user_id is null then
    v_user_id := gen_random_uuid();
    insert into auth.users (id, email, email_confirmed_at)
    values (v_user_id, 'signup-' || v_user_id || '@signup.invalid', now());
  end if;

  -- District grid size is the bank parameter, never a code constant (§4/§F).
  v_size := public.get_bank_parameter_integer('district_size');

  -- Profile insert fires handle_new_profile_onboard (003): starter ink +
  -- tokens land in the wallet via ledger grant rows, same transaction.
  insert into public.profiles (id, display_name)
  values (v_user_id, v_name);

  -- Generated home base (see 005 DESIGN NOTES): owned, never contested.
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

comment on function public.sign_up(text) is
  'Create the caller''s profile + home base. Session-bound: auth.uid() non-NULL binds the profile to the signed-in auth user (013); service-key calls (auth.uid() NULL) keep the legacy stub behavior for seeds/tooling.';

-- 013: the signup route calls sign_up with the user's access token so the
-- binding above is live. (005 revoked it from public/anon/authenticated when
-- there was no session to bind to; this is additive for authenticated only.)
revoke all on function public.sign_up(text) from public;
grant execute on function public.sign_up(text) to authenticated;
