<script lang="ts">
	// Favorite districts (design §6): server-persisted stars plus the full
	// district menu, collapsed by default, favourites first.
	import type { MeResponse } from '../api/me/+server';
	import type { PlaneDistrictMeta } from '#lib/plane';
	import type { FavoriteRow, FavoritesResponse } from '#lib/favorites';
	import { loadJson } from '#lib/loadJson';
	import { loadPlaneBundle } from '#lib/planeCache';

	let {
		me,
		/** Sections stay idle until the drawer has been opened once. */
		active = true,
		onSelectDistrict
	}: {
		me: MeResponse | null;
		active?: boolean;
		onSelectDistrict?: (districtId: string) => void;
	} = $props();

	let favorites = $state<FavoriteRow[]>([]);
	let districts = $state<PlaneDistrictMeta[]>([]);
	let loading = $state(false);
	let loadError = $state(false);
	/** District ids with a star toggle in flight (idempotency guard). */
	let busy = $state<Record<string, boolean>>({});
	/** The full district menu is collapsed by default (design §6). */
	let showAll = $state(false);

	async function load() {
		loading = true;
		loadError = false;
		const [favData, planeData] = await Promise.all([
			loadJson<FavoritesResponse>('/api/favorites'),
			loadPlaneBundle().catch(() => undefined)
		]);
		if (favData?.success) favorites = favData.favorites ?? [];
		if (planeData) districts = planeData;
		// Error state stays distinct from "no favourites yet" (CR PR #8).
		loadError = !favData?.success || !planeData;
		loading = false;
	}

	$effect(() => {
		if (!active) return;
		if (me?.authenticated && me.profile) void load();
		else {
			favorites = [];
			districts = [];
		}
	});

	const favoriteIds = $derived(new Set(favorites.map((f) => f.district_id)));

	/** Full menu order: favourites first, then the rest (stable, by name). */
	const menuDistricts = $derived(
		[...districts].sort((a, b) => {
			const fa = favoriteIds.has(a.id) ? 0 : 1;
			const fb = favoriteIds.has(b.id) ? 0 : 1;
			if (fa !== fb) return fa - fb;
			return a.name.localeCompare(b.name);
		})
	);

	/** Favourite rows joined with their plane metadata; rows whose district
	 * no longer exists drop out of the list. */
	const favoriteCards = $derived(
		favorites.flatMap((f) => {
			const meta = districts.find((d) => d.id === f.district_id) ?? null;
			return meta ? [{ fav: f, meta }] : [];
		})
	);

	async function toggleFavorite(districtId: string, next: boolean) {
		if (busy[districtId]) return;
		busy[districtId] = true;
		try {
			await fetch('/api/favorites', {
				method: next ? 'POST' : 'DELETE',
				body: JSON.stringify({ district_id: districtId })
			});
		} catch {
			// Server state unchanged; the reload below re-syncs from it anyway.
		} finally {
			busy[districtId] = false;
		}
		// The server is the truth — re-read after every outcome.
		void load();
	}

	function selectDistrict(districtId: string) {
		onSelectDistrict?.(districtId);
	}
</script>

{#if !me?.authenticated || !me.profile}
	<p class="muted">sign in to star districts</p>
{:else if loading}
	<p class="muted">loading districts…</p>
{:else if loadError}
	<p class="error-text" role="alert">couldn't load your districts</p>
	<button type="button" class="retry" onclick={() => void load()}>retry</button>
{:else}
	{#if favoriteCards.length > 0}
		<ul class="fav-list" aria-label="favorite districts">
			{#each favoriteCards as { fav, meta } (fav.district_id)}
				<li>
					<button type="button" class="fav-name" onclick={() => selectDistrict(fav.district_id)}>
						{meta.name}
					</button>
					<span class="fav-meta">
						{meta.owner_name ?? 'unclaimed'} · {meta.pixel_count} px
					</span>
					<button
						type="button"
						class="star on"
						aria-label={`unstar ${meta.name}`}
						aria-pressed="true"
						disabled={busy[fav.district_id]}
						onclick={() => toggleFavorite(fav.district_id, false)}
					>★</button>
				</li>
			{/each}
		</ul>
	{:else}
		<p class="muted">no favourites yet — star districts below</p>
	{/if}

	<!-- Districts menu: collapsed by default (design §6), favourites first. -->
	<button
		type="button"
		class="menu-toggle"
		aria-expanded={showAll}
		onclick={() => (showAll = !showAll)}
	>
		{showAll ? '▾' : '▸'} all districts ({districts.length})
	</button>
	{#if showAll}
		<ul class="district-menu" aria-label="all districts">
			{#each menuDistricts as d (d.id)}
				<li>
					<button type="button" class="district-name" onclick={() => selectDistrict(d.id)}>
						{d.name}
					</button>
					<span class="district-meta">
						{d.owner_name ?? 'unclaimed'} · {d.pixel_count} px
					</span>
					<button
						type="button"
						class="star"
						class:on={favoriteIds.has(d.id)}
						aria-label={`${favoriteIds.has(d.id) ? 'unstar' : 'star'} ${d.name}`}
						aria-pressed={favoriteIds.has(d.id)}
						disabled={busy[d.id]}
						onclick={() => toggleFavorite(d.id, !favoriteIds.has(d.id))}
					>★</button>
				</li>
			{/each}
			{#if districts.length === 0}
				<li class="muted">no districts yet</li>
			{/if}
		</ul>
	{/if}
{/if}

<style>
	/* Mobile-first: full-width rows inside the drawer; touch-friendly stars. */
	p {
		margin: 0;
	}

	.muted {
		opacity: 0.65;
		font-size: 0.875rem;
	}

	.error-text {
		font-size: 0.875rem;
		color: #ffb3b3;
	}

	.retry {
		font: inherit;
		font-size: 0.8125rem;
		margin-top: 0.25rem;
		padding: 0.5rem 0.75rem;
		min-height: 2.5rem;
		border: 1px solid rgba(255, 255, 255, 0.3);
		border-radius: 0.375rem;
		background: transparent;
		color: inherit;
		cursor: pointer;
	}

	.fav-list,
	.district-menu {
		list-style: none;
		padding: 0;
		margin: 0 0 var(--space-1);
		display: flex;
		flex-direction: column;
		gap: 0.25rem;
	}

	.fav-list li,
	.district-menu li {
		display: flex;
		align-items: center;
		gap: 0.5rem;
		min-height: 2.5rem; /* mobile touch target */
		font-size: 0.9375rem;
	}

	.fav-name,
	.district-name {
		border: none;
		background: transparent;
		padding: 0;
		color: inherit;
		text-decoration: none;
		font-weight: 600;
		font: inherit;
		cursor: pointer;
		overflow: hidden;
		text-overflow: ellipsis;
		white-space: nowrap;
		max-width: 45%;
	}

	.fav-name:hover,
	.district-name:hover {
		text-decoration: underline;
	}

	.fav-meta,
	.district-meta {
		opacity: 0.65;
		font-size: 0.75rem;
		flex: 1;
		overflow: hidden;
		text-overflow: ellipsis;
		white-space: nowrap;
		text-align: right;
	}

	.star {
		font: inherit;
		font-size: 1.125rem;
		line-height: 1;
		padding: 0.375rem 0.5rem;
		min-width: 2.5rem;
		min-height: 2.5rem;
		border: none;
		border-radius: 0.375rem;
		background: transparent;
		color: rgba(255, 255, 255, 0.45);
		cursor: pointer;
	}

	.star:hover {
		background: rgba(255, 255, 255, 0.1);
	}

	.star.on {
		color: #ffd23f;
	}

	.menu-toggle {
		font: inherit;
		font-size: 0.8125rem;
		text-transform: uppercase;
		letter-spacing: 0.06em;
		padding: 0.5rem 0;
		min-height: 2.5rem;
		border: none;
		background: transparent;
		color: inherit;
		opacity: 0.75;
		cursor: pointer;
	}

	.menu-toggle:hover {
		opacity: 1;
	}
</style>
