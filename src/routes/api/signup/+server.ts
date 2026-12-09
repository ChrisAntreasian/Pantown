// POST /api/signup  { display_name } -> sign_up RPC for the SESSION user
// (ticket 013: the signed-in auth user has no profile yet — this binds the
// profile to auth.uid()). Creates the profile (the trigger funds the starter
// grant) plus a generated home-base district, all atomically inside the
// SECURITY DEFINER RPC. Called with the user's access token so the RPC's
// session binding is live.

import { json } from '@sveltejs/kit';
import type { RequestHandler } from './$types';
import { requireSession, userRpc } from '#lib/server/session';
import type { SignUpResult } from '#lib/onboarding';

export const POST: RequestHandler = async ({ request, locals }) => {
	const session = requireSession(locals);
	if ('error' in session) return session.error;

	const body = (await request.json().catch(() => null)) as { display_name?: unknown } | null;

	if (!body || typeof body.display_name !== 'string') {
		return json(
			{ success: false, error: 'invalid_request', message: 'display_name is required' },
			{ status: 400 }
		);
	}

	const called = await userRpc<SignUpResult>(session.client, 'sign_up', {
		p_display_name: body.display_name
	});
	if ('error' in called) return called.error;

	const result = called.result;
	const status = result.success ? 201 : result.error === 'profile_exists' ? 409 : 400;
	return json(result, { status });
};
