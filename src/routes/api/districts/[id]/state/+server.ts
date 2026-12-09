// GET /api/districts/[id]/state — everything the viewer needs in one shot:
// district, tunable params (public by design), pixel rows, and (optional)
// the wallet of ?user=<profile id>.
//
// Wallet read goes through get_wallet with the service key: it is SECURITY
// INVOKER + RLS-scoped for real users, and the service role intentionally
// bypasses RLS. Until auth lands (ticket 006) the viewer picks a dev actor
// explicitly; this endpoint is the only place that convenience exists.

import { json } from '@sveltejs/kit';
import type { RequestHandler } from './$types';
import { sbFetch, sbRpc, sbSelectAll } from '#lib/server/supabase';
import type {
	CanvasParams,
	CanvasState,
	DistrictInfo,
	PixelRow,
	WalletInfo
} from '#lib/canvas';

export const GET: RequestHandler = async ({ params, url }) => {
	const districts = await sbSelectAll<DistrictInfo>(
		'districts',
		`id=eq.${params.id}&select=id,name,size,base_color,pixel_version`
	);
	if (districts.length === 0) {
		return json({ error: 'district_not_found' }, { status: 404 });
	}
	const district = districts[0];

	const paramRows = await sbFetch(
		`bank_parameters?select=key,value_integer&key=in.(pixel_ink_cost,place_tax_percent,reclaim_tax_percent)`
	).then((r) => r.json() as Promise<{ key: string; value_integer: number }[]>);
	const paramMap = new Map(paramRows.map((r) => [r.key, r.value_integer]));
	const tunables: CanvasParams = {
		pixel_ink_cost: paramMap.get('pixel_ink_cost') ?? 0,
		place_tax_percent: paramMap.get('place_tax_percent') ?? 0,
		reclaim_tax_percent: paramMap.get('reclaim_tax_percent') ?? 0
	};

	const pixels = await sbSelectAll<PixelRow>(
		'pixels',
		`district_id=eq.${params.id}&select=x,y,color_hex,owner_profile_id,ink_cost,version&order=x,y`
	);

	let wallet: WalletInfo | null = null;
	const user = url.searchParams.get('user');
	if (user && /^[0-9a-f-]{36}$/i.test(user)) {
		const res = await sbRpc<{ success: boolean; ink?: number; tokens?: number }>('get_wallet', {
			p_user_id: user
		});
		if (res.success) {
			wallet = { ink: res.ink ?? 0, tokens: res.tokens ?? 0 };
		}
	}

	const state: CanvasState = { district, params: tunables, pixels, wallet };
	return json(state);
};
