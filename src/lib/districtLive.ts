// District-scoped realtime live layer (ticket 011) — the sanctioned transport
// (architecture.md §B): a Supabase Realtime channel per district carrying
//   * postgres_changes on public.pixels filtered to the district (WAL
//     broadcast of the commit RPCs' effects — clients re-fetch truth, they
//     never trust the payload for state), and
//   * presence — a lightweight "N painters here" count, no cursor tracking.
//
// The manager NEVER decides game state: it reports changes and presence to
// callbacks; callers re-fetch via the existing routes and the RPCs stay the
// authority. Polling remains the fallback — when the subscription is not
// SUBSCRIBED the status goes 'polling'/'off' and callers keep their poll
// loops running, so realtime going away degrades, never breaks.
//
// Plain TS (no runes, no env imports): the caller supplies url/anonKey and
// (in tests) the client factory.

import { createClient, type SupabaseClient } from '@supabase/supabase-js';
import type { LiveStatus, PixelChange } from './live';

/** Minimal channel surface the manager needs — supabase-js channels adapt to
 * this in defaultClient(); tests supply fakes directly. */
export interface LiveChannel {
	onPostgresChanges(
		filter: { schema: string; table: string; filter: string },
		cb: (payload: { eventType: string; new: unknown; old: unknown }) => void
	): void;
	onPresenceSync(cb: () => void): void;
	subscribe(cb: (status: string) => void): void;
	track(payload: Record<string, unknown>): Promise<string>;
	presenceState(): Record<string, unknown[]>;
	unsubscribe(): void;
}

/** Minimal client surface — createClient() adapts to this. */
export interface LiveClient {
	channel(name: string, presenceKey: string): LiveChannel;
	removeAllChannels(): void;
}

export interface DistrictLiveOptions {
	/** District whose pixels/presence this feed watches. */
	districtId: string;
	/** Public project URL; null/'' disables realtime entirely ('off'). */
	url: string | null | undefined;
	/** Public anon key (public by design). */
	anonKey: string | null | undefined;
	/** Called once per debounced burst with the WAL changes seen. */
	onPixelChanges: (changes: PixelChange[]) => void;
	/** Painters present in the district (including us). */
	onPresence: (painters: number) => void;
	/** Status transitions — drive the UI's live/polling indicator. */
	onStatus?: (status: LiveStatus) => void;
	/** Burst-coalescing window in ms (default 120). */
	debounceMs?: number;
	/** Grace period before a not-yet-SUBSCRIBED feed counts as 'polling'. */
	watchdogMs?: number;
	/** Test seam: build the underlying client (default: supabase-js). */
	createClient?: (url: string, anonKey: string) => LiveClient;
}

/** Wrap a supabase-js client/channel into the minimal LiveClient surface. */
function defaultClient(url: string, anonKey: string): LiveClient {
	const client: SupabaseClient = createClient(url, anonKey, {
		auth: { persistSession: false, autoRefreshToken: false },
		realtime: { params: { eventsPerSecond: 10 } }
	});
	return {
		channel(name: string, presenceKey: string): LiveChannel {
			const ch = client.channel(name, { config: { presence: { key: presenceKey } } });
			return {
				onPostgresChanges(pgFilter, cb) {
					ch.on(
						'postgres_changes',
						{ event: '*', schema: pgFilter.schema, table: pgFilter.table, filter: pgFilter.filter },
						(payload) =>
							cb(payload as { eventType: string; new: unknown; old: unknown })
					);
				},
				onPresenceSync(cb) {
					ch.on('presence', { event: 'sync' }, cb);
				},
				subscribe(cb) {
					ch.subscribe((status) => cb(String(status)));
				},
				track(payload) {
					return ch.track(payload) as unknown as Promise<string>;
				},
				presenceState() {
					return ch.presenceState() as Record<string, unknown[]>;
				},
				unsubscribe() {
					client.removeChannel(ch);
				}
			};
		},
		removeAllChannels() {
			client.removeAllChannels();
		}
	};
}

/** Per-tab presence identity: random per page load, no storage, no PII. */
function tabKey(): string {
	try {
		return crypto.randomUUID();
	} catch {
		return `tab-${Date.now()}-${Math.random().toString(36).slice(2)}`;
	}
}

export class DistrictLive {
	private readonly opts: DistrictLiveOptions;
	private client: LiveClient | null = null;
	private channel: LiveChannel | null = null;
	private pending: PixelChange[] = [];
	private flushTimer: ReturnType<typeof setTimeout> | null = null;
	private watchdogTimer: ReturnType<typeof setTimeout> | null = null;
	private status: LiveStatus = 'off';
	private stopped = false;

	constructor(opts: DistrictLiveOptions) {
		this.opts = opts;
	}

	getStatus(): LiveStatus {
		return this.status;
	}

	/** Start the subscription; returns the teardown fn (idempotent). */
	start(): () => void {
		this.stopped = false;
		const { districtId, url, anonKey, onStatus, debounceMs = 120, watchdogMs = 8000 } = this.opts;
		if (!url || !anonKey || !districtId) {
			this.setStatus('off');
			return () => this.stop();
		}
		this.setStatus('connecting');
		const factory = this.opts.createClient ?? defaultClient;
		const client = factory(url, anonKey);
		this.client = client;
		const channel = client.channel(`district:${districtId}`, tabKey());
		this.channel = channel;

		channel.onPostgresChanges(
			{ schema: 'public', table: 'pixels', filter: `district_id=eq.${districtId}` },
			(payload) => {
				this.pending.push({
					eventType: payload.eventType,
					new: (payload.new ?? null) as Record<string, unknown> | null,
					old: (payload.old ?? null) as Record<string, unknown> | null
				});
				this.scheduleFlush(debounceMs);
			}
		);
		channel.onPresenceSync(() => {
			if (this.stopped) return;
			let painters = 0;
			for (const metas of Object.values(channel.presenceState())) painters += metas.length;
			this.opts.onPresence(painters);
		});

		this.watchdogTimer = setTimeout(() => {
			// Not SUBSCRIBED in time — keep trying underneath (phoenix
			// reconnects), but tell the UI polling is carrying the load.
			if (!this.stopped && this.status === 'connecting') this.setStatus('polling');
		}, watchdogMs);

		channel.subscribe((status) => {
			if (this.stopped) return;
			if (status === 'SUBSCRIBED') {
				if (this.watchdogTimer) {
					clearTimeout(this.watchdogTimer);
					this.watchdogTimer = null;
				}
				this.setStatus('live');
				void channel.track({ joinedAt: Date.now() });
			} else if (status === 'CHANNEL_ERROR' || status === 'TIMED_OUT' || status === 'CLOSED') {
				this.setStatus('polling');
			}
		});

		return () => this.stop();
	}

	/** Current live status (for callers polling outside callbacks). */
	private setStatus(status: LiveStatus): void {
		this.status = status;
		this.opts.onStatus?.(status);
	}

	private scheduleFlush(ms: number): void {
		if (this.flushTimer) return;
		this.flushTimer = setTimeout(() => {
			this.flushTimer = null;
			this.flush();
		}, ms);
	}

	private flush(): void {
		if (this.stopped || this.pending.length === 0) return;
		const changes = this.pending;
		this.pending = [];
		this.opts.onPixelChanges(changes);
	}

	private stop(): void {
		if (this.stopped && !this.channel) return;
		this.stopped = true;
		if (this.flushTimer) {
			clearTimeout(this.flushTimer);
			this.flushTimer = null;
		}
		if (this.watchdogTimer) {
			clearTimeout(this.watchdogTimer);
			this.watchdogTimer = null;
		}
		this.pending = [];
		try {
			this.channel?.unsubscribe();
			this.client?.removeAllChannels();
		} catch {
			// teardown is best-effort
		}
		this.channel = null;
		this.client = null;
		this.setStatus('off');
	}
}