// GET/POST /api/admin/districts (ticket 021). Session gate: 401/403 from the
// SESSION identity. GET lists districts with their per-district economic
// columns (null = inherit the global bank_parameters fallback). POST calls
// admin_set_district_econ with the user's access token and p_admin_id =
// session user, so the in-SQL is_admin + auth.uid() checks bind to the real
// session (defence in depth) — the RPC re-validates every field.

import { json } from '@sveltejs/kit';
import type { RequestHandler } from './$types';
import { sbFetch } from '#lib/server/supabase';
import { isAdmin } from '#lib/server/admin';
import { requireAdminSession, userRpc } from '#lib/server/session';
import { rpcErrorStatus } from '#lib/server/errors';
import type { AdminRpcResult, AdminDistrictEconRow } from '#lib/admin';

/** Econ fields accepted on POST — each optional; null clears to fallback. */
interface EconBody {
	district_id?: unknown;
	pixel_cost?: unknown;
	reclaim_cost?: unknown;
	place_tax_pct?: unknown;
	reclaim_tax_pct?: unknown;
	rent_yield_pct?: unknown;
	volume_discount?: unknown;
}

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/** null (clear) | non-negative safe integer — the shell's own validation. */
function econInt(v: unknown): number | null | undefined {
	if (v === undefined) return undefined;
	if (v === null) return null;
	if (typeof v !== 'number' || !Number.isSafeInteger(v) || v < 0) return undefined;
	return v;
}

/** Volume discount shell check — the RPC is the authority, this spares a round trip. */
function validVolumeDiscount(v: unknown): boolean {
	if (v === null) return true;
	if (typeof v !== 'object' || v === null) return false;
	const tiers = (v as { tiers?: unknown }).tiers;
	if (!Array.isArray(tiers) || tiers.length === 0 || tiers.length > 10) return false;
	return tiers.every(
		(t) =>
			typeof t === 'object' &&
			t !== null &&
			Number.isInteger((t as { at_least?: unknown }).at_least) &&
			((t as { at_least: number }).at_least as number) >= 1 &&
			Number.isInteger((t as { discount_pct?: unknown }).discount_pct) &&
			(t as { discount_pct: number }).discount_pct >= 0 &&
			(t as { discount_pct: number }).discount_pct <= 100
	);
}

export const GET: RequestHandler = async ({ locals }) => {
	const session = await requireAdminSession(locals, isAdmin);
	if ('error' in session) return session.error;
	const rows = await sbFetch(
		'districts?select=id,name,size,zone_type,pixel_cost,reclaim_cost,place_tax_pct,reclaim_tax_pct,rent_yield_pct,volume_discount&order=created_at&limit=200'
	).then((r) => r.json() as Promise<AdminDistrictEconRow[]>);
	return json({ success: true, districts: rows });
};

export const POST: RequestHandler = async ({ request, locals }) => {
	const session = await requireAdminSession(locals, isAdmin);
	if ('error' in session) return session.error;

	const body = (await request.json().catch(() => null)) as EconBody | null;
	if (!body || typeof body.district_id !== 'string' || !UUID_RE.test(body.district_id)) {
		return json(
			{ success: false, error: 'bad_request', message: 'district_id (uuid) required' },
			{ status: 400 }
		);
	}

	// Every econ field must be present-ish: number|null. undefined -> null
	// (clear) would wipe fields the client didn't mean to touch, so require
	// all six explicitly — the bank panel always sends the full form.
	const args: Record<string, number | null> = {};
	for (const key of [
		'pixel_cost',
		'reclaim_cost',
		'place_tax_pct',
		'reclaim_tax_pct',
		'rent_yield_pct'
	] as const) {
		const v = econInt(body[key]);
		if (v === undefined) {
			return json(
				{
					success: false,
					error: 'bad_request',
					message: `${key} must be an integer or null`
				},
				{ status: 400 }
			);
		}
		args[key] = v;
	}

	if (!validVolumeDiscount(body.volume_discount)) {
		return json(
			{
				success: false,
				error: 'bad_request',
				message: 'volume_discount must be null or { tiers: [1-10 entries] }'
			},
			{ status: 400 }
		);
	}

	const called = await userRpc<AdminRpcResult>(session.client, 'admin_set_district_econ', {
		p_admin_id: session.user.id,
		p_district_id: body.district_id,
		...args,
		p_volume_discount: body.volume_discount ?? null
	});
	if ('error' in called) return called.error;

	const result = called.result;
	return json(result, { status: result.success ? 200 : rpcErrorStatus(result.error) });
};
