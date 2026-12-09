// Home-base & onboarding helpers (ticket 006) — no Svelte, no network, unit-tested.
//
// The server RPCs (sign_up / check_objectives / get_onboarding) remain the
// only authority; everything here is display math and shared API shapes.

/** One authored objective with the player's progress, as returned by get_onboarding. */
export interface ObjectiveProgress {
	objective_id: string;
	slug: string;
	title: string;
	description: string;
	kind: string;
	target: number;
	progress: number;
	completed: boolean;
	completed_at: string | null;
	reward_ink: number;
	reward_tokens: number;
}

/** Shape of the get_onboarding RPC jsonb result (ticket 006). */
export interface OnboardingState {
	success: boolean;
	error?: string;
	message?: string;
	profile_id?: string;
	display_name?: string;
	home_district?: { id: string; name: string; size: number; zone_type: string } | null;
	wallet?: { ink: number; tokens: number } | null;
	base_ink_drawn?: number;
	forfeit_threshold?: number | null;
	benefits_forfeited?: boolean;
	objectives?: ObjectiveProgress[];
}

/** Shape of the sign_up RPC jsonb result (ticket 006). */
export interface SignUpResult {
	success: boolean;
	error?: string;
	message?: string;
	profile_id?: string;
	display_name?: string;
	home_district_id?: string;
}

/** One objective payout reported by check_objectives. */
export interface ObjectiveReward {
	objective_id: string;
	title: string;
	reward_ink: number;
	reward_tokens: number;
	ink_balance: number;
	tokens_balance: number;
}

/** Shape of the check_objectives RPC jsonb result (ticket 006). */
export interface CheckObjectivesResult {
	success: boolean;
	error?: string;
	message?: string;
	rewarded?: ObjectiveReward[];
}

/**
 * The first incomplete objective, in display order — the onboarding UI's
 * "first objective" pointer. Returns null when everything is done (or the
 * list is empty). Progress is clamped for display, but completion is the
 * server's call — this only sorts, never judges.
 */
export function nextObjective(objectives: ObjectiveProgress[]): ObjectiveProgress | null {
	for (const o of objectives) {
		if (!o.completed) return o;
	}
	return null;
}

/**
 * Short human line for an objective reward, e.g. "+50 ink" or "+75 tokens".
 * Integer amounts only; zero-reward currencies are omitted.
 */
export function rewardSummary(reward: ObjectiveReward): string {
	const parts: string[] = [];
	if (reward.reward_ink > 0) parts.push(`+${reward.reward_ink} ink`);
	if (reward.reward_tokens > 0) parts.push(`+${reward.reward_tokens} tokens`);
	return parts.join(', ');
}