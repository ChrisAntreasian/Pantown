// Server-only Supabase (PostgREST) access for API routes: plain fetch +
// apikey headers instead of @supabase/supabase-js (no new deps authorized).
// Service key stays server-side; all writes go through SECURITY DEFINER RPCs.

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
		console.error(`[sbFetch] Supabase ${path} failed (${res.status}): ${body}`);
		throw new Error(`Supabase request failed (${res.status})`);
	}
	return res;
}

/**
 * Walk offset/limit pages until a short page arrives (complete set) or the
 * walk passes `cap` (truncated -> throw). A full page AT exactly `cap` is not
 * truncation — one extra probe page decides (CR PR #10 f5).
 */
export async function sbSelectAllPaged<T>(
	fetchPage: (offset: number, limit: number) => Promise<T[]>,
	cap = 10000
): Promise<T[]> {
	const pageSize = 1000;
	const out: T[] = [];
	for (let offset = 0; offset <= cap; offset += pageSize) {
		const rows = await fetchPage(offset, pageSize);
		out.push(...rows);
		if (rows.length < pageSize) return out; // short page — complete set
	}
	throw new Error(`sbSelectAll: result truncated past cap ${cap}`);
}

/** SELECT with pagination past PostgREST's api.max_rows cap; throws rather
 * than serving an incomplete set silently (ticket 024 item 14). */
export async function sbSelectAll<T>(table: string, query: string, cap = 10000): Promise<T[]> {
	return sbSelectAllPaged<T>(
		(offset, limit) =>
			sbFetch(`${table}?${query}&limit=${limit}&offset=${offset}`, {
				headers: { prefer: 'count=none' }
			}).then((res) => res.json() as Promise<T[]>),
		cap
	);
}

/** Call a Postgres function through PostgREST (service_role). */
export async function sbRpc<T>(fn: string, args: Record<string, unknown>): Promise<T> {
	const res = await sbFetch(`rpc/${fn}`, { method: 'POST', body: JSON.stringify(args) });
	return (await res.json()) as T;
}
