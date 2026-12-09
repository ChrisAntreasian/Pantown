// GET /api/districts/[id]/state — everything the viewer needs in one shot:
// district, tunable params (public by design), pixel rows, and the SESSION
// user's wallet (ticket 013: the ?user= identity claim is gone — the wallet is
// fetched with the user's own token via get_wallet when signed in, null
// otherwise).

import { json } from '@sveltejs/kit';
import type { RequestHandler } from './$types';
import { sbFetch, sbSelectAll } from '#lib/server/supabase';
import { sessionUser, userRpc } from '#lib/server/session';
import type {
	CanvasParams,
	CanvasState,
	DistrictInfo,
	PixelRow,
	WalletInfo
} from '#lib/canvas';

export const GET: RequestHandler = async ({ params, locals }) => {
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

	// Wallet: session-only. The RPC runs with the user's token, so its
	// auth.uid() binding check is live even though the id matches by
	// construction (defence in depth).
	let wallet: WalletInfo | null = null;
	const user = sessionUser(locals.user);
	if (user && locals.supabase) {
		const called = await userRpc<{ success: boolean; ink?: number; tokens?: number }>(
			locals.supabase,
			'get_wallet',
			{ p_user_id: user.id }
		);
		if ('result' in called && called.result.success) {
			wallet = { ink: called.result.ink ?? 0, tokens: called.result.tokens ?? 0 };
		}
	}

	const state: CanvasState = { district, params: tunables, pixels, wallet };
	return json(state);
};
