// POST /api/districts/[id]/pixels   { user_id, x, y, color_hex } -> place_pixel
// DELETE /api/districts/[id]/pixels { user_id, x, y }            -> reclaim_pixel
//
// Thin HTTP shell over the SECURITY DEFINER RPCs — no business logic here,
// no direct table writes (AGENTS.md: all mutation via server-side functions).
// Identity note: with the service key, auth.uid() is NULL and the RPCs'
// caller-binding is dormant by design; the dev actor id in the body is the
// acting player until ticket 006 replaces this with real auth.

import { json } from '@sveltejs/kit';
import type { RequestHandler } from './$types';
import { sbRpc } from '#lib/server/supabase';
import type { CanvasRpcResult } from '#lib/canvas';

function errorStatus(error: string | undefined): number {
	if (error === 'cell_occupied' || error === 'not_your_pixel' || error === 'pixel_not_found') {
		return 409;
	}
	return 400;
}

function isInt(v: unknown): v is number {
	return typeof v === 'number' && Number.isInteger(v);
}

export const POST: RequestHandler = async ({ params, request }) => {
	const body = (await request.json().catch(() => null)) as {
		user_id?: string;
		x?: unknown;
		y?: unknown;
		color_hex?: string;
	} | null;

	if (!body || typeof body.user_id !== 'string' || !isInt(body.x) || !isInt(body.y)) {
		return json(
			{ success: false, error: 'invalid_request', message: 'user_id, x and y are required' },
			{ status: 400 }
		);
	}

	const result = await sbRpc<CanvasRpcResult>('place_pixel', {
		p_user_id: body.user_id,
		p_district_id: params.id,
		p_x: body.x,
		p_y: body.y,
		p_color_hex: body.color_hex
	});
	return json(result, { status: result.success ? 200 : errorStatus(result.error) });
};

export const DELETE: RequestHandler = async ({ params, request }) => {
	const body = (await request.json().catch(() => null)) as {
		user_id?: string;
		x?: unknown;
		y?: unknown;
	} | null;

	if (!body || typeof body.user_id !== 'string' || !isInt(body.x) || !isInt(body.y)) {
		return json(
			{ success: false, error: 'invalid_request', message: 'user_id, x and y are required' },
			{ status: 400 }
		);
	}

	const result = await sbRpc<CanvasRpcResult>('reclaim_pixel', {
		p_user_id: body.user_id,
		p_district_id: params.id,
		p_x: body.x,
		p_y: body.y
	});
	return json(result, { status: result.success ? 200 : errorStatus(result.error) });
};