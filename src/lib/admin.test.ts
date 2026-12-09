// Unit tests for the pure admin-dashboard helpers (ticket 010).
import { describe, it, expect } from 'vitest';
import {
	auditActionLabel,
	bossPreviewLines,
	bossSpecFromForm,
	commissionSpecFromForm,
	feeKindLabel,
	formatParameterValue,
	ledgerAmountLabel,
	parseIntegerParam,
	parameterEditable,
	type BankParameter,
	type BossForm,
	type CommissionForm,
	type LedgerRow
} from './admin';

const intParam: BankParameter = {
	key: 'place_tax_percent',
	description: 'tax on placement',
	value_type: 'integer',
	value_integer: 10,
	value_numeric: null,
	updated_at: '2026-12-09T00:00:00Z'
};
const numParam: BankParameter = {
	key: 'rent_yield',
	description: 'daily yield fraction',
	value_type: 'numeric',
	value_integer: null,
	value_numeric: '0.002500',
	updated_at: '2026-12-09T00:00:00Z'
};

describe('parameters (generic registry rendering)', () => {
	it('formats integer and numeric values without float math', () => {
		expect(formatParameterValue(intParam)).toBe('10');
		expect(formatParameterValue(numParam)).toBe('0.002500');
	});
	it('only integer params are editable (admin_set_parameter is integer-only)', () => {
		expect(parameterEditable(intParam)).toBe(true);
		expect(parameterEditable(numParam)).toBe(false);
	});
	it('parses safe integers and rejects everything else', () => {
		expect(parseIntegerParam('42')).toBe(42);
		expect(parseIntegerParam(' -7 ')).toBe(-7);
		expect(parseIntegerParam('1.5')).toBeNull();
		expect(parseIntegerParam('abc')).toBeNull();
		expect(parseIntegerParam('')).toBeNull();
		expect(parseIntegerParam('99999999999999999999')).toBeNull();
	});
});

describe('commissionSpecFromForm', () => {
	const base: CommissionForm = {
		zones: [{ zone: 'nw', color: '7ac74f', minCells: 10 }],
		rewardInk: 300,
		rewardTokens: 0,
		payout: 'contributors',
		announcement: 'test commission'
	};

	it('serializes a valid form to pattern-spec v1 params', () => {
		const out = commissionSpecFromForm(base);
		expect(out.ok).toBe(true);
		if (!out.ok) return;
		expect(out.params).toEqual({
			kind: 'composition',
			zones: [{ zone: 'nw', min_cells: { '7ac74f': 10 } }],
			reward: { ink: 300, tokens: 0 },
			payout: 'contributors'
		});
	});

	it('lower-cases hex colors', () => {
		const out = commissionSpecFromForm({
			...base,
			zones: [{ zone: 'anywhere', color: 'FFD23F', minCells: 6 }]
		});
		expect(out.ok).toBe(true);
		if (!out.ok) return;
		expect(out.params.zones).toEqual([{ zone: 'anywhere', min_cells: { 'ffd23f': 6 } }]);
	});

	it('rejects empty zones, bad hex, non-positive cells, zero reward', () => {
		const out = commissionSpecFromForm({
			zones: [
				{ zone: 'nw', color: 'zzz', minCells: 0 },
				// invalid on purpose — cast past the form's literal types
				{ zone: 'mid' as CommissionForm['zones'][number]['zone'], color: '7ac74f', minCells: -3 }
			],
			rewardInk: 0,
			rewardTokens: 0,
			payout: 'everyone' as CommissionForm['payout'],
			announcement: ''
		});
		expect(out.ok).toBe(false);
		if (out.ok) return;
		expect(out.errors.length).toBeGreaterThanOrEqual(5);
	});
});

describe('bossSpecFromForm / bossPreviewLines', () => {
	const boss: BossForm = {
		announcement: 'The Grey Tide returns',
		ink: '000000',
		mode: 'clear',
		stakes: ' every painted cell is washed back to bare canvas. '
	};

	it('builds the transform spec, trimming stakes', () => {
		expect(bossSpecFromForm(boss)).toEqual({
			kind: 'transform',
			ink: '000000',
			mode: 'clear',
			stakes: 'every painted cell is washed back to bare canvas.'
		});
	});

	it('previews announcement, stakes and window like the player banner', () => {
		expect(bossPreviewLines(boss, 'Jul 1 – Jul 8')).toEqual([
			'The Grey Tide returns',
			'Stakes: every painted cell is washed back to bare canvas.',
			'Jul 1 – Jul 8'
		]);
	});

	it('flags a missing announcement and skips empty stakes', () => {
		expect(bossPreviewLines({ ...boss, announcement: '  ', stakes: '' }, '')).toEqual([
			'(no announcement yet)'
		]);
	});
});

describe('display helpers', () => {
	it('labels fee kinds readably', () => {
		expect(feeKindLabel('place_tax')).toBe('place tax');
		expect(feeKindLabel('boss_transform')).toBe('boss transform');
	});
	it('renders ledger amounts with direction signs', () => {
		const row = {
			id: 1,
			profile_id: null,
			currency: 'ink',
			amount: 12,
			direction: 'debit',
			fee_kind: 'buy',
			ref_district_id: null,
			ref_x: null,
			ref_y: null,
			ref_encounter_id: null,
			note: null,
			created_at: ''
		} satisfies LedgerRow;
		expect(ledgerAmountLabel(row)).toBe('−12 ink');
		expect(ledgerAmountLabel({ ...row, direction: 'credit' })).toBe('+12 ink');
	});
	it('labels audit actions readably', () => {
		expect(auditActionLabel('schedule_boss_event')).toBe('schedule boss event');
	});
});