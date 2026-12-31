<script lang="ts">
	// App-shell header: full-bleed bar, inner wrapper capped at 1600px.
	// Exposes --header-h globally so page layouts can fill the space below it.
	import type { MeResponse } from '../api/me/+server';

	let {
		me,
		meLoading,
		onSignIn,
		onSignOut,
		/** Drawer wiring is all-or-nothing: either both props or neither. */
		onToggleDrawer,
		drawerOpen
	}: {
		me: MeResponse | null;
		meLoading: boolean;
		onSignIn: () => void;
		onSignOut: () => void;
	} & (
		| { onToggleDrawer?: undefined; drawerOpen?: undefined }
		| { onToggleDrawer: () => void; drawerOpen: boolean }
	) = $props();
</script>

<header class="app-header">
	<div class="bar">
		<a class="wordmark" href="/">Pantown</a>
		<div class="account">
			{#if onToggleDrawer}
				<button
					type="button"
					id="drawer-toggle"
					class="account-btn drawer-toggle"
					aria-label="menu"
					aria-controls="drawer"
					aria-expanded={drawerOpen}
					onclick={onToggleDrawer}
				>
					{drawerOpen ? 'close' : 'menu'}
				</button>
			{:else}
				{#if meLoading}
					<span class="user" aria-hidden="true">…</span>
				{:else if me?.authenticated}
					<span class="user">{me.profile?.display_name ?? me.user?.email ?? 'you'}</span>
					<button type="button" class="account-btn" onclick={onSignOut}>sign out</button>
				{:else}
					<button type="button" class="account-btn signin" onclick={onSignIn}>Sign in</button>
				{/if}
			{/if}
		</div>
	</div>
</header>

<style>
	/* Mobile-first: full-bleed bar; the inner wrapper scales up, never wider
	   than 1600px (design brief §1). */
	/* Single source of truth for the bar's height — pages subtract it via
	   calc(100dvh - var(--header-h)). Keep in sync with .bar padding. */
	:global(html) {
		--header-h: 3.25rem;
	}

	.app-header {
		width: 100%;
		background: rgba(0, 0, 0, 0.35);
		color: #fff;
	}

	.bar {
		max-width: 1600px;
		margin: 0 auto;
		padding: var(--space-1) var(--space-2);
		display: flex;
		align-items: center;
		justify-content: space-between;
		gap: var(--space-2);
	}

	.wordmark {
		font-weight: 700;
		font-size: 1.125rem;
		letter-spacing: 0.02em;
		color: inherit;
		text-decoration: none;
	}

	.account {
		display: flex;
		align-items: center;
		gap: var(--space-1);
		min-width: 0;
	}

	.user {
		font-size: 0.875rem;
		opacity: 0.85;
		overflow: hidden;
		text-overflow: ellipsis;
		white-space: nowrap;
	}

	.account-btn {
		font: inherit;
		font-size: 0.875rem;
		font-weight: 600;
		padding: 0.4rem 0.8rem;
		min-height: 2.5rem; /* mobile touch target */
		border-radius: 0.375rem;
		border: none;
		background: rgba(255, 255, 255, 0.9);
		color: #222;
		cursor: pointer;
	}

	.signin {
		background: #ffd23f;
	}

	.drawer-toggle {
		background: rgba(255, 255, 255, 0.15);
		color: #fff;
	}
</style>
