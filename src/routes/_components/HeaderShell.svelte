<script lang="ts">
	// App-shell header (ticket 016, design brief §1): full-bleed bar, inner
	// wrapper capped at 1600px. Wordmark left; signed-in user name (or a Sign
	// in button) right. The page owns the /api/me session (same pattern as
	// AuthPanel) and passes it in; sign-in opens the page's AuthPanel, sign-out
	// calls the existing /api/auth/signout endpoint.
	import type { MeResponse } from '../api/me/+server';

	let {
		me,
		onSignIn,
		onSignOut
	}: {
		me: MeResponse | null;
		onSignIn: () => void;
		onSignOut: () => void;
	} = $props();
</script>

<header class="app-header">
	<div class="bar">
		<a class="wordmark" href="/">Pantown</a>
		<div class="account">
			{#if me?.authenticated}
				<span class="user">{me.profile?.display_name ?? me.user?.email ?? 'you'}</span>
				<button type="button" class="account-btn" onclick={onSignOut}>sign out</button>
			{:else}
				<button type="button" class="account-btn signin" onclick={onSignIn}>Sign in</button>
			{/if}
		</div>
	</div>
</header>

<style>
	/* Mobile-first: full-bleed bar; the inner wrapper scales up, never wider
	   than 1600px (design brief §1). */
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
</style>