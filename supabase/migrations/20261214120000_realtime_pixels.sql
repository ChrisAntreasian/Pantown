-- ---------------------------------------------------------------------------
-- Live editing (ticket 011): realtime broadcast of public.pixels changes.
-- The per-cell commit RPCs stay the source of truth — this only makes their
-- effects visible sooner via district-scoped Supabase Realtime (clients
-- re-fetch truth; polling remains the fallback).
--
-- REPLICA IDENTITY FULL — kept deliberately: UPDATE events must carry changed
-- non-key columns (colour/owner/version) and DELETE events the old row, or
-- clients could not tell "someone reclaimed my cell" from "a cell vanished".
-- The default identity ships only the PK, which would break that detection.
-- Cost: larger WAL records on pixels' hot writes; accepted at MVP scale —
-- revisit (filtered publication or a lightweight version channel) if WAL
-- volume ever bites.
--
-- Publication membership is added idempotently: local realtime does not
-- auto-add tables, and re-running must not error if the table is already a
-- member (or the publication is absent, e.g. bare PG).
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
