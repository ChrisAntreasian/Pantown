<script lang="ts">
	// District viewer shell: session identity, onboarding and banner state;
	// district data + tile polling live in districtFeed.svelte.ts, UI in
	// ./_components (ticket 015). All writes go through /api routes ->
	// place_pixel / reclaim_pixel RPCs; tile updates arrive by polling.
	import { onMount } from 'svelte';
	import { page } from '$app/state';
	import { PALETTE, cellFromPoint, cellKey } from '#lib/canvas';
	import type { MeResponse } from '../../api/me/+server';
	import {
		rewardSummary,
		type CheckObjectivesResult,
		type ObjectiveReward,
		type OnboardingState
	} from '#lib/onboarding';
	import { ownerLabel } from '#lib/claims';
	import CellActions from './_components/CellActions.svelte';
	import ClaimsPanel from './_components/ClaimsPanel.svelte';
	import { DistrictFeed, POLL_MS } from './_components/districtFeed.svelte';
	import HomeBar from './_components/HomeBar.svelte';
	import Palette from './_components/Palette.svelte';
	import TileView from './_components/TileView.svelte';

	let districtId = $derived(page.params.id ?? '');
	const feed = new DistrictFeed(() => districtId);

	// Session identity (ticket 013): from /api/me — no picker, no localStorage.
	let me = $state<MeResponse | null>(null);
	let actorId = $derived(me?.profile?.id ?? null);
	let actorName = $derived(me?.profile?.display_name ?? null);

	// home base & onboarding
	let onboarding = $state<OnboardingState | null>(null);
	let welcomeDismissed = $state(false);
	let welcome = $derived(page.url.searchParams.get('welcome') === '1' && !welcomeDismissed);
	let isHomeDistrict = $derived(
		Boolean(onboarding?.home_district && onboarding.home_district.id === districtId)
	);
	let homeElsewhere = $derived(
		Boolean(onboarding?.home_district && onboarding.home_district.id !== districtId)
	);

	// interaction state
	let selectedColor = $state<string>(PALETTE[0]);
	let pending = $state<{ x: number; y: number } | null>(null);
	let banner = $state<
		| {
				kind: 'error' | 'ok';
				text: string;
				/** Rich reward callout for objective-complete moments. */
				rewards?: ObjectiveReward[];
				/** Keyed animation token for repeated notices with the same text. */
				seq: number;
		  }
		| null
	>(null);
	let bannerTimer: ReturnType<typeof setTimeout> | null = null;
	let bannerSeq = 0;
	let lastCommittedCell = $state<{ x: number; y: number } | null>(null);
	let lastCommittedToken = $state(0);

	let pendingPixel = $derived(
		pending ? (feed.pixelMap.get(cellKey(pending.x, pending.y)) ?? null) : null
	);
	let pendingOwnerName = $derived(pendingPixel ? ownerLabel(pendingPixel.owner_profile_id, feed.claims) : null);

	onMount(() => {
		void loadMe();
		const stopPolling = feed.start();
		return () => {
			stopPolling();
			if (bannerTimer) clearTimeout(bannerTimer);
		};
	});

	async function loadMe() {
		try {
			const res = await fetch('/api/me');
			me = res.ok ? ((await res.json()) as MeResponse) : null;
			if (me?.authenticated && me.profile) void loadOnboarding();
		} catch {
			me = null;
		}
	}

	async function loadOnboarding() {
		if (!actorId) return;
		try {
			const res = await fetch('/api/onboarding');
			if (res.ok) onboarding = (await res.json()) as OnboardingState;
		} catch {
			// onboarding panel is best-effort; canvas still works
		}
	}

	/** Recompute objective progress after a base action; surface any rewards. */
	async function checkObjectives() {
		if (!actorId) return;
		try {
			const res = await fetch('/api/onboarding/check', {
				method: 'POST'
			});
			const result = (await res.json()) as CheckObjectivesResult;
			if (result.success && (result.rewarded?.length ?? 0) > 0) {
				const rewards = result.rewarded as ObjectiveReward[];
				showBanner('ok', `Objective complete${rewards.length > 1 ? 's' : ''}!`, rewards);
			}
		} catch {
			// reward detection is best-effort; the next check retries
		}
		await loadOnboarding();
	}

	function showBanner(kind: 'error' | 'ok', text: string, rewards?: ObjectiveReward[]) {
		banner = { kind, text, rewards, seq: ++bannerSeq };
		if (bannerTimer) clearTimeout(bannerTimer);
		bannerTimer = setTimeout(() => (banner = null), 6000);
	}

	function onTileClick(event: MouseEvent) {
		if (!feed.canvasState || feed.busy) return;
		const target = event.currentTarget as HTMLElement;
		const cell = cellFromPoint(
			event.clientX,
			event.clientY,
			target.getBoundingClientRect(),
			feed.canvasState.district.size
		);
		if (!cell) return;
		pending = pending && pending.x === cell.x && pending.y === cell.y ? null : cell;
	}

	/** After a successful cell write: clear selection, refresh, recheck home objectives. */
	async function onCellCommitted() {
		const committedCell = pending;
		pending = null;
		if (committedCell) {
			lastCommittedCell = committedCell;
			lastCommittedToken += 1;
		}
		await feed.refresh();
		if (isHomeDistrict) void checkObjectives();
	}
</script>

<svelte:head>
	<title>{feed.canvasState?.district.name ?? 'District'} — Pantown</title>
</svelte:head>

<main>
	<header>
		<a href="/">← city</a>
		<h1>{feed.canvasState?.district.name ?? '…'}</h1>
	</header>

	{#if feed.loadError}
		<p class="banner error" role="alert">{feed.loadError} <button onclick={() => void feed.refresh()}>retry</button></p>
	{/if}

	{#if banner}
		{#key banner.seq}
			<div class="banner {banner.kind}" role="status">
				<p class="banner-title">{banner.text}</p>
				{#if banner.rewards && banner.rewards.length > 0}
					<ul class="reward-list" aria-label="objective rewards">
						{#each banner.rewards as reward (reward.objective_id)}
							<li class="reward-item">
								<span class="reward-name">{reward.title}</span>
								<span class="reward-value">{rewardSummary(reward)}</span>
							</li>
						{/each}
					</ul>
				{/if}
			</div>
		{/key}
	{/if}

	{#if feed.canvasState}
		<div class="statusbar">
			<span class="wallet">
				{#if actorName && feed.canvasState.wallet}
					<strong>{actorName}</strong> · ink {feed.canvasState.wallet.ink} · tokens {feed.canvasState.wallet.tokens}
				{:else if actorName && feed.canvasState.walletDegraded}
					<!-- CR PR #10 round-2 R1: a degraded wallet read is NOT the
					     signed-out state — say so, and retry refetches state. -->
					<strong>{actorName}</strong> · wallet unavailable —
					<button class="wallet-retry" onclick={() => void feed.refresh()}>retry</button>
				{:else if actorName}
					<strong>{actorName}</strong> · no wallet
				{:else}
					<a href="/">sign in from the city page</a> to paint
				{/if}
			</span>
			<span class="live-chip" role="status">
				{#if feed.liveStatus === 'live'}
					<span class="live-on">● live sync</span>
				{:else if feed.liveStatus === 'polling'}
					<span class="live-poll">reconnecting…</span>
				{/if}
				{#if feed.painterCount > 0}
					<span class="painters">{feed.painterCount} painter{feed.painterCount === 1 ? '' : 's'} active</span>
				{/if}
			</span>
		</div>

		{#if homeElsewhere && onboarding?.home_district}
			<p class="banner home-note">
				Your home base is <a href="/canvas/{onboarding.home_district.id}">
					{onboarding.home_district.name}</a>
				— objectives live there.
			</p>
		{/if}

		{#if isHomeDistrict && onboarding}
			<HomeBar
				{onboarding}
				{welcome}
				onDismissWelcome={() => (welcomeDismissed = true)}
			/>
		{/if}

		<ClaimsPanel
			claims={feed.claims}
			{actorId}
			{districtId}
			districtName={feed.canvasState.district.name}
			nowMs={feed.nowMs}
			onChanged={feed.refresh}
			onBanner={showBanner}
		/>

		<TileView
			src={feed.tileSrc}
			size={feed.canvasState.district.size}
			name={feed.canvasState.district.name}
			flashCell={lastCommittedCell}
			flashToken={lastCommittedToken}
			onclick={onTileClick}
		/>

		{#if pending}
			<CellActions
				{pending}
				pixel={pendingPixel}
				{pendingOwnerName}
				{selectedColor}
				params={feed.canvasState.params}
				{districtId}
				{actorId}
				bind:busy={feed.busy}
				onClose={() => (pending = null)}
				onDone={showBanner}
				onCommitted={onCellCommitted}
				onRefresh={feed.refresh}
			/>
		{/if}

		<Palette bind:selected={selectedColor} />

		<p class="hint">
			Tap a cell, then Place. Taxes: place {feed.canvasState.params.place_tax_percent}%, reclaim
			{feed.canvasState.params.reclaim_tax_percent}%.
			{feed.liveStatus === 'live'
				? 'Live updates on — other painters appear as they commit.'
				: `Tile updates every ${POLL_MS / 1000}s.`}
		</p>
	{:else if !feed.loadError}
		<p>Loading district…</p>
	{/if}
</main>

<style>
	/* Mobile-first: base styles are the phone layout; min-width scales up. */
	main {
		min-height: 100dvh;
		display: flex;
		flex-direction: column;
		align-items: center;
		gap: 0.75rem;
		padding: 0.75rem;
		font-family: system-ui, -apple-system, sans-serif;
		background: #2b2b2b;
		color: #eee;
	}

	header {
		width: 100%;
		max-width: 32rem;
		display: flex;
		align-items: baseline;
		gap: 0.75rem;
	}

	header a {
		color: #9ecbff;
		text-decoration: none;
		font-size: 0.875rem;
	}

	h1 {
		font-size: 1.25rem;
		margin: 0;
	}

	.statusbar {
		width: 100%;
		max-width: 32rem;
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		justify-content: space-between;
		gap: 0.5rem;
		font-size: 0.875rem;
	}

	.statusbar a {
		color: #9ecbff;
	}

	.wallet strong {
		color: #ffd23f;
	}

	.wallet .wallet-retry {
		background: #3a3a3a;
		color: #eee;
		border: 1px solid #666;
		border-radius: 0.5rem;
		padding: 0.2rem 0.6rem;
		font-size: 0.8rem;
		cursor: pointer;
	}

	/* live/presence chip (ticket 011) */
	.live-chip {
		padding: 0.2rem 0.45rem;
		border-radius: 999px;
		background: rgba(255, 255, 255, 0.06);
		display: flex;
		align-items: center;
		gap: 0.5rem;
		font-size: 0.75rem;
	}

	.live-on {
		color: #7ac74f;
		font-weight: 600;
	}

	.live-poll {
		color: #ffb04f;
	}

	.live-chip .painters {
		opacity: 0.8;
		animation: painter-fade-in 220ms ease-out;
	}

	.banner {
		width: 100%;
		max-width: 32rem;
		margin: 0;
		padding: 0.6rem 0.75rem;
		border-radius: 0.5rem;
		font-size: 0.9rem;
		animation: banner-pop 220ms ease-out;
		/* Ticket 024 item 22: multi-objective reward banners join with '\n' —
		   actually render the line breaks. */
		white-space: pre-line;
	}

	.banner .banner-title {
		margin: 0;
		font-weight: 700;
	}

	.banner .reward-list {
		list-style: none;
		padding: 0;
		margin: 0.45rem 0 0;
		display: flex;
		flex-direction: column;
		gap: 0.35rem;
	}

	.banner .reward-item {
		display: flex;
		justify-content: space-between;
		gap: 0.5rem;
		padding: 0.35rem 0.45rem;
		border-radius: 0.375rem;
		background: rgba(255, 255, 255, 0.08);
		font-size: 0.84rem;
	}

	.banner .reward-name {
		opacity: 0.9;
	}

	.banner .reward-value {
		font-weight: 700;
		white-space: nowrap;
	}

	.banner.error {
		background: #4a1f1f;
		border: 1px solid #a33;
	}

	.banner.ok {
		background: #1f3a26;
		border: 1px solid #3a7;
	}

	.banner button {
		margin-left: 0.5rem;
		background: #3a3a3a;
		color: #eee;
		border: 1px solid #666;
		border-radius: 0.5rem;
		padding: 0.6rem 0.9rem;
		font-size: 0.95rem;
		min-height: 2.5rem; /* mobile touch target */
		cursor: pointer;
	}

	.banner.home-note a {
		color: #9ecbff;
	}

	@keyframes banner-pop {
		from {
			opacity: 0;
			transform: translateY(-4px) scale(0.985);
		}
		to {
			opacity: 1;
			transform: translateY(0) scale(1);
		}
	}

	@keyframes painter-fade-in {
		from {
			opacity: 0;
			transform: translateY(-2px);
		}
		to {
			opacity: 0.8;
			transform: translateY(0);
		}
	}

	@media (prefers-reduced-motion: reduce) {
		.live-chip .painters,
		.banner {
			animation: none;
		}
	}

	.hint {
		width: 100%;
		max-width: 32rem;
		font-size: 0.8rem;
		opacity: 0.7;
		margin: 0;
	}

	@media (min-width: 48rem) {
		h1 {
			font-size: 1.75rem;
		}
	}
</style>
