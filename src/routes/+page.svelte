<script lang="ts">
	// City landing shell: owns the /api/me session; the join/auth surface,
	// encounters feed, income dashboard and district list live in
	// ./_components (ticket 015).
	import { onMount } from 'svelte';
	import { page } from '$app/state';

	import type { MeResponse } from './api/me/+server';
	import AuthPanel from './_components/AuthPanel.svelte';
	import DistrictList from './_components/DistrictList.svelte';
	import EncounterFeed from './_components/EncounterFeed.svelte';
	import IncomePanel from './_components/IncomePanel.svelte';

	// Session state (ticket 013): who is signed in, and do they have a profile
	// yet? Signed-out visitors get the magic-link form; signed-in users without
	// a profile get the display-name step (sign_up RPC); everyone else sees
	// their income dashboard.
	let me = $state<MeResponse | null>(null);
	let meLoading = $state(true);

	// Magic-link failure banner, straight off the redirect URL. Handles both our
	// own `?auth=` flag from /auth/confirm and GoTrue's raw `?error_code=` params
	// when it redirects straight to the site root.
	let authError = $derived.by(() => {
		const flag = page.url.searchParams.get('auth');
		const code = page.url.searchParams.get('error_code');
		if (code === 'otp_expired' || flag === 'expired') {
			return 'That sign-in link has expired or was already used — request a new one.';
		}
		if (code || flag === 'error') {
			return 'That sign-in link is invalid — request a new one.';
		}
		return null;
	});

	onMount(() => {
		void loadMe();
	});

	async function loadMe() {
		try {
			const res = await fetch('/api/me');
			me = res.ok ? ((await res.json()) as MeResponse) : null;
		} catch {
			me = null;
		} finally {
			meLoading = false;
		}
	}

	function onSignedOut() {
		me = { authenticated: false, user: null, profile: null };
	}
</script>

<svelte:head>
	<title>The Faucet — city of ink</title>
</svelte:head>

<main>
	<h1>The Faucet</h1>
	<p>city of ink.</p>

	<section class="panel" aria-label="join">
		<AuthPanel {me} {meLoading} {authError} onSignedOut={onSignedOut} />
	</section>

	<section class="panel" aria-label="encounters">
		<EncounterFeed />
	</section>

	<section class="panel" aria-label="ink at work">
		<IncomePanel {me} />
	</section>

	<nav aria-label="districts">
		<DistrictList />
	</nav>

	<footer class="admin-foot">
		<!-- Gated server-side on the session (ticket 013). -->
		<a href="/admin">admin</a>
	</footer>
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

	section.panel,
	nav {
		margin-top: 1.5rem;
		text-align: left;
		width: 100%;
		max-width: 24rem;
	}

	.panel {
		background: rgba(0, 0, 0, 0.25);
		border-radius: 0.5rem;
		padding: 0.75rem 1rem;
	}

	.admin-foot {
		margin-top: 1.5rem;
		width: 100%;
		max-width: 24rem;
		text-align: right;
	}

	.admin-foot a {
		color: rgba(255, 255, 255, 0.5);
		font-size: 0.75rem;
		text-decoration: none;
	}

	@media (min-width: 48rem) {
		h1 {
			font-size: 3rem;
		}

		p {
			font-size: 1.5rem;
		}

		/* Tablet and up: income dashboard beside the district list. */
		main {
			flex-direction: row;
			flex-wrap: wrap;
			align-items: flex-start;
			justify-content: center;
			gap: 2rem;
			padding-top: 15vh;
		}

		h1,
		main > p {
			width: 100%;
		}

		section.panel,
		nav {
			margin-top: 0.5rem;
		}
	}
</style>