// GET /api/ink-jars — per-colour {total, deployed} jar numbers for the
// SESSION user (ticket 020). Backed by the identity-bound get_ink_jars RPC
// (migration 20261213120000), called with the user's access token.

import { json } from '@sveltejs/kit';
import type { RequestHandler } from './$types';
import { requireSession, userRpc } from '#lib/server/session';
import type { InkJarsResponse } from '#lib/jars';

export const GET: RequestHandler = async ({ locals }) => {
	const session = requireSession(locals);
	if ('error' in session) return session.error;

	const called = await userRpc<InkJarsResponse>(session.client, 'get_ink_jars', {
		p_user_id: session.user.id
	});
	if ('error' in called) return called.error;

	if (!called.result.success) {
		const status = called.result.error === 'forbidden' ? 403 : 500;
		return json(called.result, { status });
	}
	return json(called.result);
};
