// Auth redirect-param handling for the landing page (ticket 024 item 20,
// CR PR #10 nit 14 + round-2 R11): read our `?auth=` flag and GoTrue's raw
// `?error_code=`/`?error=` ONCE into state, then strip them from the URL so
// the banner can't persist or reappear on refresh/back.

/** Error message for the redirect params, or null when none are present. */
export function authErrorFromParams(params: URLSearchParams): string | null {
	const flag = params.get('auth');
	const code = params.get('error_code');
	if (code === 'otp_expired' || flag === 'expired') {
		return 'That sign-in link has expired or was already used — request a new one.';
	}
	// GoTrue also lands a bare `?error=` (round-2 R11) on failed redirects.
	if (code || flag === 'error' || params.has('error')) {
		return 'That sign-in link is invalid — request a new one.';
	}
	return null;
}

/** True when either auth param is present (nothing to strip otherwise). */
export function hasAuthParams(params: URLSearchParams): boolean {
	return params.has('auth') || params.has('error_code') || params.has('error');
}

/** Remove the auth params in place; returns the remaining query string. */
export function stripAuthParams(params: URLSearchParams): string {
	params.delete('auth');
	params.delete('error_code');
	params.delete('error');
	return params.toString();
}
