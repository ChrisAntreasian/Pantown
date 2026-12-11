<script lang="ts">
	// City landing shell: owns the /api/me session; app-shell header and the
	// right slide-in drawer (ticket 020 — Ink at Work, Encounters and Favorite
	// districts live there now) plus the join/auth surface and hex plane map.
	import { onMount } from 'svelte';
	import { page } from '$app/state';

	import type { MeResponse } from './api/me/+server';
	import AuthPanel from './_components/AuthPanel.svelte';
	import Drawer from './_components/Drawer.svelte';
	import HeaderShell from './_components/HeaderShell.svelte';
	import HexPlane from './_components/HexPlane.svelte';

	// Session state (ticket 013): who is signed in, and do they have a profile
	// yet? Signed-out visitors get the magic-link form; signed-in users without
	// a profile get the display-name step (sign_up RPC); everyone else sees
	// their income dashboard.
	let me = $state<MeResponse | null>(null);
	let meLoading = $state(true);

	// The welcome block is gone (ticket 016 / design brief §1): the join/auth
	// surface is reachable via the header's Sign in button, and opens itself for
	// signed-in users who still need to claim a home base.
	let showAuth = $state(false);

	// Right slide-in drawer (ticket 020): collapsed by default; the header
	// toggle and the collapsed edge tab flip it.
	let drawerOpen = $state(false);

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
		if (me?.authenticated && !me.profile) showAuth = true;
	}

	function onSignedOut() {
		me = { authenticated: false, user: null, profile: null };
		showAuth = false;
	}

	function openAuth() {
		showAuth = true;
	}

	async function signOut() {
		await fetch('/api/auth/signout', { method: 'POST' });
		onSignedOut();
	}
</script>

<svelte:head>
	<title>Pantown — city of ink</title>
</svelte:head>

<HeaderShell
	{me}
	{meLoading}
	onSignIn={openAuth}
	onSignOut={signOut}
	onToggleDrawer={() => (drawerOpen = !drawerOpen)}
	{drawerOpen}
/>

<main>
	{#if authError}
		<p class="banner error" role="alert">{authError}</p>
	{/if}

	{#if showAuth}
		<section class="panel" aria-label="join">
			<AuthPanel {me} {meLoading} onSignedOut={onSignedOut} />
		</section>
	{/if}

	<nav class="plane" aria-label="city map">
		<HexPlane />
	</nav>

	<Drawer bind:open={drawerOpen} {me} />

	<footer class="admin-foot">
		<!-- Gated server-side on the session (ticket 013). -->
		<a href="/admin">admin</a>
	</footer>
</main>

<style>
	/* Mobile-first: base styles are the phone layout; min-width queries scale up. */
	main {
		min-height: calc(100dvh - var(--header-h, 3.25rem));
		display: flex;
		flex-direction: column;
		align-items: center;
		justify-content: center;
		gap: var(--space-1);
		padding: var(--space-2);
		text-align: center;
		background: #808080; /* middle grey — the canvas base tone (concept.md §2.11) */
		color: #fff;
	}

	.banner {
		margin: 0;
		width: 100%;
		max-width: 24rem;
		text-align: left;
	}

	.banner.error {
		font-size: 0.875rem;
		color: #ffb3b3;
	}

	section.panel,
	nav {
		text-align: left;
		width: 100%;
		max-width: 24rem;
	}

	/* The plane is the star of the page (design §3): full-bleed on phones,
	   generous but bounded on larger screens. */
	nav.plane {
		max-width: 72rem;
		height: 70dvh;
		border-radius: 0.5rem;
		overflow: hidden;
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
		/* Tablet and up: the plane gets more height; side panels live in the
		   right drawer now (ticket 020). */
		main {
			flex-direction: row;
			flex-wrap: wrap;
			align-items: flex-start;
			justify-content: center;
			gap: var(--space-4);
			padding-top: 8vh;
		}

		nav.plane {
			height: 80dvh;
		}

		.banner {
			width: 100%;
		}
	}
</style>
