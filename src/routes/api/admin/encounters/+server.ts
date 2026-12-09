// GET/POST /api/admin/encounters — ticket 010 task 4 (scheduler).
//
// GET  -> encounters list for the scheduler (ALL states, newest window
//          first) via the service role behind the server-side admin gate.
// POST -> admin_schedule_commission RPC (this ticket's migration): in-SQL
//          is_admin check, pattern-spec validation, encounter INSERT +
//          admin_audit_log row in one transaction. The client sends a
//          pattern-spec v1 params object built by commissionSpecFromForm;
//          the RPC re-validates it authoritatively.

import { json } from '@sveltejs/kit';
import type { RequestHandler } from './$types';
import { sbFetch, sbRpc } from '#lib/server/supabase';
import { adminDenied, isAdmin, rpcErrorStatus, UUID_RE } from '#lib/server/admin';
import type { AdminEncounter, AdminRpcResult } from '#lib/admin';

const ISO_RE = /^\d{4}-\d{2}-\d{2}([T ]\d{2}:\d{2}(:\d{2})?(\.\d+)?(Z|[+-]\d{2}:?\d{2})?)?$/;

export const GET: RequestHandler = async ({ url }) => {
	const actor = url.searchParams.get('actor');
	if (!actor || !UUID_RE.test(actor)) {
		return json({ success: false, error: 'bad_request', message: 'actor required' }, { status: 400 });
	}
	if (!(await isAdmin(actor))) return json(adminDenied(), { status: 403 });

	const rows = await sbFetch(
		'encounters?select=*&order=starts_at.desc&limit=200'
	).then((r) => r.json() as Promise<AdminEncounter[]>);
	return json({ success: true, encounters: rows });
};

export const POST: RequestHandler = async ({ request }) => {
	const body = (await request.json().catch(() => null)) as {
		actor?: string;
		target_district_id?: string;
		starts_at?: string;
		ends_at?: string;
		params?: Record<string, unknown>;
		announcement?: string;
	} | null;

	if (!body?.actor || !UUID_RE.test(body.actor)) {
		return json({ success: false, error: 'bad_request', message: 'actor uuid required' }, { status: 400 });
	}
	if (!(await isAdmin(body.actor))) return json(adminDenied(), { status: 403 });
	if (!body.target_district_id || !UUID_RE.test(body.target_district_id)) {
		return json({ success: false, error: 'bad_request', message: 'target_district_id required' }, { status: 400 });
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

	const result = await sbRpc<AdminRpcResult>('admin_schedule_commission', {
		p_admin_id: body.actor,
		p_target_district_ids: [body.target_district_id],
		p_starts_at: body.starts_at,
		p_ends_at: body.ends_at,
		p_params: body.params,
		p_announcement: body.announcement ?? null
	});
	return json(result, { status: result.success ? 201 : rpcErrorStatus(result.error) });
};
