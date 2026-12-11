// /api/favorites — favourite-district surface (design §6). Reads go through
// the SESSION user's own Supabase client (own-row RLS on district_favorites);
// writes go through set_district_favorite with the user's token.

import { json } from '@sveltejs/kit';
import type { RequestHandler } from './$types';
import { requireSession, userRpc } from '#lib/server/session';
import { UUID_RE } from '#lib/server/uuid';
import type { FavoriteRow, FavoriteSetResult, FavoritesResponse } from '#lib/favorites';

const PAGE_SIZE = 500;
const MAX_ROWS = 5000;

/** GET: the session user's starred districts, newest star first. */
export const GET: RequestHandler = async ({ locals }) => {
	const session = requireSession(locals);
	if ('error' in session) return session.error;

	const favorites: FavoriteRow[] = [];
	try {
		// Page through so a large favourite set is never silently truncated;
		// the RLS own-row policy scopes every page to the session user.
		for (let offset = 0; offset < MAX_ROWS; offset += PAGE_SIZE) {
			// requireSession guarantees locals.supabase is non-null; session.client
			// is the same instance but typed as RpcClient, so .from() needs the raw
			// client (the assertion is safe).
			const { data, error } = await locals.supabase!
				.from('district_favorites')
				.select('district_id,created_at')
				.eq('profile_id', session.user.id)
				.order('created_at', { ascending: false })
				.order('district_id', { ascending: true })
				.range(offset, offset + PAGE_SIZE - 1);
			if (error) throw new Error(error.message);
			const page = (data ?? []) as FavoriteRow[];
			favorites.push(...page);
			if (page.length < PAGE_SIZE) break;
		}
	} catch (err) {
		console.error('[favorites GET] district_favorites read failed:', err);
		return json(
			{ success: false, error: 'read_failed', message: 'could not load favourites' },
			{ status: 502 }
		);
	}
	return json({ success: true, favorites } satisfies FavoritesResponse);
};

/** Shared body validation + RPC call for star/unstar. */
async function setFavorite(
	locals: App.Locals,
	request: Request,
	favorited: boolean
): Promise<Response> {
	const session = requireSession(locals);
	if ('error' in session) return session.error;

	let districtId: unknown;
	try {
		const body = (await request.json()) as { district_id?: unknown };
		districtId = body.district_id;
	} catch {
		return json(
			{ success: false, error: 'invalid_body', message: 'expected JSON body' },
			{ status: 400 }
		);
	}
	if (typeof districtId !== 'string' || !UUID_RE.test(districtId)) {
		return json(
			{ success: false, error: 'invalid_district_id', message: 'district_id must be a UUID' },
			{ status: 400 }
		);
	}

	const called = await userRpc<FavoriteSetResult>(session.client, 'set_district_favorite', {
		p_district_id: districtId,
		p_favorited: favorited
	});
	if ('error' in called) return called.error;

	// district_not_found is the only expected failure; anything else is a 500.
	const status = called.result.success
		? 200
		: called.result.error === 'district_not_found'
			? 404
			: 500;
	return json(called.result, { status });
}

/** POST {district_id} — star a district. */
export const POST: RequestHandler = ({ locals, request }) => setFavorite(locals, request, true);

/** DELETE {district_id} — unstar a district. */
export const DELETE: RequestHandler = ({ locals, request }) => setFavorite(locals, request, false);
