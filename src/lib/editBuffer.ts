// Soft-edit buffer for Edit mode (ticket 019 / design §8): pure helpers, no
// Svelte, no network. Drawing in Edit mode only mutates THIS buffer; nothing
// touches the server until Commit sends each op through the existing
// per-pixel RPC routes (/api/districts/[id]/pixels), which re-validate
// everything. Cost/tax previews mirror the server's integer math via
// taxPreview — the server always wins on disagreement.
//
// Buffer shape: one op per cell ("x,y" key) tracking author intent —
//   place   -> paint/repaint intent (POST place_pixel at commit)
//   reclaim -> erase-own-pixel intent (DELETE reclaim_pixel at commit)

import { cellKey, taxPreview, type CanvasParams, type CanvasRpcResult, type PixelRow } from './canvas';

/** One buffered intent, keyed by cell. */
export interface EditOp {
	x: number;
	y: number;
	kind: 'place' | 'reclaim';
	/** Target colour for place ops (6-hex, no '#'). */
	color: string;
}

/** Committed pixels as a lookup: cellKey(x,y) -> row. */
export type CommittedLookup = Map<string, PixelRow>;

/** Rates the preview needs — CanvasParams already carries the resolved set. */
export type EditRates = Pick<
	CanvasParams,
	'pixel_ink_cost' | 'place_tax_percent' | 'reclaim_tax_percent' | 'reclaim_fee'
>;

/** Why a buffered action was refused locally (mirrors RPC error codes). */
export type EditReject = 'out_of_bounds' | 'cell_occupied' | 'not_your_pixel' | 'pixel_not_found';

export interface PaintAction {
	type: 'paint';
	color: string;
}
export interface EraseAction {
	type: 'erase';
}
export type EditAction = PaintAction | EraseAction;

export interface ApplyResult {
	/** New map (copied on change, same reference when nothing moved). */
	ops: Map<string, EditOp>;
	changed: boolean;
	rejected: EditReject | null;
}

/**
 * Apply one buffered action against the committed snapshot. Rules (server
 * semantics mirrored client-side so obviously-failing writes never enter the
 * buffer — the RPCs remain the authority at commit time):
 *   paint  : others' pixels refused (cell_occupied); repainting own/empty is
 *            a place op (the server charges placement again); a queued
 *            reclaim becomes a place (net repaint after erase).
 *   erase  : empty cells refused (pixel_not_found); others' pixels refused
 *            (not_your_pixel); a queued place on a previously-empty cell is
 *            dropped (net zero); on own pixels it queues a reclaim.
 */
export function applyEdit(
	ops: Map<string, EditOp>,
	committed: CommittedLookup,
	x: number,
	y: number,
	size: number,
	action: EditAction,
	myId: string
): ApplyResult {
	if (!Number.isInteger(x) || !Number.isInteger(y) || x < 0 || y < 0 || x >= size || y >= size) {
		return { ops, changed: false, rejected: 'out_of_bounds' };
	}
	const key = cellKey(x, y);
	const existing = ops.get(key);
	const row = committed.get(key);
	const mine = row?.owner_profile_id === myId;

	if (action.type === 'paint') {
		if (row && !mine) return { ops, changed: false, rejected: 'cell_occupied' };
		if (existing && existing.kind === 'place' && existing.color === action.color) {
			return { ops, changed: false, rejected: null };
		}
		const next = new Map(ops);
		next.set(key, { x, y, kind: 'place', color: action.color });
		return { ops: next, changed: true, rejected: null };
	}

	// erase
	if (row && !mine) return { ops, changed: false, rejected: 'not_your_pixel' };
	if (existing) {
		if (existing.kind === 'reclaim') return { ops, changed: false, rejected: null };
		// Queued place: dropping it is net-zero (empty cell stays empty; own
		// committed pixel keeps its committed colour).
		const next = new Map(ops);
		next.delete(key);
		return { ops: next, changed: true, rejected: null };
	}
	if (!row) return { ops, changed: false, rejected: 'pixel_not_found' };
	const next = new Map(ops);
	next.set(key, { x, y, kind: 'reclaim', color: '' });
	return { ops: next, changed: true, rejected: null };
}

/** Integer-safe preview of buffered changes — per-pixel cost at commit (§8 #6). */
export interface EditPreview {
	placeCount: number;
	reclaimCount: number;
	/** Ink charged for placements (per-pixel cost, no volume discount). */
	inkSpend: number;
	/** Place tax on top (taxPreview of cost × place_tax_percent). */
	taxSpend: number;
	/** Flat per-reclaim fee (district reclaim_cost rule; 0 when unset). */
	reclaimFees: number;
	/** Reclaim tax (taxPreview of recorded ink_cost × reclaim_tax_percent). */
	reclaimTaxes: number;
	/** Ink refunded by reclaims (each pixel's recorded ink_cost). */
	inkRefund: number;
	/** Total ink leaving the wallet: spend + tax + fees. */
	totalInkOut: number;
}

/**
 * Sum per-pixel cost/tax across the buffered ops. Reclaim previews use the
 * pixel's RECORDED ink_cost (the refund invariant, same as CellActions). All
 * integer math — taxPreview throws on non-integers.
 */
export function previewEditCosts(
	ops: Iterable<EditOp>,
	committed: CommittedLookup,
	rates: EditRates
): EditPreview {
	for (const [k, v] of Object.entries(rates)) {
		if (v === undefined) continue;
		if (!Number.isInteger(v)) throw new Error(`previewEditCosts: ${k} must be an integer`);
	}
	let placeCount = 0;
	let reclaimCount = 0;
	let inkSpend = 0;
	let taxSpend = 0;
	let reclaimFees = 0;
	let reclaimTaxes = 0;
	let inkRefund = 0;
	for (const op of ops) {
		if (op.kind === 'place') {
			placeCount += 1;
			inkSpend += rates.pixel_ink_cost;
			taxSpend += taxPreview(rates.pixel_ink_cost, rates.place_tax_percent);
		} else {
			reclaimCount += 1;
			const row = committed.get(cellKey(op.x, op.y));
			const recorded = row?.ink_cost ?? rates.pixel_ink_cost;
			reclaimTaxes += taxPreview(recorded, rates.reclaim_tax_percent);
			reclaimFees += rates.reclaim_fee ?? 0;
			inkRefund += recorded;
		}
	}
	return {
		placeCount,
		reclaimCount,
		inkSpend,
		taxSpend,
		reclaimFees,
		reclaimTaxes,
		inkRefund,
		totalInkOut: inkSpend + taxSpend + reclaimFees
	};
}

/** Which buffered ops still differ from (new) server truth — server wins. */
export function reconcileOps(
	ops: Iterable<EditOp>,
	committed: CommittedLookup,
	myId: string
): EditOp[] {
	const still: EditOp[] = [];
	for (const op of ops) {
		const row = committed.get(cellKey(op.x, op.y));
		if (op.kind === 'place') {
			// Satisfied only when the server now shows our pixel in the target
			// colour; an empty cell means the write never landed — keep it.
			const done =
				Boolean(row) &&
				row!.owner_profile_id === myId &&
				row!.color_hex.toLowerCase() === op.color.toLowerCase();
			if (!done) still.push(op);
		} else if (row) {
			still.push(op);
		}
	}
	return still;
}

export interface CommitOutcome {
	ok: boolean;
	/** Ops the server accepted (succeeded=true). */
	succeeded: EditOp[];
	/** First failure only — the run stops there; remaining ops stay buffered. */
	failure: { op: EditOp; error?: string; message?: string; status: number } | null;
}

/**
 * Commit the buffer: sequential per-pixel writes through the existing route
 * shells (place_pixel / reclaim_pixel underneath — server re-validates
 * everything, no client-trusted amounts). Stops at the first failure so the
 * caller can reconcile against server truth and keep the rest recoverable.
 * `fetchFn` is injectable for tests; default is global fetch.
 */
export async function commitEditBuffer(
	ops: Iterable<EditOp>,
	districtId: string,
	fetchFn: typeof fetch = fetch
): Promise<CommitOutcome> {
	const succeeded: EditOp[] = [];
	for (const op of ops) {
		const url = `/api/districts/${districtId}/pixels`;
		const init: RequestInit =
			op.kind === 'place'
				? {
						method: 'POST',
						headers: { 'content-type': 'application/json' },
						body: JSON.stringify({ x: op.x, y: op.y, color_hex: op.color })
					}
				: {
						method: 'DELETE',
						headers: { 'content-type': 'application/json' },
						body: JSON.stringify({ x: op.x, y: op.y })
					};
		let result: CanvasRpcResult | null = null;
		try {
			const res = await fetchFn(url, init);
			result = (await res.json().catch(() => null)) as CanvasRpcResult | null;
			if (!result || typeof result.success !== 'boolean') {
				return {
					ok: false,
					succeeded,
					failure: { op, error: 'rpc_failed', message: 'invalid server response', status: res.status }
				};
			}
			if (!result.success) {
				return {
					ok: false,
					succeeded,
					failure: { op, error: result.error, message: result.message, status: res.status }
				};
			}
		} catch {
			return {
				ok: false,
				succeeded,
				failure: { op, error: 'network', message: 'network error — write not confirmed', status: 0 }
			};
		}
		succeeded.push(op);
	}
	return { ok: true, succeeded, failure: null };
}