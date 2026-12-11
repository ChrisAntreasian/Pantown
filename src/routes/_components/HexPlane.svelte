<script lang="ts">
	// The hex plane (ticket 018, design brief §3/§4/§7): districts on an
	// offset-honeycomb (axial) grid, pan (drag) + zoom (wheel/pinch), Navigate
	// → District modes, viewport-driven lazy pixel loading with LRU eviction,
	// and click-pinned pixel tooltips with home-base thumbnail + outline.
	//
	// Renderer decision (ticket task 7): the plane hosts its OWN SVG renderer —
	// districts are hexagonal regions, not the per-district square <img> tile,
	// so /canvas/[id] keeps its existing TileView untouched. Pixels render as
	// SVG rects from the lazily-fetched rows (same data the outline/tooltip
	// use), which keeps zoom levels per-view and avoids N tile requests.
	//
	// Server-authoritative: everything here is read-only display; mutation
	// arrives with ticket 019. No WebSockets — metadata refresh polls.

	import { onMount } from 'svelte';
	import type { PixelRow } from '#lib/canvas';
	import { hexCorners, pixelToAxial } from '#lib/hex';
	import {
		PLANE_DRAW_RADIUS,
		PLANE_HEX_RADIUS,
		cellFromWorldPoint,
		pixelPerimeterEdges,
		resolvePlanePositions,
		visibleDistrictIds,
		type PlacedDistrict,
		type PlaneDistrictMeta
	} from '#lib/plane';
	import { LruCache } from '#lib/pixelCache';
	import type { PlayerPublicInfo } from '../api/players/[id]/+server';
	import Tooltip from './Tooltip.svelte';

	// --- geometry constants (world units) -----------------------------------
	// Districts are drawn smaller than their grid cell so adjacent hexes keep
	// the "small even gaps" layout rule (design §3). The pixel tile is the
	// largest square that fits entirely inside the drawn hexagon:
	// side = √3·R / (1 + √3/2).
	const TILE_SIDE = (Math.sqrt(3) * PLANE_DRAW_RADIUS) / (1 + Math.sqrt(3) / 2);
	const MIN_ZOOM = 0.12;
	const MAX_ZOOM = 64;
	/**
	 * Pixel rows stream in at/above this zoom; below it, shapes only. Set high
	 * enough that the initial whole-map fit (which can reach ~1.5–4× on small
	 * screens) never triggers a pixel request — "opening the map does not
	 * request every district's pixels" (ticket 018 acceptance).
	 */
	const PIXEL_LOAD_ZOOM = 8;
	/** District name labels appear at/above this zoom. */
	const LABEL_ZOOM = 0.5;
	/** Max districts whose pixels stay resident (LRU capacity). */
	const PIXEL_CAPACITY = 8;
	const CAMERA_STORAGE_KEY = 'plane-camera-v1';

	// --- data ---------------------------------------------------------------
	let metas = $state<PlaneDistrictMeta[] | null>(null);
	let loadError = $state<string | null>(null);
	const placed = $derived(metas ? resolvePlanePositions(metas) : ([] as PlacedDistrict[]));

	// --- camera & viewport ---------------------------------------------------
	let cam = $state({ x: 0, y: 0, zoom: 1 });
	let size = $state({ w: 0, h: 0 });
	let containerEl = $state<HTMLDivElement | null>(null);
	let didInitialFit = false;

	// --- modes ---------------------------------------------------------------
	let mode = $state<'navigate' | 'district'>('navigate');
	let selectedId = $state<string | null>(null);
	const selectedMeta = $derived(placed.find((d) => d.id === selectedId) ?? null);

	// --- lazy pixel cache (LRU store + reactive display mirror) --------------
	const pixelStore = new LruCache<string, PixelRow[]>(PIXEL_CAPACITY);
	let loadedPixels = $state(new Map<string, PixelRow[]>());
	const inFlight = new Set<string>();

	function syncDisplay() {
		// Mirror the store into the reactive display map (without touching
		// recency — rendering must never disturb eviction order).
		const next = new Map<string, PixelRow[]>();
		for (const id of pixelStore.keys()) {
			const rows = pixelStore.peek(id);
			if (rows) next.set(id, rows);
		}
		loadedPixels = next;
	}

	/** Fetch pixel rows for one district into the cache (idempotent). */
	async function ensureDistrictPixels(id: string): Promise<void> {
		if (pixelStore.has(id) || inFlight.has(id)) return;
		inFlight.add(id);
		try {
			const res = await fetch(`/api/districts/${id}/pixels`);
			if (!res.ok) throw new Error(`pixels load failed (${res.status})`);
			const body = (await res.json()) as { pixels: PixelRow[] };
			pixelStore.set(id, body.pixels);
			syncDisplay();
		} catch {
			// best-effort: the next camera settle / mode change retries
		} finally {
			inFlight.delete(id);
		}
	}

	/**
	 * Viewport-driven loading (design §3): districts in the view rect (+1 hex
	 * lookahead) stream their pixels once zoomed in; the selected district
	 * always does. Far districts fall out via the LRU eviction in the store.
	 */
	$effect(() => {
		// Track camera/viewport/selection so pans and zooms re-evaluate.
		void cam.x;
		void cam.y;
		void cam.zoom;
		void size.w;
		void size.h;
		void mode;
		void selectedId;
		const current = placed;
		if (!metas || size.w === 0) return;
		const timer = setTimeout(() => {
			const targets = new Set<string>();
			if (cam.zoom >= PIXEL_LOAD_ZOOM) {
				const rect = {
					x: cam.x - size.w / 2 / cam.zoom,
					y: cam.y - size.h / 2 / cam.zoom,
					width: size.w / cam.zoom,
					height: size.h / cam.zoom
				};
				for (const id of visibleDistrictIds(current, rect, PLANE_HEX_RADIUS, 1)) {
					targets.add(id);
				}
			}
			if (mode === 'district' && selectedId) targets.add(selectedId);
			for (const id of targets) void ensureDistrictPixels(id);
		}, 150);
		return () => clearTimeout(timer);
	});

	// --- owner profile info (pixel tooltip: name + home district) -----------
	const playerCache = new Map<string, PlayerPublicInfo>();
	let playerBump = $state(0);

	function loadPlayerInfo(id: string): void {
		if (playerCache.has(id)) return;
		void (async () => {
			try {
				const res = await fetch(`/api/players/${id}`);
				if (res.ok) {
					playerCache.set(id, (await res.json()) as PlayerPublicInfo);
					playerBump += 1;
				}
			} catch {
				// tooltip falls back to a neutral label; next click retries
			}
		})();
	}

	// --- pinned pixel tooltip (design §7) ------------------------------------
	let pinned = $state<{
		districtId: string;
		ownerProfileId: string;
		wx: number;
		wy: number;
		color: string;
	} | null>(null);
	let pinnedOpen = $state(false);

	// External close (back button, mode exit): mirror into the Tooltip.
	$effect(() => {
		if (!pinnedOpen && pinned) pinned = null;
	});
	function onPinnedChange(open: boolean) {
		pinnedOpen = open;
	}

	const pinnedOwner = $derived.by(() => {
		void playerBump;
		return pinned ? (playerCache.get(pinned.ownerProfileId) ?? null) : null;
	});
	const pinnedHome = $derived.by(() => {
		void playerBump;
		if (!pinnedOwner?.home_district_id) return null;
		return placed.find((d) => d.id === pinnedOwner.home_district_id) ?? null;
	});

	/** Bright perimeter outline of the pinned user's pixels (§7). */
	const pinnedOutline = $derived.by(() => {
		void playerBump;
		if (!pinned) return null;
		const rows = loadedPixels.get(pinned.districtId);
		if (!rows) return null;
		const cells = new Set<string>();
		for (const p of rows) {
			if (p.owner_profile_id === pinned.ownerProfileId) cells.add(`${p.x},${p.y}`);
		}
		return pixelPerimeterEdges(cells);
	});

	// --- coordinate helpers ---------------------------------------------------
	function screenToWorld(sx: number, sy: number) {
		return {
			x: cam.x + (sx - size.w / 2) / cam.zoom,
			y: cam.y + (sy - size.h / 2) / cam.zoom
		};
	}
	function worldToScreen(wx: number, wy: number) {
		return {
			x: (wx - cam.x) * cam.zoom + size.w / 2,
			y: (wy - cam.y) * cam.zoom + size.h / 2
		};
	}
	function clampZoom(z: number) {
		return Math.min(MAX_ZOOM, Math.max(MIN_ZOOM, z));
	}

	// --- modes -----------------------------------------------------------------
	function enterDistrict(id: string) {
		const d = placed.find((p) => p.id === id);
		if (!d) return;
		selectedId = id;
		mode = 'district';
		pinnedOpen = false;
		pinned = null;
		cam.x = d.x;
		cam.y = d.y;
		cam.zoom = clampZoom((0.9 * Math.min(size.w, size.h)) / TILE_SIDE);
		void ensureDistrictPixels(id);
	}

	function exitDistrict() {
		mode = 'navigate';
		selectedId = null;
		pinnedOpen = false;
		pinned = null;
	}

	function gotoHomeDistrict() {
		const home = pinnedHome;
		pinnedOpen = false;
		pinned = null;
		if (home) enterDistrict(home.id);
	}

	// --- pointer interaction: drag-pan, pinch-zoom, click ----------------------
	const pointers = new Map<number, { x: number; y: number }>();
	let drag: { startX: number; startY: number; camX: number; camY: number; moved: boolean } | null =
		null;
	let pinch: { dist: number; zoom: number; wx: number; wy: number } | null = null;

	function localPoint(e: PointerEvent) {
		const rect = containerEl?.getBoundingClientRect();
		return { x: e.clientX - (rect?.left ?? 0), y: e.clientY - (rect?.top ?? 0) };
	}

	function twoPointers() {
		const pts = [...pointers.values()];
		return pts.length >= 2 ? [pts[0], pts[1]] : null;
	}

	function onPointerDown(e: PointerEvent) {
		if (!containerEl) return;
		// Overlay UI (popup buttons, tooltip link) owns its own clicks — don't
		// start a pan/drag or hit-test the plane underneath.
		if (e.target instanceof Element && e.target.closest('button, a, input')) return;
		containerEl.setPointerCapture(e.pointerId);
		const p = localPoint(e);
		pointers.set(e.pointerId, p);
		if (pointers.size === 1) {
			drag = { startX: p.x, startY: p.y, camX: cam.x, camY: cam.y, moved: false };
			pinch = null;
		} else if (pointers.size === 2) {
			drag = null;
			const [a, b] = twoPointers()!;
			const mid = { x: (a.x + b.x) / 2, y: (a.y + b.y) / 2 };
			const worldMid = screenToWorld(mid.x, mid.y);
			pinch = {
				dist: Math.hypot(a.x - b.x, a.y - b.y) || 1,
				zoom: cam.zoom,
				wx: worldMid.x,
				wy: worldMid.y
			};
		}
	}

	function onPointerMove(e: PointerEvent) {
		if (!pointers.has(e.pointerId)) return;
		const p = localPoint(e);
		pointers.set(e.pointerId, p);
		if (pinch) {
			const pair = twoPointers();
			if (!pair) return;
			const dist = Math.hypot(pair[0].x - pair[1].x, pair[0].y - pair[1].y) || 1;
			const mid = { x: (pair[0].x + pair[1].x) / 2, y: (pair[0].y + pair[1].y) / 2 };
			const nextZoom = clampZoom(pinch.zoom * (dist / pinch.dist));
			cam.zoom = nextZoom;
			// Keep the world point captured at pinch start under the fingers.
			cam.x = pinch.wx - (mid.x - size.w / 2) / nextZoom;
			cam.y = pinch.wy - (mid.y - size.h / 2) / nextZoom;
			return;
		}
		if (!drag) return;
		const dx = p.x - drag.startX;
		const dy = p.y - drag.startY;
		if (!drag.moved && Math.hypot(dx, dy) > 5) drag.moved = true;
		if (drag.moved) {
			cam.x = drag.camX - dx / cam.zoom;
			cam.y = drag.camY - dy / cam.zoom;
		}
	}

	function onPointerEnd(e: PointerEvent) {
		const wasTracked = pointers.has(e.pointerId);
		const p = localPoint(e);
		pointers.delete(e.pointerId);
		if (containerEl?.hasPointerCapture(e.pointerId)) {
			containerEl.releasePointerCapture(e.pointerId);
		}
		if (pointers.size < 2) pinch = null;
		if (pointers.size === 0) {
			if (wasTracked && drag && !drag.moved) void handleClick(p.x, p.y);
			drag = null;
		}
	}

	/** Click (not drag) — mode-dependent behaviour. */
	async function handleClick(sx: number, sy: number) {
		const world = screenToWorld(sx, sy);
		if (mode === 'navigate') {
			const cell = pixelToAxial(world.x, world.y, PLANE_HEX_RADIUS);
			const d = placed.find((p) => p.cell.q === cell.q && p.cell.r === cell.r);
			if (d) enterDistrict(d.id);
			return;
		}
		// District mode: pixel pick → pinned owner tooltip (§7).
		if (!selectedMeta) return;
		const tile = {
			x: selectedMeta.x - TILE_SIDE / 2,
			y: selectedMeta.y - TILE_SIDE / 2,
			side: TILE_SIDE,
			cells: selectedMeta.size
		};
		const cell = cellFromWorldPoint(world.x, world.y, tile);
		if (!cell) {
			pinnedOpen = false;
			return;
		}
		await ensureDistrictPixels(selectedMeta.id);
		const pixel = loadedPixels
			.get(selectedMeta.id)
			?.find((p) => p.x === cell.x && p.y === cell.y);
		if (!pixel) {
			pinnedOpen = false;
			pinned = null;
			return;
		}
		const cellWorld = TILE_SIDE / selectedMeta.size;
		pinned = {
			districtId: selectedMeta.id,
			ownerProfileId: pixel.owner_profile_id,
			color: pixel.color_hex,
			wx: tile.x + (cell.x + 0.5) * cellWorld,
			wy: tile.y + (cell.y + 0.5) * cellWorld
		};
		loadPlayerInfo(pixel.owner_profile_id);
		pinnedOpen = true;
	}

	// --- wheel zoom (non-passive so we can preventDefault) ----------------------
	function onWheel(e: WheelEvent) {
		e.preventDefault();
		const rect = containerEl?.getBoundingClientRect();
		const mx = e.clientX - (rect?.left ?? 0);
		const my = e.clientY - (rect?.top ?? 0);
		const before = screenToWorld(mx, my);
		cam.zoom = clampZoom(cam.zoom * Math.exp(-e.deltaY * 0.0015));
		const after = screenToWorld(mx, my);
		cam.x += before.x - after.x;
		cam.y += before.y - after.y;
	}

	// --- Escape: exit District mode (Tooltip's own stack handles pinned first) ---
	function onKeydown(e: KeyboardEvent) {
		if (e.key !== 'Escape') return;
		if (pinnedOpen) return; // topmost tooltip consumes it
		if (mode === 'district') {
			e.preventDefault();
			exitDistrict();
		}
	}

	// --- initial fit + camera persistence ----------------------------------------
	function fitToMap() {
		if (placed.length === 0) return;
		let minX = Infinity;
		let minY = Infinity;
		let maxX = -Infinity;
		let maxY = -Infinity;
		for (const d of placed) {
			minX = Math.min(minX, d.x);
			minY = Math.min(minY, d.y);
			maxX = Math.max(maxX, d.x);
			maxY = Math.max(maxY, d.y);
		}
		// A lone district shouldn't fill the screen — keep a minimum span so
		// the "whole map" view reads as a plane with neighbours coming.
		const spanX = Math.max(maxX - minX + PLANE_HEX_RADIUS * 8, PLANE_HEX_RADIUS * 8);
		const spanY = Math.max(maxY - minY + PLANE_HEX_RADIUS * 6, PLANE_HEX_RADIUS * 6);
		cam.x = (minX + maxX) / 2;
		cam.y = (minY + maxY) / 2;
		cam.zoom = clampZoom(Math.min(size.w / spanX, size.h / spanY));
	}

	$effect(() => {
		if (didInitialFit || !metas || size.w === 0 || placed.length === 0) return;
		didInitialFit = true;
		let restored = false;
		try {
			const raw = sessionStorage.getItem(CAMERA_STORAGE_KEY);
			if (raw) {
				const saved = JSON.parse(raw) as { x: number; y: number; zoom: number };
				if (
					Number.isFinite(saved.x) &&
					Number.isFinite(saved.y) &&
					Number.isFinite(saved.zoom)
				) {
					cam.x = saved.x;
					cam.y = saved.y;
					cam.zoom = clampZoom(saved.zoom);
					restored = true;
				}
			}
		} catch {
			// private-mode / corrupt entry — fall through to the fit
		}
		if (!restored) fitToMap();
	});

	// Persist last camera per session (design §4 — cheap localStorage-style).
	$effect(() => {
		const { x, y, zoom } = cam;
		const timer = setTimeout(() => {
			try {
				sessionStorage.setItem(CAMERA_STORAGE_KEY, JSON.stringify({ x, y, zoom }));
			} catch {
				// non-fatal
			}
		}, 300);
		return () => clearTimeout(timer);
	});

	// --- lifecycle ------------------------------------------------------------------
	onMount(() => {
		const ro = new ResizeObserver((entries) => {
			const rect = entries[0]?.contentRect;
			if (rect) size = { w: rect.width, h: rect.height };
		});
		if (containerEl) ro.observe(containerEl);
		containerEl?.addEventListener('wheel', onWheel, { passive: false });
		// Capture phase: runs before Tooltip's bubble-phase window listener,
		// so `pinnedOpen` gating is reliable.
		window.addEventListener('keydown', onKeydown, true);
		void loadMeta();
		// Polled metadata refresh — no WebSockets in MVP (architecture §E).
		const poll = setInterval(() => void loadMeta(), 15000);
		return () => {
			ro.disconnect();
			containerEl?.removeEventListener('wheel', onWheel);
			window.removeEventListener('keydown', onKeydown, true);
			clearInterval(poll);
		};
	});

	async function loadMeta() {
		try {
			const res = await fetch('/api/plane');
			if (!res.ok) throw new Error(`plane load failed (${res.status})`);
			metas = (await res.json()) as PlaneDistrictMeta[];
			loadError = null;
		} catch {
			loadError = 'Could not load the city map.';
		}
	}

	// --- render helpers -----------------------------------------------------------
	function hexPoints(d: PlacedDistrict) {
		return hexCorners(d.x, d.y, PLANE_DRAW_RADIUS)
			.map(([x, y]) => `${x},${y}`)
			.join(' ');
	}

	function showPixels(d: PlacedDistrict) {
		return loadedPixels.has(d.id) && (cam.zoom >= PIXEL_LOAD_ZOOM || d.id === selectedId);
	}

	const pinnedScreen = $derived(pinned ? worldToScreen(pinned.wx, pinned.wy) : null);
</script>

<div
	class="hex-plane"
	class:district-mode={mode === 'district'}
	bind:this={containerEl}
	role="application"
	aria-label="city map"
	onpointerdown={onPointerDown}
	onpointermove={onPointerMove}
	onpointerup={onPointerEnd}
	onpointercancel={onPointerEnd}
>
	{#if loadError && !metas}
		<p class="plane-status" role="alert">
			{loadError} <button type="button" onclick={() => void loadMeta()}>retry</button>
		</p>
	{:else if !metas}
		<p class="plane-status">loading the plane…</p>
	{:else if placed.length === 0}
		<p class="plane-status">no districts on the plane yet</p>
	{:else}
		<svg
			width={size.w || 1}
			height={size.h || 1}
			aria-hidden="true"
			style="display:block; touch-action:none;"
		>
			<g
				transform={`translate(${size.w / 2} ${size.h / 2}) scale(${cam.zoom}) translate(${-cam.x} ${-cam.y})`}
			>
				{#each placed as d (d.id)}
					{@const cellWorld = TILE_SIDE / d.size}
					<polygon
						class="district-hex"
						class:selected={selectedId === d.id}
						points={hexPoints(d)}
						fill={`#${d.base_color}`}
						stroke={d.owner_profile_id ? '#ffd23f' : 'rgba(244,231,206,0.45)'}
						stroke-width={d.owner_profile_id ? 2 : 1.25}
						stroke-linejoin="round"
						vector-effect="non-scaling-stroke"
					/>
					{#if showPixels(d)}
						<g>
							<rect
								x={d.x - TILE_SIDE / 2}
								y={d.y - TILE_SIDE / 2}
								width={TILE_SIDE}
								height={TILE_SIDE}
								fill={`#${d.base_color}`}
							/>
							{#each loadedPixels.get(d.id) ?? [] as p (p.x + ':' + p.y)}
								<rect
									x={d.x - TILE_SIDE / 2 + p.x * cellWorld}
									y={d.y - TILE_SIDE / 2 + p.y * cellWorld}
									width={cellWorld}
									height={cellWorld}
									fill={`#${p.color_hex}`}
								/>
							{/each}
						</g>
					{/if}
					{#if d.id === selectedId && pinnedOutline}
						<g stroke="#fff8c4" stroke-width={2.5 / cam.zoom} fill="none" stroke-linecap="round">
							{#each pinnedOutline as edge (edge[0] + ':' + edge[1] + ':' + edge[2] + ':' + edge[3])}
								<line
									x1={d.x - TILE_SIDE / 2 + edge[0] * cellWorld}
									y1={d.y - TILE_SIDE / 2 + edge[1] * cellWorld}
									x2={d.x - TILE_SIDE / 2 + edge[2] * cellWorld}
									y2={d.y - TILE_SIDE / 2 + edge[3] * cellWorld}
								/>
							{/each}
						</g>
					{/if}
					{#if cam.zoom >= LABEL_ZOOM}
						<text
							class="district-label"
							x={d.x}
							y={d.y + PLANE_HEX_RADIUS + 8}
							font-size={7}
							text-anchor="middle"
						>
							{d.name}
						</text>
					{/if}
				{/each}
			</g>
		</svg>

		{#if pinned && pinnedScreen && mode === 'district'}
			{@const p = pinned}
			<span
				class="pin-anchor"
				style="left:{pinnedScreen.x}px; top:{pinnedScreen.y}px;"
			>
				<Tooltip
					mode="click"
					placement="auto"
					interactive
					bind:open={pinnedOpen}
					onpinned={onPinnedChange}
				>
					{#snippet children()}
						<span class="pin-dot" style={`background:#${p.color}`} aria-hidden="true"></span>
					{/snippet}
					{#snippet content()}
						<strong>
							{pinnedOwner?.display_name ?? 'another player'}
						</strong>
						<div class="pin-swatch">pixel #{p.color}</div>
						{#if pinnedOwner?.home_district_id}
							{#if pinnedHome}
								<img
									class="pin-thumb"
									src="/api/districts/{pinnedOwner.home_district_id}/thumbnail"
									alt={`${pinnedOwner.display_name}'s home base (${pinnedHome.name})`}
									width="64"
									height="64"
								/>
								<button type="button" class="pin-link" onclick={gotoHomeDistrict}>
									→ {pinnedHome.name}
								</button>
							{:else}
								<div class="pin-swatch">home district unknown</div>
							{/if}
						{:else}
							<div class="pin-swatch">no home base yet</div>
						{/if}
					{/snippet}
				</Tooltip>
			</span>
		{/if}

		{#if mode === 'district'}
			{#if selectedMeta}
				<section class="district-popup" aria-label="district info">
					<button type="button" class="popup-back" onclick={exitDistrict}>← back</button>
					<h2>{selectedMeta.name}</h2>
					<dl>
						<div>
							<dt>owner</dt>
							<dd>{selectedMeta.owner_name ?? 'unclaimed'}</dd>
						</div>
						<div>
							<dt>revenue</dt>
							<dd>{selectedMeta.lifetime_rent_tokens} tokens lifetime</dd>
						</div>
						<div>
							<dt>pixels</dt>
							<dd>{selectedMeta.pixel_count} / {selectedMeta.size * selectedMeta.size}</dd>
						</div>
					</dl>
					<a class="popup-canvas" href="/canvas/{selectedMeta.id}">open full canvas</a>
				</section>
			{/if}
		{:else}
			<p class="mode-hint">tap a district to zoom in</p>
		{/if}
	{/if}
</div>

<style>
	/* Mobile-first: the plane fills its section on phones; desktop just gets
	   more room (min-width queries scale up). */
	.hex-plane {
		position: relative;
		width: 100%;
		height: 100%;
		min-height: 24rem;
		overflow: hidden;
		background: #808080; /* canvas base tone (concept.md §2.11) */
		touch-action: none; /* pan/pinch are handled by pointer events */
		cursor: grab;
		user-select: none;
		-webkit-user-select: none;
	}

	.hex-plane:active {
		cursor: grabbing;
	}

	.hex-plane.district-mode {
		cursor: crosshair;
	}

	.plane-status {
		position: absolute;
		inset: 0;
		display: flex;
		align-items: center;
		justify-content: center;
		gap: 0.5rem;
		margin: 0;
		color: #f4e7ce;
		font-size: 0.875rem;
	}

	.plane-status button {
		background: #3a3a3a;
		color: #eee;
		border: 1px solid #666;
		border-radius: 0.5rem;
		padding: 0.4rem 0.8rem;
		cursor: pointer;
	}

	.district-hex {
		pointer-events: none; /* hit-testing goes through the global click handler */
	}

	.district-hex.selected {
		stroke: #fff8c4;
	}

	.district-label {
		pointer-events: none;
		fill: #f4e7ce;
		paint-order: stroke;
		stroke: rgba(0, 0, 0, 0.55);
		stroke-width: 2px;
		font-family: system-ui, -apple-system, sans-serif;
		letter-spacing: 0.02em;
	}

	.mode-hint {
		position: absolute;
		bottom: 0.75rem;
		left: 50%;
		transform: translateX(-50%);
		margin: 0;
		padding: 0.3rem 0.7rem;
		border-radius: 999px;
		background: rgba(0, 0, 0, 0.45);
		color: rgba(244, 231, 206, 0.85);
		font-size: 0.75rem;
		pointer-events: none;
	}

	/* --- pinned pixel tooltip anchor --------------------------------------- */
	.pin-anchor {
		position: absolute;
		z-index: 30;
		transform: translate(-50%, -50%);
	}

	.pin-dot {
		display: block;
		width: 0.75rem;
		height: 0.75rem;
		border-radius: 50%;
		border: 2px solid #fff8c4;
		box-shadow: 0 0 6px rgba(0, 0, 0, 0.6);
	}

	.pin-swatch {
		margin-top: 0.25rem;
		opacity: 0.85;
	}

	.pin-thumb {
		display: block;
		width: 4rem;
		height: 4rem;
		margin-top: 0.35rem;
		border-radius: 0.25rem;
		border: 1px solid #3a3a3a;
		image-rendering: pixelated;
	}

	.pin-link {
		display: inline-block;
		margin-top: 0.35rem;
		padding: 0.35rem 0.7rem;
		border-radius: 0.375rem;
		border: 1px solid #5a5a5a;
		background: #2d2d2d;
		color: #ffd23f;
		font-size: 0.8125rem;
		cursor: pointer;
	}

	/* --- district-mode info popup (bottom sheet) ---------------------------- */
	.district-popup {
		position: absolute;
		left: 0;
		right: 0;
		bottom: 0;
		z-index: 20;
		padding: 0.75rem 1rem calc(0.75rem + env(safe-area-inset-bottom, 0px));
		background: rgba(20, 20, 20, 0.92);
		border-top: 1px solid #3a3a3a;
		border-radius: 0.75rem 0.75rem 0 0;
		color: #f4e7ce;
	}

	.popup-back {
		position: absolute;
		top: 0.5rem;
		right: 0.75rem;
		background: #3a3a3a;
		color: #eee;
		border: 1px solid #666;
		border-radius: 0.5rem;
		padding: 0.45rem 0.9rem;
		min-height: 2.5rem; /* mobile touch target */
		font-size: 0.875rem;
		cursor: pointer;
	}

	.district-popup h2 {
		margin: 0 4.5rem 0.4rem 0;
		font-size: 1.05rem;
	}

	.district-popup dl {
		display: flex;
		flex-wrap: wrap;
		gap: 0.35rem 1.25rem;
		margin: 0 0 0.5rem;
	}

	.district-popup dt {
		font-size: 0.6875rem;
		text-transform: uppercase;
		letter-spacing: 0.06em;
		opacity: 0.65;
	}

	.district-popup dd {
		margin: 0;
		font-size: 0.875rem;
	}

	.popup-canvas {
		color: #9ecbff;
		font-size: 0.875rem;
	}

	@media (min-width: 48rem) {
		.district-popup {
			left: 50%;
			right: auto;
			transform: translateX(-50%);
			width: min(28rem, 90%);
			border-radius: 0.75rem;
			border: 1px solid #3a3a3a;
			bottom: 1rem;
		}
	}
</style>