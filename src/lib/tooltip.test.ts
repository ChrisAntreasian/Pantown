import { describe, expect, it } from 'vitest';
import {
	PALETTE_COLOR_NAMES,
	choosePlacement,
	formatColorTooltip,
	type ViewportSpace
} from './tooltip';
import { PALETTE } from './canvas';

const roomy: ViewportSpace = { top: 200, bottom: 200, left: 200, right: 200 };
const cramped: ViewportSpace = { top: 0, bottom: 0, left: 0, right: 0 };

describe('choosePlacement', () => {
	it('passes explicit placements through unchanged', () => {
		expect(choosePlacement('top', cramped)).toBe('top');
		expect(choosePlacement('bottom', cramped)).toBe('bottom');
		expect(choosePlacement('left', cramped)).toBe('left');
		expect(choosePlacement('right', cramped)).toBe('right');
	});

	it('auto picks the first side with enough room (top → bottom → right → left)', () => {
		expect(choosePlacement('auto', roomy)).toBe('top');
		expect(choosePlacement('auto', { ...roomy, top: 10 })).toBe('bottom');
		expect(
			choosePlacement('auto', { ...roomy, top: 10, bottom: 10 })
		).toBe('right');
		expect(
			choosePlacement('auto', { ...roomy, top: 10, bottom: 10, right: 10 })
		).toBe('left');
	});

	it('auto falls back to top when nothing fits', () => {
		expect(choosePlacement('auto', cramped)).toBe('top');
	});

	it('honours a custom minFit threshold', () => {
		expect(choosePlacement('auto', { top: 100, bottom: 150, left: 0, right: 0 }, 120)).toBe(
			'bottom'
		);
	});
});

describe('formatColorTooltip', () => {
	it('shows hex plus palette name for known colours', () => {
		expect(formatColorTooltip('ff2d2d')).toBe('#ff2d2d — red');
		expect(formatColorTooltip('f4e7ce')).toBe('#f4e7ce — cream');
	});

	it('normalises case and a leading hash', () => {
		expect(formatColorTooltip('#FFD23F')).toBe('#ffd23f — yellow');
	});

	it('shows bare hex for colours outside the palette', () => {
		expect(formatColorTooltip('0abcde')).toBe('#0abcde');
	});

	it('appends the documented §9 property slot when provided', () => {
		expect(
			formatColorTooltip('ffd23f', { properties: 'synergy: road colour' })
		).toBe('#ffd23f — yellow · synergy: road colour');
	});

	it('ignores empty or whitespace-only property text', () => {
		expect(formatColorTooltip('ff2d2d', { properties: '' })).toBe('#ff2d2d — red');
		expect(formatColorTooltip('ff2d2d', { properties: '   ' })).toBe('#ff2d2d — red');
	});

	it('name map covers exactly the playable palette', () => {
		expect(Object.keys(PALETTE_COLOR_NAMES).sort()).toEqual([...PALETTE].sort());
		for (const color of PALETTE) {
			expect(formatColorTooltip(color)).toContain(PALETTE_COLOR_NAMES[color]);
		}
	});
});