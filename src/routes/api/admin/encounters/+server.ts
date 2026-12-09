// GET/POST /api/admin/encounters — scheduler. Session gate (ticket 013):
// 401/403 from the SESSION identity — no claimed actor. GET lists all
// encounter states (newest window first); POST calls admin_schedule_commission
// with the user's token and p_admin_id = session user (in-SQL is_admin +
// auth.uid() re-checks, pattern-spec validation, audit row in one
// transaction). The RPC re-validates the pattern spec authoritatively.

import { json } from '@sveltejs/kit';
import type { RequestHandler } from './$types';
import { sbFetch } from '#lib/server/supabase';
import { isAdmin, UUID_RE } from '#lib/server/admin';
import { requireAdminSession, userRpc } from '#lib/server/session';
import { rpcErrorStatus } from '#lib/server/errors';
import type { AdminEncounter, AdminRpcResult } from '#lib/admin';

const ISO_RE = /^\d{4}-\d{2}-\d{2}([T ]\d{2}:\d{2}(:\d{2})?(\.\d+)?(Z|[+-]\d{2}:?\d{2})?)?$/;

export const GET: RequestHandler = async ({ locals }) => {
	const session = await requireAdminSession(locals, isAdmin);
	if ('error' in session) return session.error;

	const rows = await sbFetch('encounters?select=*&order=starts_at.desc&limit=200').then(
		(r) => r.json() as Promise<AdminEncounter[]>
	);
	return json({ success: true, encounters: rows });
};

export const POST: RequestHandler = async ({ request, locals }) => {
	const session = await requireAdminSession(locals, isAdmin);
	if ('error' in session) return session.error;

	const body = (await request.json().catch(() => null)) as {
		target_district_id?: string;
		starts_at?: string;
		ends_at?: string;
		params?: Record<string, unknown>;
		announcement?: string;
	} | null;

	if (!body?.target_district_id || !UUID_RE.test(body.target_district_id)) {
		return json(
			{ success: false, error: 'bad_request', message: 'target_district_id required' },
			{ status: 400 }
		);
	}
	if (!body.starts_at || !body.ends_at || !ISO_RE.test(body.starts_at) || !ISO_RE.test(body.ends_at)) {
		return json(
			{ success: false, error: 'bad_request', message: 'starts_at/ends_at required (ISO)' },
			{ status: 400 }
		);
	}
	if (!body.params || typeof body.params !== 'object') {
		return json({ success: false, error: 'bad_request', message: 'params (pattern spec) required' }, { status: 400 });
	}

	const called = await userRpc<AdminRpcResult>(session.client, 'admin_schedule_commission', {
		p_admin_id: session.user.id,
		p_target_district_ids: [body.target_district_id],
		p_starts_at: body.starts_at,
		p_ends_at: body.ends_at,
		p_params: body.params,
		p_announcement: body.announcement ?? null
	});
	if ('error' in called) return called.error;

	const result = called.result;
	return json(result, { status: result.success ? 201 : rpcErrorStatus(result.error) });
};
