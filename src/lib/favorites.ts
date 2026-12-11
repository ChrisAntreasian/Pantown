// Favourite-district data shapes (ticket 020, design brief §6): user-starred
// districts, persisted server-side in district_favorites (own-row RLS; writes
// only via the set_district_favorite RPC).

/** The district fields the drawer's favourites/menu surfaces need. */
export interface FavoriteDistrictInfo {
	id: string;
	name: string;
	size: number;
	base_color: string;
	pixel_version: number;
	claim_state: 'unclaimed' | 'pending' | 'auction' | 'resolved' | 'failed';
	owner_profile_id: string | null;
}

/** One district_favorites row with its district embedded. */
export interface FavoriteRow {
	district_id: string;
	created_at: string;
	district: FavoriteDistrictInfo | null;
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