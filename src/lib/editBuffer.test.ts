// Soft-edit buffer helpers — intent resolution, integer-only cost preview
// (incl. volume discount), server-wins reconciliation, and the commit
// executor's failure handling (mocked fetch; the RPCs stay the authority).

import { describe, expect, it, vi } from 'vitest';
import type { PixelRow } from './canvas';
import {
	applyEdit,
	canEditDistrict,
	commitEditBuffer,
	MAX_OPS_PER_COMMIT,
	previewColorDeltas,
	previewEditCosts,
	reconcileOps,
	type CommittedLookup,
	type EditOp
} from './editBuffer';

const ME = '11111111-1111-4111-8111-111111111111';
const OTHER = '22222222-2222-4222-8222-222222222222';

function row(x: number, y: number, owner: string, ink = 10, color = 'ff0000'): PixelRow {
	return { x, y, color_hex: color, owner_profile_id: owner, ink_cost: ink, version: 1 };
}

const RATES = {
	pixel_ink_cost: 3,
	place_tax_percent: 5,
	reclaim_tax_percent: 5,
	reclaim_fee: 1
};

describe('applyEdit — intent resolution', () => {
	const committed: CommittedLookup = new Map([
		['1,1', row(1, 1, ME)],
		['2,2', row(2, 2, OTHER)]
	]);

	it('paint on an empty cell queues a place op', () => {
		const r = applyEdit(new Map(), committed, 5, 6, 64, { type: 'paint', color: 'ffd23f' }, ME);
		expect(r.rejected).toBeNull();
		expect(r.ops.get('5,6')).toEqual({ x: 5, y: 6, kind: 'place', color: 'ffd23f' });
	});

	it('paint over own committed pixel is a place (repaint)', () => {
		const r = applyEdit(new Map(), committed, 1, 1, 64, { type: 'paint', color: '00ff00' }, ME);
		expect(r.rejected).toBeNull();
		expect(r.ops.get('1,1')?.kind).toBe('place');
	});

	it('paint over another player pixel is refused (cell_occupied)', () => {
		const r = applyEdit(new Map(), committed, 2, 2, 64, { type: 'paint', color: 'ffd23f' }, ME);
		expect(r.rejected).toBe('cell_occupied');
		expect(r.changed).toBe(false);
		expect(r.ops.size).toBe(0);
	});

	it('erase on an empty cell is refused (pixel_not_found)', () => {
		const r = applyEdit(new Map(), committed, 9, 9, 64, { type: 'erase' }, ME);
		expect(r.rejected).toBe('pixel_not_found');
	});

	it('erase on another player pixel is refused (not_your_pixel)', () => {
		const r = applyEdit(new Map(), committed, 2, 2, 64, { type: 'erase' }, ME);
		expect(r.rejected).toBe('not_your_pixel');
	});

	it('erase on own pixel queues a reclaim op', () => {
		const r = applyEdit(new Map(), committed, 1, 1, 64, { type: 'erase' }, ME);
		expect(r.rejected).toBeNull();
		expect(r.ops.get('1,1')?.kind).toBe('reclaim');
	});

	it('erase after paint on a previously-empty cell is net zero (op dropped)', () => {
		let r = applyEdit(new Map(), committed, 7, 7, 64, { type: 'paint', color: 'ffd23f' }, ME);
		r = applyEdit(r.ops, committed, 7, 7, 64, { type: 'erase' }, ME);
		expect(r.rejected).toBeNull();
		expect(r.ops.has('7,7')).toBe(false);
	});

	it('paint after erase on own pixel becomes a place again', () => {
		let r = applyEdit(new Map(), committed, 1, 1, 64, { type: 'erase' }, ME);
		r = applyEdit(r.ops, committed, 1, 1, 64, { type: 'paint', color: '2d7dd2' }, ME);
		expect(r.ops.get('1,1')).toEqual({ x: 1, y: 1, kind: 'place', color: '2d7dd2' });
	});

	it('repeated identical paints and erases are idempotent', () => {
		let r = applyEdit(new Map(), committed, 3, 3, 64, { type: 'paint', color: 'a8a8a8' }, ME);
		r = applyEdit(r.ops, committed, 3, 3, 64, { type: 'paint', color: 'a8a8a8' }, ME);
		expect(r.changed).toBe(false);
		r = applyEdit(r.ops, committed, 1, 1, 64, { type: 'erase' }, ME);
		r = applyEdit(r.ops, committed, 1, 1, 64, { type: 'erase' }, ME);
		expect(r.changed).toBe(false);
		expect([...r.ops.values()].filter((o) => o.kind === 'reclaim')).toHaveLength(1);
	});

	it('out-of-bounds cells are refused', () => {
		const r = applyEdit(new Map(), committed, 64, 0, 64, { type: 'paint', color: 'ffd23f' }, ME);
		expect(r.rejected).toBe('out_of_bounds');
	});

	it('negative coordinates are refused (out_of_bounds)', () => {
		const r = applyEdit(new Map(), committed, -1, 0, 64, { type: 'paint', color: 'ffd23f' }, ME);
		expect(r.rejected).toBe('out_of_bounds');
		const r2 = applyEdit(new Map(), committed, 0, -2, 64, { type: 'erase' }, ME);
		expect(r2.rejected).toBe('out_of_bounds');
	});

	it('applyEdit never mutates the input map', () => {
		const input = new Map<string, EditOp>();
		applyEdit(input, committed, 4, 4, 64, { type: 'paint', color: 'ffd23f' }, ME);
		expect(input.size).toBe(0);
	});
});

describe('previewEditCosts — integer cost math', () => {
	it('sums per-pixel cost + place tax across place ops', () => {
		const ops: EditOp[] = [
			{ x: 0, y: 0, kind: 'place', color: 'ff0000' },
			{ x: 1, y: 0, kind: 'place', color: 'ff0000' },
			{ x: 2, y: 0, kind: 'place', color: 'ff0000' }
		];
		const p = previewEditCosts(ops, new Map(), RATES);
		expect(p.placeCount).toBe(3);
		expect(p.inkSpend).toBe(9); // 3 x 3
		expect(p.taxSpend).toBe(0); // floor(3*5/100)=0 per pixel
		expect(p.totalInkOut).toBe(9);
	});

	describe('previewColorDeltas — per-colour jar deltas', () => {
		it('charges placement to the placed colour (cost + tax)', () => {
			const ops: EditOp[] = [{ x: 0, y: 0, kind: 'place', color: 'FF0000' }];
			const deltas = previewColorDeltas(
				ops,
				new Map(),
				{ pixel_ink_cost: 20, place_tax_percent: 10, reclaim_tax_percent: 0 },
				ME
			);
			expect(deltas.ff0000).toBe(-22);
		});

		it('refunds reclaim net to the reclaimed pixel colour', () => {
			const committed: CommittedLookup = new Map([['1,1', row(1, 1, ME, 40, '2d7dd2')]]);
			const ops: EditOp[] = [{ x: 1, y: 1, kind: 'reclaim', color: '' }];
			const deltas = previewColorDeltas(ops, committed, {
				pixel_ink_cost: 1,
				place_tax_percent: 0,
				reclaim_tax_percent: 10,
				reclaim_fee: 2
			});
			expect(deltas['2d7dd2']).toBe(34); // 40 - 4 - 2
		});
	});

	it('tax is per-pixel floor math, never rounded up in bulk', () => {
		// cost 10 @ 5% = 0 tax per pixel; 4 pixels still 0 — per-pixel at commit.
		const ops: EditOp[] = Array.from({ length: 4 }, (_, i) => ({
			x: i,
			y: 0,
			kind: 'place' as const,
			color: 'ff0000'
		}));
		const p = previewEditCosts(ops, new Map(), {
			pixel_ink_cost: 10,
			place_tax_percent: 5,
			reclaim_tax_percent: 5
		});
		expect(p.taxSpend).toBe(0);
		// cost 100 @ 5% = 5 per pixel.
		const p2 = previewEditCosts(ops, new Map(), {
			pixel_ink_cost: 100,
			place_tax_percent: 5,
			reclaim_tax_percent: 5
		});
		expect(p2.taxSpend).toBe(20);
	});

	it('reclaim previews use recorded ink_cost, add fee + tax, and refund', () => {
		const committed: CommittedLookup = new Map([['1,1', row(1, 1, ME, 40)]]);
		const ops: EditOp[] = [{ x: 1, y: 1, kind: 'reclaim', color: '' }];
		const p = previewEditCosts(ops, committed, RATES);
		expect(p.reclaimCount).toBe(1);
		expect(p.reclaimTaxes).toBe(2); // floor(40*5/100)
		expect(p.reclaimFees).toBe(1);
		expect(p.inkRefund).toBe(40);
		expect(p.totalInkOut).toBe(1); // fee only — refund comes back
	});

	it('mixed place + reclaim totals stay integral', () => {
		const committed: CommittedLookup = new Map([['1,1', row(1, 1, ME, 40)]]);
		const ops: EditOp[] = [
			{ x: 0, y: 0, kind: 'place', color: 'ff0000' },
			{ x: 1, y: 1, kind: 'reclaim', color: '' }
		];
		const p = previewEditCosts(ops, committed, {
			pixel_ink_cost: 20,
			place_tax_percent: 10,
			reclaim_tax_percent: 25,
			reclaim_fee: 2
		});
		expect(p.inkSpend).toBe(20);
		expect(p.taxSpend).toBe(2);
		expect(p.reclaimTaxes).toBe(10);
		expect(p.reclaimFees).toBe(2);
		expect(p.inkRefund).toBe(40);
		expect(p.totalInkOut).toBe(24);
	});

	it('throws on non-integer rates (integer money, always)', () => {
		expect(() =>
			previewEditCosts([], new Map(), { ...RATES, pixel_ink_cost: 1.5 })
		).toThrow(/integer/);
	});

	it('place previews apply the district volume discount like place_pixel', () => {
		// Owner already holds 2 pixels; tier at_least 2 → 20% off: cost 10 → 8.
		const committed: CommittedLookup = new Map([
			['0,0', row(0, 0, ME)],
			['0,1', row(0, 1, ME)]
		]);
		const ops: EditOp[] = [
			{ x: 1, y: 0, kind: 'place', color: 'ff0000' },
			{ x: 2, y: 0, kind: 'place', color: 'ff0000' }
		];
		const p = previewEditCosts(
			ops,
			committed,
			{ ...RATES, pixel_ink_cost: 10, volume_discount: { tiers: [{ at_least: 2, discount_pct: 20 }] } },
			ME
		);
		expect(p.inkSpend).toBe(16); // 2 × 8, not 2 × 10
		expect(p.taxSpend).toBe(0); // floor(8×5/100) = 0 per pixel
	});

	it('discount tiers can qualify mid-commit as placements land', () => {
		// Owner holds 1 pixel; tier at_least 2 → first place is full price,
		// second (holding 2 by then) gets the discount — same count place_pixel
		// does per write.
		const committed: CommittedLookup = new Map([['0,0', row(0, 0, ME)]]);
		const ops: EditOp[] = [
			{ x: 1, y: 0, kind: 'place', color: 'ff0000' },
			{ x: 2, y: 0, kind: 'place', color: 'ff0000' }
		];
		const p = previewEditCosts(
			ops,
			committed,
			{ pixel_ink_cost: 10, place_tax_percent: 0, reclaim_tax_percent: 0, volume_discount: { tiers: [{ at_least: 2, discount_pct: 50 }] } },
			ME
		);
		expect(p.inkSpend).toBe(15); // 10 + 5
	});

	it('reclaim ops missing from the snapshot are flagged, not invented', () => {
		// Stale snapshot: no fabricated fee/tax/refund figures.
		const ops: EditOp[] = [{ x: 9, y: 9, kind: 'reclaim', color: '' }];
		const p = previewEditCosts(ops, new Map(), RATES);
		expect(p.reclaimCount).toBe(1);
		expect(p.unknownReclaims).toBe(1);
		expect(p.reclaimFees).toBe(0);
		expect(p.reclaimTaxes).toBe(0);
		expect(p.inkRefund).toBe(0);
		expect(p.totalInkOut).toBe(0);
	});
});

describe('reconcileOps — server wins', () => {
	it('drops satisfied places, keeps unsatisfied ones', () => {
		const committed: CommittedLookup = new Map([
			['0,0', row(0, 0, ME, 3, 'ffd23f')], // place succeeded (colour matches)
			['1,1', row(1, 1, OTHER)] // occupied by someone else — still failing
		]);
		const ops: EditOp[] = [
			{ x: 0, y: 0, kind: 'place', color: 'FFD23F' }, // case-insensitive match
			{ x: 1, y: 1, kind: 'place', color: 'ffd23f' },
			{ x: 5, y: 5, kind: 'place', color: 'ffd23f' } // committed nothing — but empty means uncommitted
		];
		const still = reconcileOps(ops, committed, ME);
		// (5,5): no server row -> the place never landed, keep it.
		expect(still).toEqual([
			{ x: 1, y: 1, kind: 'place', color: 'ffd23f' },
			{ x: 5, y: 5, kind: 'place', color: 'ffd23f' }
		]);
	});

	it('drops reclaims once the pixel is gone; keeps others', () => {
		const committed: CommittedLookup = new Map([['1,1', row(1, 1, OTHER)]]);
		const ops: EditOp[] = [
			{ x: 0, y: 0, kind: 'reclaim', color: '' }, // gone -> satisfied
			{ x: 1, y: 1, kind: 'reclaim', color: '' } // still there -> keep
		];
		expect(reconcileOps(ops, committed, ME)).toEqual([{ x: 1, y: 1, kind: 'reclaim', color: '' }]);
	});
});

describe('commitEditBuffer — batched route commit, stop on failure', () => {
	const ops: EditOp[] = [
		{ x: 0, y: 0, kind: 'place', color: 'ffd23f' },
		{ x: 1, y: 0, kind: 'place', color: 'ffd23f' },
		{ x: 2, y: 0, kind: 'reclaim', color: '' }
	];

	it('happy path: posts one batch payload to /commit', async () => {
		const fetchFn = vi.fn(async (_url: RequestInfo | URL, init?: RequestInit) => {
			expect(init?.method).toBe('POST');
			return Response.json({ success: true, succeeded: 3, total: 3, failure: null });
		});
		const out = await commitEditBuffer(ops, 'd1', fetchFn);
		expect(out.ok).toBe(true);
		expect(out.succeeded).toHaveLength(3);
		expect(fetchFn).toHaveBeenCalledTimes(1);
		const calls = fetchFn.mock.calls as Array<[string, RequestInit | undefined]>;
		expect(calls[0][0]).toBe('/api/districts/d1/commit');
		expect(calls[0][1]?.method).toBe('POST');
		expect(JSON.parse(String(calls[0][1]?.body))).toEqual({ ops });
	});

	it('reports first failed op with prior successes from the batch response', async () => {
		const fetchFn = vi.fn(async () =>
			Response.json(
				{
					success: false,
					succeeded: 1,
					total: 3,
					failure: { index: 1, error: 'insufficient_ink', message: 'need 4 ink', status: 402 }
				},
				{ status: 402 }
			)
		);
		const out = await commitEditBuffer(ops, 'd1', fetchFn);
		expect(out.ok).toBe(false);
		expect(out.succeeded).toEqual([ops[0]]);
		expect(out.failure?.error).toBe('insufficient_ink');
		expect(fetchFn).toHaveBeenCalledTimes(1);
	});

	it('network errors fail the run without throwing', async () => {
		const fetchFn = vi.fn(async () => {
			throw new Error('offline');
		});
		const out = await commitEditBuffer(ops, 'd1', fetchFn);
		expect(out.ok).toBe(false);
		expect(out.failure?.error).toBe('network');
		expect(out.succeeded).toHaveLength(0);
	});

	it('invalid server responses fail the run as rpc_failed', async () => {
		const fetchFn = vi.fn(async () => new Response('<html>gateway junk</html>', { status: 502 }));
		const out = await commitEditBuffer(ops, 'd1', fetchFn);
		expect(out.ok).toBe(false);
		expect(out.failure?.error).toBe('rpc_failed');
		expect(out.succeeded).toHaveLength(0);
		expect(fetchFn).toHaveBeenCalledTimes(1);
	});

	it('refuses oversized buffers before any write (too_many_ops)', async () => {
		const many: EditOp[] = Array.from({ length: MAX_OPS_PER_COMMIT + 1 }, (_, i) => ({
			x: i,
			y: 0,
			kind: 'place' as const,
			color: 'ffd23f'
		}));
		const fetchFn = vi.fn(async () => Response.json({ success: true }));
		const out = await commitEditBuffer(many, 'd1', fetchFn);
		expect(out.ok).toBe(false);
		expect(out.succeeded).toEqual([]);
		expect(out.failure?.error).toBe('too_many_ops');
		expect(out.failure?.op).toBeNull();
		expect(fetchFn).not.toHaveBeenCalled(); // refused up front — buffer stays intact
	});

	it('commits a buffer exactly at the cap', async () => {
		const many: EditOp[] = Array.from({ length: MAX_OPS_PER_COMMIT }, (_, i) => ({
			x: i,
			y: 0,
			kind: 'place' as const,
			color: 'ffd23f'
		}));
		const fetchFn = vi.fn(async () =>
			Response.json({
				success: true,
				succeeded: MAX_OPS_PER_COMMIT,
				total: MAX_OPS_PER_COMMIT,
				failure: null
			})
		);
		const out = await commitEditBuffer(many, 'd1', fetchFn);
		expect(out.ok).toBe(true);
		expect(out.succeeded).toHaveLength(MAX_OPS_PER_COMMIT);
		expect(fetchFn).toHaveBeenCalledTimes(1);
	});

	it('reports progress as ops land', async () => {
		const seen: Array<[number, number]> = [];
		const fetchFn = vi.fn(async () =>
			Response.json({ success: true, succeeded: 3, total: 3, failure: null })
		);
		const out = await commitEditBuffer(ops, 'd1', fetchFn, (done, total) => seen.push([done, total]));
		expect(out.ok).toBe(true);
		expect(seen).toEqual([[3, 3]]);
	});
});

describe('canEditDistrict', () => {
	it('public districts and own districts only', () => {
		expect(canEditDistrict(ME, null)).toBe(true);
		expect(canEditDistrict(ME, ME)).toBe(true);
		expect(canEditDistrict(ME, OTHER)).toBe(false);
		expect(canEditDistrict(null, null)).toBe(false);
		expect(canEditDistrict(null, ME)).toBe(false);
	});
});
