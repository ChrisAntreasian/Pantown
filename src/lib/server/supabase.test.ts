// Pagination-walk tests for sbSelectAllPaged (CR PR #10 f5): the old loop
// threw "truncated" for a COMPLETE set of exactly `cap` rows. The walk is
// decided by a short page, never by the cap itself.

import { afterEach, describe, expect, it, vi } from 'vitest';
import { sbSelectAll, sbSelectAllPaged, withDefaultOrder } from './supabase';

/** Fake page source: `total` rows served in windows of `pageSize`. */
function fakePages(total: number, pageSize = 1000) {
	return vi.fn(async (offset: number, limit: number) => {
		const n = Math.max(0, Math.min(limit, total - offset));
		return Array.from({ length: n }, (_, i) => ({ id: offset + i }));
	});
}

describe('sbSelectAllPaged', () => {
	it('returns a set shorter than one page in one fetch', async () => {
		const fetchPage = fakePages(250);
		const got = await sbSelectAllPaged(fetchPage);
		expect(got).toHaveLength(250);
		expect(fetchPage).toHaveBeenCalledTimes(1);
	});

	it('walks multiple full pages to a short one', async () => {
		const fetchPage = fakePages(2500);
		const got = await sbSelectAllPaged(fetchPage);
		expect(got).toHaveLength(2500);
		expect(fetchPage).toHaveBeenCalledTimes(3);
	});

	it('accepts a COMPLETE set of exactly cap rows (off-by-one fix)', async () => {
		const fetchPage = fakePages(10000);
		const got = await sbSelectAllPaged(fetchPage, 10000);
		expect(got).toHaveLength(10000);
		// the extra probe page at offset=cap comes back short -> complete
		expect(fetchPage).toHaveBeenCalledWith(10000, 1000);
	});

	it('throws when the walk passes the cap with full pages', async () => {
		const fetchPage = fakePages(15000);
		// CR PR #10 round-2 R9: the message names the throwing function.
		await expect(sbSelectAllPaged(fetchPage, 10000)).rejects.toThrow(
			/sbSelectAllPaged: result truncated past cap 10000/
		);
	});

	it('returns a set slightly over cap when a short page proves completeness', async () => {
		// cap bounds the walk, not the answer: 10001 rows means the page at
		// offset 10000 holds 1 row — a short page, so the set is complete.
		const fetchPage = fakePages(10001);
		const got = await sbSelectAllPaged(fetchPage, 10000);
		expect(got).toHaveLength(10001);
	});
});

// Wrapper URL construction (CR PR #10 round-2 R12): sbSelectAll was only ever
// tested through its pure pager; these pin the URL/init it builds — the
// paging params, the prefer header, and the stable default order (R5).
describe('sbSelectAll URL construction', () => {
	afterEach(() => vi.unstubAllGlobals());

	function stubEmptyFetch() {
		const fetchMock = vi.fn(
			async (_input: string | URL | Request, _init?: RequestInit) =>
				new Response('[]', { status: 200 })
		);
		vi.stubGlobal('fetch', fetchMock);
		return fetchMock;
	}

	it('builds /rest/v1/<table> with limit, offset, prefer and default order=id.asc', async () => {
		const fetchMock = stubEmptyFetch();
		await sbSelectAll('districts', 'id=eq.d1&select=id,name');
		expect(fetchMock).toHaveBeenCalledTimes(1);
		const url = new URL(fetchMock.mock.calls[0]![0] as string);
		expect(`${url.origin}${url.pathname}`).toBe('http://127.0.0.1:1/rest/v1/districts');
		expect(url.searchParams.get('id')).toBe('eq.d1');
		expect(url.searchParams.get('order')).toBe('id.asc'); // R5 stable page order
		expect(url.searchParams.get('limit')).toBe('1000');
		expect(url.searchParams.get('offset')).toBe('0');
		const init = fetchMock.mock.calls[0]![1] as RequestInit;
		expect((init.headers as Headers).get('prefer')).toBe('count=none');
	});

	it('keeps a caller-supplied order instead of forcing id.asc', async () => {
		const fetchMock = stubEmptyFetch();
		await sbSelectAll('pixels', 'district_id=eq.d1&select=x,y&order=x,y');
		const url = new URL(fetchMock.mock.calls[0]![0] as string);
		expect(url.searchParams.get('order')).toBe('x,y');
	});

	it('walks pages, bumping offset by pageSize until a short page', async () => {
		// 1500-row fake source: offset 0 is a full page, offset 1000 is short.
		const fetchMock = vi.fn(async (input: string | URL | Request) => {
			const offset = Number(new URL(input as string).searchParams.get('offset'));
			const rows = Array.from({ length: Math.max(0, Math.min(1000, 1500 - offset)) }, (_, i) => ({
				id: offset + i
			}));
			return new Response(JSON.stringify(rows), { status: 200 });
		});
		vi.stubGlobal('fetch', fetchMock);
		const got = await sbSelectAll('pixels', 'district_id=eq.d1&select=x,y&order=x,y');
		expect(got).toHaveLength(1500);
		expect(fetchMock).toHaveBeenCalledTimes(2);
		expect(new URL(fetchMock.mock.calls[1]![0] as string).searchParams.get('offset')).toBe('1000');
	});

	it('appends a clean order param even for an empty query (no stray leading &)', async () => {
		const fetchMock = stubEmptyFetch();
		await sbSelectAll('districts', '');
		const url = new URL(fetchMock.mock.calls[0]![0] as string);
		expect(`${url.origin}${url.pathname}`).toBe('http://127.0.0.1:1/rest/v1/districts');
		expect(url.searchParams.get('order')).toBe('id.asc');
		expect(url.search).toBe('?order=id.asc&limit=1000&offset=0');
	});
});

// Pure order-append helper (review observation): the old string concat was
// fragile for queries without a leading '?' — these pin the robust behaviour.
describe('withDefaultOrder', () => {
	it('appends order=id.asc with a single & separator', () => {
		expect(withDefaultOrder('select=id,name')).toBe('select=id,name&order=id.asc');
		expect(withDefaultOrder('id=eq.d1&select=id')).toBe('id=eq.d1&select=id&order=id.asc');
	});

	it('returns a bare order for an empty query (no leading &)', () => {
		expect(withDefaultOrder('')).toBe('order=id.asc');
	});

	it('does not double up when the query already ends in a separator', () => {
		expect(withDefaultOrder('select=id&')).toBe('select=id&order=id.asc');
	});

	it('keeps a caller-supplied order wherever it sits', () => {
		expect(withDefaultOrder('order=created.desc')).toBe('order=created.desc');
		expect(withDefaultOrder('select=id&order=x,y&limit=5')).toBe('select=id&order=x,y&limit=5');
	});

	it('only treats a real query param as order (not a value that contains order=)', () => {
		expect(withDefaultOrder('note=eq.xorder=y')).toBe('note=eq.xorder=y&order=id.asc');
		expect(withDefaultOrder('note=eq.a b order=c')).toBe('note=eq.a b order=c&order=id.asc');
	});
});
