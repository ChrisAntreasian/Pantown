// Pagination-walk tests for sbSelectAllPaged (CR PR #10 f5): the old loop
// threw "truncated" for a COMPLETE set of exactly `cap` rows. The walk is
// decided by a short page, never by the cap itself.

import { describe, expect, it, vi } from 'vitest';
import { sbSelectAllPaged } from './supabase';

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
		await expect(sbSelectAllPaged(fetchPage, 10000)).rejects.toThrow(/truncated past cap 10000/);
	});

	it('returns a set slightly over cap when a short page proves completeness', async () => {
		// cap bounds the walk, not the answer: 10001 rows means the page at
		// offset 10000 holds 1 row — a short page, so the set is complete.
		const fetchPage = fakePages(10001);
		const got = await sbSelectAllPaged(fetchPage, 10000);
		expect(got).toHaveLength(10001);
	});
});
