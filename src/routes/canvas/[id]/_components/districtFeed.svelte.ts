// District data feed: state fetch, ETag tile polling, claims sidecar —
// extracted from the canvas page shell (ticket 015). Route-local, no UI;
// the pure display logic lives in #lib/canvas + #lib/claims (unit-tested).
// Ticket 011 adds the realtime live layer on top: pixel changes broadcast
// over Supabase Realtime trigger an immediate refresh; the ETag poll loop
// keeps running underneath as the automatic fallback.
import { PUBLIC_SUPABASE_ANON_KEY, PUBLIC_SUPABASE_URL } from '$app/env/public';
import { cellKey, type CanvasState, type PixelRow } from '#lib/canvas';
import type { ClaimsState } from '#lib/claims';
import { DistrictLive } from '#lib/districtLive';
import type { LiveStatus } from '#lib/live';

const POLL_MS = 4000;

export class DistrictFeed {
	private getDistrictId: () => string;

	canvasState = $state<CanvasState | null>(null);
	loadError = $state<string | null>(null);
	claims = $state<ClaimsState | null>(null);
	busy = $state(false);
	/** Realtime live-layer status (ticket 011): 'off'/'connecting'/'live'/'polling'. */
	liveStatus = $state<LiveStatus>('off');
	/** Painters present in this district (presence, including us). */
	painterCount = $state(0);
	/** Ticked by poll() so countdowns re-render even on 304 ticks. */
	nowMs = $state(Date.now());
	/** Bumped after each state load to force the <img> past its cache. */
	tileKey = $state(0);

	// Not reactive — only read inside fetch().
	private etag: string | null = null;
	private timer: ReturnType<typeof setInterval> | null = null;

	constructor(getDistrictId: () => string) {
		this.getDistrictId = getDistrictId;
	}

	/** Pixels indexed for O(1) lookup. */
	get pixelMap(): Map<string, PixelRow> {
		const map = new Map<string, PixelRow>();
		for (const p of this.canvasState?.pixels ?? []) map.set(cellKey(p.x, p.y), p);
		return map;
	}

	get tileSrc(): string | undefined {
		return this.canvasState
			? `/api/districts/${this.getDistrictId()}/tile?v=${this.tileKey}`
			: undefined;
	}

	async refresh() {
		try {
			const res = await fetch(`/api/districts/${this.getDistrictId()}/state`);
			if (!res.ok) throw new Error(`state load failed (${res.status})`);
			const next = (await res.json()) as CanvasState;
			this.canvasState = next;
			this.etag = `"${next.district.pixel_version}"`;
			this.tileKey += 1;
			this.loadError = null;
			void this.loadClaims();
			this.nowMs = Date.now();
		} catch (err) {
			this.loadError = err instanceof Error ? err.message : 'failed to load district';
		}
	}

	/** Poll the tile endpoint with the current ETag; refetch on change. */
	async poll() {
		this.nowMs = Date.now(); // keep countdowns fresh even on 304 ticks
		if (!this.canvasState || this.busy) return;
		try {
			const res = await fetch(
				`/api/districts/${this.getDistrictId()}/tile`,
				this.etag ? { headers: { 'if-none-match': this.etag } } : {}
			);
			if (res.status === 304) return; // tile unchanged — the common case
			await this.refresh();
		} catch {
			// polling is best-effort; next tick retries
		}
	}

	private async loadClaims() {
		try {
			const res = await fetch(`/api/districts/${this.getDistrictId()}/claims`);
			if (res.ok) this.claims = (await res.json()) as ClaimsState;
			else this.claims = null;
		} catch {
			// claims panel is best-effort; canvas still works
		}
	}

	/** Kick off the first load, the poll loop (fallback) and the realtime
	 * live layer; returns the teardown fn. */
	start(): () => void {
		void this.refresh();
		this.timer = setInterval(() => void this.poll(), POLL_MS);
		const live = new DistrictLive({
			districtId: this.getDistrictId(),
			url: PUBLIC_SUPABASE_URL,
			anonKey: PUBLIC_SUPABASE_ANON_KEY,
			onPixelChanges: () => {
				// A remote painter's commit landed — refresh now instead of
				// waiting for the next poll tick.
				void this.refresh();
			},
			onPresence: (n) => (this.painterCount = n),
			onStatus: (s) => (this.liveStatus = s)
		});
		const stopLive = live.start();
		return () => {
			if (this.timer) clearInterval(this.timer);
			stopLive();
		};
	}
}

export { POLL_MS };