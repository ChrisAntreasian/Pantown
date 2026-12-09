-- ============================================================================
-- Ticket 014 (review follow-up m3) — grants hygiene: zero anon-executable
-- functions in schema public.
--
-- Measured state before this migration: anon held EXECUTE on
--   block_ledger_mutation, set_updated_at, check_encounter,
--   get_active_encounters, get_claims_state
-- (inherited default privileges for functions — 002 only revoked defaults on
-- tables/sequences). The app's browser client never calls PostgREST directly;
-- every call is a server-side route shell using the service_role key, so anon
-- needs no execute grants at all.
--
-- Trigger functions (block_ledger_mutation, set_updated_at) fire through
-- table triggers, which do not consult EXECUTE grants — revoking anon is a
-- pure surface reduction. authenticated keeps its existing grants on
-- check_encounter / get_active_encounters / get_claims_state (session auth,
-- ticket 013, may still use them with a user token).
-- ============================================================================

revoke execute on function public.block_ledger_mutation() from anon;
revoke execute on function public.set_updated_at() from anon;
revoke execute on function public.check_encounter(uuid) from anon;
revoke execute on function public.get_active_encounters() from anon;
revoke execute on function public.get_claims_state(uuid) from anon;

-- Close the leak at the source: functions created in schema public no longer
-- inherit EXECUTE for anon (mirrors 002's table/sequence default-privilege
-- revokes).
alter default privileges in schema public revoke execute on functions from anon;