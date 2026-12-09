<script lang="ts">
	// "Ink at work" income dashboard — extracted from the landing page
	// (ticket 015). Reads /api/income once a profile exists; the page owns
	// the /api/me session.
	import type { IncomeSummary } from '#lib/canvas';
	import type { MeResponse } from '../api/me/+server';

	let { me }: { me: MeResponse | null } = $props();

	let income = $state<IncomeSummary | null>(null);
	let incomeLoading = $state(false);

	async function loadIncome() {
		incomeLoading = true;
		try {
			const res = await fetch('/api/income');
			const data = res.ok ? ((await res.json()) as IncomeSummary) : null;
			income = data && data.success ? data : null;
		} catch {
			income = null;
		} finally {
			incomeLoading = false;
		}
	}

	// Load as soon as a signed-in profile is known (was: loadMe callback).
	$effect(() => {
		if (me?.authenticated && me.profile) void loadIncome();
	});
</script>

<h2>Ink at work</h2>
{#if !me?.authenticated || !me.profile}
	<p class="muted">sign in to see your ink at work</p>
{:else}
	{#if incomeLoading}
		<p class="muted">measuring ink…</p>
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
		gap: 0.5rem;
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