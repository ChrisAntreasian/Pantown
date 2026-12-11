// Pure claims/auction helpers — no Svelte, no network. Display math only
// (countdown text, minimum next bid, error text); the RPCs are the authority.

// ---------------------------------------------------------------------------
// Shared API shapes (server routes + viewer page)
// ---------------------------------------------------------------------------

/** One pending claim, as returned by get_claims_state. */
export interface PendingClaimInfo {
	claim_id: string;
	claimer_profile_id: string;
	claimer_name: string | null;
	window_end: string;
}

/** Auction block, as returned by get_claims_state (null when none/history-less). */
export interface AuctionInfo {
	auction_id: string;
	reserve: number;
	current_high_bid: number;
	current_high_bidder: string | null;
	current_high_bidder_name: string | null;
	bid_count: number;
	ends_at: string;
	extend_minutes: number;
	resolved_at: string | null;
	winner_profile_id: string | null;
}

/** Shape of the get_claims_state RPC jsonb result. */
export interface ClaimsState {
	success: boolean;
	error?: string;
	message?: string;
	district_id?: string;
	claim_state?: 'unclaimed' | 'pending' | 'auction' | 'resolved' | 'failed';
	owner_profile_id?: string | null;
	owner_name?: string | null;
	pending_claim?: PendingClaimInfo | null;
	auction?: AuctionInfo | null;
}

/** Shape of the claim_district RPC jsonb result. */
export interface ClaimRpcResult {
	success: boolean;
	error?: string;
	message?: string;
	outcome?: 'pending' | 'auction_started' | 'claimed';
	district_id?: string;
	window_end?: string;
	window_hours?: number;
	auction_id?: string;
	reserve?: number;
	extend_minutes?: number;
	ends_at?: string;
}

/** Shape of the place_bid RPC jsonb result. */
export interface BidRpcResult {
	success: boolean;
	error?: string;
	message?: string;
	auction_id?: string;
	amount?: number;
	extended?: boolean;
	ends_at?: string;
	extend_minutes?: number;
	refunded_prev_bid?: number;
	tokens_balance?: number;
}

// ---------------------------------------------------------------------------
// State selectors (ticket 015 — extracted from the canvas page)
// ---------------------------------------------------------------------------

/**
 * The auction the viewer should act on right now, or null: an auction only
 * counts while it is unresolved AND the district's claim state says 'auction'.
 */
export function activeAuction(claims: ClaimsState | null | undefined): AuctionInfo | null {
	const a = claims?.auction;
	return a && !a.resolved_at && claims?.claim_state === 'auction' ? a : null;
}

/**
 * The pending claim the viewer should see, or null: only while the district's
 * claim state says 'pending'.
 */
export function activePending(
	claims: ClaimsState | null | undefined
): PendingClaimInfo | null {
	const p = claims?.pending_claim;
	return p && claims?.claim_state === 'pending' ? p : null;
}

/**
 * Display label for whoever holds a pixel: the district owner's name when the
 * holder is the recorded owner, "another player" otherwise. Pure — used by
 * the canvas cell-action bar.
 */
export function ownerLabel(
	pixelOwnerProfileId: string | null | undefined,
	claims: ClaimsState | null | undefined
): string {
	return pixelOwnerProfileId && pixelOwnerProfileId === claims?.owner_profile_id
		? (claims?.owner_name ?? 'another player')
		: 'another player';
}

// ---------------------------------------------------------------------------
// Display math
// ---------------------------------------------------------------------------

/**
 * Minimum next valid bid — mirrors place_bid's validation: must be >= reserve
 * AND > current_high_bid, so the minimum is the max of the two (ticket 022:
 * a high bid below the reserve used to advertise a minimum place_bid rejects).
 * Integer math only; server remains the authority.
 */
export function minNextBid(reserve: number, currentHighBid: number): number {
	if (!Number.isInteger(reserve) || !Number.isInteger(currentHighBid)) {
		throw new Error('minNextBid: integer math only');
	}
	if (reserve < 0 || currentHighBid < 0) {
		throw new Error('minNextBid: negative inputs');
	}
	return Math.max(reserve, currentHighBid + 1);
}

/**
 * Human countdown for the pending window / auction deadline.
 * Returns null for past/invalid instants ("ended"), otherwise a compact
 * "<d>d <h>h <m>m" style string with the largest two units (mobile-sized).
 */
export function formatCountdown(nowMs: number, iso: string | null | undefined): string | null {
	if (!iso) return null;
	const endMs = Date.parse(iso);
	if (Number.isNaN(endMs)) return null;
	let diff = endMs - nowMs;
	if (diff <= 0) return null;
	const totalMinutes = Math.floor(diff / 60_000);
	const days = Math.floor(totalMinutes / 1440);
	const hours = Math.floor((totalMinutes % 1440) / 60);
	const minutes = totalMinutes % 60;
	if (days > 0) return `${days}d ${hours}h`;
	if (hours > 0) return `${hours}h ${minutes}m`;
	if (minutes > 0) return `${minutes}m`;
	return '<1m';
}

/** Friendly, mobile-sized error text for claims/auction RPC error codes. */
export function describeClaimError(code: string | undefined | null): string {
	switch (code) {
		case 'already_owned':
			return 'This district already has an owner.';
		case 'already_pending':
			return 'You already have a live claim here — wait for it to resolve.';
		case 'auction_in_progress':
			return 'An auction is live on this district — join the bidding instead.';
		case 'not_claimable':
			return 'Home bases are generated, not claimed.';
		case 'below_reserve':
			return 'That bid is below the bank reserve — bids start higher.';
		case 'below_high_bid':
			return 'You must outbid the current high bid.';
		case 'insufficient_funds':
			return 'Not enough tokens to escrow that bid.';
		case 'invalid_amount':
			return 'Bid must be a positive whole number of tokens.';
		case 'auction_ended':
			return 'The auction deadline passed — the bank is resolving it now.';
		case 'auction_resolved':
			return 'This auction has already resolved.';
		case 'auction_not_found':
			return 'This auction no longer exists.';
		case 'district_not_found':
			return 'This district does not exist.';
		case 'profile_not_found':
			return 'No wallet found for the selected player.';
		case 'forbidden':
			return 'You can only act as your own player.';
		case 'misconfigured':
			return 'The bank has not set the claims parameters yet.';
		default:
			return 'The bank rejected that action. Please try again.';
	}
}