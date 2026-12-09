// GET/POST /api/admin/parameters. GET lists bank_parameters generically from
// the registry (no hard-coded key list); POST calls admin_set_parameter
// (integer-only, in-SQL is_admin check). Server-side admin gate first.

import { json } from '@sveltejs/kit';
import type { RequestHandler } from './$types';
import { sbFetch, sbRpc } from '#lib/server/supabase';
import { adminDenied, isAdmin, UUID_RE } from '#lib/server/admin';
import { rpcErrorStatus } from '#lib/server/errors';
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
