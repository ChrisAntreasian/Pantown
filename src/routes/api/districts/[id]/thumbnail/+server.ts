// GET /api/districts/[id]/thumbnail — the district's baked home-base
// thumbnail: a 64×64 PNG snapshot.
//
// "Regenerate on commit, not per request": the raster is memoised in an
// in-memory LRU keyed by district + pixel_version (the counter the pixels
// trigger bumps on every commit). Repeated requests hit the memo (or a 304
// via ETag); the expensive downsample+encode only runs when the version
// actually changed. Served from the API route rather than Supabase Storage:
// no public-bucket/service-role upload plumbing, still server-authoritative
// (bytes are rendered from the DB, never client input).

import type { RequestHandler } from './$types';
import { sbSelectAll } from '#lib/server/supabase';
import { encodePng, rasterizeThumbnail } from '#lib/server/png';
import { LruCache } from '#lib/pixelCache';
import { UUID_RE } from '#lib/uuid';
import type { DistrictInfo, PixelRow } from '#lib/canvas';

const THUMB_SIZE = 64;
/** Baked rasters kept warm — one per recently-viewed district version. */
const baked = new LruCache<string, Uint8Array>(64);

export const GET: RequestHandler = async ({ params, request }) => {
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
	const etag = `"${district.pixel_version}"`;
	if (request.headers.get('if-none-match') === etag) {
		return new Response(null, { status: 304, headers: { etag } });
	}

	const cacheKey = `${params.id}:${district.pixel_version}`;
	let png = baked.get(cacheKey);
	if (!png) {
		const pixels = await sbSelectAll<PixelRow>(
			'pixels',
			// explicit order: x,y is unique per district and selected, so the
			// wrapper's id.asc default (which needs id in the select) stays off.
			`district_id=eq.${params.id}&select=x,y,color_hex&order=x,y`
		);
		const rgb = rasterizeThumbnail(district, pixels, THUMB_SIZE);
		png = await encodePng(THUMB_SIZE, THUMB_SIZE, rgb);
		baked.set(cacheKey, png);
	}

	return new Response(png as BodyInit, {
		headers: {
			'content-type': 'image/png',
			etag,
			// Snapshot semantics: the ETag (pixel_version) changes on every
			// commit, so the browser cache can hold it; still revalidate to
			// keep a stale thumbnail from outliving one poll cycle.
			'cache-control': 'no-cache'
		}
	});
};
