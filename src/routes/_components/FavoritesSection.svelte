<script lang="ts">
	// Favorite districts (ticket 020, design brief §6): the user's starred
	// districts (server-persisted via /api/favorites — set_district_favorite
	// RPC, identity from the session) plus the full district list in a menu
	// COLLAPSED by default, favourites surfaced first. Star/unstar round-trips
	// the server before the list updates — no localStorage truth.
	import type { MeResponse } from '../api/me/+server';
	import type { PlaneDistrictMeta } from '#lib/plane';
	import type { FavoriteRow } from '#lib/favorites';

	let { me }: { me: MeResponse | null } = $props();

	let favorites = $state<FavoriteRow[]>([]);
	let districts = $state<PlaneDistrictMeta[]>([]);
	let loading = $state(false);
	/** District ids with a star toggle in flight (idempotency guard). */
	let busy = $state<Record<string, boolean>>({});
	/** The full district menu is collapsed by default (design §6). */
	let showAll = $state(false);

	async function load() {
		loading = true;
		try {
			const [favRes, planeRes] = await Promise.all([
				fetch('/api/favorites'),
				fetch('/api/plane')
			]);
			if (favRes.ok) {
				const data = (await favRes.json()) as { success?: boolean; favorites?: FavoriteRow[] };
				favorites = data.success ? (data.favorites ?? []) : [];
			}
			if (planeRes.ok) {
				districts = ((await planeRes.json()) as PlaneDistrictMeta[]) ?? [];
			}
		} catch {
			// Keep whatever we had.
		} finally {
			loading = false;
		}
	}

	$effect(() => {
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

	/** Favourite rows joined with their plane metadata (owner, pixel count).
	 * flatMap so TypeScript narrows `meta` to non-null inside the list. */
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
			const res = await fetch('/api/favorites', {
				method: next ? 'POST' : 'DELETE',
				body: JSON.stringify({ district_id: districtId })
			});
			const data = (await res.json()) as { success?: boolean };
			// Re-read from the server either way — its state is the truth.
			if (data.success || res.status === 404) void load();
		} catch {
			// Server state unchanged; a reload will resync if needed.
		} finally {
			busy[districtId] = false;
		}
	}
</script>

{#if !me?.authenticated || !me.profile}
	<p class="muted">sign in to star districts</p>
{:else if loading}
	<p class="muted">loading districts…</p>
{:else}
	{#if favoriteCards.length > 0}
		<ul class="fav-list" aria-label="favorite districts">
			{#each favoriteCards as { fav, meta } (fav.district_id)}
				<li>
					<a class="fav-name" href="/canvas/{fav.district_id}">{meta.name}</a>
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

	<!-- Districts menu: collapsed by default (design §6); the full list stays
	     reachable here, favourites surfaced first. -->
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
					<a class="district-name" href="/canvas/{d.id}">{d.name}</a>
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
		color: inherit;
		text-decoration: none;
		font-weight: 600;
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