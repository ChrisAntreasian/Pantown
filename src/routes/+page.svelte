<script lang="ts">
	import { onMount } from 'svelte';
	import { goto } from '$app/navigation';
	import { page } from '$app/state';
	import type { IncomeSummary } from '#lib/canvas';
	import type { MeResponse } from './api/me/+server';
	import type { SignUpResult } from '#lib/onboarding';
	import {
		bossStatusLine,
		describeCheckResult,
		encounterStateLabel,
		requirementLines,
		type CheckEncounterResult,
		type EncounterFeedItem
	} from '#lib/encounters';

	// District rows carry claim_state so the list shows claim/auction badges.
	let districts = $state<{
		id: string;
		name: string;
		size: number;
		claim_state: 'unclaimed' | 'pending' | 'auction' | 'resolved' | 'failed';
		owner_profile_id: string | null;
	}[]>([]);
	let loaded = $state(false);

	// Session state (ticket 013): who is signed in, and do they have a profile
	// yet? Signed-out visitors get the magic-link form; signed-in users without
	// a profile get the display-name step (sign_up RPC); everyone else sees
	// their income dashboard.
	let me = $state<MeResponse | null>(null);
	let meLoading = $state(true);

	let signInEmail = $state('');
	let signInBusy = $state(false);
	let signInSent = $state(false);
	let authError = $state<string | null>(null);

	let signupName = $state('');
	let signupBusy = $state(false);
	let signupError = $state<string | null>(null);

	let income = $state<IncomeSummary | null>(null);
	let incomeLoading = $state(false);

	async function loadMe() {
		try {
			const res = await fetch('/api/me');
			me = res.ok ? ((await res.json()) as MeResponse) : null;
			if (me?.authenticated && me.profile) void loadIncome();
		} catch {
			me = null;
		} finally {
			meLoading = false;
		}
	}

	onMount(() => {
		if (page.url.searchParams.get('auth') === 'error') {
			authError = 'That sign-in link is invalid or expired — request a new one.';
		}
		void loadMe();
		fetch('/api/districts')
			.then((r) => (r.ok ? r.json() : []))
			.then((rows) => {
				districts = rows;
				loaded = true;
			})
			.catch(() => {
				loaded = true;
			});
		loadEncounters();
	});

	// Magic-link sign-in: email -> Supabase sends the link -> /auth/confirm.
	async function sendSignInLink() {
		const email = signInEmail.trim();
		if (!email || signInBusy) return;
		signInBusy = true;
		authError = null;
		try {
			const res = await fetch('/api/auth/signin', {
				method: 'POST',
				headers: { 'content-type': 'application/json' },
				body: JSON.stringify({ email })
			});
			const result = (await res.json()) as { success?: boolean; message?: string };
			if (result.success) signInSent = true;
			else authError = result.message ?? 'Could not send the sign-in link.';
		} catch {
			authError = 'Network error — try again.';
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
		me = { authenticated: false, user: null, profile: null };
		income = null;
		signInSent = false;
	}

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

	// Encounters feed from /api/encounters; "check" triggers server-side
	// commission detection. Nothing is decided client-side.
	let encounters = $state<EncounterFeedItem[]>([]);
	let checkingId = $state<string | null>(null);
	let checkFeedback = $state<Record<string, string | null>>({});

	function loadEncounters() {
		fetch('/api/encounters')
			.then((r) => (r.ok ? r.json() : null))
			.then((data) => {
				encounters = data && data.success ? (data.encounters ?? []) : [];
			})
			.catch(() => {});
	}

	async function checkEncounter(id: string) {
		if (checkingId) return;
		checkingId = id;
		checkFeedback[id] = null;
		try {
			const res = await fetch(`/api/encounters/${id}/check`, { method: 'POST' });
			const result = (await res.json()) as CheckEncounterResult;
			checkFeedback[id] =
				describeCheckResult(result) ??
				(result.success ? null : (result.message ?? 'Check failed — try again.'));
			if (result.success) loadEncounters(); // state/progress may have changed
		} catch {
			checkFeedback[id] = 'Network error — try again.';
		} finally {
			checkingId = null;
		}
	}

</script>

<svelte:head>
	<title>The Faucet — city of ink</title>
</svelte:head>

<main>
	<h1>The Faucet</h1>
	<p>city of ink.</p>

	<section class="panel" aria-label="join">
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
			<button type="button" class="enc-check" onclick={() => void signOut()}>sign out</button>
		{/if}
		{#if authError}
			<p class="signup-error" role="alert">{authError}</p>
		{/if}
		{#if signupError}
			<p class="signup-error" role="alert">{signupError}</p>
		{/if}
	</section>

	<section class="panel" aria-label="encounters">
		<h2>Encounters</h2>
		{#if encounters.length === 0}
			<p class="muted">nothing on the calendar yet</p>
		{:else}
			<ul class="enc-list">
				{#each encounters as enc (enc.id)}
					<li class="enc">
						<div class="enc-head">
							<strong>{enc.announcement ?? enc.type}</strong>
							<span class="badge enc-state {enc.state}">{encounterStateLabel(enc.state)}</span>
						</div>
						<div class="muted">{#each enc.districts as d (d.id)}<a href="/canvas/{d.id}">{d.name}</a>{/each}</div>
						{#if enc.state === 'scheduled'}
							<p class="muted">starts {new Date(enc.starts_at).toLocaleDateString()}</p>
						{/if}
						{#if enc.commission?.valid}
							<ul class="enc-reqs">
								{#each requirementLines(enc.commission) as line (line)}
									<li>{line}</li>
								{/each}
							</ul>
							<p class="muted enc-reward">
								Reward {enc.commission.reward?.ink ?? 0} ink +
								{enc.commission.reward?.tokens ?? 0} tokens —
								{enc.commission.payout === 'owner'
									? 'goes to the district owner'
									: 'split among all contributors'}.
							</p>
							{#if enc.state === 'active'}
								<button
									type="button"
									class="enc-check"
									disabled={checkingId !== null}
									onclick={() => void checkEncounter(enc.id)}
								>
									{checkingId === enc.id ? 'checking…' : 'Check pattern'}
								</button>
							{/if}
							{#if checkFeedback[enc.id]}
								<p class="enc-feedback" role="status">{checkFeedback[enc.id]}</p>
							{/if}
						{:else if enc.commission && !enc.commission.valid}
							<p class="enc-feedback" role="alert">{enc.commission.message ?? 'Pattern spec invalid.'}</p>
						{:else if enc.boss}
							<!-- Telegraphed adversary banner: countdown, live warning, aftermath. -->
							<div class="boss-banner" class:boss-live={enc.state === 'active'}>
								{#if enc.boss.valid}
									<p class="boss-status">{bossStatusLine(enc)}</p>
									{#if enc.boss.stakes}
										<p class="boss-stakes">Stakes: {enc.boss.stakes}</p>
									{/if}
								{:else}
									<p class="enc-feedback" role="alert">{enc.boss.message ?? 'Boss spec invalid.'}</p>
								{/if}
							</div>
						{/if}
					</li>
				{/each}
			</ul>
		{/if}
	</section>

	<section class="panel" aria-label="ink at work">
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
	</section>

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

	/* Encounters */
	.enc-list {
		list-style: none;
		padding: 0;
		margin: 0;
		display: flex;
		flex-direction: column;
		gap: 0.75rem;
	}

	.enc {
		background: rgba(0, 0, 0, 0.2);
		border-radius: 0.375rem;
		padding: 0.6rem 0.75rem;
	}

	.enc-head {
		display: flex;
		justify-content: space-between;
		align-items: baseline;
		gap: 0.5rem;
	}

	.enc a {
		color: #fff;
	}

	.badge.enc-state.active {
		background: rgba(255, 210, 63, 0.25);
		color: #ffd23f;
	}

	.badge.enc-state.scheduled {
		background: rgba(158, 203, 255, 0.2);
		color: #9ecbff;
	}

	.badge.enc-state.completed {
		background: rgba(122, 199, 79, 0.25);
		color: #b7f0b1;
	}

	.badge.enc-state.expired,
	.badge.enc-state.cancelled,
	.badge.enc-state.failed {
		background: rgba(255, 255, 255, 0.12);
		opacity: 0.75;
	}

	.enc-reqs {
		margin: 0.4rem 0 0;
		padding-left: 1.1rem;
		font-size: 0.9375rem;
	}

	.enc-reward {
		margin: 0.35rem 0 0;
	}

	.enc-check {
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

	.enc-check:disabled {
		opacity: 0.5;
		cursor: default;
	}

	.enc-feedback {
		margin: 0.5rem 0 0;
		font-size: 0.875rem;
		color: #ffd23f;
	}

	/* Boss events — adversary banner. Base styles are the phone layout. */
	.boss-banner {
		margin-top: 0.5rem;
		padding: 0.5rem 0.75rem;
		border-radius: 0.375rem;
		border: 1px solid rgba(255, 255, 255, 0.35);
		background: #000;
		color: #fff;
	}

	.boss-banner.boss-live {
		border-color: #fff;
		box-shadow: 0 0 0 2px rgba(255, 255, 255, 0.35);
		animation: boss-pulse 2s ease-in-out infinite;
	}

	.boss-status {
		margin: 0;
		font-weight: 600;
	}

	.boss-stakes {
		margin: 0.35rem 0 0;
		font-size: 0.875rem;
		opacity: 0.85;
	}

	@keyframes boss-pulse {
		0%,
		100% {
			box-shadow: 0 0 0 2px rgba(255, 255, 255, 0.35);
		}
		50% {
			box-shadow: 0 0 0 4px rgba(255, 255, 255, 0.15);
		}
	}

	@media (prefers-reduced-motion: reduce) {
		.boss-banner.boss-live {
			animation: none;
		}
	}

	.muted {
		opacity: 0.65;
		font-size: 0.875rem;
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