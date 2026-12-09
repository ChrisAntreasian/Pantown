// GET/POST /api/admin/parameters. Session gate (ticket 013): 401/403 from the
// SESSION identity — no claimed actor. GET lists bank_parameters generically
// from the registry (no hard-coded key list); POST calls admin_set_parameter
// with the user's access token and p_admin_id = session user, so the in-SQL
// is_admin + auth.uid() checks bind to the real session (defence in depth).

import { json } from '@sveltejs/kit';
import type { RequestHandler } from './$types';
import { sbFetch } from '#lib/server/supabase';
import { isAdmin } from '#lib/server/admin';
import { requireAdminSession, userRpc } from '#lib/server/session';
import { rpcErrorStatus } from '#lib/server/errors';
import type { AdminRpcResult, BankParameter } from '#lib/admin';

export const GET: RequestHandler = async ({ locals }) => {
	const session = await requireAdminSession(locals, isAdmin);
	if ('error' in session) return session.error;
	const rows = await sbFetch('bank_parameters?select=*&order=key').then(
		(r) => r.json() as Promise<BankParameter[]>
	);
	return json({ success: true, parameters: rows });
};

export const POST: RequestHandler = async ({ request, locals }) => {
	const session = await requireAdminSession(locals, isAdmin);
	if ('error' in session) return session.error;

	const body = (await request.json().catch(() => null)) as
		| { key?: string; value?: number }
		| null;
	if (!body?.key || typeof body.value !== 'number' || !Number.isSafeInteger(body.value)) {
		return json(
			{ success: false, error: 'bad_request', message: 'key and an integer value required' },
			{ status: 400 }
		);
	}

	const called = await userRpc<AdminRpcResult>(session.client, 'admin_set_parameter', {
		p_admin_id: session.user.id,
		p_key: body.key,
		p_value: body.value
	});
	if ('error' in called) return called.error;

	const result = called.result;
	return json(result, { status: result.success ? 200 : rpcErrorStatus(result.error) });
};
