-- ---------------------------------------------------------------------------
-- Live editing (ticket 011): realtime tile broadcast, district-scoped.
--
-- The per-cell commit RPCs (ticket 004) stay the single source of truth —
-- this migration only makes their effects VISIBLE sooner: Supabase Realtime
-- streams WAL changes on public.pixels to district-scoped clients, which
-- re-fetch pixels/tile (ETag-aware). Polling stays the fallback; nothing here
-- changes commit semantics, and pixels' public-read RLS policy is what
-- authorizes the anon/authenticated realtime subscriptions.
--
--   * REPLICA IDENTITY FULL — DELETE events on pixels must carry the old row
--     (the default identity only ships the PK), so a client can tell "someone
--     reclaimed my cell" from "a cell vanished for other reasons".
--   * Publication membership is added idempotently: local realtime does not
--     auto-add tables, and re-running must not error if the table is already
--     a member (or the publication is absent entirely, e.g. bare PG).
-- ---------------------------------------------------------------------------

alter table public.pixels replica identity full;

do $$
begin
	if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
		if not exists (
			select 1
			from pg_publication_tables
			where pubname = 'supabase_realtime'
			  and schemaname = 'public'
			  and tablename = 'pixels'
		) then
			alter publication supabase_realtime add table public.pixels;
		end if;
	end if;
end
$$;