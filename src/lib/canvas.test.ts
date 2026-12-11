import { describe, expect, it } from 'vitest';
import {
	PALETTE,
	cellFromPoint,
	cellKey,
	describeError,
	isPlayerColor,
	rentEstimatePerDay,
	taxPreview
} from './canvas';

describe('canvas helpers', () => {
	it('palette contains no black or white', () => {
		for (const color of PALETTE) {
			expect(isPlayerColor(color)).toBe(true);
		}
	});

	it('isPlayerColor rejects black/white in any case and malformed hex', () => {
		expect(isPlayerColor('000000')).toBe(false);
		expect(isPlayerColor('ffffff')).toBe(false);
		expect(isPlayerColor('FFFFFF')).toBe(false);
		expect(isPlayerColor('00000')).toBe(false);
		expect(isPlayerColor('zzzzzz')).toBe(false);
		expect(isPlayerColor('#ff0000')).toBe(false);
		expect(isPlayerColor('ff0000')).toBe(true);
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
});

describe('rent estimate', () => {
	it('rentEstimatePerDay mirrors the server integer floor math', () => {
		// verification 005 check 5: value 25, yield 1%, 60-min windows -> 6
		expect(rentEstimatePerDay(25, 1, 60)).toBe(6);
		// value 40 @ 10% per 60-min window -> 4 * 24 = 96
		expect(rentEstimatePerDay(40, 10, 60)).toBe(96);
		// floors, never rounds up: 19 * 1 * 1440 / 6000 = 4.56 -> 4
		expect(rentEstimatePerDay(19, 1, 60)).toBe(4);
		// zero deployment earns nothing
		expect(rentEstimatePerDay(0, 10, 60)).toBe(0);
	});

	it('rentEstimatePerDay rejects non-integers and invalid inputs', () => {
		expect(() => rentEstimatePerDay(1.5, 1, 60)).toThrow(/integer/);
		expect(() => rentEstimatePerDay(-1, 1, 60)).toThrow(/invalid/);
		expect(() => rentEstimatePerDay(10, 1, 0)).toThrow(/invalid/);
	});
});