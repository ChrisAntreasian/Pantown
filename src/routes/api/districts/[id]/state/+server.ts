// GET /api/districts/[id]/state — everything the viewer needs in one shot:
// district, its RESOLVED economic rates (ticket 021: district columns over
// the global bank_parameters fallbacks — commit previews and tooltips follow
// the district), pixel rows, and the SESSION user's wallet (ticket 013: the
// ?user= identity claim is gone — the wallet is fetched with the user's own
// token via get_wallet when signed in, null otherwise).

import { json } from '@sveltejs/kit';
import type { RequestHandler } from './$types';
import { sbFetch, sbSelectAll } from '#lib/server/supabase';
import { sessionUser, userRpc } from '#lib/server/session';
import {
	resolveDistrictRates,
	type DistrictEconRow,
	type GlobalEconDefaults,
	type VolumeDiscount
} from '#lib/district-econ';
import { UUID_RE } from '#lib/uuid';
import type {
	CanvasParams,
	CanvasState,
	DistrictInfo,
	PixelRow,
	WalletInfo
} from '#lib/canvas';

/** District row incl. the ticket-021 econ columns (null = inherit global). */
interface DistrictStateRow extends DistrictInfo {
	pixel_cost: number | null;
	reclaim_cost: number | null;
	place_tax_pct: number | null;
	reclaim_tax_pct: number | null;
	rent_yield_pct: number | null;
	volume_discount: VolumeDiscount | null;
}

export const GET: RequestHandler = async ({ params, locals }) => {
	// Validate before ANY filter string is built (ticket 022): params.id is
	// user input, and raw interpolation into a PostgREST filter is an injection
	// surface, not just a 404.
	if (!UUID_RE.test(params.id)) {
		return json({ error: 'invalid_id' }, { status: 400 });
	}

	const districts = await sbSelectAll<DistrictStateRow>(
		'districts',
		`id=eq.${params.id}&select=id,name,size,base_color,pixel_version,pixel_cost,reclaim_cost,place_tax_pct,reclaim_tax_pct,rent_yield_pct,volume_discount`
	);
	if (districts.length === 0) {
		return json({ error: 'district_not_found' }, { status: 404 });
	}
	const row = districts[0];

	// Global fallbacks (public-read bank_parameters, 002 transparency).
	const paramRows = await sbFetch(
		`bank_parameters?select=key,value_integer&key=in.(pixel_ink_cost,place_tax_percent,reclaim_tax_percent,rent_yield_percent)`
	).then((r) => r.json() as Promise<{ key: string; value_integer: number }[]>);
	const paramMap = new Map(paramRows.map((r) => [r.key, r.value_integer]));
	const globals: GlobalEconDefaults = {
		pixel_ink_cost: paramMap.get('pixel_ink_cost') ?? 0,
		place_tax_percent: paramMap.get('place_tax_percent') ?? 0,
		reclaim_tax_percent: paramMap.get('reclaim_tax_percent') ?? 0,
		rent_yield_percent: paramMap.get('rent_yield_percent') ?? 0
	};

	// Resolved per-district rates — what previews/charge will use (ticket 021
	// task 5: the district's current rates ride the existing state route).
	const rates = resolveDistrictRates(
		{
			pixel_cost: row.pixel_cost,
			reclaim_cost: row.reclaim_cost,
			place_tax_pct: row.place_tax_pct,
			reclaim_tax_pct: row.reclaim_tax_pct,
			rent_yield_pct: row.rent_yield_pct,
			volume_discount: row.volume_discount
		},
		globals
	);
	const tunables: CanvasParams = {
		pixel_ink_cost: rates.pixel_cost,
		place_tax_percent: rates.place_tax_pct,
		reclaim_tax_percent: rates.reclaim_tax_pct,
		reclaim_fee: rates.reclaim_cost,
		volume_discount: rates.volume_discount
	};

	const { pixel_cost: _p, reclaim_cost: _r, place_tax_pct: _pt, reclaim_tax_pct: _rt, rent_yield_pct: _ry, volume_discount: _vd, ...district } = row;

	const pixels = await sbSelectAll<PixelRow>(
		'pixels',
		`district_id=eq.${params.id}&select=x,y,color_hex,owner_profile_id,ink_cost,version&order=x,y`
	);

	// Wallet: session-only. The RPC runs with the user's token, so its
	// auth.uid() binding check is live even though the id matches by
	// construction (defence in depth).
	let wallet: WalletInfo | null = null;
	let walletDegraded = false;
	const user = sessionUser(locals.user);
	if (user && locals.supabase) {
		const called = await userRpc<{ success: boolean; ink?: number; tokens?: number }>(
			locals.supabase,
			'get_wallet',
			{ p_user_id: user.id }
		);
		if ('result' in called && called.result.success) {
			wallet = { ink: called.result.ink ?? 0, tokens: called.result.tokens ?? 0 };
		} else {
			// Ticket 024 item 11 + CR PR #10 nit 17 + round-2 R1: log the failure
			// AND tell the client it happened — for BOTH non-success shapes:
			// result-level failure ({ success:false }) and transport-class error
			// ('error' in called, incl. the 401 auth class). Either way the
			// wallet:null means "degraded", never silently "signed out".
			walletDegraded = true;
			console.error(
				`[district-state] get_wallet failed for ${user.id} (${params.id})`
			);
		}
	}

	const state: CanvasState = { district, params: tunables, pixels, wallet, walletDegraded };
	return json(state);
};
