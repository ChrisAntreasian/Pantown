import { describe, it, expect } from 'vitest';
import { rpcErrorStatus } from './errors';

describe('rpcErrorStatus (shared error mapper)', () => {
	it('maps canvas conflict codes to 409', () => {
		expect(rpcErrorStatus('cell_occupied')).toBe(409);
		expect(rpcErrorStatus('not_your_pixel')).toBe(409);
		expect(rpcErrorStatus('pixel_not_found')).toBe(409);
	});

	it('maps permission codes to 403', () => {
		expect(rpcErrorStatus('permission_denied')).toBe(403);
		expect(rpcErrorStatus('forbidden')).toBe(403);
	});

	it('maps validation codes to 422', () => {
		expect(rpcErrorStatus('invalid_params')).toBe(422);
		expect(rpcErrorStatus('invalid_window')).toBe(422);
		expect(rpcErrorStatus('missing_announcement')).toBe(422);
		expect(rpcErrorStatus('no_targets')).toBe(422);
	});

	it('maps unknown_district to 404', () => {
		expect(rpcErrorStatus('unknown_district')).toBe(404);
	});

	it('defaults unknown, undefined and empty codes to 400', () => {
		expect(rpcErrorStatus(undefined)).toBe(400);
		expect(rpcErrorStatus('')).toBe(400);
		expect(rpcErrorStatus('some_new_code')).toBe(400);
	});
});