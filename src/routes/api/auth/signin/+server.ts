// POST /api/auth/signin  { email } -> magic link (email OTP). Supabase creates
// the auth.users row on first sign-in; profile creation stays a separate step
// (/api/signup) so identity binding never mixes. No identity is ever claimed
// here — this only asks Auth to send a link.

import { json } from '@sveltejs/kit';
import type { RequestHandler } from './$types';
import { SITE_URL } from '$app/env/private';

const EMAIL_RE = /^[^@\s]+@[^@\s]+\.[^@\s]+$/;

export const POST: RequestHandler = async ({ request, locals }) => {
	if (!locals.supabase) {
		return json({ success: false, error: 'server_misconfigured' }, { status: 500 });
	}
	const body = (await request.json().catch(() => null)) as { email?: unknown } | null;
	const email = typeof body?.email === 'string' ? body.email.trim().toLowerCase() : '';
	if (!email || !EMAIL_RE.test(email)) {
		return json(
			{ success: false, error: 'invalid_request', message: 'a valid email is required' },
			{ status: 400 }
		);
	}

	const { error } = await locals.supabase.auth.signInWithOtp({
		email,
		options: {
			shouldCreateUser: true,
			// Local dev + allowed origins are configured in supabase/config.jsonc.
			// Ticket 024: redirect origin comes from SITE_URL when configured —
			// never echo the request's Host header into an emailed link.
			emailRedirectTo: new URL(
				'/auth/confirm',
				SITE_URL?.trim() || request.url
			).toString()
		}
	});
	if (error) {
		console.error(`[signin] signInWithOtp failed: ${error.message}`);
		return json(
			{ success: false, error: 'signin_failed', message: 'could not send the sign-in link' },
			{ status: 502 }
		);
	}
	// Uniform response: never reveal whether the email exists.
	return json({ success: true, message: 'check your email for the sign-in link' });
};
