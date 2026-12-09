<script lang="ts">
	// District viewer (ticket 004): renders the district tile, tap/click a
	// cell to paint or reclaim — pixel-by-pixel only, no brushes. All writes
	// go through /api routes -> place_pixel / reclaim_pixel RPCs; the client
	// never writes to tables. Tile updates arrive by polling the tile endpoint
	// with If-None-Match (no websockets in MVP — architecture §E2 / 011).
	import { onMount } from 'svelte';
	import { page } from '$app/state';
	import {
		PALETTE,
		cellFromPoint,
		cellKey,
		describeError,
		taxPreview,
		type CanvasState,
		type CanvasRpcResult,
		type PixelRow,
		type ProfileInfo
	} from '#lib/canvas';
	import {
		nextObjective,
		rewardSummary,
		type CheckObjectivesResult,
		type ObjectiveReward,
		type OnboardingState
	} from '#lib/onboarding';
	import {
		describeClaimError,
		formatCountdown,
		minNextBid,
		type BidRpcResult,
		type ClaimRpcResult,
		type ClaimsState
	} from '#lib/claims';

	const POLL_MS = 4000;
	const ACTOR_STORAGE_KEY = 'faucet_actor';

	let districtId = $derived(page.params.id);

	// server state
	let canvasState = $state<CanvasState | null>(null);
	let loadError = $state<string | null>(null);
	let etag = $state<string | null>(null);
	let tileKey = $state(0); // bumped to force the <img> past its cache

	// pixels indexed for O(1) lookup
	let pixelMap = $derived.by(() => {
		const map = new Map<string, PixelRow>();
		for (const p of canvasState?.pixels ?? []) map.set(cellKey(p.x, p.y), p);
		return map;
	});

	// dev actor (replaced by real auth in ticket 006)
	let profiles = $state<ProfileInfo[]>([]);
	let actorId = $state<string | null>(null);
	let actorName = $derived(
		profiles.find((p) => p.id === actorId)?.display_name ?? 'select a player'
	);

	// home base & onboarding (ticket 006)
	let onboarding = $state<OnboardingState | null>(null);
	let welcomeDismissed = $state(false);
	let welcome = $derived(page.url.searchParams.get('welcome') === '1' && !welcomeDismissed);
	let isHomeDistrict = $derived(
		Boolean(onboarding?.home_district && onboarding.home_district.id === districtId)
	);
	let homeElsewhere = $derived(
		Boolean(onboarding?.home_district && onboarding.home_district.id !== districtId)
	);
	let firstObjective = $derived(nextObjective(onboarding?.objectives ?? []));

	// interaction state
	let selectedColor = $state<string>(PALETTE[0]);
	let pending = $state<{ x: number; y: number } | null>(null);
	let banner = $state<{ kind: 'error' | 'ok'; text: string } | null>(null);
	let busy = $state(false);
	let pollTimer: ReturnType<typeof setInterval> | null = null;
	let bannerTimer: ReturnType<typeof setTimeout> | null = null;

	// claims & auctions (ticket 007)
	let claims = $state<ClaimsState | null>(null);
	let nowMs = $state(Date.now()); // ticked by poll() so countdowns re-render
	let bidAmount = $state('');
	let claimBusy = $state(false);

	let districtOwnerName = $derived(claims?.owner_name ?? null);
	let liveAuction = $derived.by(() => {
		const a = claims?.auction;
		return a && !a.resolved_at && claims?.claim_state === 'auction' ? a : null;
	});
	let livePending = $derived.by(() => {
		const p = claims?.pending_claim;
		return p && claims?.claim_state === 'pending' ? p : null;
	});
	let livePendingIsMine = $derived(
		Boolean(livePending && actorId && livePending.claimer_profile_id === actorId)
	);
	let auctionCountdown = $derived(formatCountdown(nowMs, liveAuction?.ends_at));
	let windowCountdown = $derived(formatCountdown(nowMs, livePending?.window_end));
	let minBid = $derived(liveAuction ? minNextBid(liveAuction.reserve, liveAuction.current_high_bid) : 0);

	let tileSrc = $derived(
		canvasState ? `/api/districts/${districtId}/tile?v=${tileKey}` : undefined
	);

	let placeTax = $derived(
		canvasState ? taxPreview(canvasState.params.pixel_ink_cost, canvasState.params.place_tax_percent) : 0
	);
	let reclaimTax = $derived(
		canvasState ? taxPreview(canvasState.params.pixel_ink_cost, canvasState.params.reclaim_tax_percent) : 0
	);

	onMount(() => {
		const stored = localStorage.getItem(ACTOR_STORAGE_KEY);
		if (stored) actorId = stored;

		void loadProfiles();
		void refresh();
		void loadOnboarding();
		pollTimer = setInterval(() => void poll(), POLL_MS);

		return () => {
			if (pollTimer) clearInterval(pollTimer);
			if (bannerTimer) clearTimeout(bannerTimer);
		};
	});

	async function loadProfiles() {
		try {
			const res = await fetch('/api/profiles');
			if (res.ok) profiles = await res.json();
		} catch {
			// picker is best-effort; state still loads
		}
	}

	async function refresh() {
		try {
			const user = actorId ? `?user=${encodeURIComponent(actorId)}` : '';
			const res = await fetch(`/api/districts/${districtId}/state${user}`);
			if (!res.ok) throw new Error(`state load failed (${res.status})`);
			const next = (await res.json()) as CanvasState;
			canvasState = next;
			etag = `"${next.district.pixel_version}"`;
			tileKey += 1;
			loadError = null;
			void loadClaims();
			nowMs = Date.now();
		} catch (err) {
			loadError = err instanceof Error ? err.message : 'failed to load district';
		}
	}

	/** Poll the tile endpoint with the current ETag; refetch on change. */
	async function poll() {
		nowMs = Date.now(); // keep countdowns fresh even on 304 ticks
		if (!canvasState || busy) return;
		try {
			const res = await fetch(
				`/api/districts/${districtId}/tile`,
				etag ? { headers: { 'if-none-match': etag } } : {}
			);
			if (res.status === 304) return; // tile unchanged — the common case
			await refresh();
		} catch {
			// polling is best-effort; next tick retries
		}
	}

	function selectActor(id: string) {
		actorId = id || null;
		if (actorId) localStorage.setItem(ACTOR_STORAGE_KEY, actorId);
		else localStorage.removeItem(ACTOR_STORAGE_KEY);
		pending = null;
		onboarding = null;
		bidAmount = '';
		void refresh();
		void loadOnboarding();
	}

	async function loadClaims() {
		try {
			const res = await fetch(`/api/districts/${districtId}/claims`);
			if (res.ok) claims = (await res.json()) as ClaimsState;
			else claims = null;
		} catch {
			// claims panel is best-effort; canvas still works
		}
	}

	/** Claim the district (or contest a pending claim -> auction). */
	async function claimDistrict() {
		if (!actorId || claimBusy) return;
		claimBusy = true;
		try {
			const res = await fetch(`/api/districts/${districtId}/claims`, {
				method: 'POST',
				headers: { 'content-type': 'application/json' },
				body: JSON.stringify({ user_id: actorId })
			});
			const result = (await res.json()) as ClaimRpcResult;
			if (result.success) {
				if (result.outcome === 'auction_started') {
					showBanner(
						'ok',
						`Auction started — reserve ${result.reserve} tokens, timer extended per bid.`
					);
				} else if (result.outcome === 'claimed') {
					showBanner('ok', 'Window expired — the district is yours!');
				} else {
					showBanner(
						'ok',
						`Claim pending for ${result.window_hours}h — first come, first served.`
					);
				}
				bidAmount = '';
				await refresh();
			} else {
				showBanner('error', describeClaimError(result.error));
				await refresh();
			}
		} catch {
			showBanner('error', 'Network error — claim not committed. Try again.');
		} finally {
			claimBusy = false;
		}
	}

	/** Bid on the live auction — escrowed tokens, anti-snipe extension. */
	async function bid() {
		if (!actorId || !liveAuction || claimBusy) return;
		const amount = Number.parseInt(bidAmount, 10);
		if (!Number.isInteger(amount) || amount <= 0) {
			showBanner('error', 'Bid must be a positive whole number of tokens.');
			return;
		}
		claimBusy = true;
		try {
			const res = await fetch(`/api/auctions/${liveAuction.auction_id}/bids`, {
				method: 'POST',
				headers: { 'content-type': 'application/json' },
				body: JSON.stringify({ user_id: actorId, amount })
			});
			const result = (await res.json()) as BidRpcResult;
			if (result.success) {
				const notes = [`Bid escrowed: ${result.amount} tokens.`];
				if (result.extended) notes.push(`Timer extended +${result.extend_minutes}m.`);
				if ((result.refunded_prev_bid ?? 0) > 0) {
					notes.push(`Outbid refund: +${result.refunded_prev_bid} tokens.`);
				}
				showBanner('ok', notes.join(' '));
				bidAmount = '';
				await refresh();
			} else {
				showBanner('error', describeClaimError(result.error));
				await refresh();
			}
		} catch {
			showBanner('error', 'Network error — bid not committed. Try again.');
		} finally {
			claimBusy = false;
		}
	}

	async function loadOnboarding() {
		if (!actorId) return;
		try {
			const res = await fetch(`/api/onboarding/${encodeURIComponent(actorId)}`);
			if (res.ok) onboarding = (await res.json()) as OnboardingState;
		} catch {
			// onboarding panel is best-effort; canvas still works
		}
	}

	/** Recompute objective progress after a base action; surface any rewards. */
	async function checkObjectives() {
		if (!actorId) return;
		try {
			const res = await fetch(`/api/onboarding/${encodeURIComponent(actorId)}/check`, {
				method: 'POST'
			});
			const result = (await res.json()) as CheckObjectivesResult;
			if (result.success && (result.rewarded?.length ?? 0) > 0) {
				const rewards = result.rewarded as ObjectiveReward[];
				showBanner(
					'ok',
					rewards.map((r) => `Objective complete: ${r.title} — ${rewardSummary(r)}`).join('\n')
				);
			}
		} catch {
			// reward detection is best-effort; the next check retries
		}
		await loadOnboarding();
	}

	function showBanner(kind: 'error' | 'ok', text: string) {
		banner = { kind, text };
		if (bannerTimer) clearTimeout(bannerTimer);
		bannerTimer = setTimeout(() => (banner = null), 6000);
	}

	function onTileClick(event: MouseEvent) {
		if (!canvasState || busy) return;
		const target = event.currentTarget as HTMLElement;
		const cell = cellFromPoint(
			event.clientX,
			event.clientY,
			target.getBoundingClientRect(),
			canvasState.district.size
		);
		if (!cell) return;
		pending = pending && pending.x === cell.x && pending.y === cell.y ? null : cell;
	}

	let pendingPixel = $derived(
		pending ? (pixelMap.get(cellKey(pending.x, pending.y)) ?? null) : null
	);
	let pendingIsMine = $derived(Boolean(pendingPixel && pendingPixel.owner_profile_id === actorId));
	let pendingIsOthers = $derived(Boolean(pendingPixel && pendingPixel.owner_profile_id !== actorId));
	let pendingOwnerName = $derived(
		pendingPixel
			? (profiles.find((p) => p.id === pendingPixel.owner_profile_id)?.display_name ??
				'another player')
			: null
	);

	async function place() {
		if (!pending || !actorId || !canvasState) return;
		busy = true;
		try {
			const res = await fetch(`/api/districts/${districtId}/pixels`, {
				method: 'POST',
				headers: { 'content-type': 'application/json' },
				body: JSON.stringify({
					user_id: actorId,
					x: pending.x,
					y: pending.y,
					color_hex: selectedColor
				})
			});
			const result = (await res.json()) as CanvasRpcResult;
			if (result.success) {
				showBanner(
					'ok',
					`Placed at (${pending.x}, ${pending.y}): ${result.ink_spent} ink + ${result.tax} tax`
				);
				pending = null;
				await refresh();
				if (isHomeDistrict) void checkObjectives();
			} else {
				showBanner('error', describeError(result.error));
				if (result.error === 'cell_occupied') await refresh();
			}
		} catch {
			showBanner('error', 'Network error — placement not committed. Try again.');
		} finally {
			busy = false;
		}
	}

	async function reclaim() {
		if (!pending || !actorId) return;
		busy = true;
		try {
			const res = await fetch(`/api/districts/${districtId}/pixels`, {
				method: 'DELETE',
				headers: { 'content-type': 'application/json' },
				body: JSON.stringify({ user_id: actorId, x: pending.x, y: pending.y })
			});
			const result = (await res.json()) as CanvasRpcResult;
			if (result.success) {
				showBanner('ok', `Reclaimed from (${pending.x}, ${pending.y}): +${result.ink_received} ink − ${result.tax} tax`);
				pending = null;
				await refresh();
				if (isHomeDistrict) {
					// reclaiming from the base is "ink drawn from base" — refresh
					// the forfeit state and objective progress (ticket 006 task 4).
					void checkObjectives();
				}
			} else {
				showBanner('error', describeError(result.error));
			}
		} catch {
			showBanner('error', 'Network error — reclaim not committed. Try again.');
		} finally {
			busy = false;
		}
	}
</script>

<svelte:head>
	<title>{canvasState?.district.name ?? 'District'} — The Faucet</title>
</svelte:head>

<main>
	<header>
		<a href="/">← city</a>
		<h1>{canvasState?.district.name ?? '…'}</h1>
	</header>

	{#if loadError}
		<p class="banner error" role="alert">{loadError} <button onclick={() => void refresh()}>retry</button></p>
	{/if}

	{#if banner}
		<p class="banner {banner.kind}" role="status">{banner.text}</p>
	{/if}

	{#if canvasState}
		<div class="statusbar">
			<label>
				playing as
				<select value={actorId ?? ''} onchange={(e) => selectActor((e.currentTarget as HTMLSelectElement).value)}>
					<option value="">— select —</option>
					{#each profiles as profile (profile.id)}
						<option value={profile.id}>{profile.display_name}</option>
					{/each}
				</select>
			</label>
			<span class="wallet">
				{#if canvasState.wallet}
					<strong>{actorName}</strong> · ink {canvasState.wallet.ink} · tokens {canvasState.wallet.tokens}
				{:else if actorId}
					<strong>{actorName}</strong> · no wallet
				{:else}
					pick a player to see your wallet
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
			<section class="homebar" aria-label="home base">
				{#if welcome}
					<p class="welcome">
						<strong>Welcome home.</strong> The bank granted you starter ink — tap a
						cell, pick a color, press Place to paint your base.
						<button class="dismiss" onclick={() => (welcomeDismissed = true)}>got it</button>
					</p>
				{/if}

				{#if onboarding.benefits_forfeited}
					<p class="forfeit" role="status">
						You’ve drawn {onboarding.base_ink_drawn} ink from this base — base
						benefits are forfeited.
					</p>
				{/if}

				<h2>Objectives{firstObjective ? ` — next: ${firstObjective.title}` : ''}</h2>
				<ul class="objectives">
					{#each onboarding.objectives ?? [] as objective (objective.objective_id)}
						<li class:done={objective.completed} class:next={firstObjective?.objective_id === objective.objective_id}>
							<span class="obj-title">
								{objective.completed ? '✓ ' : ''}{objective.title}
							</span>
							<span class="obj-progress">
								{objective.progress}/{objective.target}
							</span>
							<span class="obj-reward">
								{#if objective.reward_ink > 0}+{objective.reward_ink} ink{/if}
								{#if objective.reward_tokens > 0}+{objective.reward_tokens} tokens{/if}
							</span>
						</li>
					{/each}
				</ul>
			</section>
		{/if}

		{#if claims?.owner_profile_id}
			<p class="banner owner-badge" role="status">
				🏷 owned by <strong>{districtOwnerName ?? 'a player'}</strong>
				{#if claims.owner_profile_id === actorId} — that’s you{:else if !actorId}(pick a player to claim it yourself){/if}
			</p>
		{:else if liveAuction}
			<section class="claimsbar auction" aria-label="district auction">
				<h2>🔨 Auction — {canvasState.district.name}</h2>
				<p class="claim-line">
					reserve <strong>{liveAuction.reserve}</strong> tokens ·
					high bid <strong>{liveAuction.current_high_bid}</strong>
					({liveAuction.current_high_bidder_name ?? 'none yet'}) ·
					{liveAuction.bid_count} {liveAuction.bid_count === 1 ? 'bid' : 'bids'}
				</p>
				{#if auctionCountdown}
					<p class="countdown" role="timer">⏳ ends in <strong>{auctionCountdown}</strong> — any bid inside the last {liveAuction.extend_minutes}m pushes the timer out</p>
				{:else}
					<p class="countdown">deadline passed — the bank is resolving this auction</p>
				{/if}
				{#if actorId && auctionCountdown}
					<div class="bidbox">
						<label>
							<span class="muted">your bid (tokens, min {minBid})</span>
							<input
								type="text"
								inputmode="numeric"
								pattern="[0-9]*"
								placeholder={String(minBid)}
								value={bidAmount}
								oninput={(e) => (bidAmount = e.currentTarget.value)}
								disabled={claimBusy}
							/>
						</label>
						<button disabled={claimBusy} onclick={bid}>
							{claimBusy ? 'escrowing…' : `Bid ≥ ${minBid}`}
						</button>
					</div>
				{:else if !actorId}
					<p class="muted">pick a player to bid</p>
				{/if}
			</section>
		{:else if livePending}
			<section class="claimsbar" aria-label="pending claim">
				<h2>📋 Claim pending</h2>
				<p class="claim-line">
					{livePending.claimer_name ?? 'A player'} claimed this district —
					{#if windowCountdown}
						window closes in <strong>{windowCountdown}</strong>
					{:else}
						window is closing…
					{/if}
				</p>
				{#if actorId && !livePendingIsMine}
					<p class="muted">A second claim now starts a token auction.</p>
					<button disabled={claimBusy} onclick={claimDistrict}>
						{claimBusy ? 'contesting…' : 'Contest → start auction'}
					</button>
				{:else if livePendingIsMine}
					<p class="muted">that’s you — no rivals, you take it when the window expires.</p>
				{/if}
			</section>
		{:else if claims?.claim_state === 'failed'}
			<p class="banner auction-failed" role="status">
				The last auction drew no bids — this district is up for grabs again.
				{#if actorId}
					<button disabled={claimBusy} onclick={claimDistrict}>
						{claimBusy ? 'claiming…' : 'Claim this district'}
					</button>
				{/if}
			</p>
		{:else if claims}
			<p class="banner claim-cta" role="status">
				Unclaimed district — no owner, no rent.
				{#if actorId}
					<button disabled={claimBusy} onclick={claimDistrict}>
						{claimBusy ? 'claiming…' : 'Claim this district'}
					</button>
				{:else}
					<span class="muted">pick a player to claim it</span>
				{/if}
			</p>
		{/if}

		<div class="tilewrap">
			<!-- svelte-ignore a11y_no_static_element_interactions -->
			<!-- The tile is a picture; cells are activated by click/tap on it. -->
			<img
				src={tileSrc}
				alt="{canvasState.district.name} canvas tile"
				width={canvasState.district.size}
				height={canvasState.district.size}
				onclick={onTileClick}
			/>
		</div>

		{#if pending}
			<div class="actionbar" role="group" aria-label="cell actions">
				{#if pendingIsOthers}
					<p>Cell ({pending.x}, {pending.y}) is occupied — owned by {pendingOwnerName}.</p>
					<button onclick={() => (pending = null)}>close</button>
				{:else if pendingIsMine && pendingPixel}
					<p>Your pixel ({pendingPixel.color_hex}) at ({pending.x}, {pending.y}).</p>
					<div class="actions">
						<button disabled={busy} onclick={place}>
							Repaint {selectedColor} · −{canvasState.params.pixel_ink_cost + placeTax} ink
						</button>
						<button disabled={busy} onclick={reclaim}>
							Reclaim · +{canvasState.params.pixel_ink_cost - reclaimTax} ink
						</button>
						<button onclick={() => (pending = null)}>cancel</button>
					</div>
				{:else}
					<p>
						Paint ({pending.x}, {pending.y})
						<span class="swatch" style:background-color="#{selectedColor}"></span>
						{selectedColor} · costs {canvasState.params.pixel_ink_cost} ink + {placeTax} tax
					</p>
					<div class="actions">
						<button disabled={busy} onclick={place}>Place</button>
						<button onclick={() => (pending = null)}>cancel</button>
					</div>
				{/if}
			</div>
		{/if}

		<div class="palette" role="group" aria-label="color palette">
			{#each PALETTE as color (color)}
				<button
					class="swatch-btn"
					class:selected={selectedColor === color}
					style:background-color="#{color}"
					aria-label="select color {color}"
					onclick={() => (selectedColor = color)}
				></button>
			{/each}
		</div>

		<p class="hint">
			Tap a cell, then Place. Taxes: place {canvasState.params.place_tax_percent}%, reclaim
			{canvasState.params.reclaim_tax_percent}%. Tile updates every {POLL_MS / 1000}s.
		</p>
	{:else if !loadError}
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

	.statusbar label {
		display: flex;
		align-items: center;
		gap: 0.4rem;
		opacity: 0.85;
	}

	select {
		background: #1e1e1e;
		color: #eee;
		border: 1px solid #555;
		border-radius: 0.375rem;
		padding: 0.35rem 0.5rem;
		font-size: 1rem; /* prevents iOS zoom-on-focus */
		min-height: 2.25rem; /* touch target */
	}

	.wallet strong {
		color: #ffd23f;
	}

	.banner.home-note a {
		color: #9ecbff;
	}

	.homebar {
		width: 100%;
		max-width: 32rem;
		background: #1e1e1e;
		border: 1px solid #555;
		border-radius: 0.5rem;
		padding: 0.6rem 0.75rem;
		font-size: 0.9rem;
	}

	.homebar h2 {
		font-size: 0.8125rem;
		text-transform: uppercase;
		letter-spacing: 0.08em;
		opacity: 0.7;
		margin: 0.5rem 0 0.25rem;
	}

	.homebar .welcome {
		margin: 0;
	}

	.homebar .welcome .dismiss {
		margin-left: 0.5rem;
		padding: 0.25rem 0.6rem;
		min-height: 2rem;
		font-size: 0.8125rem;
	}

	.homebar .forfeit {
		margin: 0.5rem 0 0;
		color: #ffb3b3;
	}

	.objectives {
		list-style: none;
		padding: 0;
		margin: 0;
		display: flex;
		flex-direction: column;
		gap: 0.375rem;
	}

	.objectives li {
		display: flex;
		justify-content: space-between;
		align-items: baseline;
		gap: 0.5rem;
		padding: 0.375rem 0.5rem;
		border-radius: 0.375rem;
		background: rgba(255, 255, 255, 0.05);
	}

	.objectives li.next {
		border: 1px solid #ffd23f;
	}

	.objectives li.done {
		opacity: 0.55;
	}

	.objectives .obj-progress {
		font-variant-numeric: tabular-nums;
		opacity: 0.85;
	}

	.objectives .obj-reward {
		color: #ffd23f;
		font-size: 0.8125rem;
		white-space: nowrap;
	}

	.banner {
		width: 100%;
		max-width: 32rem;
		margin: 0;
		padding: 0.6rem 0.75rem;
		border-radius: 0.5rem;
		font-size: 0.9rem;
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
	}

	.banner.owner-badge {
		background: #1e2a1e;
		border: 1px solid #4a7;
	}

	.banner.auction-failed,
	.banner.claim-cta {
		display: flex;
		flex-wrap: wrap;
		align-items: center;
		gap: 0.5rem;
	}

	.banner.claim-cta {
		background: #2a2417;
		border: 1px solid #a83;
	}

	.claimsbar {
		width: 100%;
		max-width: 32rem;
		background: #1e1e1e;
		border: 1px solid #555;
		border-radius: 0.5rem;
		padding: 0.6rem 0.75rem;
		font-size: 0.9rem;
	}

	.claimsbar.auction {
		border-color: #ffd23f;
	}

	.claimsbar h2 {
		font-size: 0.8125rem;
		text-transform: uppercase;
		letter-spacing: 0.08em;
		opacity: 0.8;
		margin: 0 0 0.4rem;
	}

	.claimsbar .claim-line {
		margin: 0 0 0.4rem;
	}

	.claimsbar .countdown {
		margin: 0 0 0.5rem;
		color: #ffd23f;
	}

	.bidbox {
		display: flex;
		flex-wrap: wrap;
		align-items: flex-end;
		gap: 0.5rem;
	}

	.bidbox label {
		display: flex;
		flex-direction: column;
		gap: 0.2rem;
		flex: 1;
		min-width: 8rem;
	}

	.bidbox input {
		font: inherit;
		font-variant-numeric: tabular-nums;
		padding: 0.5rem 0.6rem;
		border-radius: 0.375rem;
		border: 1px solid #555;
		background: #141414;
		color: #eee;
		min-height: 2.5rem; /* mobile touch target */
	}

	.tilewrap {
		width: 100%;
		max-width: 32rem;
	}

	.tilewrap img {
		display: block;
		width: 100%;
		height: auto;
		aspect-ratio: 1;
		border: 2px solid #555;
		border-radius: 0.25rem;
		touch-action: manipulation;
		user-select: none;
		cursor: crosshair;
	}

	.actionbar {
		width: 100%;
		max-width: 32rem;
		background: #1e1e1e;
		border: 1px solid #555;
		border-radius: 0.5rem;
		padding: 0.6rem 0.75rem;
		font-size: 0.9rem;
	}

	.actionbar p {
		margin: 0 0 0.5rem;
	}

	.actions {
		display: flex;
		flex-wrap: wrap;
		gap: 0.5rem;
	}

	button {
		background: #3a3a3a;
		color: #eee;
		border: 1px solid #666;
		border-radius: 0.5rem;
		padding: 0.6rem 0.9rem;
		font-size: 0.95rem;
		min-height: 2.5rem; /* mobile touch target */
		cursor: pointer;
	}

	button:disabled {
		opacity: 0.5;
	}

	.palette {
		width: 100%;
		max-width: 32rem;
		display: grid;
		grid-template-columns: repeat(6, 1fr);
		gap: 0.5rem;
	}

	.swatch-btn {
		aspect-ratio: 1;
		min-height: 2.75rem;
		border-radius: 0.5rem;
		border: 2px solid transparent;
		padding: 0;
	}

	.swatch-btn.selected {
		border-color: #fff;
		box-shadow: 0 0 0 2px #000;
	}

	.swatch {
		display: inline-block;
		width: 0.9rem;
		height: 0.9rem;
		border-radius: 0.2rem;
		border: 1px solid #000;
		vertical-align: middle;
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

		.palette {
			grid-template-columns: repeat(12, 1fr);
		}
	}
</style>