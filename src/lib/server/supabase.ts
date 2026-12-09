// Server-only Supabase (PostgREST) access for API routes.
//
// WHY NOT @supabase/supabase-js: no new dependencies are authorized in this
// ticket; the Data API is plain REST, so fetch + apikey headers is enough.
//
// All writes go through the SECURITY DEFINER RPCs (place_pixel / reclaim_pixel)
// with the service_role key — the client never writes to tables directly
// (AGENTS.md discipline). Identity: until auth lands (ticket 006) the viewer
// passes an explicitly chosen dev actor id; the RPCs' auth.uid() binding stays
// dormant for service-key calls (auth.uid() NULL) by design. DO NOT expose
// the service key to the browser.

import { SUPABASE_SERVICE_ROLE_KEY, SUPABASE_URL } from '$app/env/private';

function supabaseUrl(): string {
	if (!SUPABASE_URL) throw new Error('SUPABASE_URL is not configured (see .env.example)');
	return SUPABASE_URL.replace(/\/$/, '');
}

function serviceKey(): string {
	if (!SUPABASE_SERVICE_ROLE_KEY) {
		throw new Error('SUPABASE_SERVICE_ROLE_KEY is not configured (see .env.example)');
	}
	return SUPABASE_SERVICE_ROLE_KEY;
}

/** Fetch from the Supabase Data API as service_role. */
export async function sbFetch(path: string, init: RequestInit = {}): Promise<Response> {
	const headers = new Headers(init.headers);
	headers.set('apikey', serviceKey());
	headers.set('authorization', `Bearer ${serviceKey()}`);
	if (init.body !== undefined && !headers.has('content-type')) {
		headers.set('content-type', 'application/json');
	}
	const res = await fetch(`${supabaseUrl()}/rest/v1/${path}`, { ...init, headers });
	if (!res.ok) {
		const body = await res.text();
		throw new Error(`Supabase ${path} failed (${res.status}): ${body}`);
	}
	return res;
}

/**
 * SELECT with pagination: PostgREST caps responses at api.max_rows (1000
 * locally), so walk offset/limit windows until a short page arrives.
 */
export async function sbSelectAll<T>(table: string, query: string, cap = 10000): Promise<T[]> {
	const pageSize = 1000;
	const out: T[] = [];
	for (let offset = 0; offset < cap; offset += pageSize) {
		const res = await sbFetch(
			`${table}?${query}&limit=${pageSize}&offset=${offset}`,
			{ headers: { prefer: 'count=none' } }
		);
		const rows = (await res.json()) as T[];
		out.push(...rows);
		if (rows.length < pageSize) break;
	}
	return out;
}

/** Call a Postgres function through PostgREST (service_role). */
export async function sbRpc<T>(fn: string, args: Record<string, unknown>): Promise<T> {
	const res = await sbFetch(`rpc/${fn}`, { method: 'POST', body: JSON.stringify(args) });
	return (await res.json()) as T;
}