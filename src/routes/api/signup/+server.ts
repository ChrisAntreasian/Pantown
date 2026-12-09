// POST /api/signup  { display_name } -> sign_up RPC (ticket 006).
//
// Server-side signup surface until real email auth lands: creates the
// profile (the 003 trigger funds the starter grant) plus a generated
// home-base district, all atomically inside the SECURITY DEFINER RPC.
// No business logic here — thin shell over the RPC, per repo discipline.

import { json } from '@sveltejs/kit';
import type { RequestHandler } from './$types';
import { sbRpc } from '#lib/server/supabase';
import type { SignUpResult } from '#lib/onboarding';

export const POST: RequestHandler = async ({ request }) => {
	const body = (await request.json().catch(() => null)) as { display_name?: unknown } | null;

	if (!body || typeof body.display_name !== 'string') {
		return json(
			{ success: false, error: 'invalid_request', message: 'display_name is required' },
			{ status: 400 }
		);
	}

	const result = await sbRpc<SignUpResult>('sign_up', { p_display_name: body.display_name });
	return json(result, { status: result.success ? 201 : 400 });
};