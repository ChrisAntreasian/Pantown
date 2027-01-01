// Soft-edit buffer for Edit mode: pure intent resolution, cost preview,
// reconcile and commit helpers — no Svelte, no network. Buffered ops commit
// through the existing per-pixel RPC routes; the server stays the authority.

import {
	cellKey,
	taxPreview,
	type CanvasParams,
	type PixelRow
} from './canvas';
import { discountedPixelCost, type VolumeDiscount } from './district-econ';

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
	'pixel_ink_cost' | 'place_tax_percent' | 'reclaim_tax_percent' | 'reclaim_fee' | 'volume_discount'
>;

/** Cap on ops per commit run. Oversized buffers are refused up front (no
 * writes) so the player commits in smaller sections; nothing is charged. */
export const MAX_OPS_PER_COMMIT = 500;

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

/** Edit gate: a public (unowned) district or the signed-in user's own. */
export function canEditDistrict(myId: string | null, ownerProfileId: string | null): boolean {
	return myId !== null && (ownerProfileId === null || ownerProfileId === myId);
}

/**
 * Apply one buffered action against the committed snapshot. Mirrors the
 * server rules client-side so obviously-failing writes never enter the
 * buffer; the RPCs remain the authority at commit time.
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
		// Queued place on a previously-empty cell: dropping it is net-zero.
		const next = new Map(ops);
		next.delete(key);
		return { ops: next, changed: true, rejected: null };
	}
	if (!row) return { ops, changed: false, rejected: 'pixel_not_found' };
	const next = new Map(ops);
	next.set(key, { x, y, kind: 'reclaim', color: '' });
	return { ops: next, changed: true, rejected: null };
}

/** Integer-safe preview of buffered changes — the math the RPCs will apply. */
export interface EditPreview {
	placeCount: number;
	reclaimCount: number;
	/** Reclaim ops whose cell is missing from the snapshot — excluded from figures. */
	unknownReclaims: number;
	/** Ink charged for placements (district pixel cost after volume discount). */
	inkSpend: number;
	/** Place tax on top (taxPreview of discounted cost × place_tax_percent). */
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
 * Per-colour deltas against current jar balances after applying buffered ops.
 * Negative = spend, positive = refund. Uses the same integer cost/tax math as
 * previewEditCosts so UI gating can prevent obviously impossible paint strokes.
 */
export function previewColorDeltas(
	ops: Iterable<EditOp>,
	committed: CommittedLookup,
	rates: EditRates,
	myId?: string
): Record<string, number> {
	let owned = 0;
	if (myId) {
		for (const row of committed.values()) {
			if (row.owner_profile_id === myId) owned += 1;
		}
	}
	const deltas: Record<string, number> = {};
	for (const op of ops) {
		if (op.kind === 'place') {
			const color = op.color.toLowerCase();
			const cost = discountedPixelCost(rates.pixel_ink_cost, owned, rates.volume_discount ?? null);
			const tax = taxPreview(cost, rates.place_tax_percent);
			deltas[color] = (deltas[color] ?? 0) - (cost + tax);
			if (!committed.has(cellKey(op.x, op.y))) owned += 1;
			continue;
		}
		const row = committed.get(cellKey(op.x, op.y));
		if (!row) continue;
		const color = row.color_hex.toLowerCase();
		const reclaimTax = taxPreview(row.ink_cost, rates.reclaim_tax_percent);
		const reclaimFee = rates.reclaim_fee ?? 0;
		const net = row.ink_cost - reclaimTax - reclaimFee;
		deltas[color] = (deltas[color] ?? 0) + net;
		if (myId && row.owner_profile_id === myId) owned -= 1;
	}
	return deltas;
}

/**
 * Sum per-pixel cost/tax across the buffered ops with the math place_pixel /
 * reclaim_pixel will apply — volume-discount tiers included (held-pixel count
 * tracked like the server's, so tiers can qualify mid-commit).
 */
export function previewEditCosts(
	ops: Iterable<EditOp>,
	committed: CommittedLookup,
	rates: EditRates,
	myId?: string
): EditPreview {
	const numeric: [string, number | undefined][] = [
		['pixel_ink_cost', rates.pixel_ink_cost],
		['place_tax_percent', rates.place_tax_percent],
		['reclaim_tax_percent', rates.reclaim_tax_percent],
		['reclaim_fee', rates.reclaim_fee]
	];
	for (const [k, v] of numeric) {
		if (v !== undefined && !Number.isInteger(v)) {
			throw new Error(`previewEditCosts: ${k} must be an integer`);
		}
	}
	let owned = 0;
	if (myId) {
		for (const row of committed.values()) {
			if (row.owner_profile_id === myId) owned += 1;
		}
	}
	let placeCount = 0;
	let reclaimCount = 0;
	let unknownReclaims = 0;
	let inkSpend = 0;
	let taxSpend = 0;
	let reclaimFees = 0;
	let reclaimTaxes = 0;
	let inkRefund = 0;
	for (const op of ops) {
		if (op.kind === 'place') {
			placeCount += 1;
			const cost = discountedPixelCost(
				rates.pixel_ink_cost,
				owned,
				rates.volume_discount ?? null
			);
			inkSpend += cost;
			taxSpend += taxPreview(cost, rates.place_tax_percent);
			// A place on an empty cell adds to our holdings — the next op may
			// cross a discount tier, exactly as it would at commit time.
			if (!committed.has(cellKey(op.x, op.y))) owned += 1;
		} else {
			reclaimCount += 1;
			const row = committed.get(cellKey(op.x, op.y));
			if (!row) {
				// Stale snapshot — skip rather than fabricate figures.
				unknownReclaims += 1;
				continue;
			}
			reclaimTaxes += taxPreview(row.ink_cost, rates.reclaim_tax_percent);
			reclaimFees += rates.reclaim_fee ?? 0;
			inkRefund += row.ink_cost;
			if (myId && row.owner_profile_id === myId) owned -= 1;
		}
	}
	return {
		placeCount,
		reclaimCount,
		unknownReclaims,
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
			// Satisfied only when the server shows our pixel in the target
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
	/** First failure only — the run stops there; remaining ops stay buffered.
	 * `op` is null for run-level refusals (e.g. too_many_ops) where no op ran. */
	failure: { op: EditOp | null; error?: string; message?: string; status: number } | null;
}

interface BatchCommitFailure {
	index: number;
	error?: string;
	message?: string;
	status: number;
}

interface BatchCommitResponse {
	success: boolean;
	succeeded: number;
	total: number;
	failure: BatchCommitFailure | null;
}

/**
 * Commit the buffer through one batched route call. The server applies ops in
 * order and stops at first failure so the tail stays buffered/recoverable.
 * Buffers over MAX_OPS_PER_COMMIT are refused before any write.
 */
export async function commitEditBuffer(
	ops: Iterable<EditOp>,
	districtId: string,
	fetchFn: typeof fetch = fetch,
	onProgress?: (done: number, total: number) => void
): Promise<CommitOutcome> {
	const pending = [...ops];
	if (pending.length > MAX_OPS_PER_COMMIT) {
		// Refuse up front — nothing is written, the buffer stays intact.
		return {
			ok: false,
			succeeded: [],
			failure: {
				op: null,
				error: 'too_many_ops',
				message: `commit at most ${MAX_OPS_PER_COMMIT} changes at a time`,
				status: 400
			}
		};
	}
	const total = pending.length;
	try {
		const res = await fetchFn(`/api/districts/${encodeURIComponent(districtId)}/commit`, {
			method: 'POST',
			headers: { 'content-type': 'application/json' },
			body: JSON.stringify({ ops: pending })
		});
		const batch = (await res.json().catch(() => null)) as BatchCommitResponse | null;
		if (!batch || typeof batch.success !== 'boolean' || !Number.isInteger(batch.succeeded)) {
			return {
				ok: false,
				succeeded: [],
				failure: {
					op: pending[0] ?? null,
					error: 'rpc_failed',
					message: 'invalid server response',
					status: res.status
				}
			};
		}
		const succeeded = pending.slice(0, Math.max(0, Math.min(batch.succeeded, total)));
		onProgress?.(succeeded.length, total);
		if (batch.success) return { ok: true, succeeded, failure: null };
		const failIndex = batch.failure?.index ?? succeeded.length;
		return {
			ok: false,
			succeeded,
			failure: {
				op: pending[failIndex] ?? pending[succeeded.length] ?? null,
				error: batch.failure?.error,
				message: batch.failure?.message,
				status: batch.failure?.status ?? res.status
			}
		};
	} catch {
		return {
			ok: false,
			succeeded: [],
			failure: {
				op: pending[0] ?? null,
				error: 'network',
				message: 'network error — write not confirmed',
				status: 0
			}
		};
	}
}
