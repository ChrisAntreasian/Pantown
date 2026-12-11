// GET /api/districts/[id]/tile — the district's raster tile as SVG.
// ETag = districts.pixel_version (monotone counter bumped by the pixels
// trigger; max(pixel.version) would go stale on deletes — see migration
// 20261209120300 header). Clients poll with If-None-Match; 304 = unchanged.

import type { RequestHandler } from './$types';
import { sbSelectAll } from '#lib/server/supabase';
import { renderTileSvg } from '#lib/server/tile';
import { UUID_RE } from '#lib/uuid';
import type { DistrictInfo, PixelRow } from '#lib/canvas';

export const GET: RequestHandler = async ({ params, request }) => {
	// Validate before ANY filter string is built (ticket 022).
	if (!UUID_RE.test(params.id)) {
		return new Response('Invalid district id', { status: 400 });
	}

	const districts = await sbSelectAll<DistrictInfo>(
		'districts',
		`id=eq.${params.id}&select=id,name,size,base_color,pixel_version`
	);
	if (districts.length === 0) {
		return new Response('District not found', { status: 404 });
	}
	const district = districts[0];

	const pixels = await sbSelectAll<PixelRow>(
		'pixels',
		// explicit order: x,y is unique per district and selected (CR PR #10 R5).
		`district_id=eq.${params.id}&select=x,y,color_hex&order=x,y`
	);

	const etag = `"${district.pixel_version}"`;
	if (request.headers.get('if-none-match') === etag) {
		return new Response(null, { status: 304, headers: { etag } });
	}

	return new Response(renderTileSvg(district, pixels), {
		headers: {
			'content-type': 'image/svg+xml',
			etag,
			// Always revalidate: a stale tile is a wrong canvas. The ETag makes
			// the 304 path cheap.
			'cache-control': 'no-cache'
		}
	});
};
