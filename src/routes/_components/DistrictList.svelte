<script lang="ts">
	import { onMount } from 'svelte';
	// District list with claim-state badges — extracted from the landing page
	// (ticket 015). Owns its fetch; rows carry claim_state from the API.
	let districts = $state<{
		id: string;
		name: string;
		size: number;
		claim_state: 'unclaimed' | 'pending' | 'auction' | 'resolved' | 'failed';
		owner_profile_id: string | null;
	}[]>([]);
	let loaded = $state(false);

	// Mounts with the page — same timing as before extraction (and SSR-safe:
	// relative-URL fetches must not run eagerly during SSR).
	onMount(() => {
		void fetch('/api/districts')
			.then((r) => (r.ok ? r.json() : []))
			.then((rows) => {
				districts = rows;
				loaded = true;
			})
			.catch(() => {
				loaded = true;
			});
	});
</script>

<h2>Districts</h2>
{#if !loaded}
	<p class="muted">loading…</p>
{:else if districts.length === 0}
	<p class="muted">no districts yet</p>
{:else}
	<ul>
		{#each districts as district (district.id)}
			<li>
				<a href="/canvas/{district.id}">{district.name}</a>
				<span class="badges">
					<span class="muted">{district.size}×{district.size}</span>
					{#if district.owner_profile_id}
						<span class="badge owned">owned</span>
					{:else if district.claim_state === 'auction'}
						<span class="badge auction">auction</span>
					{:else if district.claim_state === 'pending'}
						<span class="badge pending">claim pending</span>
					{:else}
						<span class="badge open">unclaimed</span>
					{/if}
				</span>
			</li>
		{/each}
	</ul>
{/if}

<style>
	h2 {
		font-size: 1rem;
		text-transform: uppercase;
		letter-spacing: 0.08em;
		opacity: 0.7;
		margin: 0 0 0.5rem;
	}

	p {
		margin: 0;
	}

	.muted {
		opacity: 0.65;
		font-size: 0.875rem;
	}

	ul {
		list-style: none;
		padding: 0;
		margin: 0;
		display: flex;
		flex-direction: column;
		gap: 0.5rem;
	}

	li {
		display: flex;
		justify-content: space-between;
		align-items: baseline;
		background: rgba(0, 0, 0, 0.25);
		border-radius: 0.5rem;
		padding: 0.75rem 1rem;
	}

	a {
		color: #fff;
		font-weight: 600;
		text-decoration: none;
	}

	.badges {
		display: flex;
		align-items: center;
		gap: 0.4rem;
	}

	.badge {
		font-size: 0.6875rem;
		text-transform: uppercase;
		letter-spacing: 0.06em;
		padding: 0.15rem 0.45rem;
		border-radius: 999px;
		white-space: nowrap;
	}

	.badge.owned {
		background: rgba(122, 199, 79, 0.25);
		color: #b7f0b1;
	}

	.badge.auction {
		background: rgba(255, 210, 63, 0.25);
		color: #ffd23f;
	}

	.badge.pending {
		background: rgba(158, 203, 255, 0.2);
		color: #9ecbff;
	}

	.badge.open {
		background: rgba(255, 255, 255, 0.12);
		opacity: 0.75;
	}
</style>