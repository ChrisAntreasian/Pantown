// GET /api/income — "ink at work" dashboard for the SESSION user (ticket 013:
// the [id] identity path is gone; identity comes from locals only). Everything
// is computed server-side by get_income_summary, called with the user's access
// token so the RPC's forbidden-check binds to the real session.

import { json } from '@sveltejs/kit';
import type { RequestHandler } from './$types';
import { requireSession, userRpc } from '#lib/server/session';
import type { IncomeSummary } from '#lib/canvas';

export const GET: RequestHandler = async ({ locals }) => {
	const session = requireSession(locals);
	if ('error' in session) return session.error;

	const called = await userRpc<IncomeSummary>(session.client, 'get_income_summary', {
		p_user_id: session.user.id
	});
	if ('error' in called) return called.error;

	const summary = called.result;
	if (!summary.success) {
		const status = summary.error === 'forbidden' ? 403 : 500;
		return json(summary, { status });
	}
	return json(summary);
};
