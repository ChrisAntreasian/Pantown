<script lang="ts">
	// "Ink at work" income dashboard (ticket 015). Reads /api/income once the
	// drawer section is active and a profile exists.
	import type { IncomeSummary } from '#lib/canvas';
	import type { MeResponse } from '../api/me/+server';
	import { loadJson } from '#lib/loadJson';

	let {
		me,
		/** Sections stay idle until the drawer has been opened once. */
		active = true
	}: {
		me: MeResponse | null;
		active?: boolean;
	} = $props();

	let income = $state<IncomeSummary | null>(null);
	let incomeLoading = $state(false);
	let loadError = $state(false);

	async function loadIncome() {
		incomeLoading = true;
		loadError = false;
		const data = await loadJson<IncomeSummary>('/api/income');
		// Error state stays distinct from "no income data" (CR PR #8).
		if (data) {
			income = data;
		} else {
			loadError = true;
		}
		incomeLoading = false;
	}

	$effect(() => {
		if (!active) return;
		if (me?.authenticated && me.profile) void loadIncome();
	});
</script>

<h2>Ink at work</h2>
{#if !me?.authenticated || !me.profile}
	<p class="muted">sign in to see your ink at work</p>
{:else}
	{#if incomeLoading}
		<p class="muted">measuring ink…</p>
	{:else if loadError}
		<p class="error-text" role="alert">couldn't load your income</p>
		<button type="button" class="retry" onclick={() => void loadIncome()}>retry</button>
	{:else if !income}
		<p class="muted">no income data</p>
	{:else}
		<dl class="stats">
			<div>
				<dt>deployed ink</dt>
				<dd>{income.deployed_pixels ?? 0} px · {income.deployed_value ?? 0} value</dd>
			</div>
			<div>
				<dt>estimated rent / day</dt>
				<dd>{income.estimated_rent_per_day ?? 0} tokens</dd>
			</div>
			<div>
				<dt>rent earned so far</dt>
				<dd>{income.lifetime_rent_tokens ?? 0} tokens</dd>
			</div>
		</dl>

		{#if (income.recent_rent?.length ?? 0) > 0}
			<h3 class="muted">recent rent</h3>
			<ul class="rent-list">
				{#each income.recent_rent ?? [] as entry (entry.id)}
					<li>
						<span class="amount">+{entry.amount}</span>
						<span class="muted when">{new Date(entry.created_at).toLocaleDateString()}</span>
					</li>
				{/each}
			</ul>
		{:else}
			<p class="muted">no rent paid yet — deploy ink to start earning</p>
		{/if}
	{/if}
{/if}

<style>
	h2 {
		font-size: 1rem;
		text-transform: uppercase;
		letter-spacing: 0.08em;
		opacity: 0.7;
		margin: 0 0 0.5rem;
	}

	h3 {
		font-size: 0.8125rem;
		text-transform: uppercase;
		letter-spacing: 0.08em;
		margin: 0.75rem 0 0.25rem;
	}

	p {
		margin: 0;
	}

	.muted {
		opacity: 0.65;
		font-size: 0.875rem;
	}

	.error-text {
		font-size: 0.875rem;
		color: #ffb3b3;
	}

	.retry {
		font: inherit;
		font-size: 0.8125rem;
		margin-top: 0.25rem;
		padding: 0.5rem 0.75rem;
		min-height: 2.5rem;
		border: 1px solid rgba(255, 255, 255, 0.3);
		border-radius: 0.375rem;
		background: transparent;
		color: inherit;
		cursor: pointer;
	}

	.stats {
		margin: 0;
		display: flex;
		flex-direction: column;
		gap: 0.375rem;
	}

	.stats div {
		display: flex;
		justify-content: space-between;
		align-items: baseline;
		gap: var(--space-2);
	}

	.stats dt {
		opacity: 0.7;
		font-size: 0.875rem;
	}

	.stats dd {
		margin: 0;
		font-weight: 600;
		font-variant-numeric: tabular-nums;
	}

	.rent-list {
		list-style: none;
		padding: 0;
		margin: 0;
		display: flex;
		flex-direction: column;
		gap: 0.25rem;
	}

	.rent-list li {
		display: flex;
		justify-content: space-between;
		align-items: baseline;
		font-size: 0.9375rem;
	}

	.rent-list .amount {
		color: #b7f0b1;
		font-weight: 600;
		font-variant-numeric: tabular-nums;
	}
</style>
