// Unit tests for the pure encounter helpers (ticket 008).
import { describe, it, expect } from 'vitest';
import {
	bossResultLine,
	bossStatusLine,
	colorName,
	describeCheckResult,
	encounterStateLabel,
	godInkName,
	countdownLabel,
	requirementLine,
	requirementLines,
	splitReward,
	type CheckEncounterResult,
	type CommissionInfo
} from './encounters';

describe('colorName', () => {
	it('names palette colors', () => {
		expect(colorName('7ac74f')).toBe('green');
		expect(colorName('FFD23F')).toBe('yellow'); // case-insensitive
	});
	it('falls back to the hex itself', () => {
		expect(colorName('123456')).toBe('123456');
	});
});

describe('requirementLine', () => {
	it('renders one readable line per zone', () => {
		expect(
			requirementLine({
				zone: 'nw',
				colors: [{ color: '7ac74f', have: 3, need: 10, satisfied: false }]
			})
		).toBe('north-west quarter: 10 green (have 3)');
	});
	it('renders anywhere zones plainly', () => {
		expect(
			requirementLine({
				zone: 'anywhere',
				colors: [{ color: 'ffd23f', have: 6, need: 6, satisfied: true }]
			})
		).toBe('anywhere in the district: 6 yellow (have 6)');
	});
});

describe('requirementLines', () => {
	const commission: CommissionInfo = {
		valid: true,
		matched: false,
		zones: [
			{ zone: 'nw', colors: [{ color: '7ac74f', have: 0, need: 10, satisfied: false }] },
			{ zone: 'se', colors: [{ color: '2d7dd2', have: 4, need: 10, satisfied: false }] }
		]
	};
	it('maps every zone to a line', () => {
		expect(requirementLines(commission)).toHaveLength(2);
	});
	it('is empty for missing/invalid specs', () => {
		expect(requirementLines(null)).toEqual([]);
		expect(requirementLines({ valid: false, error: 'invalid_params' })).toEqual([]);
	});
});

describe('splitReward', () => {
	it('integer floor split like the server', () => {
		expect(splitReward(300, 2)).toEqual({ share: 150, remainder: 0 });
		expect(splitReward(10, 3)).toEqual({ share: 3, remainder: 1 });
		expect(splitReward(0, 5)).toEqual({ share: 0, remainder: 0 });
	});
	it('rejects non-integers and nonsense inputs', () => {
		expect(() => splitReward(1.5, 2)).toThrowError(/integer math only/);
		expect(() => splitReward(-1, 2)).toThrowError(/invalid inputs/);
		expect(() => splitReward(10, 0)).toThrowError(/invalid inputs/);
	});
});

describe('encounterStateLabel', () => {
	it('labels the lifecycle states', () => {
		expect(encounterStateLabel('scheduled')).toBe('upcoming');
		expect(encounterStateLabel('active')).toBe('live');
		expect(encounterStateLabel('completed')).toBe('completed');
		expect(encounterStateLabel('expired')).toBe('expired');
	});
});

describe('describeCheckResult', () => {
	it('null for failures / in-progress', () => {
		expect(describeCheckResult(null)).toBeNull();
		expect(describeCheckResult({ success: false, error: 'x' })).toBeNull();
		expect(
			describeCheckResult({ success: true, matched: false, progress: { valid: true } })
		).toBe('Not yet — keep painting the pattern.');
	});
	it('summarizes a paid commission', () => {
		const result: CheckEncounterResult = {
			success: true,
			matched: true,
			outcome: 'commission_paid',
			contributors: 2,
			paid: [
				{ profile_id: 'a', display_name: 'Ada', ink: 150, tokens: 75 },
				{ profile_id: 'b', display_name: 'Bo', ink: 150, tokens: 75 }
			]
		};
		expect(describeCheckResult(result)).toBe(
			'Commission complete — 2 contributors split 300 ink + 150 tokens.'
		);
	});
	it('names a single contributor', () => {
		expect(
			describeCheckResult({
				success: true,
				matched: true,
				outcome: 'commission_paid',
				paid: [{ profile_id: 'a', display_name: 'Ada', ink: 300, tokens: 0 }]
			})
		).toBe('Commission complete — Ada split 300 ink + 0 tokens.');
	});
	it('reports awaiting-owner and already-resolved', () => {
		expect(
			describeCheckResult({ success: true, matched: true, outcome: 'awaiting_owner' })
		).toContain('district owner');
		expect(
			describeCheckResult({ success: true, already_resolved: true })
		).toContain('once');
	});
});

// ---------------------------------------------------------------------------
// Boss event helpers (ticket 009)
// ---------------------------------------------------------------------------

describe('godInkName', () => {
	it('names the reserved god inks', () => {
		expect(godInkName('000000')).toBe('black');
		expect(godInkName('FFFFFF')).toBe('white');
	});
	it('falls back gracefully', () => {
		expect(godInkName(undefined)).toBe('god-mode');
		expect(godInkName('123456')).toBe('123456');
	});
});

describe('countdownLabel', () => {
	const now = new Date('2026-12-09T12:00:00Z');
	it('formats distances mobile-sized', () => {
		expect(countdownLabel('2026-12-09T12:00:20Z', now)).toBe('in 20s');
		expect(countdownLabel('2026-12-09T12:45:00Z', now)).toBe('in 45m');
		expect(countdownLabel('2026-12-09T15:30:00Z', now)).toBe('in 3h 30m');
		expect(countdownLabel('2026-12-12T12:00:00Z', now)).toBe('in 3d');
		expect(countdownLabel('2026-12-13T14:00:00Z', now)).toBe('in 4d 2h');
	});
	it('clamps past timestamps to "now"', () => {
		expect(countdownLabel('2026-12-09T11:00:00Z', now)).toBe('now');
		expect(countdownLabel('not a date', now)).toBe('now');
	});
});

describe('bossStatusLine', () => {
	it('counts down while scheduled', () => {
		const now = new Date('2026-12-09T12:00:00Z');
		const line = bossStatusLine(
			{
				state: 'scheduled',
				starts_at: '2026-12-16T12:00:00Z',
				boss: { valid: true, ink: '000000', mode: 'clear' },
				result: null
			},
			now
		);
		expect(line).toBe('The black storm arrives in 7d.');
	});
	it('says so while active, per mode', () => {
		const base = { state: 'active' as const, starts_at: '', result: null };
		expect(
			bossStatusLine({ ...base, boss: { valid: true, ink: 'ffffff', mode: 'clear' } })
		).toContain('happening now');
		expect(
			bossStatusLine({ ...base, boss: { valid: true, ink: '000000', mode: 'overwrite' } })
		).toContain('black ink');
	});
	it('summarizes the aftermath once resolved', () => {
		const line = bossStatusLine({
			state: 'completed',
			starts_at: '',
			boss: { valid: true, ink: '000000', mode: 'clear' },
			result: {
				outcome: 'boss_transform_applied',
				ink: '000000',
				mode: 'clear',
				total_affected: 12,
				ink_lost: 34
			}
		});
		expect(line).toBe('The storm passed — 12 cell(s) washed back to bare canvas, 34 ink lost.');
	});
	it('is null for invalid/missing boss specs', () => {
		expect(
			bossStatusLine({ state: 'active', starts_at: '', boss: null, result: null })
		).toBeNull();
		expect(
			bossStatusLine({ state: 'active', starts_at: '', boss: { valid: false }, result: null })
		).toBeNull();
	});
});

describe('bossResultLine', () => {
	it('summarizes overwritten transforms', () => {
		expect(
			bossResultLine({
				outcome: 'boss_transform_applied',
				ink: 'ffffff',
				mode: 'overwrite',
				total_affected: 3,
				ink_lost: 8
			})
		).toBe('The storm passed — 3 cell(s) repainted in white ink, 8 ink lost.');
	});
	it('is null for other outcomes / missing results', () => {
		expect(bossResultLine(null)).toBeNull();
		expect(bossResultLine({ outcome: 'expired' })).toBeNull();
	});
});
