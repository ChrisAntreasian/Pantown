// Pure encounter-engine helpers (ticket 008) — no Svelte, no network, unit-tested.
//
// The RPCs (get_active_encounters / check_encounter) and the pg_cron sweep
// remain the only authority; everything here is display math (requirement
// text, reward split preview, state labels). Detection and payout happen
// server-side from pixels — the client never claims completion.

// ---------------------------------------------------------------------------
// Shared API shapes (server routes + UI)
// ---------------------------------------------------------------------------

/** One color requirement inside a commission zone (as returned by the RPCs). */
export interface CommissionColorProgress {
	color: string;
	have: number;
	need: number;
	satisfied: boolean;
}

/** One zone of a commission pattern spec. */
export interface CommissionZoneProgress {
	zone: 'nw' | 'ne' | 'sw' | 'se' | 'anywhere';
	colors: CommissionColorProgress[];
}

/** Commission block on an encounter (null for non-commission encounters). */
export interface CommissionInfo {
	valid: boolean;
	error?: string;
	message?: string;
	matched?: boolean;
	payout?: 'owner' | 'contributors';
	reward?: { ink: number; tokens: number };
	zone_count?: number;
	zones?: CommissionZoneProgress[];
}

/** Boss transform spec block on a boss encounter (from boss_transform_spec). */
export interface BossInfo {
	valid: boolean;
	error?: string;
	message?: string;
	ink?: string;
	mode?: 'overwrite' | 'clear';
	stakes?: string;
	affects?: { owners?: string[]; colors?: string[] };
}

/** Post-event result of a resolved boss encounter (encounters.result). */
export interface BossResult {
	outcome?: string;
	ink?: string;
	mode?: 'overwrite' | 'clear';
	stakes?: string;
	districts?: { id: string; name: string; affected: number }[];
	total_affected?: number;
	ink_lost?: number;
	resolved_at?: string;
}

/** One row of the encounter feed (get_active_encounters). */
export interface EncounterFeedItem {
	id: string;
	type: string;
	state: 'scheduled' | 'active' | 'completed' | 'cancelled' | 'failed' | 'expired';
	announcement: string | null;
	starts_at: string;
	ends_at: string;
	resolved_at: string | null;
	result: Record<string, unknown> | null;
	districts: { id: string; name: string }[];
	commission?: CommissionInfo | null;
	boss?: BossInfo | null;
}

/** Shape of the get_active_encounters RPC jsonb result. */
export interface EncounterFeed {
	success: boolean;
	error?: string;
	message?: string;
	encounters?: EncounterFeedItem[];
}

/** Shape of the check_encounter RPC jsonb result. */
export interface CheckEncounterResult {
	success: boolean;
	error?: string;
	message?: string;
	already_resolved?: boolean;
	matched?: boolean;
	outcome?: string;
	encounter_id?: string;
	contributors?: number;
	paid?: { profile_id: string; display_name: string | null; ink: number; tokens: number }[];
	progress?: CommissionInfo;
}

// ---------------------------------------------------------------------------
// Display helpers
// ---------------------------------------------------------------------------

/** Playable palette display names (mirrors PALETTE order in canvas.ts). */
const COLOR_NAMES: Record<string, string> = {
	'ff2d2d': 'red',
	'ff8f1f': 'orange',
	'ffd23f': 'yellow',
	'7ac74f': 'green',
	'1f9e89': 'teal',
	'2d7dd2': 'blue',
	'7b5fe0': 'violet',
	'e84f99': 'pink',
	'8b5a2b': 'brown',
	'a8a8a8': 'light grey',
	'525252': 'dark grey',
	'f4e7ce': 'cream'
};

/** Friendly name for a hex color (falls back to the hex itself). */
export function colorName(hex: string): string {
	return COLOR_NAMES[hex.toLowerCase()] ?? hex;
}

/** Friendly zone label for requirement text. */
export function zoneLabel(zone: CommissionZoneProgress['zone']): string {
	switch (zone) {
		case 'nw':
			return 'north-west quarter';
		case 'ne':
			return 'north-east quarter';
		case 'sw':
			return 'south-west quarter';
		case 'se':
			return 'south-east quarter';
		case 'anywhere':
			return 'anywhere in the district';
	}
}

/**
 * One human-readable requirement line, e.g.
 * "north-west quarter: 10 green (have 3)". Mobile-sized, no jargon.
 */
export function requirementLine(zone: CommissionZoneProgress): string {
	const where = zoneLabel(zone.zone);
	const parts = zone.colors.map(
		(c) => `${c.need} ${colorName(c.color)} (have ${c.have})`
	);
	return `${where}: ${parts.join(', ')}`;
}

/** All requirement lines for a commission (empty when no spec/invalid). */
export function requirementLines(commission: CommissionInfo | null | undefined): string[] {
	if (!commission?.valid || !commission.zones) return [];
	return commission.zones.map(requirementLine);
}

/**
 * Preview of an equal integer reward split — mirrors resolve_commission's
 * floor split (the server may hand remainder units to the lowest ids; the
 * preview shows the floor, which is what every contributor is guaranteed).
 * Integer math only; the server remains the authority.
 */
export function splitReward(total: number, contributors: number): { share: number; remainder: number } {
	if (!Number.isInteger(total) || !Number.isInteger(contributors)) {
		throw new Error('splitReward: integer math only');
	}
	if (total < 0 || contributors <= 0) {
		throw new Error('splitReward: invalid inputs');
	}
	return { share: Math.floor(total / contributors), remainder: total % contributors };
}

// ---------------------------------------------------------------------------
// Boss event display helpers (ticket 009)
// ---------------------------------------------------------------------------

/** Friendly name for the reserved god-mode inks. */
export function godInkName(hex: string | undefined): string {
	switch ((hex ?? '').toLowerCase()) {
		case '000000':
			return 'black';
		case 'ffffff':
			return 'white';
		default:
			return hex ?? 'god-mode';
	}
}

/**
 * Human countdown to a timestamp, mobile-sized: "in 3d 4h", "in 45m",
 * "in 20s", or "now" once past. Pure display math — the server's starts_at
 * is the authority; this only formats the distance.
 */
export function countdownLabel(iso: string, now: Date = new Date()): string {
	const ms = new Date(iso).getTime() - now.getTime();
	if (!Number.isFinite(ms) || ms <= 0) return 'now';
	const s = Math.floor(ms / 1000);
	if (s < 60) return `in ${s}s`;
	const m = Math.floor(s / 60);
	if (m < 60) return `in ${m}m`;
	const h = Math.floor(m / 60);
	if (h < 48) return `in ${h}h${m % 60 > 0 ? ` ${m % 60}m` : ''}`;
	const d = Math.floor(h / 24);
	return `in ${d}d${h % 24 > 0 ? ` ${h % 24}h` : ''}`;
}

/**
 * One status line for a boss encounter, by state: countdown while scheduled,
 * "the storm is here" while active, aftermath while resolved. Returns null
 * when there is nothing boss-specific to say (invalid/missing spec).
 */
export function bossStatusLine(
	enc: Pick<EncounterFeedItem, 'state' | 'starts_at' | 'boss' | 'result'>,
	now: Date = new Date()
): string | null {
	if (!enc.boss?.valid) return null;
	const ink = godInkName(enc.boss.ink);
	if (enc.state === 'scheduled') {
		return `The ${ink} storm arrives ${countdownLabel(enc.starts_at, now)}.`;
	}
	if (enc.state === 'active') {
		return enc.boss.mode === 'clear'
			? 'It is happening now — cells are being washed away.'
			: `It is happening now — ${ink} ink is sweeping the district.`;
	}
	return bossResultLine(enc.result as BossResult | null | undefined);
}

/** Post-event summary line from the encounter result (null when absent). */
export function bossResultLine(result: BossResult | null | undefined): string | null {
	if (!result || result.outcome !== 'boss_transform_applied') return null;
	const cells = result.total_affected ?? 0;
	const inkLost = result.ink_lost ?? 0;
	const what =
		result.mode === 'clear'
			? `${cells} cell(s) washed back to bare canvas`
			: `${cells} cell(s) repainted in ${godInkName(result.ink)} ink`;
	return `The storm passed — ${what}, ${inkLost} ink lost.`;
}

/** Short state label for the encounter badge. */
export function encounterStateLabel(
	state: EncounterFeedItem['state']
): string {
	switch (state) {
		case 'scheduled':
			return 'upcoming';
		case 'active':
			return 'live';
		case 'completed':
			return 'completed';
		case 'expired':
			return 'expired';
		default:
			return state;
	}
}

/**
 * One-line feedback after a check_encounter call — completion feedback for
 * the UI (ticket task 5). Returns null when there is nothing to say.
 */
export function describeCheckResult(result: CheckEncounterResult | null): string | null {
	if (!result || !result.success) return null;
	if (result.already_resolved) return 'Already settled — the bank paid this one out once.';
	if (result.outcome === 'commission_paid') {
		const paid = result.paid ?? [];
		const ink = paid.reduce((sum, p) => sum + p.ink, 0);
		const tokens = paid.reduce((sum, p) => sum + p.tokens, 0);
		const who = paid.length === 1
			? (paid[0].display_name ?? 'one contributor')
			: `${paid.length} contributors`;
		return `Commission complete — ${who} split ${ink} ink + ${tokens} tokens.`;
	}
	if (result.outcome === 'awaiting_owner') {
		return 'Pattern matched — the reward goes to the district owner once it has one.';
	}
	if (result.matched === false) return 'Not yet — keep painting the pattern.';
	return null;
}