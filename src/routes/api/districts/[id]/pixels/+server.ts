// GET    /api/districts/[id]/pixels -> public pixel rows (plane lazy loading)
// POST /api/districts/[id]/pixels   { x, y, color_hex } -> place_pixel
// DELETE /api/districts/[id]/pixels { x, y }            -> reclaim_pixel
//
// GET is the plane's lazy pixel stream (ticket 018): rows carry the owner id
// so the client can draw click tooltips + owner perimeter outlines. Public
// world data; the client never POSTs/DELETEs through this route without a
// session (below).
//
// Thin HTTP shell over the SECURITY DEFINER RPCs — no business logic here, no
// direct table writes (AGENTS.md: all mutation via server-side functions).
// Identity comes from the session (ticket 013): no user_id in the body, and
// the RPC runs with the user's access token so its auth.uid() binding check
// is the authority — acting for anyone else comes back `forbidden` (403).

import { json } from '@sveltejs/kit';
import type { RequestHandler } from './$types';
import { requireSession, userRpc } from '#lib/server/session';
import { rpcErrorStatus } from '#lib/server/errors';
import { sbSelectAll } from '#lib/server/supabase';
import { UUID_RE } from '#lib/server/uuid';
import type { CanvasRpcResult, PixelRow } from '#lib/canvas';

/** Plane lazy-load read: one district's painted cells, public fields only. */
export const GET: RequestHandler = async ({ params }) => {
	if (!UUID_RE.test(params.id)) {
		return json({ error: 'invalid_id' }, { status: 400 });
	}
	const pixels = await sbSelectAll<PixelRow>(
		'pixels',
		`district_id=eq.${params.id}&select=x,y,color_hex,owner_profile_id,version&order=x,y`
	);
	return json({ district_id: params.id, pixels });
};

function isInt(v: unknown): v is number {
	return typeof v === 'number' && Number.isInteger(v);
}

export const POST: RequestHandler = async ({ params, request, locals }) => {
	const session = requireSession(locals);
	if ('error' in session) return session.error;

	const body = (await request.json().catch(() => null)) as {
		x?: unknown;
		y?: unknown;
		color_hex?: string;
	} | null;

	if (!body || !isInt(body.x) || !isInt(body.y)) {
		return json(
			{ success: false, error: 'invalid_request', message: 'x and y are required' },
			{ status: 400 }
		);
	}

	const called = await userRpc<CanvasRpcResult>(session.client, 'place_pixel', {
		p_user_id: session.user.id,
		p_district_id: params.id,
		p_x: body.x,
		p_y: body.y,
		p_color_hex: body.color_hex
	});
	if ('error' in called) return called.error;

	const result = called.result;
	return json(result, { status: result.success ? 200 : rpcErrorStatus(result.error) });
};

export const DELETE: RequestHandler = async ({ params, request, locals }) => {
	const session = requireSession(locals);
	if ('error' in session) return session.error;

	const body = (await request.json().catch(() => null)) as { x?: unknown; y?: unknown } | null;

	if (!body || !isInt(body.x) || !isInt(body.y)) {
		return json(
			{ success: false, error: 'invalid_request', message: 'x and y are required' },
			{ status: 400 }
		);
	}

	const called = await userRpc<CanvasRpcResult>(session.client, 'reclaim_pixel', {
		p_user_id: session.user.id,
		p_district_id: params.id,
		p_x: body.x,
		p_y: body.y
	});
	if ('error' in called) return called.error;

	const result = called.result;
	return json(result, { status: result.success ? 200 : rpcErrorStatus(result.error) });
};
