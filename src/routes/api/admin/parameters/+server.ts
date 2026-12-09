// GET/POST /api/admin/parameters — ticket 010 task 1.
//
// GET  -> list bank_parameters generically from the registry (no hard-coded
//          key list — a new parameter row is a new dashboard field).
// POST -> admin_set_parameter RPC (003): in-SQL is_admin check, integer-only,
//          writes the admin_audit_log row itself. Server-side admin gate here
//          FIRST (task 5), RPC re-checks in-SQL (defence in depth).

import { json } from '@sveltejs/kit';
import type { RequestHandler } from './$types';
import { sbFetch, sbRpc } from '#lib/server/supabase';
import { adminDenied, isAdmin, rpcErrorStatus, UUID_RE } from '#lib/server/admin';
import type { BankParameter } from '#lib/admin';
import type { AdminRpcResult } from '#lib/admin';

export const GET: RequestHandler = async ({ url }) => {
	const actor = url.searchParams.get('actor');
	if (!(await isAdmin(actor))) return json(adminDenied(), { status: 403 });
	const rows = await sbFetch('bank_parameters?select=*&order=key').then(
		(r) => r.json() as Promise<BankParameter[]>
	);
	return json({ success: true, parameters: rows });
};

export const POST: RequestHandler = async ({ request }) => {
	const body = (await request.json().catch(() => null)) as
		| { actor?: string; key?: string; value?: number }
		| null;
	if (!body?.actor || !UUID_RE.test(body.actor)) {
		return json({ success: false, error: 'bad_request', message: 'actor uuid required' }, { status: 400 });
	}
	if (!(await isAdmin(body.actor))) return json(adminDenied(), { status: 403 });
	if (!body.key || typeof body.value !== 'number' || !Number.isSafeInteger(body.value)) {
		return json(
			{ success: false, error: 'bad_request', message: 'key and an integer value required' },
			{ status: 400 }
		);
	}
	const result = await sbRpc<AdminRpcResult>('admin_set_parameter', {
		p_admin_id: body.actor,
		p_key: body.key,
		p_value: body.value
	});
	return json(result, { status: result.success ? 200 : rpcErrorStatus(result.error) });
};
