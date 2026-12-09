// POST /api/onboarding/check — recompute base-scoped objective progress and
// pay any that complete (ticket 013: session-scoped; the [id] identity path is
// gone). Called after paint actions in the player's home base; the RPC
// re-derives everything from pixels server-side and binds to the session.

import { json } from '@sveltejs/kit';
import type { RequestHandler } from './$types';
import { requireSession, userRpc } from '#lib/server/session';
import type { CheckObjectivesResult } from '#lib/onboarding';

export const POST: RequestHandler = async ({ locals }) => {
	const session = requireSession(locals);
	if ('error' in session) return session.error;

	const called = await userRpc<CheckObjectivesResult>(session.client, 'check_objectives', {
		p_user_id: session.user.id
	});
	if ('error' in called) return called.error;

	const result = called.result;
	if (!result.success) {
		const status = result.error === 'forbidden' ? 403 : 400;
		return json(result, { status });
	}
	return json(result);
};
