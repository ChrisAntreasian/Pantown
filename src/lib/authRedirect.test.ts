// Auth redirect-param handling for the landing page (ticket 024 item 20,
// CR PR #10 nit 14): read once, strip once, keep unrelated params.

import { describe, expect, it } from 'vitest';
import { authErrorFromParams, hasAuthParams, stripAuthParams } from './authRedirect';

describe('authErrorFromParams', () => {
	it('maps our expired flag to the expired message', () => {
		const msg = authErrorFromParams(new URLSearchParams('auth=expired'));
		expect(msg).toContain('expired');
	});

	it('maps GoTrue otp_expired to the expired message', () => {
		const msg = authErrorFromParams(new URLSearchParams('error_code=otp_expired'));
		expect(msg).toContain('expired');
	});

	it('maps error flags to the invalid message', () => {
		expect(authErrorFromParams(new URLSearchParams('auth=error'))).toContain('invalid');
		expect(authErrorFromParams(new URLSearchParams('error_code=access_denied'))).toContain(
			'invalid'
		);
	});

	it('maps GoTrue bare error param to the invalid message (round-2 R11)', () => {
		expect(authErrorFromParams(new URLSearchParams('error=access_denied'))).toContain('invalid');
	});

	it('returns null for clean or unrelated params', () => {
		expect(authErrorFromParams(new URLSearchParams())).toBeNull();
		expect(authErrorFromParams(new URLSearchParams('utm=x'))).toBeNull();
	});
});

describe('hasAuthParams / stripAuthParams', () => {
	it('strips only the auth params, in place', () => {
		const params = new URLSearchParams('utm=x&auth=error&keep=1&error_code=otp_expired');
		expect(hasAuthParams(params)).toBe(true);
		const qs = stripAuthParams(params);
		expect(qs).toBe('utm=x&keep=1');
		expect(hasAuthParams(params)).toBe(false);
	});

	it('strips GoTrue bare error param too (round-2 R11)', () => {
		const params = new URLSearchParams('error=access_denied&utm=x');
		expect(hasAuthParams(params)).toBe(true);
		expect(stripAuthParams(params)).toBe('utm=x');
		expect(hasAuthParams(params)).toBe(false);
	});

	it('reports false when there is nothing to strip', () => {
		const params = new URLSearchParams('utm=x');
		expect(hasAuthParams(params)).toBe(false);
		expect(stripAuthParams(params)).toBe('utm=x');
	});
});
