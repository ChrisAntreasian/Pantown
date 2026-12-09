// GET /api/admin/ledger — ticket 010 task 2: read-only ledger explorer.
// Server-side admin gate (task 5) BEFORE the service-role read: the ledger
// has no client read policy for other players' rows (002), so this route is
// the only way admins see all money movement. Filters: profile, fee_kind,
// date window (from/to), limit. Read-only — the ledger is append-only.

import { json } from '@sveltejs/kit';
import type { RequestHandler } from './$types';
import { sbFetch } from '#lib/server/supabase';
import { adminDenied, isAdmin, UUID_RE } from '#lib/server/admin';
import type { LedgerRow } from '#lib/admin';

const ISO_RE = /^\d{4}-\d{2}-\d{2}([T ]\d{2}:\d{2}(:\d{2})?(\.\d+)?(Z|[+-]\d{2}:?\d{2})?)?$/;

export const GET: RequestHandler = async ({ url }) => {
	const actor = url.searchParams.get('actor');
	if (!actor || !UUID_RE.test(actor)) {
		return json({ success: false, error: 'bad_request', message: 'actor required' }, { status: 400 });
	}
	if (!(await isAdmin(actor))) return json(adminDenied(), { status: 403 });

	const limitRaw = Number(url.searchParams.get('limit') ?? '50');
	const limit = Number.isSafeInteger(limitRaw) ? Math.min(Math.max(limitRaw, 1), 200) : 50;

	const clauses: string[] = ['select=*', 'order=created_at.desc', `limit=${limit}`];
	const profile = url.searchParams.get('profile');
	if (profile && UUID_RE.test(profile)) clauses.push(`profile_id=eq.${profile}`);
	const feeKind = url.searchParams.get('fee_kind');
	if (feeKind && /^[a-z_]{1,32}$/.test(feeKind)) clauses.push(`fee_kind=eq.${feeKind}`);
	const from = url.searchParams.get('from');
	if (from && ISO_RE.test(from)) clauses.push(`created_at=gte.${encodeURIComponent(from)}`);
	const to = url.searchParams.get('to');
	if (to && ISO_RE.test(to)) clauses.push(`created_at=lte.${encodeURIComponent(to)}`);

	const rows = await sbFetch(`ledger?${clauses.join('&')}`).then(
		(r) => r.json() as Promise<LedgerRow[]>
	);
	return json({ success: true, ledger: rows });
};
