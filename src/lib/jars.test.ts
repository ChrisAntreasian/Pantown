// Ticket 020: jar fill-fraction math (design §5 — fill = deployed/total,
// total = 0 is an empty jar, never a divide-by-zero).

import { describe, expect, it } from 'vitest';
import { isColorKey, jarFillFraction } from './jars';

describe('jarFillFraction', () => {
	it('deployed / total', () => {
		expect(jarFillFraction({ total: 10, deployed: 4 })).toBeCloseTo(0.4);
	});

	it('total = 0 -> empty jar, no divide-by-zero', () => {
		expect(jarFillFraction({ total: 0, deployed: 0 })).toBe(0);
		expect(jarFillFraction({ total: 0, deployed: 5 })).toBe(0);
	});

	it('missing jar reads as empty', () => {
		expect(jarFillFraction(undefined)).toBe(0);
	});

	it('over-deployed clamps to full', () => {
		expect(jarFillFraction({ total: 3, deployed: 9 })).toBe(1);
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
