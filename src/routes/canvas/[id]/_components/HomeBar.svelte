<script lang="ts">
	// Home-base bar: welcome note, base-benefit forfeit notice, objectives
	// list — extracted from the canvas page (ticket 015). View + next-objective
	// selection only; the check itself is a server call (onboarding lib stays pure).
	import { nextObjective, type OnboardingState } from '#lib/onboarding';

	let {
		onboarding,
		welcome,
		onDismissWelcome
	}: {
		onboarding: OnboardingState;
		welcome: boolean;
		onDismissWelcome: () => void;
	} = $props();

	let firstObjective = $derived(nextObjective(onboarding.objectives ?? []));
</script>

<section class="homebar" aria-label="home base">
	{#if welcome}
		<p class="welcome">
			<strong>Welcome home.</strong> The bank granted you starter ink — tap a
			cell, pick a color, press Place to paint your base.
			<button class="dismiss" onclick={onDismissWelcome}>got it</button>
		</p>
	{/if}

	{#if onboarding.benefits_forfeited}
		<p class="forfeit" role="status">
			You’ve drawn {onboarding.base_ink_drawn} ink from this base — base
			benefits are forfeited.
		</p>
	{/if}

	<h2>Objectives{firstObjective ? ` — next: ${firstObjective.title}` : ''}</h2>
	<ul class="objectives">
		{#each onboarding.objectives ?? [] as objective (objective.objective_id)}
			<li class:done={objective.completed} class:next={firstObjective?.objective_id === objective.objective_id}>
				<span class="obj-title">
					{objective.completed ? '✓ ' : ''}{objective.title}
				</span>
				<span class="obj-progress">
					{objective.progress}/{objective.target}
				</span>
				<span class="obj-reward">
					{#if objective.reward_ink > 0}+{objective.reward_ink} ink{/if}
					{#if objective.reward_tokens > 0}+{objective.reward_tokens} tokens{/if}
				</span>
			</li>
		{/each}
	</ul>
</section>

<style>
	.homebar {
		width: 100%;
		max-width: 32rem;
		background: #1e1e1e;
		border: 1px solid #555;
		border-radius: 0.5rem;
		padding: 0.6rem 0.75rem;
		font-size: 0.9rem;
	}

	.homebar h2 {
		font-size: 0.8125rem;
		text-transform: uppercase;
		letter-spacing: 0.08em;
		opacity: 0.7;
		margin: 0.5rem 0 0.25rem;
	}

	.homebar .welcome {
		margin: 0;
	}

	.homebar .welcome .dismiss {
		margin-left: 0.5rem;
		padding: 0.25rem 0.6rem;
		min-height: 2rem;
		font-size: 0.8125rem;
		background: #3a3a3a;
		color: #eee;
		border: 1px solid #666;
		border-radius: 0.5rem;
		cursor: pointer;
	}

	.homebar .forfeit {
		margin: 0.5rem 0 0;
		color: #ffb3b3;
	}

	.objectives {
		list-style: none;
		padding: 0;
		margin: 0;
		display: flex;
		flex-direction: column;
		gap: 0.375rem;
	}

	.objectives li {
		display: flex;
		justify-content: space-between;
		align-items: baseline;
		gap: 0.5rem;
		padding: 0.375rem 0.5rem;
		border-radius: 0.375rem;
		background: rgba(255, 255, 255, 0.05);
	}

	.objectives li.next {
		border: 1px solid #ffd23f;
		box-shadow: 0 0 0 1px rgba(255, 210, 63, 0.2) inset;
		animation: objective-glow 2.2s ease-in-out infinite;
	}

	.objectives li.done {
		opacity: 0.55;
	}

	.objectives li.done .obj-title::before {
		content: '✨';
		margin-right: 0.25rem;
	}

	.objectives .obj-progress {
		font-variant-numeric: tabular-nums;
		opacity: 0.85;
	}

	.objectives .obj-reward {
		color: #ffd23f;
		font-size: 0.8125rem;
		white-space: nowrap;
	}

	@keyframes objective-glow {
		0%,
		100% {
			box-shadow: 0 0 0 1px rgba(255, 210, 63, 0.2) inset;
		}
		50% {
			box-shadow:
				0 0 0 1px rgba(255, 210, 63, 0.34) inset,
				0 0 10px rgba(255, 210, 63, 0.2);
		}
	}

	@media (prefers-reduced-motion: reduce) {
		.objectives li.next {
			animation: none;
		}
	}
</style>