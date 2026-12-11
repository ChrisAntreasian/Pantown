// Bounded LRU cache for lazily-loaded district pixel data (ticket 018,
// design brief §3: districts in/near the viewport stream in; far ones are
// evicted). Pure — the plane component owns the reactive wiring.

export class LruCache<K, V> {
	private map = new Map<K, V>();

	constructor(readonly capacity: number) {
		if (!Number.isInteger(capacity) || capacity <= 0) {
			throw new Error('LruCache: capacity must be a positive integer');
		}
	}

	get size(): number {
		return this.map.size;
	}

	has(key: K): boolean {
		return this.map.has(key);
	}

	/** Read WITHOUT refreshing recency (rendering paths use this). */
	peek(key: K): V | undefined {
		return this.map.get(key);
	}

	/** Read; refreshes recency. Miss returns undefined. */
	get(key: K): V | undefined {
		if (!this.map.has(key)) return undefined;
		const value = this.map.get(key) as V;
		this.map.delete(key);
		this.map.set(key, value); // re-insert = most recent
		return value;
	}

	/** Write; evicts the least-recently-used entry when over capacity. */
	set(key: K, value: V): void {
		if (this.map.has(key)) this.map.delete(key);
		this.map.set(key, value);
		while (this.map.size > this.capacity) {
			const oldest = this.map.keys().next();
			if (oldest.done) break;
			this.map.delete(oldest.value);
		}
	}

	delete(key: K): boolean {
		return this.map.delete(key);
	}

	/** Current keys, least-recently-used first. Does NOT touch recency. */
	keys(): K[] {
		return [...this.map.keys()];
	}

	clear(): void {
		this.map.clear();
	}
}