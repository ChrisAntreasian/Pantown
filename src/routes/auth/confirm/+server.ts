// GET /auth/confirm — magic-link callback. Two link shapes are handled:
//   * token_hash + type (the classic magic-link email form) -> verifyOtp
//   * code (PKCE form)                                      -> exchangeCodeForSession
// The session lands in cookies via the hooks' adapter, then we redirect to a
// same-origin `next` path (open-redirect guard: "/…" only, never "//").

import { redirect } from '@sveltejs/kit';
import type { RequestHandler } from './$types';

function safeNext(raw: string | null): string {
	if (raw && /^\/[^/\\]/.test(raw) && !raw.startsWith('//')) return raw;
	return '/';
}

export const GET: RequestHandler = async ({ url, locals }) => {
	if (!locals.supabase) {
		return redirect(302, safeNext(url.searchParams.get('next')));
	}

	const code = url.searchParams.get('code');
	const tokenHash = url.searchParams.get('token_hash');
	const type = url.searchParams.get('type');

	let failed = false;
	if (code) {
		const { error } = await locals.supabase.auth.exchangeCodeForSession(code);
		failed = error !== null;
	} else if (tokenHash && type) {
		const { error } = await locals.supabase.auth.verifyOtp({
			token_hash: tokenHash,
			type: type as Parameters<typeof locals.supabase.auth.verifyOtp>[0]['type']
		});
		failed = error !== null;
	} else {
		failed = true;
	}

	if (failed) {
		// Back to the landing page with a visible flag; the landing shows the error.
		return redirect(302, '/?auth=error');
	}
	return redirect(302, safeNext(url.searchParams.get('next')));
};
