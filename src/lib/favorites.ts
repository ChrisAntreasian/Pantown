// Favourite-district data shapes (design §6): user-starred districts,
// persisted server-side in district_favorites (own-row RLS; writes only via
// the set_district_favorite RPC).

/** One district_favorites row; the client joins plane metadata for display. */
export interface FavoriteRow {
	district_id: string;
	created_at: string;
}

/** Shape of the /api/favorites GET response. */
export interface FavoritesResponse {
	success: boolean;
	error?: string;
	message?: string;
	favorites?: FavoriteRow[];
}

/** Shape of the set_district_favorite RPC / /api/favorites POST-DELETE result. */
export interface FavoriteSetResult {
	success: boolean;
	error?: string;
	message?: string;
	district_id?: string;
	favorited?: boolean;
}
