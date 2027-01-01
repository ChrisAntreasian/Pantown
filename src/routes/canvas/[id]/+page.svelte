<script lang="ts">
	// District viewer shell: session identity, onboarding and banner state;
	// district data + tile polling live in districtFeed.svelte.ts, UI in
	// ./_components (ticket 015). This page now uses buffered draw commits:
	// users paint/erase freely, then persist in one "Commit ink" action.
	import { onMount } from 'svelte';
	import { page } from '$app/state';
	import { PALETTE, cellKey, cellsAlongLine, describeError } from '#lib/canvas';
	import {
		applyEdit,
		commitEditBuffer,
		previewColorDeltas,
		previewEditCosts,
		reconcileOps,
		type EditOp
	} from '#lib/editBuffer';
	import { jarRemainingAmount, type InkJarsResponse } from '#lib/jars';
	import type { MeResponse } from '../../api/me/+server';
	import {
		rewardSummary,
		type CheckObjectivesResult,
		type ObjectiveReward,
		type OnboardingState
	} from '#lib/onboarding';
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
	let drawTool = $state<'paint' | 'erase'>('paint');
	let drawing = $state(false);
	let lastDrawCell = $state<{ x: number; y: number } | null>(null);
	let drawNotice = $state<string | null>(null);
	let drawOps = $state.raw(new Map<string, EditOp>());
	let jarAmounts = $state<Record<string, number>>({});
	let jarCapacities = $state<Record<string, number>>({});
	let commitProgress = $state<{ done: number; total: number } | null>(null);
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

	let committedLookup = $derived(
		new Map((feed.canvasState?.pixels ?? []).map((p) => [cellKey(p.x, p.y), p]))
	);
	let drawPreview = $derived.by(() => {
		if (!feed.canvasState || !actorId) return null;
		try {
			return previewEditCosts(drawOps.values(), committedLookup, feed.canvasState.params, actorId);
		} catch {
			return null;
		}
	});
	let projectedJarLevels = $derived.by(() => {
		const levels: Record<string, number> = {};
		const deltas =
			feed.canvasState && actorId
				? previewColorDeltas(drawOps.values(), committedLookup, feed.canvasState.params, actorId)
				: {};
		const colors = new Set<string>([
			...Object.keys(jarAmounts),
			...Object.keys(jarCapacities),
			...Object.keys(deltas)
		]);
		for (const color of colors) {
			const remaining = Math.max(0, (jarAmounts[color] ?? 0) + (deltas[color] ?? 0));
			const capacity = Math.max(1, jarCapacities[color] ?? remaining);
			levels[color] = Math.max(0, Math.min(1, remaining / capacity));
		}
		return levels;
	});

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
			if (me?.authenticated && me.profile) {
				void loadOnboarding();
				void loadJarLevels();
			}
		} catch {
			me = null;
		}
	}

	async function loadJarLevels() {
		if (!me?.authenticated || !me.profile) {
			jarAmounts = {};
			jarCapacities = {};
			return;
		}
		try {
			const res = await fetch('/api/ink-jars');
			if (!res.ok) return;
			const body = (await res.json()) as InkJarsResponse;
			if (!body.success || !body.jars) return;
			jarAmounts = Object.fromEntries(
				Object.entries(body.jars).map(([color, jar]) => [color.toLowerCase(), jarRemainingAmount(jar)])
			);
			jarCapacities = Object.fromEntries(
				Object.entries(body.jars).map(([color, jar]) => [color.toLowerCase(), Math.max(1, jar.total + jar.deployed)])
			);
		} catch {
			// best-effort visual meter
		}
	}

	function hasColorInkAfter(next: Map<string, EditOp>, color: string): boolean {
		if (!feed.canvasState || !actorId) return true;
		const deltas = previewColorDeltas(next.values(), committedLookup, feed.canvasState.params, actorId);
		const lower = color.toLowerCase();
		const remaining = (jarAmounts[lower] ?? 0) + (deltas[lower] ?? 0);
		return remaining >= 0;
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

	function applyDrawCell(x: number, y: number) {
		if (!feed.canvasState || !actorId) return;
		const result = applyEdit(
			drawOps,
			committedLookup,
			x,
			y,
			feed.canvasState.district.size,
			drawTool === 'paint' ? { type: 'paint', color: selectedColor } : { type: 'erase' },
			actorId
		);
		if (result.rejected) {
			drawNotice = describeError(result.rejected);
			return;
		}
		if (result.changed) {
			if (drawTool === 'paint' && !hasColorInkAfter(result.ops, selectedColor)) {
				drawNotice = describeError('insufficient_color_ink');
				return;
			}
			drawOps = result.ops;
		}
	}

	function onCellPointerDown(cell: { x: number; y: number }) {
		if (!actorId || feed.busy) return;
		drawing = true;
		lastDrawCell = null;
		drawNotice = null;
		onCellPointerMove(cell);
	}

	function onCellPointerMove(cell: { x: number; y: number }) {
		if (!drawing || !feed.canvasState || !actorId) return;
		const from = lastDrawCell;
		const segment = from ? cellsAlongLine(from, cell) : [cell];
		for (const point of segment) applyDrawCell(point.x, point.y);
		lastDrawCell = cell;
	}

	function onCellPointerUp() {
		drawing = false;
		lastDrawCell = null;
	}

	async function commitInk() {
		if (!actorId || !feed.canvasState || drawOps.size === 0 || feed.busy) return;
		feed.busy = true;
		commitProgress = null;
		drawNotice = null;
		const pending = [...drawOps.values()];
		try {
			const outcome = await commitEditBuffer(pending, districtId, fetch, (done, total) => {
				commitProgress = { done, total };
			});
			const landed = outcome.succeeded;
			if (landed.length > 0) {
				lastCommittedCell = { x: landed[landed.length - 1].x, y: landed[landed.length - 1].y };
				lastCommittedToken += 1;
			}
			await feed.refresh();
			if (outcome.ok) {
				drawOps = new Map();
				showBanner('ok', `Committed ${landed.length} ink change${landed.length === 1 ? '' : 's'}.`);
			} else {
				const message =
					(landed.length > 0
						? `${landed.length} change${landed.length === 1 ? '' : 's'} committed, then: `
						: '') + describeError(outcome.failure?.error);
				showBanner('error', message);
				const still = reconcileOps(pending, committedLookup, actorId);
				drawOps = new Map(still.map((op) => [cellKey(op.x, op.y), op]));
			}
			if (landed.length > 0) void loadJarLevels();
			if (isHomeDistrict && landed.length > 0) void checkObjectives();
		} catch {
			showBanner('error', 'Commit failed unexpectedly — try again.');
		} finally {
			commitProgress = null;
			feed.busy = false;
			drawing = false;
			lastDrawCell = null;
		}
	}

	function discardInk() {
		if (feed.busy) return;
		drawOps = new Map();
		drawNotice = null;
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
			drawEnabled={Boolean(actorId)}
			bufferOps={[...drawOps.values()]}
			onCellPointerDown={onCellPointerDown}
			onCellPointerMove={onCellPointerMove}
			onCellPointerUp={onCellPointerUp}
		/>

		<section class="drawbar" aria-label="draw controls">
			<div class="tool-row">
				<button
					type="button"
					class="tool-toggle"
					class:active={drawTool === 'paint'}
					onclick={() => (drawTool = 'paint')}
				>
					Paint
				</button>
				<button
					type="button"
					class="tool-toggle"
					class:active={drawTool === 'erase'}
					onclick={() => (drawTool = 'erase')}
				>
					Erase
				</button>
			</div>

			{#if drawTool === 'paint'}
				<Palette bind:selected={selectedColor} levels={projectedJarLevels} />
			{/if}

			<div class="commit-row">
				{#if drawPreview}
					<p class="commit-preview">
						{drawOps.size} buffered · {drawPreview.totalInkOut} ink out
						{#if drawPreview.reclaimCount > 0}
							· reclaim +{drawPreview.inkRefund}
						{/if}
					</p>
				{:else}
					<p class="commit-preview">sign in to draw and commit ink</p>
				{/if}
				<div class="commit-actions">
					<button type="button" class="discard-btn" disabled={drawOps.size === 0 || feed.busy} onclick={discardInk}>
						Discard
					</button>
					<button type="button" class="commit-btn" disabled={drawOps.size === 0 || feed.busy || !actorId} onclick={commitInk}>
						{feed.busy ? 'Committing…' : 'Commit ink'}
					</button>
				</div>
				{#if commitProgress}
					<p class="commit-progress">
						Committing {commitProgress.done}/{commitProgress.total}…
					</p>
				{/if}
				{#if drawNotice}
					<p class="draw-notice" role="status">{drawNotice}</p>
				{/if}
			</div>
		</section>

		<p class="hint">
			{drawTool === 'paint'
				? 'Drag or tap to paint buffered ink, then Commit ink to persist.'
				: 'Drag or tap to buffer erases of your own pixels, then Commit ink.'}
			Taxes: place {feed.canvasState.params.place_tax_percent}%, reclaim {feed.canvasState.params.reclaim_tax_percent}%.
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
		padding-bottom: 14.5rem;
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

	.drawbar {
		position: fixed;
		left: 0;
		right: 0;
		bottom: 0;
		z-index: 25;
		width: min(32rem, calc(100vw - 1rem));
		margin: 0 auto;
		background: #1e1e1e;
		border: 1px solid #555;
		border-radius: 0.75rem 0.75rem 0 0;
		padding: 0.65rem 0.75rem calc(0.65rem + env(safe-area-inset-bottom, 0px));
		box-shadow: 0 -8px 24px rgba(0, 0, 0, 0.42);
	}

	.tool-row {
		display: flex;
		gap: 0.5rem;
		margin-bottom: 0.6rem;
	}

	.tool-toggle {
		font: inherit;
		padding: 0.5rem 0.85rem;
		border: 1px solid #666;
		border-radius: 0.45rem;
		background: #3a3a3a;
		color: #eee;
		cursor: pointer;
	}

	.tool-toggle.active {
		background: #ffd23f;
		color: #222;
		border-color: #ffd23f;
		font-weight: 700;
	}

	.commit-row {
		margin-top: 0.7rem;
		display: flex;
		flex-direction: column;
		gap: 0.45rem;
	}

	.commit-preview {
		margin: 0;
		font-size: 0.875rem;
		opacity: 0.9;
	}

	.commit-actions {
		display: flex;
		gap: 0.5rem;
	}

	.commit-btn,
	.discard-btn {
		font: inherit;
		border: 1px solid #666;
		border-radius: 0.5rem;
		padding: 0.6rem 0.9rem;
		min-height: 2.5rem;
		cursor: pointer;
	}

	.discard-btn {
		background: #323232;
		color: #eee;
	}

	.commit-btn {
		background: #ffd23f;
		border-color: #ffd23f;
		color: #222;
		font-weight: 700;
	}

	.commit-btn:disabled,
	.discard-btn:disabled {
		opacity: 0.45;
		cursor: default;
	}

	.commit-progress,
	.draw-notice {
		margin: 0;
		font-size: 0.82rem;
	}

	.draw-notice {
		color: #ffcd7a;
	}

	@media (min-width: 48rem) {
		h1 {
			font-size: 1.75rem;
		}
	}
</style>
