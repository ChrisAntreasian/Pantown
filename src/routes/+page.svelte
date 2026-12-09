<script lang="ts">
	import { onMount } from 'svelte';
	import { goto } from '$app/navigation';
	import type { IncomeSummary, ProfileInfo } from '#lib/canvas';
	import type { SignUpResult } from '#lib/onboarding';
	import {
		bossStatusLine,
		describeCheckResult,
		encounterStateLabel,
		requirementLines,
		type CheckEncounterResult,
		type EncounterFeedItem
	} from '#lib/encounters';

	// Landing page: district list (canvas viewer entry) + the "ink at work"
	// income dashboard (ticket 005 task 4) + signup (ticket 006 — new players
	// land in a generated home base with starter ink and objectives).
	// District rows carry claim_state so the list shows claim/auction badges.
	let districts = $state<{
		id: string;
		name: string;
		size: number;
		claim_state: 'unclaimed' | 'pending' | 'auction' | 'resolved' | 'failed';
		owner_profile_id: string | null;
	}[]>([]);
	let loaded = $state(false);

	// Signup (ticket 006): display name -> sign_up RPC via /api/signup.
	let signupName = $state('');
	let signupBusy = $state(false);
	let signupError = $state<string | null>(null);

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
				// Land the new player in their home base, welcomed + pointed
				// at the first objective (ticket 006 task 2).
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

	// Income dashboard — dev-actor picker until auth lands (ticket 006),
	// same pattern as the canvas viewer.
	let profiles = $state<ProfileInfo[]>([]);
	let selectedProfile = $state('');
	let income = $state<IncomeSummary | null>(null);
	let incomeLoading = $state(false);

	onMount(() => {
		fetch('/api/districts')
			.then((r) => (r.ok ? r.json() : []))
			.then((rows) => {
				districts = rows;
				loaded = true;
			})
			.catch(() => {
				loaded = true;
			});
		fetch('/api/profiles')
			.then((r) => (r.ok ? r.json() : []))
			.then((rows: ProfileInfo[]) => {
				profiles = rows;
				if (rows.length > 0) selectProfile(rows[0].id);
			})
			.catch(() => {});
		loadEncounters();
	});

	// Encounters (ticket 008): feed from /api/encounters (scheduled/active +
	// recently settled). The "check" button triggers server-side commission
	// detection; the sweep settles the rest. Nothing is decided client-side.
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

	function selectProfile(id: string) {
		selectedProfile = id;
		income = null;
		incomeLoading = true;
		fetch(`/api/income/${id}`)
			.then((r) => (r.ok ? r.json() : null))
			.then((data: IncomeSummary | null) => {
				income = data && data.success ? data : null;
				incomeLoading = false;
			})
			.catch(() => {
				incomeLoading = false;
			});
	}
</script>

<svelte:head>
	<title>The Faucet — city of ink</title>
</svelte:head>

<main>
	<h1>The Faucet</h1>
	<p>city of ink.</p>

	<section class="panel" aria-label="join">
		<h2>Join the city</h2>
		<p class="muted">Pick a name. The bank grants starter ink and assigns you a home base.</p>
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
							<!-- Boss event (ticket 009): telegraphed adversary banner —
							     countdown while scheduled, live warning while active,
							     aftermath summary once resolved. Server is the authority. -->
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
		{#if profiles.length === 0}
			<p class="muted">no players yet</p>
		{:else}
			<label class="picker">
				<span class="muted">player</span>
				<select onchange={(e) => selectProfile(e.currentTarget.value)}>
					{#each profiles as profile (profile.id)}
						<option value={profile.id} selected={profile.id === selectedProfile}>
							{profile.display_name}
						</option>
					{/each}
				</select>
			</label>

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
		<!-- Admin dashboard (ticket 010): gated server-side; the link carries
		     the selected dev actor so admins land authenticated-by-picker. -->
		<a href={selectedProfile ? `/admin?actor=${selectedProfile}` : '/admin'}>admin</a>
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

	.picker {
		display: flex;
		flex-direction: column;
		gap: 0.25rem;
		margin-bottom: 0.75rem;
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

	.picker select {
		font: inherit;
		padding: 0.375rem 0.5rem;
		border-radius: 0.375rem;
		border: none;
		background: rgba(255, 255, 255, 0.9);
		color: #222;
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

	/* Encounters (ticket 008) */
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

	/* Boss events (ticket 009) — dramatic adversary banner. Base styles are
	   the phone layout; the middle-grey page makes black/white accents read. */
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