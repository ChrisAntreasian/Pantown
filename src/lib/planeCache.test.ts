// planeCache: the shared /api/plane read dedupes concurrent callers into one
// fetch and retries after a failure (cache cleared).

import { afterEach, describe, expect, it, vi } from 'vitest';
import { loadPlaneBundle } from './planeCache';

afterEach(() => {
	vi.unstubAllGlobals();
});

describe('loadPlaneBundle', () => {
	it('dedupes concurrent callers into a single fetch', async () => {
		const fetchMock = vi.fn().mockResolvedValue(Response.json([{ id: 'd1' }]));
		vi.stubGlobal('fetch', fetchMock);
		const [a, b] = await Promise.all([loadPlaneBundle(), loadPlaneBundle()]);
		expect(fetchMock).toHaveBeenCalledTimes(1);
		expect(a).toEqual([{ id: 'd1' }]);
		expect(b).toBe(a);
	});

	it('clears the cache after a failure so the next call retries', async () => {
		// Fresh module instance: the previous test left a successful cache.
		vi.resetModules();
		const { loadPlaneBundle: freshLoad } = await import('./planeCache');
		const fetchMock = vi
			.fn()
			.mockResolvedValueOnce(new Response('boom', { status: 500 }))
			.mockResolvedValueOnce(Response.json([{ id: 'd2' }]));
		vi.stubGlobal('fetch', fetchMock);
		await expect(freshLoad()).rejects.toThrow();
		expect(await freshLoad()).toEqual([{ id: 'd2' }]);
		expect(fetchMock).toHaveBeenCalledTimes(2);
	});
});
