import { describe, expect, it } from 'vitest';
import { LruCache } from './pixelCache';

describe('LruCache', () => {
	it('rejects non-positive or fractional capacity', () => {
		expect(() => new LruCache(0)).toThrow();
		expect(() => new LruCache(1.5)).toThrow();
	});

	it('stores and reads back', () => {
		const cache = new LruCache<string, number>(2);
		cache.set('a', 1);
		expect(cache.get('a')).toBe(1);
		expect(cache.has('a')).toBe(true);
		expect(cache.get('missing')).toBeUndefined();
	});

	it('evicts the least-recently-used entry when over capacity', () => {
		const cache = new LruCache<string, number>(2);
		cache.set('a', 1);
		cache.set('b', 2);
		cache.set('c', 3); // evicts 'a'
		expect(cache.has('a')).toBe(false);
		expect(cache.get('b')).toBe(2);
		expect(cache.get('c')).toBe(3);
		expect(cache.size).toBe(2);
	});

	it('a read refreshes recency so the other key evicts first', () => {
		const cache = new LruCache<string, number>(2);
		cache.set('a', 1);
		cache.set('b', 2);
		cache.get('a'); // 'a' is now most-recent
		cache.set('c', 3); // evicts 'b'
		expect(cache.has('b')).toBe(false);
		expect(cache.has('a')).toBe(true);
		expect(cache.has('c')).toBe(true);
	});

	it('overwriting a key does not grow the cache', () => {
		const cache = new LruCache<string, number>(2);
		cache.set('a', 1);
		cache.set('a', 2);
		expect(cache.size).toBe(1);
		expect(cache.get('a')).toBe(2);
	});

	it('peek reads without refreshing recency', () => {
		const cache = new LruCache<string, number>(2);
		cache.set('a', 1);
		cache.set('b', 2);
		expect(cache.peek('a')).toBe(1);
		cache.set('c', 3); // 'a' was only peeked, so 'a' still evicts
		expect(cache.has('a')).toBe(false);
		expect(cache.has('b')).toBe(true);
	});

	it('delete and clear work', () => {
		const cache = new LruCache<string, number>(3);
		cache.set('a', 1);
		expect(cache.delete('a')).toBe(true);
		expect(cache.delete('a')).toBe(false);
		cache.set('b', 1);
		cache.clear();
		expect(cache.size).toBe(0);
	});
});