// GET /api/plane — the map plane's one-shot metadata bundle (ticket 018,
// design brief §3: "all district metadata loads up front"). Backed by the
// get_plane_metadata RPC (migration 20261212120000): district basics + plane
// coords + owner name + pixel count + lifetime rent. NO pixel rows here —
// those stream lazily per viewport district via /api/districts/[id]/pixels.

import { json } from '@sveltejs/kit';
import type { RequestHandler } from './$types';
import { sbRpc } from '#lib/server/supabase';
import type { PlaneDistrictMeta } from '#lib/plane';

export const GET: RequestHandler = async () => {
	const rows = await sbRpc<PlaneDistrictMeta[]>('get_plane_metadata', {});
	return json(rows);
};