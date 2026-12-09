// POST /api/encounters/[id]/check — trigger commission detection for one
// encounter (ticket 008 task 5). The RPC re-derives the pattern from pixels
// server-side and pays via the ledger when it matches; the client contributes
// nothing but the encounter id. Idempotent (resolved_at guard).

import { json } from '@sveltejs/kit';
import type { RequestHandler } from './$types';
import { sbRpc } from '#lib/server/supabase';
import type { CheckEncounterResult } from '#lib/encounters';

export const POST: RequestHandler = async ({ params }) => {
	if (!/^[0-9a-f-]{36}$/i.test(params.id)) {
		return json({ success: false, error: 'invalid_id' }, { status: 400 });
	}

	const result = await sbRpc<CheckEncounterResult>('check_encounter', {
		p_encounter_id: params.id
	});

	if (!result.success) {
		const status = result.error === 'encounter_not_found' ? 404 : 400;
		return json(result, { status });
	}
	return json(result);
};