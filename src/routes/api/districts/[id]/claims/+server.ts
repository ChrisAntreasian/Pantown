// GET/POST /api/districts/[id]/claims. GET -> get_claims_state RPC (public
// district state, service key). POST -> claim_district with the SESSION user
// (ticket 013: no user_id in the body; the RPC runs with the user's access
// token so its auth.uid() binding is the authority).

import { json } from '@sveltejs/kit';
import type { RequestHandler } from './$types';
import { sbRpc } from '#lib/server/supabase';
import { requireSession, userRpc } from '#lib/server/session';
import { rpcErrorStatus } from '#lib/server/errors';
import type { ClaimRpcResult, ClaimsState } from '#lib/claims';

export const GET: RequestHandler = async ({ params }) => {
	const state = await sbRpc<ClaimsState>('get_claims_state', {
		p_district_id: params.id
	});
	if (!state.success) {
		return json(state, { status: 404 });
	}
	return json(state);
};

export const POST: RequestHandler = async ({ params, locals }) => {
	const session = requireSession(locals);
	if ('error' in session) return session.error;

	const called = await userRpc<ClaimRpcResult>(session.client, 'claim_district', {
		p_user_id: session.user.id,
		p_district_id: params.id
	});
	if ('error' in called) return called.error;

	const result = called.result;
	// RPC results carry their own error codes (ticket 024 item 13): forbidden
	// is a 403, not a blanket 409.
	return json(result, { status: result.success ? 200 : rpcErrorStatus(result.error) });
};
