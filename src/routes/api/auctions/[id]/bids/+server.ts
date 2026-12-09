// POST /api/auctions/[id]/bids — ticket 007.
// place_bid RPC with the dev actor in the body: validates reserve/high-bid,
// escrows the bid, refunds the outbid high bidder, applies anti-snipe.
// All integer tokens; the RPC is the only authority.

import { json } from '@sveltejs/kit';
import type { RequestHandler } from './$types';
import { sbRpc } from '#lib/server/supabase';
import type { BidRpcResult } from '#lib/claims';

const UUID_RE = /^[0-9a-f-]{36}$/i;

export const POST: RequestHandler = async ({ params, request }) => {
	const body = (await request.json().catch(() => null)) as
		| { user_id?: string; amount?: unknown }
		| null;
	if (!body?.user_id || !UUID_RE.test(body.user_id)) {
		return json({ success: false, error: 'profile_not_found', message: 'user_id required' }, { status: 400 });
	}
	if (!Number.isInteger(body.amount)) {
		return json({ success: false, error: 'invalid_amount', message: 'amount must be an integer' }, { status: 400 });
	}
	const result = await sbRpc<BidRpcResult>('place_bid', {
		p_user_id: body.user_id,
		p_auction_id: params.id,
		p_amount: body.amount as number
	});
	return json(result, { status: result.success ? 200 : 409 });
};