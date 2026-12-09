import { describe, expect, it } from 'vitest';
import { nextObjective, rewardSummary, type ObjectiveProgress, type ObjectiveReward } from './onboarding';

function obj(overrides: Partial<ObjectiveProgress>): ObjectiveProgress {
	return {
		objective_id: 'o',
		slug: 'slug',
		title: 'Title',
		description: 'Desc',
		kind: 'paint_cells_in_base',
		target: 5,
		progress: 0,
		completed: false,
		completed_at: null,
		reward_ink: 0,
		reward_tokens: 0,
		...overrides
	};
}

describe('nextObjective', () => {
	it('returns the first incomplete objective in order', () => {
		const list = [
			obj({ slug: 'done-1', completed: true }),
			obj({ slug: 'first-open' }),
			obj({ slug: 'second-open' })
		];
		expect(nextObjective(list)?.slug).toBe('first-open');
	});

	it('returns null when every objective is complete', () => {
		const list = [obj({ slug: 'a', completed: true }), obj({ slug: 'b', completed: true })];
		expect(nextObjective(list)).toBeNull();
	});

	it('returns null for an empty list', () => {
		expect(nextObjective([])).toBeNull();
	});

	it('does not judge completion by progress — the server decides', () => {
		// progress >= target but completed=false is the server's business;
		// nextObjective must still surface it as the next one.
		const list = [obj({ slug: 'at-target', target: 5, progress: 9, completed: false })];
		expect(nextObjective(list)?.slug).toBe('at-target');
	});
});

describe('rewardSummary', () => {
	it('formats an ink reward', () => {
		const reward: ObjectiveReward = {
			objective_id: 'x',
			title: 't',
			reward_ink: 50,
			reward_tokens: 0,
			ink_balance: 0,
			tokens_balance: 0
		};
		expect(rewardSummary(reward)).toBe('+50 ink');
	});

	it('formats a token reward', () => {
		const reward: ObjectiveReward = {
			objective_id: 'x',
			title: 't',
			reward_ink: 0,
			reward_tokens: 75,
			ink_balance: 0,
			tokens_balance: 0
		};
		expect(rewardSummary(reward)).toBe('+75 tokens');
	});

	it('joins both currencies when both are paid', () => {
		const reward: ObjectiveReward = {
			objective_id: 'x',
			title: 't',
			reward_ink: 10,
			reward_tokens: 20,
			ink_balance: 0,
			tokens_balance: 0
		};
		expect(rewardSummary(reward)).toBe('+10 ink, +20 tokens');
	});
});