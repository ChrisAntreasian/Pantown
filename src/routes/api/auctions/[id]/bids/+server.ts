// POST /api/auctions/[id]/bids  { amount } -> place_bid with the SESSION user
// (ticket 013: no user_id in the body; the RPC runs with the user's access
// token — reserve/high-bid validation, escrow, refunds, anti-snipe, and the
// auth.uid() binding check all stay in SQL as the authority).

import { json } from '@sveltejs/kit';
import type { RequestHandler } from './$types';
import { requireSession, userRpc } from '#lib/server/session';
import { rpcErrorStatus } from '#lib/server/errors';
import type { BidRpcResult } from '#lib/claims';

export const POST: RequestHandler = async ({ params, request, locals }) => {
	const session = requireSession(locals);
	if ('error' in session) return session.error;

	const body = (await request.json().catch(() => null)) as { amount?: unknown } | null;
	if (!body || !Number.isInteger(body.amount)) {
		return json(
			{ success: false, error: 'invalid_amount', message: 'amount must be an integer' },
			{ status: 400 }
		);
	}

	const called = await userRpc<BidRpcResult>(session.client, 'place_bid', {
		p_user_id: session.user.id,
		p_auction_id: params.id,
		p_amount: body.amount as number
	});
	if ('error' in called) return called.error;

	const result = called.result;
	// RPC results carry their own error codes (ticket 024 item 13): forbidden
	// is a 403, not a blanket 409.
	return json(result, { status: result.success ? 200 : rpcErrorStatus(result.error) });
};
