<script lang="ts">
	// Join panel — magic-link sign-in + first-time display-name claim (ticket
	// 013 surface), extracted from the landing page (ticket 015). The page owns
	// the /api/me session; this component owns the two write flows.
	import { goto } from '$app/navigation';
	import type { MeResponse } from '../api/me/+server';
	import type { SignUpResult } from '#lib/onboarding';

	let {
		me,
		meLoading,
		/** URL-reported sign-in failure (page derives it from ?auth=error). */
		authError,
		onSignedOut
	}: {
		me: MeResponse | null;
		meLoading: boolean;
		authError: string | null;
		onSignedOut: () => void;
	} = $props();

	let signInEmail = $state('');
	let signInBusy = $state(false);
	let signInSent = $state(false);
	let linkError = $state<string | null>(null);

	let signupName = $state('');
	let signupBusy = $state(false);
	let signupError = $state<string | null>(null);

	// Magic-link sign-in: email -> Supabase sends the link -> /auth/confirm.
	async function sendSignInLink() {
		const email = signInEmail.trim();
		if (!email || signInBusy) return;
		signInBusy = true;
		linkError = null;
		try {
			const res = await fetch('/api/auth/signin', {
				method: 'POST',
				headers: { 'content-type': 'application/json' },
				body: JSON.stringify({ email })
			});
			const result = (await res.json()) as { success?: boolean; message?: string };
			if (result.success) signInSent = true;
			else linkError = result.message ?? 'Could not send the sign-in link.';
		} catch {
			linkError = 'Network error — try again.';
		} finally {
			signInBusy = false;
		}
	}

	// First-time users: display name -> sign_up RPC via /api/signup.
	async function signup() {
		const name = signupName.trim();
		if (!name || signupBusy) return;
		signupBusy = true;
		signupError = null;
		try {
			const res = await fetch('/api/signup', {
				method: 'POST',
				headers: { 'content-type': 'application/json' },
				body: JSON.stringify({ display_name: name })
			});
			const result = (await res.json()) as SignUpResult;
			if (result.success && result.home_district_id) {
				await goto(`/canvas/${result.home_district_id}?welcome=1`);
				return;
			}
			signupError = result.message ?? 'Signup failed — try again.';
		} catch {
			signupError = 'Network error — signup not committed. Try again.';
		} finally {
			signupBusy = false;
		}
	}

	async function signOut() {
		await fetch('/api/auth/signout', { method: 'POST' });
		onSignedOut();
	}
</script>

{#if meLoading}
	<h2>Join the city</h2>
	<p class="muted">checking your seat…</p>
{:else if !me?.authenticated}
	<h2>Join the city</h2>
	<p class="muted">Sign in with a magic link. New here? The bank grants starter ink and assigns you a home base.</p>
	{#if signInSent}
		<p class="signup-ok" role="status">Check your email — your sign-in link is on its way.</p>
	{:else}
		<form
			class="signup"
			onsubmit={(e) => {
				e.preventDefault();
				void sendSignInLink();
			}}
		>
			<input
				type="email"
				maxlength="254"
				placeholder="your email"
				value={signInEmail}
				oninput={(e) => (signInEmail = e.currentTarget.value)}
				disabled={signInBusy}
			/>
			<button type="submit" disabled={signInBusy || signInEmail.trim().length === 0}>
				{signInBusy ? 'sending…' : 'Send magic link'}
			</button>
		</form>
	{/if}
{:else if !me.profile}
	<h2>Claim your home base</h2>
	<p class="muted">Signed in as {me.user?.email}. Pick a name — the bank grants starter ink and assigns you a home base.</p>
	<form
		class="signup"
		onsubmit={(e) => {
			e.preventDefault();
			void signup();
		}}
	>
		<input
			type="text"
			maxlength="64"
			placeholder="your name"
			value={signupName}
			oninput={(e) => (signupName = e.currentTarget.value)}
			disabled={signupBusy}
		/>
		<button type="submit" disabled={signupBusy || signupName.trim().length === 0}>
			{signupBusy ? 'claiming…' : 'Claim a home base'}
		</button>
	</form>
{:else}
	<h2>Welcome, {me.profile.display_name}</h2>
	<p class="muted">Signed in as {me.user?.email}.</p>
	<button type="button" class="signout" onclick={() => void signOut()}>sign out</button>
{/if}
{#if authError}
	<p class="signup-error" role="alert">{authError}</p>
{/if}
{#if linkError}
	<p class="signup-error" role="alert">{linkError}</p>
{/if}
{#if signupError}
	<p class="signup-error" role="alert">{signupError}</p>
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

	.signup {
		display: flex;
		gap: 0.5rem;
	}

	.signup input {
		flex: 1;
		min-width: 0;
		font: inherit;
		padding: 0.5rem 0.6rem;
		border-radius: 0.375rem;
		border: none;
		background: rgba(255, 255, 255, 0.9);
		color: #222;
		min-height: 2.5rem; /* mobile touch target */
	}

	.signup button {
		font: inherit;
		font-weight: 600;
		padding: 0.5rem 0.9rem;
		min-height: 2.5rem;
		border-radius: 0.375rem;
		border: none;
		background: #ffd23f;
		color: #222;
		cursor: pointer;
	}

	.signup button:disabled {
		opacity: 0.5;
		cursor: default;
	}

	.signout {
		margin-top: 0.5rem;
		font: inherit;
		font-weight: 600;
		padding: 0.4rem 0.8rem;
		min-height: 2.5rem; /* mobile touch target */
		border-radius: 0.375rem;
		border: none;
		background: rgba(255, 255, 255, 0.9);
		color: #222;
		cursor: pointer;
	}

	.signup-error {
		margin: 0.5rem 0 0;
		font-size: 0.875rem;
		color: #ffb3b3;
	}

	.signup-ok {
		margin: 0.5rem 0 0;
		font-size: 0.9375rem;
		color: #b7f0b1;
	}
</style>