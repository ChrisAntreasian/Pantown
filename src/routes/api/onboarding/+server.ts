// GET /api/onboarding — home-base & onboarding state for the SESSION user
// (ticket 013: session-scoped, [id] identity path removed). One server-side
// RPC returns home district, wallet, objectives with progress, and the
// base-forfeiture state; called with the user's token so its binding binds.

import { json } from '@sveltejs/kit';
import type { RequestHandler } from './$types';
import { requireSession, userRpc } from '#lib/server/session';
import type { OnboardingState } from '#lib/onboarding';

export const GET: RequestHandler = async ({ locals }) => {
	const session = requireSession(locals);
	if ('error' in session) return session.error;

	const called = await userRpc<OnboardingState>(session.client, 'get_onboarding', {
		p_user_id: session.user.id
	});
	if ('error' in called) return called.error;

	const state = called.result;
	if (!state.success) {
		const status =
			state.error === 'forbidden' ? 403 : state.error === 'profile_not_found' ? 404 : 500;
		return json(state, { status });
	}
	return json(state);
};
