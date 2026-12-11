// POST /api/encounters/[id]/check — trigger commission detection for one
// encounter (ticket 013: session required — any signed-in player may poke the
// detector, but anon callers are out). The RPC re-derives the pattern from
// pixels server-side and pays via the ledger when it matches; idempotent
// (resolved_at guard).

import { json } from '@sveltejs/kit';
import type { RequestHandler } from './$types';
import { requireSession, userRpc } from '#lib/server/session';
import { UUID_RE } from '#lib/server/uuid';
import type { CheckEncounterResult } from '#lib/encounters';

export const POST: RequestHandler = async ({ params, locals }) => {
	const session = requireSession(locals);
	if ('error' in session) return session.error;

	if (!UUID_RE.test(params.id)) {
		return json({ success: false, error: 'invalid_id' }, { status: 400 });
	}

	const called = await userRpc<CheckEncounterResult>(session.client, 'check_encounter', {
		p_encounter_id: params.id
	});
	if ('error' in called) return called.error;

	const result = called.result;
	if (!result.success) {
		const status = result.error === 'encounter_not_found' ? 404 : 400;
		return json(result, { status });
	}
	return json(result);
};
