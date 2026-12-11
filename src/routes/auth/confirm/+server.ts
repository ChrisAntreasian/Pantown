// GET /auth/confirm — magic-link callback. Two link shapes are handled:
//   * token_hash + type (the classic magic-link email form) -> verifyOtp
//   * code (PKCE form)                                      -> exchangeCodeForSession
// The session lands in cookies via the hooks' adapter, then we redirect to a
// same-origin `next` path (open-redirect guard: "/…" only, never "//").

import { redirect } from '@sveltejs/kit';
import type { RequestHandler } from './$types';

function classify(error: { message?: string } | null): 'expired' | 'error' | null {
	if (!error) return null;
	return /expired|already been used|otp/i.test(error.message ?? '') ? 'expired' : 'error';
}

function safeNext(raw: string | null): string {
	if (raw && /^\/[^/\\]/.test(raw) && !raw.startsWith('//')) return raw;
	return '/';
}

export const GET: RequestHandler = async ({ url, locals }) => {
	// GoTrue sometimes redirects here (or to root) with `?error=…&error_code=…`
	// already attached — normalise it to our own flag and stop.
	const rawError = url.searchParams.get('error');
	if (rawError) {
		const flag = url.searchParams.get('error_code') === 'otp_expired' ? 'expired' : 'error';
		return redirect(302, `/?auth=${flag}`);
	}

	if (!locals.supabase) {
		return redirect(302, safeNext(url.searchParams.get('next')));
	}

	const code = url.searchParams.get('code');
	const tokenHash = url.searchParams.get('token_hash');
	const type = url.searchParams.get('type');

	let failed: 'expired' | 'error' | null = null;
	if (code) {
		const { error } = await locals.supabase.auth.exchangeCodeForSession(code);
		failed = classify(error);
	} else if (tokenHash && type) {
		const { error } = await locals.supabase.auth.verifyOtp({
			token_hash: tokenHash,
			type: type as Parameters<typeof locals.supabase.auth.verifyOtp>[0]['type']
		});
		failed = classify(error);
	} else {
		failed = 'error';
	}

	if (failed) {
		// Back to the landing page with a visible flag; the landing shows the error.
		return redirect(302, `/?auth=${failed}`);
	}
	return redirect(302, safeNext(url.searchParams.get('next')));
};
