// Jar fill-fraction math: fill = remaining / (remaining + deployed),
// with safe handling for missing/zero/invalid values.

import { describe, expect, it } from 'vitest';
import { isColorKey, jarFillFraction } from './jars';

describe('jarFillFraction', () => {
	it('remaining / (remaining + deployed)', () => {
		expect(jarFillFraction({ total: 10, deployed: 4 })).toBeCloseTo(10 / 14);
	});

	it('total = 0 -> empty jar, no divide-by-zero', () => {
		expect(jarFillFraction({ total: 0, deployed: 0 })).toBe(0);
		expect(jarFillFraction({ total: 0, deployed: 5 })).toBe(0);
	});

	it('missing jar reads as empty', () => {
		expect(jarFillFraction(undefined)).toBe(0);
	});

	it('stays within [0,1] even with odd inputs', () => {
		expect(jarFillFraction({ total: 3, deployed: 9 })).toBeCloseTo(0.25);
	});

	it('negative total is treated as empty', () => {
		expect(jarFillFraction({ total: -1, deployed: 2 })).toBe(0);
	});
});

describe('isColorKey', () => {
	it('accepts 6-digit hex, any case', () => {
		expect(isColorKey('ff0000')).toBe(true);
		expect(isColorKey('FF0000')).toBe(true);
		expect(isColorKey('0a1b2c')).toBe(true);
	});

	it('rejects anything else (style-interpolation guard)', () => {
		expect(isColorKey('f00')).toBe(false);
		expect(isColorKey('ff00000')).toBe(false);
		expect(isColorKey('')).toBe(false);
		expect(isColorKey('ff00; }body{color:red')).toBe(false);
		expect(isColorKey('gg0000')).toBe(false);
	});
});
