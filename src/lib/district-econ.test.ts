import { describe, expect, it } from 'vitest';
import {
	discountedPixelCost,
	districtEconFormToRpc,
	parseIssueColor,
	resolveDistrictRates,
	validateDistrictEconForm,
	volumeDiscountPercent,
	type DistrictEconForm,
	type GlobalEconDefaults
} from './district-econ';
import { taxPreview } from './canvas';

// Global fallbacks as seeded (20261209120100 + 20261209120300).
const GLOBALS: GlobalEconDefaults = {
	pixel_ink_cost: 1,
	place_tax_percent: 5,
	reclaim_tax_percent: 5,
	rent_yield_percent: 1
};

describe('district rate resolution', () => {
	it('falls back to globals when the district sets nothing', () => {
		const r = resolveDistrictRates(null, GLOBALS);
		expect(r).toEqual({
			pixel_cost: 1,
			reclaim_cost: 0,
			place_tax_pct: 5,
			reclaim_tax_pct: 5,
			rent_yield_pct: 1,
			volume_discount: null
		});
	});

	it('district values override globals field by field', () => {
		const r = resolveDistrictRates(
			{
				pixel_cost: 2,
				reclaim_cost: null,
				place_tax_pct: 10,
				reclaim_tax_pct: null,
				rent_yield_pct: 3,
				volume_discount: null
			},
			GLOBALS
		);
		expect(r.pixel_cost).toBe(2);
		expect(r.reclaim_cost).toBe(0); // fee off by default
		expect(r.place_tax_pct).toBe(10);
		expect(r.reclaim_tax_pct).toBe(5); // still global
		expect(r.rent_yield_pct).toBe(3);
	});

	it('a district may set every field (no fallbacks left)', () => {
		const r = resolveDistrictRates(
			{
				pixel_cost: 8,
				reclaim_cost: 1,
				place_tax_pct: 0,
				reclaim_tax_pct: 0,
				rent_yield_pct: 5,
				volume_discount: { tiers: [{ at_least: 10, discount_pct: 25 }] }
			},
			GLOBALS
		);
		expect(r).toEqual({
			pixel_cost: 8,
			reclaim_cost: 1,
			place_tax_pct: 0,
			reclaim_tax_pct: 0,
			rent_yield_pct: 5,
			volume_discount: { tiers: [{ at_least: 10, discount_pct: 25 }] }
		});
	});
});

describe('volume discount math (integer only)', () => {
	const tiers = {
		tiers: [
			{ at_least: 10, discount_pct: 10 },
			{ at_least: 50, discount_pct: 25 }
		]
	};

	it('no tier eligible below the first threshold', () => {
		expect(volumeDiscountPercent(tiers, 9)).toBeNull();
		expect(discountedPixelCost(4, 9, tiers)).toBe(4);
	});

	it('best eligible tier wins; discount is floor-integer', () => {
		expect(volumeDiscountPercent(tiers, 10)).toBe(10);
		expect(volumeDiscountPercent(tiers, 49)).toBe(10);
		expect(volumeDiscountPercent(tiers, 50)).toBe(25);
		// 4 - floor(4*10/100) = 4 - 0 = 4; 4 - floor(4*25/100) = 4 - 1 = 3
		expect(discountedPixelCost(4, 10, tiers)).toBe(4);
		expect(discountedPixelCost(4, 50, tiers)).toBe(3);
		expect(discountedPixelCost(8, 50, tiers)).toBe(6); // 8 - 2
	});

	it('a discounted pixel never drops below 1 ink', () => {
		// 1 ink at 100% off still costs 1 (pixels.ink_cost > 0 invariant).
		expect(discountedPixelCost(1, 5, { tiers: [{ at_least: 1, discount_pct: 100 }] })).toBe(1);
		// 2 ink at 75% off: 2 - floor(1.5) = 2 - 1 = 1 (not 0).
		expect(discountedPixelCost(2, 5, { tiers: [{ at_least: 1, discount_pct: 75 }] })).toBe(1);
	});

	it('rule off or malformed tiers -> no discount', () => {
		expect(discountedPixelCost(4, 999, null)).toBe(4);
		expect(discountedPixelCost(4, 999, { tiers: [] })).toBe(4);
		expect(volumeDiscountPercent({ tiers: [{ at_least: 0, discount_pct: 50 }] }, 5)).toBeNull();
		expect(() => discountedPixelCost(1.5, 0, tiers)).toThrowError(/integer/i);
		expect(() => discountedPixelCost(-1, 0, tiers)).toThrowError(/non-negative/i);
	});
});

describe('bank panel district econ form', () => {
	const base: DistrictEconForm = {
		pixel_cost: '2',
		reclaim_cost: '',
		place_tax_pct: '5',
		reclaim_tax_pct: '5',
		rent_yield_pct: '1',
		volume_discount_on: false,
		tiers: []
	};

	it('accepts a clean form; empty fields clear to fallback (null)', () => {
		expect(validateDistrictEconForm(base)).toEqual([]);
		const rpc = districtEconFormToRpc(base);
		expect(rpc.pixel_cost).toBe(2);
		expect(rpc.reclaim_cost).toBeNull();
		expect(rpc.volume_discount).toBeNull();
	});

	it('rejects non-integers, out-of-range percents, and bad tiers', () => {
		const errors = validateDistrictEconForm({
			...base,
			pixel_cost: '1.5',
			place_tax_pct: '150',
			volume_discount_on: true,
			tiers: [{ at_least: '0', discount_pct: '5' }, { at_least: 'x', discount_pct: '200' }]
		});
		expect(errors.some((e) => /pixel cost/.test(e))).toBe(true);
		expect(errors.some((e) => /place tax/.test(e))).toBe(true);
		expect(errors.filter((e) => /tier/.test(e))).toHaveLength(3); // tier1: at_least, tier2: at_least + pct
	});

	it('requires at least one tier when the discount is on', () => {
		const errors = validateDistrictEconForm({ ...base, volume_discount_on: true });
		expect(errors).toContain('volume discount: add at least one tier');
	});

	it('serializes tiers when on', () => {
		const rpc = districtEconFormToRpc({
			...base,
			volume_discount_on: true,
			tiers: [{ at_least: '10', discount_pct: '10' }]
		});
		expect(rpc.volume_discount).toEqual({ tiers: [{ at_least: 10, discount_pct: 10 }] });
	});
});

describe('issue-colour picker normalization', () => {
	it('accepts bare and #-prefixed hex, lowercases; rejects the rest', () => {
		expect(parseIssueColor('#ff2d2d')).toBe('ff2d2d');
		expect(parseIssueColor('FF2D2D')).toBe('ff2d2d');
		expect(parseIssueColor('000000')).toBe('000000'); // banker may issue black
		expect(parseIssueColor('fffff')).toBeNull();
		expect(parseIssueColor('gggggg')).toBeNull();
		expect(parseIssueColor('')).toBeNull();
	});
});

// ---------------------------------------------------------------------------
// Balance guard (acceptance criterion): per district, the combined place +
// reclaim tax must stay below the rent the deployed ink pays over a reasonable
// horizon. Simulated with integer floor math at the same granularity the
// server uses (per-pixel tax at place/reclaim, per-district rent per window).
// ---------------------------------------------------------------------------

interface SimConfig {
	label: string;
	pixel_cost: number;
	place_tax_pct: number;
	reclaim_tax_pct: number;
	rent_yield_pct: number;
}

/** Simulated districts + a home base using the global fallbacks (ticket 021 seeds). */
const SEEDED: SimConfig[] = [
	{ label: 'home base (global fallback)', pixel_cost: 1, place_tax_pct: 5, reclaim_tax_pct: 5, rent_yield_pct: 1 },
	{ label: 'MVP Plaza (seeded mid)', pixel_cost: 2, place_tax_pct: 5, reclaim_tax_pct: 5, rent_yield_pct: 1 },
	// A stress config: heavy taxes on a mid-cost pixel — the guard's edge.
	{ label: 'stress (high tax, mid cost)', pixel_cost: 4, place_tax_pct: 10, reclaim_tax_pct: 10, rent_yield_pct: 1 }
];

/**
 * Deploy `pixels` cells, hold for `windows` rent windows, then reclaim all.
 * Returns total place+reclaim tax vs total rent — all integer floor math.
 */
function simulate(cfg: SimConfig, pixels: number, windows: number) {
	const deployedValue = pixels * cfg.pixel_cost;
	const placeTax = pixels * taxPreview(cfg.pixel_cost, cfg.place_tax_pct);
	const reclaimTax = pixels * taxPreview(cfg.pixel_cost, cfg.reclaim_tax_pct);
	const rent = windows * Math.floor((deployedValue * cfg.rent_yield_pct) / 100);
	return { taxes: placeTax + reclaimTax, rent, deployedValue };
}

describe('balance guard — place+reclaim tax stays below rent over a horizon', () => {
	const PIXELS = 500; // a serious deployment, still integer-safe
	const WINDOWS = 24 * 30; // ~30 days of hourly windows — "reasonable horizon"

	it.each(SEEDED)('$label: taxes < rent over the horizon', (cfg) => {
		const { taxes, rent } = simulate(cfg, PIXELS, WINDOWS);
		expect(rent).toBeGreaterThan(taxes);
	});

	it('the guard is not vacuous: a pathological district fails it', () => {
		// 50%+50% tax on 10-ink pixels, tiny deployment vs 1% yield: rent per
		// window floors to 0 while taxes bite every place/reclaim — the combined
		// tax exceeds rent at any horizon. (The banker would catch this from the
		// panel; the sim proves the assertion can actually fail.)
		const pathological: SimConfig = {
			label: 'bad',
			pixel_cost: 10,
			place_tax_pct: 50,
			reclaim_tax_pct: 50,
			rent_yield_pct: 1
		};
		const { taxes, rent } = simulate(pathological, 9, WINDOWS);
		expect(rent).toBe(0);
		expect(taxes).toBeGreaterThan(0);
		expect(rent).toBeLessThanOrEqual(taxes);
	});
});