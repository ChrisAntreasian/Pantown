// Live-editing helpers (ticket 011) — pure: no Svelte, no network, no env.
// Transport lives in districtLive.ts; the commit RPCs stay the source of truth.

import { cellKey } from './canvas';
import type { PixelRow } from './canvas';
import type { CommittedLookup, EditOp } from './editBuffer';

/** One WAL change on public.pixels (postgres_changes payload, loosely typed —
 * clients re-fetch truth; the payload is never trusted for state). */
export interface PixelChange {
	eventType: 'INSERT' | 'UPDATE' | 'DELETE' | string;
	/** New row shape (null for DELETE); fields vary by replica identity. */
	new: Record<string, unknown> | null;
	/** Old row shape (null for INSERT). */
	old: Record<string, unknown> | null;
}

/** Shape the client can apply directly to its local pixel rows. */
export interface PixelChangeRow {
	district_id: string;
	x: number;
	y: number;
	color_hex: string;
	owner_profile_id: string;
	ink_cost: number;
	version: number;
}

function isPixelChangeRow(value: unknown): value is PixelChangeRow {
	const row = value as PixelChangeRow | null;
	return Boolean(
		row &&
			typeof row.district_id === 'string' &&
			typeof row.x === 'number' &&
			typeof row.y === 'number' &&
			typeof row.color_hex === 'string' &&
			typeof row.owner_profile_id === 'string' &&
			typeof row.ink_cost === 'number' &&
			typeof row.version === 'number'
	);
}

/** Does a change payload belong to a district? The channel filter already
 * scopes this; DistrictLive uses it as a defensive second gate. */
export function changeBelongsToDistrict(change: PixelChange, districtId: string): boolean {
	const row = change.eventType === 'DELETE' ? change.old : change.new;
	const id = row?.district_id;
	return typeof id === 'string' && id.toLowerCase() === districtId.toLowerCase();
}

/**
 * Apply realtime pixel changes to an in-memory row set. Intended for snappy
 * UI updates between full refreshes; callers should still reconcile against
 * server truth periodically.
 */
export function applyPixelChanges(rows: PixelRow[], changes: PixelChange[]): PixelRow[] {
	const byCell = new Map<string, PixelRow>(rows.map((r) => [cellKey(r.x, r.y), r]));
	for (const change of changes) {
		if (change.eventType === 'DELETE') {
			const oldRow = isPixelChangeRow(change.old) ? change.old : null;
			if (!oldRow) continue;
			byCell.delete(cellKey(oldRow.x, oldRow.y));
			continue;
		}
		const newRow = isPixelChangeRow(change.new) ? change.new : null;
		if (!newRow) continue;
		byCell.set(cellKey(newRow.x, newRow.y), {
			x: newRow.x,
			y: newRow.y,
			color_hex: newRow.color_hex,
			owner_profile_id: newRow.owner_profile_id,
			ink_cost: newRow.ink_cost,
			version: newRow.version
		});
	}
	return [...byCell.values()].sort((a, b) => (a.x === b.x ? a.y - b.y : a.x - b.x));
}

/** Connection status of the district live layer, as the UI should read it. */
export type LiveStatus =
	/** No realtime configured/available — polling only. */
	| 'off'
	/** Subscribing (or waiting on the watchdog). */
	| 'connecting'
	/** Realtime subscribed — changes arrive by broadcast. */
	| 'live'
	/** Realtime failed/closed — polling carries the load. */
	| 'polling';

export interface BufferPruneResult {
	/** Ops that can still be committed (new Map — never mutates the input). */
	ops: Map<string, EditOp>;
	/** Ops dropped because they can no longer succeed or are already done. */
	lost: EditOp[];
	/** How many of `lost` were taken/changed by ANOTHER painter (the ones
	 * worth a toast; silently-satisfied ops — our own second tab committed —
	 * count as lost but not lostToOthers). */
	lostToOthers: number;
}

/** Reconcile the soft-edit buffer against fresh server truth (server wins).
 * `place` is kept while the cell is empty or still ours (other colour = repaint
 * stands; same colour = already done). `reclaim` is kept while the cell still
 * exists and is ours. Everything else is lost (worth a toast iff another
 * painter took it). Pure: returns a new Map, input never mutated. */
export function pruneBufferAgainstServer(
	ops: Iterable<EditOp>,
	committed: CommittedLookup,
	myId: string
): BufferPruneResult {
	const kept = new Map<string, EditOp>();
	const lost: EditOp[] = [];
	let lostToOthers = 0;
	for (const op of ops) {
		const row = committed.get(cellKey(op.x, op.y));
		if (op.kind === 'place') {
			if (!row) {
				kept.set(cellKey(op.x, op.y), op); // still empty — committable
			} else if (row.owner_profile_id === myId) {
				if (row.color_hex.toLowerCase() === op.color.toLowerCase()) {
					lost.push(op); // satisfied — our pixel is already in place
				} else {
					kept.set(cellKey(op.x, op.y), op); // ours, other colour — repaint stands
				}
			} else {
				lost.push(op);
				lostToOthers += 1;
			}
		} else {
			// reclaim
			if (!row) {
				lost.push(op); // cell gone — nothing to reclaim
			} else if (row.owner_profile_id === myId) {
				kept.set(cellKey(op.x, op.y), op);
			} else {
				lost.push(op);
				lostToOthers += 1;
			}
		}
	}
	return { ops: kept, lost, lostToOthers };
}

/** Toast/notice text for a prune result — null when nothing was lost. */
export function describePruneLoss(result: BufferPruneResult): string | null {
	if (result.lost.length === 0) return null;
	const n = result.lost.length;
	const plural = n === 1 ? '' : 's';
	if (result.lostToOthers === n) {
		return `${n} buffered change${plural} reverted — another painter got there first.`;
	}
	if (result.lostToOthers > 0) {
		return `${result.lostToOthers} change${result.lostToOthers === 1 ? '' : 's'} reverted — ` +
			`another painter got there first; ${n - result.lostToOthers} already committed.`;
	}
	return `${n} change${plural} already reflected on the server — dropped from the buffer.`;
}

/** Context for deciding whether a server-truth reload may reconcile the
 * soft-edit buffer. */
export interface ReloadReconcileContext {
	districtSelected: boolean;
	editMode: boolean;
	identified: boolean;
	committing: boolean;
}

/** Never prune while a commit is in flight: the commit flow reconciles the
 * buffer against fresh server state itself, and a prune toast would clobber
 * its error notices. */
export function shouldReconcileOnReload(ctx: ReloadReconcileContext): boolean {
	return ctx.districtSelected && ctx.editMode && ctx.identified && !ctx.committing;
}
