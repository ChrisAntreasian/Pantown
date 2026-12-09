// GET/POST /api/districts/[id]/claims — ticket 007.
//
// GET  -> get_claims_state RPC: owner, pending claim, latest auction block.
// POST -> claim_district RPC with the dev actor's user_id in the body. Until
// auth lands the RPC's auth.uid() binding is dormant for service-key calls;
// identity arrives via p_user_id exactly like the 004 pixel routes.

import { json } from '@sveltejs/kit';
import type { RequestHandler } from './$types';
import { sbRpc } from '#lib/server/supabase';
import type { ClaimRpcResult, ClaimsState } from '#lib/claims';

const UUID_RE = /^[0-9a-f-]{36}$/i;

export const GET: RequestHandler = async ({ params }) => {
	const state = await sbRpc<ClaimsState>('get_claims_state', {
		p_district_id: params.id
	});
	if (!state.success) {
		return json(state, { status: 404 });
	}
	return json(state);
};

export const POST: RequestHandler = async ({ params, request }) => {
	const body = (await request.json().catch(() => null)) as { user_id?: string } | null;
	if (!body?.user_id || !UUID_RE.test(body.user_id)) {
		return json({ success: false, error: 'profile_not_found', message: 'user_id required' }, { status: 400 });
	}
	const result = await sbRpc<ClaimRpcResult>('claim_district', {
		p_user_id: body.user_id,
		p_district_id: params.id
	});
	return json(result, { status: result.success ? 200 : 409 });
};