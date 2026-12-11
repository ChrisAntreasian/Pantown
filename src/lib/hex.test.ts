import { describe, expect, it } from 'vitest';
import {
	HEX_NEIGHBOR_DIRECTIONS,
	axialKey,
	axialToPixel,
	hexCorners,
	hexDistance,
	hexNeighbors,
	pixelToAxial,
	spiralPositions,
	type Axial
} from './hex';

describe('axialToPixel / pixelToAxial', () => {
	it('round-trips integer axial cells', () => {
		const size = 28;
		for (const q of [-3, -1, 0, 2, 5]) {
			for (const r of [-4, 0, 1, 3]) {
				const px = axialToPixel(q, r, size);
				const back = pixelToAxial(px.x, px.y, size);
				expect(back).toEqual({ q, r });
			}
		}
	});

	it('round-trips fractional points that snap to their cell', () => {
		const size = 10;
		const centre = axialToPixel(3, -2, size);
		const jittered = pixelToAxial(centre.x + 1.5, centre.y - 1.5, size);
		expect(jittered).toEqual({ q: 3, r: -2 });
	});

	it('origin maps to origin and neighbours sit one hex away', () => {
		const size = 20;
		expect(axialToPixel(0, 0, size)).toEqual({ x: 0, y: 0 });
		const right = axialToPixel(1, 0, size);
		expect(right.x).toBeCloseTo(size * Math.sqrt(3), 9);
		expect(right.y).toBeCloseTo(0, 9);
	});
});

describe('hexDistance', () => {
	it('is zero for the same cell', () => {
		expect(hexDistance({ q: 2, r: -1 }, { q: 2, r: -1 })).toBe(0);
	});

	it('counts single steps as 1 in all six directions', () => {
		for (const dir of HEX_NEIGHBOR_DIRECTIONS) {
			expect(hexDistance({ q: 0, r: 0 }, dir)).toBe(1);
		}
	});

	it('matches a known multi-step path', () => {
		// (0,0) -> (3,-2): three steps east-ish along a shortest path.
		expect(hexDistance({ q: 0, r: 0 }, { q: 3, r: -2 })).toBe(3);
		expect(hexDistance({ q: -2, r: 4 }, { q: 1, r: 1 })).toBe(3);
	});
});

describe('hexNeighbors', () => {
	it('returns six distinct cells, all distance 1', () => {
		const cell: Axial = { q: 2, r: 3 };
		const neighbours = hexNeighbors(cell);
		expect(neighbours).toHaveLength(6);
		const keys = new Set(neighbours.map(axialKey));
		expect(keys.size).toBe(6);
		for (const n of neighbours) {
			expect(hexDistance(cell, n)).toBe(1);
		}
		expect(neighbours).not.toContainEqual(cell);
	});
});

describe('hexCorners', () => {
	it('returns six points on the circumradius, vertex up and down', () => {
		const size = 15;
		const pts = hexCorners(100, 50, size);
		expect(pts).toHaveLength(6);
		for (const [x, y] of pts) {
			const d = Math.hypot(x - 100, y - 50);
			expect(d).toBeCloseTo(size, 9);
		}
		// Pointy-top: a vertex straight up and straight down (x === cx).
		expect(pts.some(([x, y]) => Math.abs(x - 100) < 1e-9 && y < 50)).toBe(true);
		expect(pts.some(([x, y]) => Math.abs(x - 100) < 1e-9 && y > 50)).toBe(true);
	});
});

describe('axialKey', () => {
	it('is stable and distinguishes cells', () => {
		expect(axialKey({ q: 1, r: -2 })).toBe('1,-2');
		expect(axialKey({ q: 1, r: -2 })).not.toBe(axialKey({ q: 1, r: 2 }));
	});
});

describe('spiralPositions', () => {
	it('starts at the origin and handles tiny counts', () => {
		expect(spiralPositions(0)).toEqual([]);
		expect(spiralPositions(1)).toEqual([{ q: 0, r: 0 }]);
		expect(spiralPositions(2)[0]).toEqual({ q: 0, r: 0 });
	});

	it('produces distinct positions for any count', () => {
		const positions = spiralPositions(40);
		expect(positions).toHaveLength(40);
		const keys = new Set(positions.map(axialKey));
		expect(keys.size).toBe(40);
	});

	it('fills contiguous rings (distance grows by at most 1 per ring)', () => {
		const positions = spiralPositions(37); // 1 + 6 + 12 + 18 = ring 3 complete
		const origin: Axial = { q: 0, r: 0 };
		positions.slice(1, 7).forEach((p) => expect(hexDistance(origin, p)).toBe(1));
		positions.slice(7, 19).forEach((p) => expect(hexDistance(origin, p)).toBe(2));
		positions.slice(19, 37).forEach((p) => expect(hexDistance(origin, p)).toBe(3));
	});

	it('is deterministic', () => {
		expect(spiralPositions(10)).toEqual(spiralPositions(10));
	});
});