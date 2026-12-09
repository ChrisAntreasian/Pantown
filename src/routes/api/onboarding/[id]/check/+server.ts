// POST /api/onboarding/[id]/check — recompute base-scoped objective progress
// and pay any that complete. Called after paint actions in the player's home
// base; the RPC re-derives everything from pixels server-side.

import { json } from '@sveltejs/kit';
import type { RequestHandler } from './$types';
import { sbRpc } from '#lib/server/supabase';
import type { CheckObjectivesResult } from '#lib/onboarding';

export const POST: RequestHandler = async ({ params }) => {
	if (!/^[0-9a-f-]{36}$/i.test(params.id)) {
		return json({ success: false, error: 'invalid_id' }, { status: 400 });
	}

	const result = await sbRpc<CheckObjectivesResult>('check_objectives', { p_user_id: params.id });

	if (!result.success) {
		const status = result.error === 'forbidden' ? 403 : 400;
		return json(result, { status });
	}
	return json(result);
};