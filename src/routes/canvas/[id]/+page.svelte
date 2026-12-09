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

	// interaction state
	let selectedColor = $state<string>(PALETTE[0]);
	let pending = $state<{ x: number; y: number } | null>(null);
	let banner = $state<{ kind: 'error' | 'ok'; text: string } | null>(null);
	let busy = $state(false);
	let pollTimer: ReturnType<typeof setInterval> | null = null;
	let bannerTimer: ReturnType<typeof setTimeout> | null = null;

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
		} catch (err) {
			loadError = err instanceof Error ? err.message : 'failed to load district';
		}
	}

	/** Poll the tile endpoint with the current ETag; refetch on change. */
	async function poll() {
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
		void refresh();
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