<script lang="ts">
	import { onMount } from 'svelte';
	import type { DistrictInfo } from '#lib/canvas';

	// Landing page lists districts so the canvas viewer is reachable.
	let districts = $state<DistrictInfo[]>([]);
	let loaded = $state(false);

	onMount(() => {
		fetch('/api/districts')
			.then((r) => (r.ok ? r.json() : []))
			.then((rows: DistrictInfo[]) => {
				districts = rows;
				loaded = true;
			})
			.catch(() => {
				loaded = true;
			});
	});
</script>

<svelte:head>
	<title>The Faucet — city of ink</title>
</svelte:head>

<main>
	<h1>The Faucet</h1>
	<p>city of ink.</p>

	<nav aria-label="districts">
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
						<span class="muted">{district.size}×{district.size}</span>
					</li>
			{/each}
		</ul>
		{/if}
	</nav>
</main>

<style>
	/* Mobile-first: base styles are the phone layout; min-width queries scale up. */
	main {
		min-height: 100dvh;
		display: flex;
		flex-direction: column;
		align-items: center;
		justify-content: center;
		gap: 0.5rem;
		padding: 1rem;
		text-align: center;
		font-family: system-ui, -apple-system, sans-serif;
		background: #808080; /* middle grey — the canvas base tone (concept.md §2.11) */
		color: #fff;
	}

	h1 {
		font-size: 2rem;
		margin: 0;
	}

	p {
		font-size: 1.125rem;
		margin: 0;
		opacity: 0.85;
	}

	nav {
		margin-top: 1.5rem;
		text-align: left;
		width: 100%;
		max-width: 24rem;
	}

	nav h2 {
		font-size: 1rem;
		text-transform: uppercase;
		letter-spacing: 0.08em;
		opacity: 0.7;
	}

	nav ul {
		list-style: none;
		padding: 0;
		margin: 0;
		display: flex;
		flex-direction: column;
		gap: 0.5rem;
	}

	nav li {
		display: flex;
		justify-content: space-between;
		align-items: baseline;
		background: rgba(0, 0, 0, 0.25);
		border-radius: 0.5rem;
		padding: 0.75rem 1rem;
	}

	nav a {
		color: #fff;
		font-weight: 600;
		text-decoration: none;
	}

	.muted {
		opacity: 0.65;
		font-size: 0.875rem;
	}

	@media (min-width: 48rem) {
		h1 {
			font-size: 3rem;
		}

		p {
			font-size: 1.5rem;
		}
	}
</style>