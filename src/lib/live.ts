// Live-editing helpers (ticket 011) — pure functions only, no Svelte, no
// network, no env. The realtime TRANSPORT lives in districtLive.ts; the
// commit RPCs remain the single source of truth. These helpers answer the
// one question the client live layer needs: after a remote change lands,
// which buffered ops are still committable — and which were lost to another
// painter (cell reverts + toast, never silent).

import { cellKey } from './canvas';
import type { CommittedLookup, EditOp } from './editBuffer';

/** One WAL change on public.pixels as delivered by Supabase Realtime
 * (postgres_changes payload, loosely typed — the client re-fetches truth
 * from the pixels route; it never trusts the payload for state). */
export interface PixelChange {
	eventType: 'INSERT' | 'UPDATE' | 'DELETE' | string;
	/** New row shape (null for DELETE); fields vary by replica identity. */
	new: Record<string, unknown> | null;
	/** Old row shape (null for INSERT). */
	old: Record<string, unknown> | null;
}

/** Does a change payload belong to a district? The channel filter already
 * scopes this; the check exists so callers can be defensive and tests can
 * pin the contract (filter strings are built from UUIDs server-side too). */
export function changeBelongsToDistrict(change: PixelChange, districtId: string): boolean {
	const row = change.eventType === 'DELETE' ? change.old : change.new;
	const id = row?.district_id;
	return typeof id === 'string' && id.toLowerCase() === districtId.toLowerCase();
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

/**
 * Reconcile a soft-edit buffer against fresh server truth (ticket 011 task
 * 2): the server always wins. For each buffered op:
 *
 *  - place: keep while the cell is empty or still ours (repaints of our own
 *    pixel stay committable). Drop when the server shows OUR pixel in the
 *    target colour (already done — e.g. our other tab committed it) or
 *    SOMEONE ELSE's pixel (lost the race — `cell_occupied` on commit, so
 *    drop it now and toast instead of paying a round-trip to learn).
 *  - reclaim: keep while the cell still exists and is ours. Drop when the
 *    cell is gone (already reclaimed) or now belongs to someone else.
 *
 * Pure: returns a new Map; the input buffer is never mutated.
 */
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

/** Toast/notice text for a prune result — null when nothing was lost.
 * Kept here (pure) so the wording is unit-tested and consistent across the
 * plane and the canvas page. */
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