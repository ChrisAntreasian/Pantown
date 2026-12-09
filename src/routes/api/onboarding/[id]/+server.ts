// GET /api/onboarding/[id] — home-base & onboarding read for one profile. One
// server-side RPC returns home district, wallet, objectives with progress, and
// the base-forfeiture state; nothing is trusted from the client.

import { json } from '@sveltejs/kit';
import type { RequestHandler } from './$types';
import { sbRpc } from '#lib/server/supabase';
import type { OnboardingState } from '#lib/onboarding';

export const GET: RequestHandler = async ({ params }) => {
	if (!/^[0-9a-f-]{36}$/i.test(params.id)) {
		return json({ success: false, error: 'invalid_id' }, { status: 400 });
	}

	const state = await sbRpc<OnboardingState>('get_onboarding', { p_user_id: params.id });

	if (!state.success) {
		const status =
			state.error === 'forbidden' ? 403 : state.error === 'profile_not_found' ? 404 : 500;
		return json(state, { status });
	}
	return json(state);
};