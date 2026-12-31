// Ticket 011 — pure live-layer helpers: buffer pruning against fresh server
// truth and the loss toast wording.

import { describe, expect, it } from 'vitest';
import type { PixelRow } from './canvas';
import { cellKey } from './canvas';
import type { EditOp } from './editBuffer';
import {
	applyPixelChanges,
	changeBelongsToDistrict,
	describePruneLoss,
	pruneBufferAgainstServer,
	shouldReconcileOnReload,
	type PixelChange
} from './live';

const ME = '11111111-1111-1111-1111-111111111111';
const OTHER = '22222222-2222-2222-2222-222222222222';

function row(x: number, y: number, owner: string, color = 'ff2d2d'): PixelRow {
	return {
		x,
		y,
		color_hex: color,
		owner_profile_id: owner,
		ink_cost: 10,
		version: 1
	} as PixelRow;
}

function lookup(rows: PixelRow[]): Map<string, PixelRow> {
	return new Map(rows.map((r) => [cellKey(r.x, r.y), r]));
}

function place(x: number, y: number, color = '7ac74f'): EditOp {
	return { x, y, kind: 'place', color };
}
function reclaim(x: number, y: number): EditOp {
	return { x, y, kind: 'reclaim', color: '' };
}

describe('pruneBufferAgainstServer', () => {
	it('keeps ops whose cells are still empty (committable)', () => {
		const r = pruneBufferAgainstServer([place(1, 2)], lookup([]), ME);
		expect(r.lost).toHaveLength(0);
		expect(r.ops.size).toBe(1);
		expect(r.ops.get('1,2')).toMatchObject({ x: 1, y: 2, kind: 'place' });
	});

	it('drops a place already satisfied by our own pixel in the target colour', () => {
		const r = pruneBufferAgainstServer(
			[place(3, 4, '7ac74f')],
			lookup([row(3, 4, ME, '7ac74f')]),
			ME
		);
		expect(r.ops.size).toBe(0);
		expect(r.lost).toHaveLength(1);
		expect(r.lostToOthers).toBe(0);
	});

	it('keeps a repaint of our own pixel when the colour differs', () => {
		const r = pruneBufferAgainstServer(
			[place(0, 0, 'ffd23f')],
			lookup([row(0, 0, ME, 'ff2d2d')]),
			ME
		);
		expect(r.ops.size).toBe(1);
		expect(r.lost).toHaveLength(0);
	});

	it('reverts a place whose cell another painter took (lostToOthers)', () => {
		const r = pruneBufferAgainstServer(
			[place(5, 6, '7ac74f')],
			lookup([row(5, 6, OTHER, '2d7dd2')]),
			ME
		);
		expect(r.ops.size).toBe(0);
		expect(r.lostToOthers).toBe(1);
	});

	it('keeps a reclaim while the cell is still ours; drops when gone', () => {
		const stillOurs = pruneBufferAgainstServer([reclaim(2, 2)], lookup([row(2, 2, ME)]), ME);
		expect(stillOurs.ops.size).toBe(1);
		expect(stillOurs.lost).toHaveLength(0);

		const gone = pruneBufferAgainstServer([reclaim(2, 3)], lookup([]), ME);
		expect(gone.ops.size).toBe(0);
		expect(gone.lost).toHaveLength(1);
		expect(gone.lostToOthers).toBe(0);
	});

	it('reverts a reclaim whose cell now belongs to someone else', () => {
		const r = pruneBufferAgainstServer([reclaim(7, 8)], lookup([row(7, 8, OTHER)]), ME);
		expect(r.ops.size).toBe(0);
		expect(r.lostToOthers).toBe(1);
	});

	it('never mutates the input map and splits mixed outcomes', () => {
		const input = new Map<string, EditOp>();
		input.set('0,0', place(0, 0)); // taken by other
		input.set('1,1', place(1, 1)); // still empty
		input.set('2,2', reclaim(2, 2)); // still ours
		const r = pruneBufferAgainstServer(input.values(), lookup([row(0, 0, OTHER), row(2, 2, ME)]), ME);
		expect(input.size).toBe(3); // untouched
		expect(r.ops.size).toBe(2);
		expect(r.lost).toHaveLength(1);
		expect(r.lostToOthers).toBe(1);
	});
});

describe('describePruneLoss', () => {
	it('is null when nothing was lost', () => {
		const r = pruneBufferAgainstServer([place(1, 1)], lookup([]), ME);
		expect(describePruneLoss(r)).toBeNull();
	});

	it('words the all-lost-to-others case', () => {
		const r = pruneBufferAgainstServer(
			[place(1, 1), place(2, 2)],
			lookup([row(1, 1, OTHER), row(2, 2, OTHER)]),
			ME
		);
		expect(describePruneLoss(r)).toBe('2 buffered changes reverted — another painter got there first.');
	});

	it('mentions the already-committed remainder in the mixed case', () => {
		const r = pruneBufferAgainstServer(
			[place(1, 1), place(2, 2, '7ac74f')],
			lookup([row(1, 1, OTHER), row(2, 2, ME, '7ac74f')]),
			ME
		);
		expect(describePruneLoss(r)).toBe(
			'1 change reverted — another painter got there first; 1 already committed.'
		);
	});

	it('words the silent (self-satisfied) case', () => {
		const r = pruneBufferAgainstServer(
			[place(9, 9, '7ac74f')],
			lookup([row(9, 9, ME, '7ac74f')]),
			ME
		);
		expect(describePruneLoss(r)).toBe('1 change already reflected on the server — dropped from the buffer.');
	});
});

describe('shouldReconcileOnReload', () => {
	const base = { districtSelected: true, editMode: true, identified: true, committing: false };

	it('reconciles when the selected district is in edit mode with an identity', () => {
		expect(shouldReconcileOnReload(base)).toBe(true);
	});

	it('never prunes while a commit is in flight', () => {
		expect(shouldReconcileOnReload({ ...base, committing: true })).toBe(false);
	});

	it('requires selection, edit mode and identity', () => {
		expect(shouldReconcileOnReload({ ...base, districtSelected: false })).toBe(false);
		expect(shouldReconcileOnReload({ ...base, editMode: false })).toBe(false);
		expect(shouldReconcileOnReload({ ...base, identified: false })).toBe(false);
	});
});

describe('changeBelongsToDistrict', () => {
	const DISTRICT = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa';
	const other = { district_id: 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb' };

	it('matches INSERT/UPDATE new rows and DELETE old rows', () => {
		expect(changeBelongsToDistrict({ eventType: 'INSERT', new: { district_id: DISTRICT }, old: null }, DISTRICT)).toBe(true);
		expect(changeBelongsToDistrict({ eventType: 'UPDATE', new: other, old: null }, DISTRICT)).toBe(false);
		expect(changeBelongsToDistrict({ eventType: 'DELETE', new: null, old: { district_id: DISTRICT } }, DISTRICT)).toBe(true);
	});

	it('rejects missing/odd district ids', () => {
		const c: PixelChange = { eventType: 'INSERT', new: {}, old: null };
		expect(changeBelongsToDistrict(c, DISTRICT)).toBe(false);
	});
});

describe('applyPixelChanges', () => {
	it('applies insert/update/delete deltas and returns sorted rows', () => {
		const rows: PixelRow[] = [row(1, 0, ME, 'ff2d2d'), row(3, 0, OTHER, '2d7dd2')];
		const changes: PixelChange[] = [
			{
				eventType: 'INSERT',
				new: {
					district_id: 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
					x: 2,
					y: 0,
					color_hex: 'ffd23f',
					owner_profile_id: ME,
					ink_cost: 10,
					version: 1
				},
				old: null
			},
			{
				eventType: 'UPDATE',
				new: {
					district_id: 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
					x: 1,
					y: 0,
					color_hex: '7ac74f',
					owner_profile_id: OTHER,
					ink_cost: 11,
					version: 2
				},
				old: {
					district_id: 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
					x: 1,
					y: 0,
					color_hex: 'ff2d2d',
					owner_profile_id: ME,
					ink_cost: 10,
					version: 1
				}
			},
			{
				eventType: 'DELETE',
				new: null,
				old: {
					district_id: 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
					x: 3,
					y: 0,
					color_hex: '2d7dd2',
					owner_profile_id: OTHER,
					ink_cost: 10,
					version: 1
				}
			}
		];
		const out = applyPixelChanges(rows, changes);
		expect(out).toEqual([
			{ x: 1, y: 0, color_hex: '7ac74f', owner_profile_id: OTHER, ink_cost: 11, version: 2 },
			{ x: 2, y: 0, color_hex: 'ffd23f', owner_profile_id: ME, ink_cost: 10, version: 1 }
		]);
	});

	it('ignores malformed payload rows without throwing', () => {
		const rows: PixelRow[] = [row(0, 0, ME)];
		const out = applyPixelChanges(rows, [
			{ eventType: 'INSERT', new: { x: 1 }, old: null },
			{ eventType: 'DELETE', new: null, old: { y: 0 } }
		]);
		expect(out).toEqual(rows);
	});
});
