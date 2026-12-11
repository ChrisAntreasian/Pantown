// Pure canvas-viewer helpers — no Svelte, no network. Display math only;
// the server RPCs are the authority — if a preview ever disagrees, the server wins.

import type { VolumeDiscount } from './district-econ';

/** Playable palette — deliberately excludes black/white (concept principle 11). */
export const PALETTE: readonly string[] = [
	'ff2d2d', // red
	'ff8f1f', // orange
	'ffd23f', // yellow
	'7ac74f', // green
	'1f9e89', // teal
	'2d7dd2', // blue
	'7b5fe0', // violet
	'e84f99', // pink
	'8b5a2b', // brown
	'a8a8a8', // light grey
	'525252', // dark grey
	'f4e7ce' // cream
];

/** Colour names for the palette — single source; tooltip helpers consume it. */
export const PALETTE_COLOR_NAMES: Readonly<Record<string, string>> = {
	ff2d2d: 'red',
	ff8f1f: 'orange',
	ffd23f: 'yellow',
	'7ac74f': 'green',
	'1f9e89': 'teal',
	'2d7dd2': 'blue',
	'7b5fe0': 'violet',
	e84f99: 'pink',
	'8b5a2b': 'brown',
	a8a8a8: 'light grey',
	'525252': 'dark grey',
	f4e7ce: 'cream'
};

const HEX_RE = /^[0-9A-Fa-f]{6}$/;

/** True if a player may place this color (well-formed hex, not black/white). */
export function isPlayerColor(hex: string): boolean {
	return HEX_RE.test(hex) && !['000000', 'ffffff'].includes(hex.toLowerCase());
}

/**
 * Advisory place/reclaim tax preview — mirrors public.compute_tax:
 * integer floor division of cost * percent / 100. Never negative.
 */
export function taxPreview(cost: number, percent: number): number {
	if (!Number.isInteger(cost) || !Number.isInteger(percent)) {
		throw new Error('taxPreview: integer math only');
	}
	if (cost < 0 || percent < 0) {
		throw new Error('taxPreview: negative inputs');
	}
	return Math.floor((cost * percent) / 100);
}

/**
 * Map a click point to a grid cell. Returns null when the point falls outside
 * the (square) tile. `rect` is the rendered tile's bounding client rect.
 */
export function cellFromPoint(
	clientX: number,
	clientY: number,
	rect: { left: number; top: number; width: number; height: number },
	size: number
): { x: number; y: number } | null {
	if (rect.width <= 0 || rect.height <= 0 || size <= 0) return null;
	const x = Math.floor(((clientX - rect.left) / rect.width) * size);
	const y = Math.floor(((clientY - rect.top) / rect.height) * size);
	if (x < 0 || y < 0 || x >= size || y >= size) return null;
	return { x, y };
}

/** Friendly, mobile-sized error text for RPC error codes (task 5). */
export function describeError(code: string | undefined | null): string {
	switch (code) {
		case 'cell_occupied':
			return 'That cell belongs to another player — your ink and tax were refunded.';
		case 'insufficient_ink':
			return 'Not enough ink in your wallet for this placement.';
		case 'reserved_color':
			return 'Black and white are reserved for the banker — pick another color.';
		case 'invalid_color':
			return 'That color is not valid.';
		case 'out_of_bounds':
			return 'That cell is outside the district.';
		case 'district_not_found':
			return 'This district does not exist.';
		case 'pixel_not_found':
			return 'That cell is empty — nothing to reclaim.';
		case 'not_your_pixel':
			return 'That pixel belongs to another player.';
		case 'wallet_not_found':
			return 'No wallet found for the selected player.';
		case 'forbidden':
			return 'You can only act as your own player.';
		case 'reclaim_tax_exceeds_value':
			return 'Reclaim tax exceeds the refund — ask the banker to retune rates.';
		case 'too_many_ops':
			return 'That is too many changes to commit at once — commit in smaller sections.';
		default:
			return 'The bank rejected that action. Please try again.';
	}
}

/** "x,y" -> pixel map key. */
export function cellKey(x: number, y: number): string {
	return `${x},${y}`;
}

// ---------------------------------------------------------------------------
// Shared API shapes (server routes + viewer page)
// ---------------------------------------------------------------------------

export interface DistrictInfo {
	id: string;
	name: string;
	size: number;
	base_color: string;
	pixel_version: number;
}

export interface PixelRow {
	x: number;
	y: number;
	color_hex: string;
	owner_profile_id: string;
	ink_cost: number;
	version: number;
}

export interface WalletInfo {
	ink: number;
	tokens: number;
}

export interface CanvasParams {
	pixel_ink_cost: number;
	place_tax_percent: number;
	reclaim_tax_percent: number;
	/**
	 * Flat per-reclaim ink fee from the district's reclaim_cost rule (ticket
	 * 021); absent/0 = none. pixel_ink_cost/place_tax_percent/reclaim_tax_
	 * percent are the district-RESOLVED rates (district value when set, else
	 * the global fallback) — previews and charge follow the district.
	 */
	reclaim_fee?: number;
	/** District volume-discount tiers for placement previews; null/absent = off. */
	volume_discount?: VolumeDiscount | null;
}

export interface CanvasState {
	district: DistrictInfo;
	params: CanvasParams;
	pixels: PixelRow[];
	wallet: WalletInfo | null;
}

export interface ProfileInfo {
	id: string;
	display_name: string;
}

/** Advisory rent estimate — mirrors the server's integer math:
 * floor(value * yield * 1440 / (interval * 100)) tokens/day. Display math only. */
export function rentEstimatePerDay(
	deployedValue: number,
	yieldPercent: number,
	intervalMinutes: number
): number {
	if (
		!Number.isInteger(deployedValue) ||
		!Number.isInteger(yieldPercent) ||
		!Number.isInteger(intervalMinutes)
	) {
		throw new Error('rentEstimatePerDay: integer math only');
	}
	if (deployedValue < 0 || yieldPercent < 0 || intervalMinutes <= 0) {
		throw new Error('rentEstimatePerDay: invalid inputs');
	}
	return Math.floor((deployedValue * yieldPercent * 1440) / (intervalMinutes * 100));
}

/** One recent rent ledger entry, as returned by get_income_summary. */
export interface RentEntry {
	id: number;
	amount: number;
	note: string | null;
	created_at: string;
}

/** Shape of the get_income_summary RPC jsonb result. */
export interface IncomeSummary {
	success: boolean;
	error?: string;
	message?: string;
	profile_id?: string;
	deployed_pixels?: number;
	deployed_value?: number;
	rent_yield_percent?: number;
	accrual_interval_minutes?: number;
	estimated_rent_per_day?: number;
	lifetime_rent_tokens?: number;
	recent_rent?: RentEntry[];
}

/** Shape of the place/reclaim RPC jsonb results (error fields optional). */
export interface CanvasRpcResult {
	success: boolean;
	error?: string;
	message?: string;
	version?: number;
	ink_spent?: number;
	tax?: number;
	ink_received?: number;
	ink_balance?: number;
	refunded_ink?: number;
	refunded_tax?: number;
	/** District economics (ticket 021): base cost before volume discount,
	 * discount percent applied, and the flat reclaim fee charged. */
	base_pixel_cost?: number;
	discount_pct?: number | null;
	fee?: number;
}
