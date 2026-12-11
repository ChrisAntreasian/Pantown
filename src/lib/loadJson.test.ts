// loadJson: failure-aware JSON reads for dashboard sections — every failure
// mode collapses to `undefined` so callers can show error-vs-empty distinctly.

import { afterEach, describe, expect, it, vi } from 'vitest';
import { loadJson } from './loadJson';

afterEach(() => {
	vi.unstubAllGlobals();
});

describe('loadJson', () => {
	it('returns the parsed body on 2xx', async () => {
		vi.stubGlobal('fetch', vi.fn().mockResolvedValue(Response.json({ success: true, jars: { ff0000: { total: 2, deployed: 1 } } })));
		const data = await loadJson<{ success: boolean; jars: Record<string, unknown> }>('/api/ink-jars');
		expect(data?.success).toBe(true);
		expect(data?.jars.ff0000).toEqual({ total: 2, deployed: 1 });
	});

	it('returns undefined on a success:false body', async () => {
		vi.stubGlobal('fetch', vi.fn().mockResolvedValue(Response.json({ success: false, error: 'rpc_failed' })));
		expect(await loadJson<{ success: boolean }>('/api/ink-jars')).toBeUndefined();
	});

	it('returns undefined on non-2xx', async () => {
		vi.stubGlobal('fetch', vi.fn().mockResolvedValue(new Response('nope', { status: 502 })));
		expect(await loadJson<unknown>('/api/favorites')).toBeUndefined();
	});

	it('returns undefined when fetch throws', async () => {
		vi.stubGlobal('fetch', vi.fn().mockRejectedValue(new Error('offline')));
		expect(await loadJson<unknown>('/api/plane')).toBeUndefined();
	});

	it('passes through plain arrays (no success field)', async () => {
		vi.stubGlobal('fetch', vi.fn().mockResolvedValue(Response.json([{ id: 'd1' }])));
		expect(await loadJson<Array<{ id: string }>>('/api/plane')).toEqual([{ id: 'd1' }]);
	});
});
