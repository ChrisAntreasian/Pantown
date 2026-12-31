import { describe, expect, it } from 'vitest';
import {
	PALETTE,
	cellsAlongLine,
	cellFromPoint,
	cellKey,
	describeError,
	moveCell,
	taxPreview
} from './canvas';

describe('canvas helpers', () => {
	it('palette contains no black or white', () => {
		for (const color of PALETTE) {
			expect(/^[0-9a-f]{6}$/i.test(color) && !['000000', 'ffffff'].includes(color.toLowerCase())).toBe(true);
		}
	});


	it('taxPreview mirrors compute_tax integer floor division', () => {
		expect(taxPreview(1, 5)).toBe(0); // seeded default: floors to zero
		expect(taxPreview(10, 50)).toBe(5);
		expect(taxPreview(10, 5)).toBe(0);
		expect(taxPreview(7, 33)).toBe(2); // floor(2.31)
		expect(taxPreview(0, 50)).toBe(0);
		expect(() => taxPreview(1.5, 5)).toThrowError(/integer/i);
		expect(() => taxPreview(-1, 5)).toThrowError(/negative/i);
	});

	it('cellFromPoint maps clicks to cells and rejects out-of-tile points', () => {
		const rect = { left: 10, top: 20, width: 64, height: 64 };
		const size = 64;
		expect(cellFromPoint(10, 20, rect, size)).toEqual({ x: 0, y: 0 });
		expect(cellFromPoint(10 + 32, 20 + 32, rect, size)).toEqual({ x: 32, y: 32 });
		expect(cellFromPoint(10 + 63, 20 + 63, rect, size)).toEqual({ x: 63, y: 63 });
		expect(cellFromPoint(10 + 64, 20, rect, size)).toBeNull();
		expect(cellFromPoint(9, 20, rect, size)).toBeNull();
		expect(cellFromPoint(10, 20 + 64, rect, size)).toBeNull();
		expect(cellFromPoint(10, 19, rect, size)).toBeNull();
	});

	it('describeError covers the RPC error codes', () => {
		expect(describeError('cell_occupied')).toMatch(/refunded/i);
		expect(describeError('insufficient_ink')).toMatch(/not enough ink/i);
		expect(describeError('reserved_color')).toMatch(/reserved/i);
		expect(describeError('pixel_not_found')).toMatch(/empty/i);
		expect(describeError('not_your_pixel')).toMatch(/another player/i);
	expect(describeError('too_many_ops')).toMatch(/smaller sections/i);
		expect(describeError(undefined)).toMatch(/rejected/i);
	});

	it('cellKey round-trips', () => {
		expect(cellKey(3, 4)).toBe('3,4');
	});

	it('cellsAlongLine walks contiguous cells between points', () => {
		expect(cellsAlongLine({ x: 2, y: 2 }, { x: 2, y: 2 })).toEqual([{ x: 2, y: 2 }]);
		expect(cellsAlongLine({ x: 0, y: 0 }, { x: 3, y: 0 })).toEqual([
			{ x: 0, y: 0 },
			{ x: 1, y: 0 },
			{ x: 2, y: 0 },
			{ x: 3, y: 0 }
		]);
		expect(cellsAlongLine({ x: 0, y: 0 }, { x: 0, y: 3 })).toEqual([
			{ x: 0, y: 0 },
			{ x: 0, y: 1 },
			{ x: 0, y: 2 },
			{ x: 0, y: 3 }
		]);
		expect(cellsAlongLine({ x: 0, y: 0 }, { x: 3, y: 3 })).toEqual([
			{ x: 0, y: 0 },
			{ x: 1, y: 1 },
			{ x: 2, y: 2 },
			{ x: 3, y: 3 }
		]);
		expect(cellsAlongLine({ x: 4, y: 1 }, { x: 1, y: 3 })).toEqual([
			{ x: 4, y: 1 },
			{ x: 3, y: 2 },
			{ x: 2, y: 2 },
			{ x: 1, y: 3 }
		]);
	});

	// Keyboard cell navigation (review observation): the pure step math behind
	// TileView's arrow keys — one cell per press, clamped to the district.
	describe('moveCell', () => {
		it('steps from the tile centre when the cursor is null', () => {
			expect(moveCell(null, 'left', 16)).toEqual({ x: 6, y: 7 });
			expect(moveCell(null, 'right', 16)).toEqual({ x: 8, y: 7 });
		});

		it('steps one cell along the row and between rows', () => {
			expect(moveCell({ x: 3, y: 5 }, 'left', 16)).toEqual({ x: 2, y: 5 });
			expect(moveCell({ x: 3, y: 5 }, 'right', 16)).toEqual({ x: 4, y: 5 });
			expect(moveCell({ x: 3, y: 5 }, 'up', 16)).toEqual({ x: 3, y: 4 });
			expect(moveCell({ x: 3, y: 5 }, 'down', 16)).toEqual({ x: 3, y: 6 });
		});

		it('clamps to the district bounds', () => {
			expect(moveCell({ x: 0, y: 0 }, 'left', 8)).toEqual({ x: 0, y: 0 });
			expect(moveCell({ x: 0, y: 0 }, 'up', 8)).toEqual({ x: 0, y: 0 });
			expect(moveCell({ x: 7, y: 7 }, 'right', 8)).toEqual({ x: 7, y: 7 });
			expect(moveCell({ x: 7, y: 7 }, 'down', 8)).toEqual({ x: 7, y: 7 });
		});

		it('stays put on degenerate grids (size 1 and size <= 0)', () => {
			expect(moveCell(null, 'right', 1)).toEqual({ x: 0, y: 0 });
			expect(moveCell({ x: 0, y: 0 }, 'down', 0)).toEqual({ x: 0, y: 0 });
		});
	});
});
