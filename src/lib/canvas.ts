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
		case 'insufficient_color_ink':
			return 'That color jar is empty for this placement cost.';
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

/** Arrow-key direction for keyboard cell navigation (TileView). */
export type CellDir = 'left' | 'right' | 'up' | 'down';

/**
 * Integer grid-line traversal between two cells (inclusive), using a
 * Bresenham walk. Used by drag-painting so fast pointer movement still
 * touches every crossed cell instead of skipping over gaps.
 */
export function cellsAlongLine(
	from: { x: number; y: number },
	to: { x: number; y: number }
): Array<{ x: number; y: number }> {
	let x0 = from.x;
	let y0 = from.y;
	const x1 = to.x;
	const y1 = to.y;
	const dx = Math.abs(x1 - x0);
	const dy = Math.abs(y1 - y0);
	const sx = x0 < x1 ? 1 : -1;
	const sy = y0 < y1 ? 1 : -1;
	let err = dx - dy;
	const out: Array<{ x: number; y: number }> = [];
	while (true) {
		out.push({ x: x0, y: y0 });
		if (x0 === x1 && y0 === y1) break;
		const e2 = 2 * err;
		if (e2 > -dy) {
			err -= dy;
			x0 += sx;
		}
		if (e2 < dx) {
			err += dx;
			y0 += sy;
		}
	}
	return out;
}

/**
 * Keyboard cell navigation: step one cell in `dir` from `cell` (or the tile
 * centre when `cell` is null), clamped to the district bounds. The page's
 * cell model is a square size×size grid (`cellFromPoint`) — there is no
 * odd-row hex offset in it; lib/hex's axial hex math belongs to district
 * placement on the map plane, not cells within a district.
 */
export function moveCell(
	cell: { x: number; y: number } | null,
	dir: CellDir,
	size: number
): { x: number; y: number } {
	if (size <= 0) return { x: 0, y: 0 };
	const cur = cell ?? { x: Math.floor((size - 1) / 2), y: Math.floor((size - 1) / 2) };
	const dx = dir === 'left' ? -1 : dir === 'right' ? 1 : 0;
	const dy = dir === 'up' ? -1 : dir === 'down' ? 1 : 0;
	const clamp = (v: number) => Math.min(size - 1, Math.max(0, v));
	return { x: clamp(cur.x + dx), y: clamp(cur.y + dy) };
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
	/** True when a signed-in viewer's wallet read failed — result-level or
	 * transport-class — so wallet:null means "degraded", not "signed out"
	 * (CR PR #10 nit 17 + round-2 R1). */
	walletDegraded?: boolean;
}

export interface ProfileInfo {
	id: string;
	display_name: string;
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
