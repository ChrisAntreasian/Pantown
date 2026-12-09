// POST /api/admin/encounters/boss — ticket 010 task 4: trigger the 009 boss
// adversary RPC from the dashboard. The client sends the boss FORM (ink,
// mode, stakes, announcement, window, targets); this route serializes the
// transform spec and calls schedule_boss_event — the in-SQL is_admin check,
// structural validation (future window, stated stakes, existing districts)
// and the audit row all stay server-side. Server-side admin gate first
// (task 5); the RPC re-checks (defence in depth).

import { json } from '@sveltejs/kit';
import type { RequestHandler } from './$types';
import { sbRpc } from '#lib/server/supabase';
import { adminDenied, isAdmin, rpcErrorStatus, UUID_RE } from '#lib/server/admin';
import type { AdminRpcResult } from '#lib/admin';

const ISO_RE = /^\d{4}-\d{2}-\d{2}([T ]\d{2}:\d{2}(:\d{2})?(\.\d+)?(Z|[+-]\d{2}:?\d{2})?)?$/;

export const POST: RequestHandler = async ({ request }) => {
	const body = (await request.json().catch(() => null)) as {
		actor?: string;
		target_district_ids?: string[];
		starts_at?: string;
		ends_at?: string;
		ink?: string;
		mode?: string;
		stakes?: string;
		announcement?: string;
	} | null;

	if (!body?.actor || !UUID_RE.test(body.actor)) {
		return json({ success: false, error: 'bad_request', message: 'actor uuid required' }, { status: 400 });
	}
	if (!(await isAdmin(body.actor))) return json(adminDenied(), { status: 403 });
	if (!Array.isArray(body.target_district_ids) || body.target_district_ids.length === 0) {
		return json(
			{ success: false, error: 'bad_request', message: 'target_district_ids required' },
			{ status: 400 }
		);
	}
	if (body.target_district_ids.some((id) => typeof id !== 'string' || !UUID_RE.test(id))) {
		return json({ success: false, error: 'bad_request', message: 'invalid district id' }, { status: 400 });
	}
	if (!body.starts_at || !body.ends_at || !ISO_RE.test(body.starts_at) || !ISO_RE.test(body.ends_at)) {
		return json(
			{ success: false, error: 'bad_request', message: 'starts_at/ends_at required (ISO)' },
			{ status: 400 }
		);
	}
	if (body.ink !== '000000' && body.ink !== 'ffffff') {
		return json(
			{ success: false, error: 'bad_request', message: 'boss ink must be 000000 or ffffff' },
			{ status: 400 }
		);
	}
	if (body.mode !== 'overwrite' && body.mode !== 'clear') {
		return json({ success: false, error: 'bad_request', message: 'mode must be overwrite or clear' }, { status: 400 });
	}

	const result = await sbRpc<AdminRpcResult>('schedule_boss_event', {
		p_admin_id: body.actor,
		p_target_district_ids: body.target_district_ids,
		p_starts_at: body.starts_at,
		p_ends_at: body.ends_at,
		p_params: {
			kind: 'transform',
			ink: body.ink,
			mode: body.mode,
			stakes: body.stakes ?? ''
		},
		p_announcement: body.announcement ?? ''
	});
	return json(result, { status: result.success ? 201 : rpcErrorStatus(result.error) });
};
