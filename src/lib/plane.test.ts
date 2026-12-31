import { describe, expect, it } from 'vitest';
import {
	PLANE_HEX_RADIUS,
	cellFromWorldPoint,
	pixelPerimeterEdges,
	resolvePlanePositions,
	visibleDistrictIds,
	type PlaneDistrictMeta,
	type WorldRect
} from './plane';
import { axialToPixel } from './hex';

function meta(overrides: Partial<PlaneDistrictMeta> & { id: string }): PlaneDistrictMeta {
	return {
		name: overrides.id,
		size: 64,
		zone_type: 'public',
		base_color: '808080',
		pixel_version: 1,
		plane_q: null,
		plane_r: null,
		owner_profile_id: null,
		owner_name: null,
		pixel_count: 0,
		lifetime_rent_tokens: 0,
		...overrides
	};
}

describe('resolvePlanePositions', () => {
	it('keeps persisted coords and converts them to world positions', () => {
		const placed = resolvePlanePositions([meta({ id: 'a', plane_q: 2, plane_r: -1 })]);
		const expected = axialToPixel(2, -1, PLANE_HEX_RADIUS);
		expect(placed[0].cell).toEqual({ q: 2, r: -1 });
		expect(placed[0].x).toBeCloseTo(expected.x, 9);
		expect(placed[0].y).toBeCloseTo(expected.y, 9);
	});

	it('fills unplaced districts on the spiral, avoiding persisted cells', () => {
		const placed = resolvePlanePositions([
			meta({ id: 'home', plane_q: 0, plane_r: 0 }),
			meta({ id: 'b' }),
			meta({ id: 'c' }),
			meta({ id: 'd' })
		]);
		expect(placed[0].cell).toEqual({ q: 0, r: 0 });
		const cells = placed.slice(1).map((p) => `${p.cell.q},${p.cell.r}`);
		expect(new Set(cells).size).toBe(3);
		// Origin is taken by the persisted district, so the spiral starts at ring 1.
		for (const p of placed.slice(1)) {
			expect(`${p.cell.q},${p.cell.r}`).not.toBe('0,0');
		}
	});

	it('is deterministic for the same input order', () => {
		const metas = [meta({ id: 'x' }), meta({ id: 'y' }), meta({ id: 'z', plane_q: 1, plane_r: 1 })];
		const a = resolvePlanePositions(metas).map((p) => p.cell);
		const b = resolvePlanePositions(metas).map((p) => p.cell);
		expect(a).toEqual(b);
	});

	it('handles an empty list', () => {
		expect(resolvePlanePositions([])).toEqual([]);
	});
});

describe('visibleDistrictIds', () => {
	const placed = resolvePlanePositions([
		meta({ id: 'origin', plane_q: 0, plane_r: 0 }),
		meta({ id: 'east', plane_q: 1, plane_r: 0 }),
		meta({ id: 'far', plane_q: 6, plane_r: -3 })
	]);
	const east = axialToPixel(1, 0, PLANE_HEX_RADIUS);
	const view: WorldRect = { x: east.x - 10, y: east.y - 10, width: 20, height: 20 };

	it('includes districts whose centre is in the viewport', () => {
		const visible = visibleDistrictIds(placed, view, 0, 0);
		expect(visible.has('east')).toBe(true);
		expect(visible.has('origin')).toBe(false);
		expect(visible.has('far')).toBe(false);
	});

	it('margin pulls in districts just off-screen', () => {
		const gap = east.x - axialToPixel(0, 0, PLANE_HEX_RADIUS).x; // one hex spacing
		const tight: WorldRect = { x: east.x - 2, y: east.y - 2, width: 4, height: 4 };
		const withMargin = visibleDistrictIds(placed, tight, gap, 0);
		expect(withMargin.has('origin')).toBe(true);
	});

	it('+1 hex lookahead adds neighbours of in-view districts', () => {
		const withLookahead = visibleDistrictIds(placed, view, 0, 1);
		expect(withLookahead.has('origin')).toBe(true); // neighbour of east
		expect(withLookahead.has('far')).toBe(false);
	});
});

describe('pixelPerimeterEdges', () => {
	it('a single cell has four perimeter edges', () => {
		const edges = pixelPerimeterEdges(new Set(['0,0']));
		expect(edges).toHaveLength(4);
		expect(edges).toContainEqual([0, 0, 1, 0]);
		expect(edges).toContainEqual([1, 0, 1, 1]);
		expect(edges).toContainEqual([0, 1, 1, 1]);
		expect(edges).toContainEqual([0, 0, 0, 1]);
	});

	it('two adjacent cells cancel their shared edge (6 edges total)', () => {
		const edges = pixelPerimeterEdges(new Set(['0,0', '1,0']));
		expect(edges).toHaveLength(6);
		// The shared vertical edge x=1 between the two cells must not appear.
		expect(edges.some(([x1, y1, x2, y2]) => x1 === 1 && x2 === 1 && y1 === 0 && y2 === 1)).toBe(
			false
		);
	});

	it('a ring shape outlines both silhouette sides', () => {
		// 2x2 block: 8 perimeter edges (4 outer per corner cell, shared ones cancel).
		const edges = pixelPerimeterEdges(new Set(['0,0', '1,0', '0,1', '1,1']));
		expect(edges).toHaveLength(8);
	});

	it('empty input yields no edges', () => {
		expect(pixelPerimeterEdges(new Set())).toEqual([]);
	});
});

describe('cellFromWorldPoint', () => {
	const tile = { x: 100, y: 50, side: 64, cells: 64 };

	it('maps inside points to the right cell', () => {
		expect(cellFromWorldPoint(100, 50, tile)).toEqual({ x: 0, y: 0 });
		expect(cellFromWorldPoint(101, 52, tile)).toEqual({ x: 1, y: 2 });
		expect(cellFromWorldPoint(163.9, 113.9, tile)).toEqual({ x: 63, y: 63 });
	});

	it('rejects points outside the square tile', () => {
		expect(cellFromWorldPoint(99, 50, tile)).toBeNull();
		expect(cellFromWorldPoint(50, 50, tile)).toBeNull();
		expect(cellFromWorldPoint(100, 114, tile)).toBeNull();
	});

	it('rejects degenerate tiles', () => {
		expect(cellFromWorldPoint(0, 0, { ...tile, side: 0 })).toBeNull();
		expect(cellFromWorldPoint(0, 0, { ...tile, cells: 0 })).toBeNull();
	});
});