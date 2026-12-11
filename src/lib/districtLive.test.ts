// Ticket 011 — DistrictLive manager behaviour against a fake realtime
// channel: status mapping, burst coalescing, presence counting, teardown.

import { describe, expect, it, vi } from 'vitest';
import { DistrictLive, type LiveChannel, type LiveClient } from './districtLive';
import type { LiveStatus, PixelChange } from './live';

const DISTRICT = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa';

class FakeChannel implements LiveChannel {
	postgresCb: ((payload: { eventType: string; new: unknown; old: unknown }) => void) | null = null;
	presenceCb: (() => void) | null = null;
	subscribeCb: ((status: string) => void) | null = null;
	tracked: Record<string, unknown>[] = [];
	unsubscribed = false;
	presence: Record<string, unknown[]> = {};

	onPostgresChanges(
		_filter: { schema: string; table: string; filter: string },
		cb: (payload: { eventType: string; new: unknown; old: unknown }) => void
	) {
		this.postgresCb = cb;
	}
	onPresenceSync(cb: () => void) {
		this.presenceCb = cb;
	}
	subscribe(cb: (status: string) => void) {
		this.subscribeCb = cb;
	}
	async track(payload: Record<string, unknown>) {
		this.tracked.push(payload);
		return 'ok';
	}
	presenceState() {
		return this.presence;
	}
	unsubscribe() {
		this.unsubscribed = true;
	}

	// test drivers
	emitStatus(status: string) {
		this.subscribeCb?.(status);
	}
	emitChange(eventType: string, row: Record<string, unknown> | null) {
		this.postgresCb?.({ eventType, new: row, old: eventType === 'DELETE' ? row : null });
	}
	emitPresence(state: Record<string, unknown[]>) {
		this.presence = state;
		this.presenceCb?.();
	}
}

function makeClient() {
	const channels: FakeChannel[] = [];
	const client: LiveClient = {
		channel() {
			const ch = new FakeChannel();
			channels.push(ch);
			return ch;
		},
		removeAllChannels() {
			/* noop */
		}
	};
	return { client, channels };
}

function makeLive(overrides: Partial<ConstructorParameters<typeof DistrictLive>[0]> = {}) {
	const { client, channels } = makeClient();
	const changes: PixelChange[][] = [];
	const statuses: LiveStatus[] = [];
	let presence = -1;
	const live = new DistrictLive({
		districtId: DISTRICT,
		url: 'http://127.0.0.1:55421',
		anonKey: 'test-anon-key',
		onPixelChanges: (batch) => changes.push(batch),
		onPresence: (n) => (presence = n),
		onStatus: (s) => statuses.push(s),
		createClient: () => client,
		...overrides
	});
	return { live, channels, changes, statuses, getPresence: () => presence };
}

describe('DistrictLive', () => {
	it('stays off (and never subscribes) without url/anon key', () => {
		const { live, channels, statuses } = makeLive({ url: null });
		const stop = live.start();
		expect(live.getStatus()).toBe('off');
		expect(channels).toHaveLength(0);
		expect(statuses).toEqual(['off']);
		stop();
	});

	it('tracks connecting → live and joins presence on SUBSCRIBED', () => {
		const { live, channels, statuses } = makeLive();
		live.start();
		expect(live.getStatus()).toBe('connecting');
		expect(channels[0].subscribeCb).toBeTruthy();
		channels[0].emitStatus('SUBSCRIBED');
		expect(live.getStatus()).toBe('live');
		expect(channels[0].tracked).toHaveLength(1);
		expect(statuses).toEqual(['connecting', 'live']);
	});

	it('maps CHANNEL_ERROR / TIMED_OUT / CLOSED to polling', () => {
		const { live, channels } = makeLive();
		live.start();
		for (const s of ['CHANNEL_ERROR', 'TIMED_OUT', 'CLOSED']) {
			channels[0].emitStatus(s);
			expect(live.getStatus()).toBe('polling');
		}
	});

	it('coalesces a burst of changes into one flush callback', async () => {
		vi.useFakeTimers();
		const { live, channels, changes } = makeLive({ debounceMs: 100 });
		live.start();
		channels[0].emitStatus('SUBSCRIBED');
		channels[0].emitChange('INSERT', { district_id: DISTRICT, x: 1, y: 1 });
		channels[0].emitChange('UPDATE', { district_id: DISTRICT, x: 2, y: 2 });
		expect(changes).toHaveLength(0); // debounced, not fired yet
		await vi.advanceTimersByTimeAsync(150);
		expect(changes).toHaveLength(1);
		expect(changes[0]).toHaveLength(2);
		expect(changes[0][0].eventType).toBe('INSERT');
		vi.useRealTimers();
	});

	it('counts presence across all tracked keys', () => {
		const { live, channels, getPresence } = makeLive();
		live.start();
		channels[0].emitPresence({ t1: [{ joinedAt: 1 }], t2: [{ joinedAt: 2 }, { joinedAt: 3 }] });
		expect(getPresence()).toBe(3);
	});

	it('watchdog flips connecting → polling when SUBSCRIBED never arrives', async () => {
		vi.useFakeTimers();
		const { live, channels } = makeLive({ watchdogMs: 1000 });
		live.start();
		await vi.advanceTimersByTimeAsync(1100);
		expect(live.getStatus()).toBe('polling');
		// …and a late SUBSCRIBED still recovers to live.
		channels[0].emitStatus('SUBSCRIBED');
		expect(live.getStatus()).toBe('live');
		vi.useRealTimers();
	});

	it('teardown unsubscribes, drops pending changes, and ignores late events', () => {
		vi.useFakeTimers();
		const { live, channels, changes } = makeLive({ debounceMs: 50 });
		const stop = live.start();
		stop();
		expect(channels[0].unsubscribed).toBe(true);
		expect(live.getStatus()).toBe('off');
		// Late events after teardown must not resurrect callbacks.
		channels[0].emitChange('INSERT', { district_id: DISTRICT });
		vi.advanceTimersByTime(500);
		expect(changes).toHaveLength(0);
		vi.useRealTimers();
	});
});