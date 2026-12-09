// Unit tests for the pure encounter helpers (ticket 008).
import { describe, it, expect } from 'vitest';
import {
	colorName,
	describeCheckResult,
	encounterStateLabel,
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