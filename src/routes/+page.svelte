<svelte:head>
	<title>The Faucet — city of ink</title>
</svelte:head>

<main>
	<h1>The Faucet</h1>
	<p>city of ink. Coming soon.</p>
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

	@media (min-width: 48rem) {
		h1 {
			font-size: 3rem;
		}

		p {
			font-size: 1.5rem;
		}
	}
</style>