// /api/favorites — the drawer's favourite-districts surface (ticket 020,
// design brief §6). Server-authoritative persistence: reads go through
// district_favorites (service-role read scoped to the SESSION user), writes
// through the identity-bound set_district_favorite RPC with the user's own
// access token — no client-supplied actor, no localStorage truth.

import { json } from '@sveltejs/kit';
import type { RequestHandler } from './$types';
import { sbFetch } from '#lib/server/supabase';
import { requireSession, userRpc } from '#lib/server/session';
import type {
	FavoriteDistrictInfo,
	FavoriteRow,
	FavoriteSetResult,
	FavoritesResponse
} from '#lib/favorites';

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

/** GET: the session user's starred districts, newest star first. */
export const GET: RequestHandler = async ({ locals }) => {
	const session = requireSession(locals);
	if ('error' in session) return session.error;

	interface RawRow {
		district_id: string;
		created_at: string;
		districts: FavoriteDistrictInfo | FavoriteDistrictInfo[] | null;
	}
	const rows = await sbFetch(
		`district_favorites?select=district_id,created_at,districts(id,name,size,base_color,pixel_version,claim_state,owner_profile_id)` +
			`&profile_id=eq.${session.user.id}&order=created_at.desc&limit=500`
	).then((r) => r.json() as Promise<RawRow[]>);

	const favorites: FavoriteRow[] = rows.map((row) => ({
		district_id: row.district_id,
		created_at: row.created_at,
		// to-one FK embed — normalise array shape defensively.
		district: Array.isArray(row.districts) ? (row.districts[0] ?? null) : row.districts
	}));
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

	const status = called.result.success ? 200 : called.result.error === 'district_not_found' ? 404 : 400;
	return json(called.result, { status });
}

/** POST {district_id} — star a district. */
export const POST: RequestHandler = ({ locals, request }) => setFavorite(locals, request, true);

/** DELETE {district_id} — unstar a district. */
export const DELETE: RequestHandler = ({ locals, request }) => setFavorite(locals, request, false);