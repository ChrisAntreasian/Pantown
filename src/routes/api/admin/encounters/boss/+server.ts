// POST /api/admin/encounters/boss — serialize the boss form into a transform
// spec and call schedule_boss_event with the user's token (p_admin_id =
// session user). Session gate first (ticket 013: no claimed actor); the
// in-SQL is_admin + auth.uid() checks, structural validation and audit row
// stay server-side.

import { json } from '@sveltejs/kit';
import type { RequestHandler } from './$types';
import { isAdmin, UUID_RE } from '#lib/server/admin';
import { requireAdminSession, userRpc } from '#lib/server/session';
import { rpcErrorStatus } from '#lib/server/errors';
import type { AdminRpcResult } from '#lib/admin';

const ISO_RE = /^\d{4}-\d{2}-\d{2}([T ]\d{2}:\d{2}(:\d{2})?(\.\d+)?(Z|[+-]\d{2}:?\d{2})?)?$/;

export const POST: RequestHandler = async ({ request, locals }) => {
	const session = await requireAdminSession(locals, isAdmin);
	if ('error' in session) return session.error;

	const body = (await request.json().catch(() => null)) as {
		target_district_ids?: string[];
		starts_at?: string;
		ends_at?: string;
		ink?: string;
		mode?: string;
		stakes?: string;
		announcement?: string;
	} | null;

	if (!body || !Array.isArray(body.target_district_ids) || body.target_district_ids.length === 0) {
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

	const called = await userRpc<AdminRpcResult>(session.client, 'schedule_boss_event', {
		p_admin_id: session.user.id,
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
	if ('error' in called) return called.error;

	const result = called.result;
	return json(result, { status: result.success ? 201 : rpcErrorStatus(result.error) });
};
