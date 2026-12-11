// Admin dashboard helpers — pure functions + API shapes only; the audited
// RPCs are the authority. Parameter keys are never hard-coded: the bank_parameters
// registry drives rendering, and only the value TYPE drives behavior.

// ---------------------------------------------------------------------------
// API shapes (server routes + UI)
// ---------------------------------------------------------------------------

/** One bank_parameters row as returned by the Data API. */
export interface BankParameter {
	key: string;
	description: string;
	value_type: 'integer' | 'numeric';
	value_integer: number | null;
	value_numeric: string | null; // exact decimal as string — never a float
	updated_at: string;
}

/** One ledger row (append-only source of truth — read-only here). */
export interface LedgerRow {
	id: number;
	profile_id: string | null; // null = bank-side row
	currency: 'ink' | 'token';
	amount: number;
	direction: 'debit' | 'credit';
	fee_kind: string;
	ref_district_id: string | null;
	ref_x: number | null;
	ref_y: number | null;
	ref_encounter_id: string | null;
	note: string | null;
	created_at: string;
}

/** One admin_audit_log row, with the admin's display name joined in. */
export interface AuditRow {
	id: number;
	admin_id: string;
	action_type: string;
	target_type: string;
	target_id: string;
	description: string;
	created_at: string;
	profiles?: { display_name: string } | null;
}

/** An encounters row for the scheduler list (all states). */
export interface AdminEncounter {
	id: string;
	type: 'commission' | 'boss' | 'purge' | 'pvp_battle' | 'ink_tap';
	target_district_ids: string[];
	starts_at: string;
	ends_at: string;
	params: Record<string, unknown>;
	state: 'scheduled' | 'active' | 'completed' | 'cancelled' | 'failed' | 'expired';
	announcement: string | null;
	created_by_admin_id: string | null;
}

/** The commission form, serialized to a pattern-spec v1 params object. */
export interface CommissionZoneForm {
	zone: 'nw' | 'ne' | 'sw' | 'se' | 'anywhere';
	color: string; // 6-hex, no leading #
	minCells: number;
}

export interface CommissionForm {
	zones: CommissionZoneForm[];
	rewardInk: number;
	rewardTokens: number;
	payout: 'contributors' | 'owner';
	announcement: string;
}

/** The boss form (schedule_boss_event, 009). */
export interface BossForm {
	announcement: string;
	ink: '000000' | 'ffffff';
	mode: 'overwrite' | 'clear';
	stakes: string;
}

export type AdminRpcResult = {
	success: boolean;
	error?: string;
	message?: string;
	encounter_id?: string;
};

/** A district row as the bank panel edits it (ticket 021 econ columns). */
export interface AdminDistrictEconRow {
	id: string;
	name: string;
	size: number;
	zone_type: string;
	pixel_cost: number | null;
	reclaim_cost: number | null;
	place_tax_pct: number | null;
	reclaim_tax_pct: number | null;
	rent_yield_pct: number | null;
	volume_discount: import('./district-econ').VolumeDiscount | null;
}

// ---------------------------------------------------------------------------
// Parameters (generic registry rendering)
// ---------------------------------------------------------------------------

/** Display value for a parameter row (integers plain; decimals as stored). */
export function formatParameterValue(p: BankParameter): string {
	if (p.value_type === 'integer') return String(p.value_integer ?? '');
	return p.value_numeric ?? '';
}

/**
 * Only integer parameters are editable from the dashboard: the audited
 * admin_set_parameter RPC is integer-only by design (003 — no floats through
 * the admin surface). Numeric params render read-only.
 */
export function parameterEditable(p: BankParameter): boolean {
	return p.value_type === 'integer';
}

/**
 * Parse a form-entered parameter value into the integer admin_set_parameter
 * expects, or null when invalid (empty, non-integer, non-safe).
 */
export function parseIntegerParam(raw: string): number | null {
	const trimmed = raw.trim();
	if (!/^-?\d+$/.test(trimmed)) return null;
	const n = Number(trimmed);
	if (!Number.isSafeInteger(n)) return null;
	return n;
}

// ---------------------------------------------------------------------------
// Commission form -> pattern-spec v1 params (mirrors validate_commission_params)
// ---------------------------------------------------------------------------

const HEX6_RE = /^[0-9a-fA-F]{6}$/;
const ZONES = ['nw', 'ne', 'sw', 'se', 'anywhere'] as const;

/**
 * Serialize the commission form into a pattern-spec v1 params object, with
 * client-side validation that MIRRORS the server's validate_commission_params
 * (the RPC re-validates authoritatively — this only spares a round trip).
 * Returns { ok, params, errors }.
 */
export function commissionSpecFromForm(
	form: CommissionForm
): { ok: true; params: Record<string, unknown> } | { ok: false; errors: string[] } {
	const errors: string[] = [];

	if (form.zones.length === 0) errors.push('add at least one zone requirement');
	const zones: Record<string, unknown>[] = [];
	for (const z of form.zones) {
		if (!ZONES.includes(z.zone)) errors.push(`unknown zone ${z.zone}`);
		if (!HEX6_RE.test(z.color)) errors.push(`zone ${z.zone}: color ${z.color || '(empty)'} is not 6-hex`);
		if (!Number.isInteger(z.minCells) || z.minCells <= 0)
			errors.push(`zone ${z.zone}: cells must be a positive integer`);
		zones.push({ zone: z.zone, min_cells: { [z.color.toLowerCase()]: z.minCells } });
	}

	if (!Number.isInteger(form.rewardInk) || form.rewardInk < 0)
		errors.push('reward ink must be a non-negative integer');
	if (!Number.isInteger(form.rewardTokens) || form.rewardTokens < 0)
		errors.push('reward tokens must be a non-negative integer');
	if (form.rewardInk + form.rewardTokens <= 0) errors.push('reward must pay something');

	if (!['contributors', 'owner'].includes(form.payout))
		errors.push(`unsupported payout ${form.payout}`);

	if (errors.length > 0) return { ok: false, errors };
	return {
		ok: true,
		params: {
			kind: 'composition',
			zones,
			reward: { ink: form.rewardInk, tokens: form.rewardTokens },
			payout: form.payout
		}
	};
}

// ---------------------------------------------------------------------------
// Boss form -> schedule_boss_event args + announcement preview (009)
// ---------------------------------------------------------------------------

/** Serialize the boss form into the transform params the RPC validates. */
export function bossSpecFromForm(form: BossForm): Record<string, unknown> {
	return {
		kind: 'transform',
		ink: form.ink.toLowerCase(),
		mode: form.mode,
		stakes: form.stakes.trim()
	};
}

/** Announcement preview — what players see telegraphed before the admin commits. */
export function bossPreviewLines(form: BossForm, windowLabel: string): string[] {
	const lines: string[] = [];
	const announcement = form.announcement.trim();
	lines.push(announcement === '' ? '(no announcement yet)' : announcement);
	const stakes = form.stakes.trim();
	if (stakes !== '') lines.push(`Stakes: ${stakes}`);
	if (windowLabel !== '') lines.push(windowLabel);
	return lines;
}

// ---------------------------------------------------------------------------
// Display helpers
// ---------------------------------------------------------------------------

/** Human label for a fee_kind (ledger view). */
export function feeKindLabel(kind: string): string {
	return kind.replace(/_/g, ' ');
}

/** "±amount currency" for a ledger row — debit reads as money leaving. */
export function ledgerAmountLabel(row: LedgerRow): string {
	const sign = row.direction === 'credit' ? '+' : '−';
	return `${sign}${row.amount} ${row.currency}`;
}

/** Short admin-facing label for an audit action_type. */
export function auditActionLabel(actionType: string): string {
	return actionType.replace(/_/g, ' ');
}