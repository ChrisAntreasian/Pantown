// GET /api/income/[id] — "ink at work" dashboard read for one profile
// (ticket 005 task 4). Everything is computed server-side by the
// get_income_summary RPC (pixels aggregate + bank parameters + rent ledger
// rows); nothing deployment-related is trusted from the client.
//
// The RPC is SECURITY INVOKER + identity-bound for real users; the service
// role bypasses RLS by design (same dev-actor pattern as the canvas routes
// until auth lands in ticket 006).

import { json } from '@sveltejs/kit';
import type { RequestHandler } from './$types';
import { sbRpc } from '#lib/server/supabase';
import type { IncomeSummary } from '#lib/canvas';

export const GET: RequestHandler = async ({ params }) => {
	if (!/^[0-9a-f-]{36}$/i.test(params.id)) {
		return json({ success: false, error: 'invalid_id' }, { status: 400 });
	}

	const summary = await sbRpc<IncomeSummary>('get_income_summary', {
		p_user_id: params.id
	});

	if (!summary.success) {
		const status = summary.error === 'forbidden' ? 403 : 500;
		return json(summary, { status });
	}
	return json(summary);
};