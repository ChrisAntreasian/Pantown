<script lang="ts">
	// The map plane: districts on an offset grid with pan
	// (drag / two-finger), zoom, and in-place draw mode when zoomed-in, lazy pixel
	// loading, pinned pixel tooltips, and a client-side soft-edit buffer —
	// the server RPCs stay authoritative throughout.

	import { onMount } from 'svelte';
	import { PUBLIC_SUPABASE_ANON_KEY, PUBLIC_SUPABASE_URL } from '$app/env/public';
	import {
		cellsAlongLine,
		cellKey,
		PALETTE,
		describeError,
		type CanvasParams,
		type CanvasState,
		type PixelRow
	} from '#lib/canvas';
	import {
		applyEdit,
		canEditDistrict,
		commitEditBuffer,
		previewColorDeltas,
		previewEditCosts,
		reconcileOps,
		type CommittedLookup,
		type EditOp
	} from '#lib/editBuffer';
	import { DistrictLive } from '#lib/districtLive';
	import {
		applyPixelChanges,
		describePruneLoss,
		pruneBufferAgainstServer,
		shouldReconcileOnReload,
		type LiveStatus,
		type PixelChange
	} from '#lib/live';
	import { pixelToAxial } from '#lib/hex';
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
	import { jarRemainingAmount, type InkJarsResponse } from '#lib/jars';
	import { LruCache } from '#lib/pixelCache';
	import type { MeResponse } from '../api/me/+server';
	import type { PlayerPublicInfo } from '../api/players/[id]/+server';
	import Tooltip from './Tooltip.svelte';

	let { me }: { me: MeResponse | null } = $props();

	// --- geometry constants (world units) -----------------------------------
	// Districts are drawn smaller than their grid cell so adjacent hexes keep
	// small even gaps. The pixel tile is the largest square that fits inside
	// the drawn hexagon: side = √3·R / (1 + √3/2).
	const TILE_SIDE = (Math.sqrt(3) * PLANE_DRAW_RADIUS) / (1 + Math.sqrt(3) / 2);
	const MIN_ZOOM = 0.12;
	const MAX_ZOOM = 64;
	/** Pixel rows stream in at/above this zoom; below it, shapes only — the
	 * initial whole-map fit must never request every district's pixels. */
	const PIXEL_LOAD_ZOOM = 8;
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
	let mode = $state<'navigate' | 'district' | 'edit'>('navigate');
	let selectedId = $state<string | null>(null);
	let hoveredId = $state<string | null>(null);
	const selectedMeta = $derived(placed.find((d) => d.id === selectedId) ?? null);

	// --- session identity (Edit-mode gate: public or own district) -----------
	const myId = $derived(me?.authenticated && me.profile ? me.profile.id : null);

	/** Another player's owned district is read-only from the UI — the RPCs
	 * (cell_occupied / not_your_pixel) remain the backstop. */
	const canEdit = $derived(
		myId !== null && selectedMeta !== null && canEditDistrict(myId, selectedMeta.owner_profile_id)
	);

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

	/** Districts whose forced reload arrived while a fetch was in flight. */
	const reloadPending = new Set<string>();

	/** Fetch a district's pixel rows (server rows are truth). `force` skips
	 * the cache check; a force arriving mid-fetch is followed up once so no
	 * burst is silently dropped. */
	async function ensureDistrictPixels(id: string, force = false): Promise<void> {
		if (!force && (pixelStore.has(id) || inFlight.has(id))) return;
		if (inFlight.has(id)) {
			if (force) reloadPending.add(id);
			return;
		}
		inFlight.add(id);
		try {
			const res = await fetch(`/api/districts/${encodeURIComponent(id)}/pixels`);
			if (!res.ok) throw new Error(`pixels load failed (${res.status})`);
			const body = (await res.json()) as { pixels: PixelRow[] };
			applyServerPixels(id, body.pixels);
		} catch {
			// best-effort: camera settle / poll tick / next burst retries
		} finally {
			inFlight.delete(id);
			if (reloadPending.delete(id)) void ensureDistrictPixels(id, true);
		}
	}

	/** Publish fresh server rows; in Edit mode, reconcile the soft buffer
	 * against them (server wins, stolen cells revert with a toast). */
	function applyServerPixels(id: string, pixels: PixelRow[]): void {
		pixelStore.set(id, pixels);
		syncDisplay();
		if (
			myId === null ||
			!shouldReconcileOnReload({
				districtSelected: id === selectedId,
				editMode: mode === 'edit',
				identified: true,
				committing
			})
		)
			return;
		editCommitted = new Map(pixels.map((p) => [cellKey(p.x, p.y), p]));
		const pruned = pruneBufferAgainstServer(ops.values(), editCommitted, myId);
		const notice = describePruneLoss(pruned);
		if (notice) {
			ops = pruned.ops;
			editNotice = notice;
		}
	}

	/** Apply a burst of WAL payload rows to already-loaded pixels (best effort,
	 * for quick local paint feedback). Full re-fetch still follows for truth. */
	function applyLiveDelta(id: string, changes: PixelChange[]) {
		const current = pixelStore.peek(id);
		if (!current) return;
		const next = applyPixelChanges(current, changes);
		pixelStore.set(id, next);
		syncDisplay();
	}

	// --- realtime live layer (ticket 011) ----------------------------------
	let liveStatus = $state<LiveStatus>('off');
	let painterCount = $state(0);

	// District-scoped Supabase Realtime while a district is open: pixel changes
	// trigger an immediate reload; presence drives the painter count. The
	// interval below is the safety net for a silently-dead socket: every 15s
	// while polling/off, backed off to ~60s (every 4th tick) while live.
	$effect(() => {
		const id = selectedId;
		if (id === null) {
			liveStatus = 'off';
			painterCount = 0;
			return;
		}
		const live = new DistrictLive({
			districtId: id,
			url: PUBLIC_SUPABASE_URL,
			anonKey: PUBLIC_SUPABASE_ANON_KEY,
			onPixelChanges: (changes) => {
				applyLiveDelta(id, changes);
				void ensureDistrictPixels(id, true);
			},
			onPresence: (n) => (painterCount = n),
			onStatus: (s) => (liveStatus = s)
		});
		const stop = live.start();
		let liveTicks = 0;
		const poll = setInterval(() => {
			if (liveStatus !== 'live') liveTicks = 0;
			else if (++liveTicks < 4) return;
			liveTicks = 0;
			void ensureDistrictPixels(id, true);
		}, 15000);
		return () => {
			stop();
			clearInterval(poll);
			painterCount = 0;
			liveStatus = 'off';
		};
	});

	/** Viewport-driven loading: districts in the view rect (+1 hex lookahead)
	 * stream their pixels once zoomed in; the selected district always does. */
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
			if ((mode === 'district' || mode === 'edit') && selectedId) targets.add(selectedId);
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
				const res = await fetch(`/api/players/${encodeURIComponent(id)}`);
				if (res.ok) {
					playerCache.set(id, (await res.json()) as PlayerPublicInfo);
					playerBump += 1;
				}
			} catch {
				// tooltip falls back to a neutral label; next click retries
			}
		})();
	}

	// --- pinned pixel tooltip ------------------------------------------------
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

	/** Bright perimeter outline of the pinned user's pixels. */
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

	// --- soft-edit buffer ------------------------------------------------------
	/** Committed snapshot + resolved rates for the district being edited. */
	let editRates = $state<CanvasParams | null>(null);
	let editCommitted = $state<CommittedLookup>(new Map());
	/** Buffered intents, keyed by "x,y" (one op per cell). */
	let ops = $state.raw(new Map<string, EditOp>());
	let editTool = $state<'paint' | 'erase'>('paint');
	let editColor = $state(PALETTE[2]);
	let editJarAmounts = $state<Record<string, number>>({});
	let editJarCapacities = $state<Record<string, number>>({});
	let editNotice = $state<string | null>(null);
	let confirmOpen = $state(false);
	let discardOpen = $state(false);
	let committing = $state(false);
	let commitProgress = $state<{ done: number; total: number } | null>(null);

	const editPreview = $derived.by(() => {
		if (!editRates) return null;
		try {
			return previewEditCosts(ops.values(), editCommitted, editRates, myId ?? undefined);
		} catch (err) {
			// Malformed server rates must not crash the plane — but never fail
			// silently either: surface a warning so the null preview is debuggable.
			console.warn('editPreview: cost preview failed — malformed server rates?', err);
			return null;
		}
	});
	const projectedEditJarLevels = $derived.by(() => {
		const levels: Record<string, number> = {};
		const deltas =
			editRates && myId ? previewColorDeltas(ops.values(), editCommitted, editRates, myId) : {};
		const colors = new Set<string>([
			...Object.keys(editJarAmounts),
			...Object.keys(editJarCapacities),
			...Object.keys(deltas)
		]);
		for (const color of colors) {
			const remaining = Math.max(0, (editJarAmounts[color] ?? 0) + (deltas[color] ?? 0));
			const capacity = Math.max(1, editJarCapacities[color] ?? remaining);
			levels[color] = Math.max(0, Math.min(1, remaining / capacity));
		}
		return levels;
	});

	/** Pulsing silhouette of the buffered cells. */
	const bufferOutline = $derived.by(() => {
		if (mode !== 'edit') return null;
		const cells = new Set<string>();
		for (const op of ops.values()) cells.add(cellKey(op.x, op.y));
		return cells.size > 0 ? pixelPerimeterEdges(cells) : null;
	});

	/** Rates must be non-negative integers (integer money, always). */
	function hasIntegerRates(p: CanvasParams): boolean {
		return [p.pixel_ink_cost, p.place_tax_percent, p.reclaim_tax_percent, p.reclaim_fee].every(
			(v) => v === undefined || (Number.isInteger(v) && v >= 0)
		);
	}

	/** Pull the state route (resolved rates + committed pixels) into the
	 * edit snapshot. Throws on failure or malformed rates. */
	async function loadDistrictState(districtId: string) {
		const res = await fetch(`/api/districts/${encodeURIComponent(districtId)}/state`);
		if (!res.ok) throw new Error(String(res.status));
		const body = (await res.json()) as CanvasState;
		if (!hasIntegerRates(body.params)) throw new Error('malformed server rates');
		editRates = body.params;
		editCommitted = new Map(body.pixels.map((p) => [cellKey(p.x, p.y), p]));
		refreshDistrictPixels(body.pixels);
	}

	/** Enter in-place draw mode: pull resolved rates + committed pixels. */
	async function enterEdit() {
		if (!selectedMeta || !canEditDistrict(myId, selectedMeta.owner_profile_id) || committing) return;
		try {
			await loadDistrictState(selectedMeta.id);
			ops = new Map();
			editTool = 'paint';
			editNotice = null;
			confirmOpen = false;
			discardOpen = false;
			mode = 'edit';
			void loadJarLevels();
		} catch {
			editNotice = 'Could not load district rates — try again.';
		}
	}

	async function loadJarLevels() {
		if (!me?.authenticated || !me.profile) {
			editJarAmounts = {};
			editJarCapacities = {};
			return;
		}
		try {
			const res = await fetch('/api/ink-jars');
			if (!res.ok) return;
			const body = (await res.json()) as InkJarsResponse;
			if (!body.success || !body.jars) return;
			editJarAmounts = Object.fromEntries(
				Object.entries(body.jars).map(([color, jar]) => [color.toLowerCase(), jarRemainingAmount(jar)])
			);
			editJarCapacities = Object.fromEntries(
				Object.entries(body.jars).map(([color, jar]) => [color.toLowerCase(), Math.max(1, jar.total + jar.deployed)])
			);
		} catch {
			// best-effort visual meter
		}
	}

	function hasEditColorInkAfter(next: Map<string, EditOp>, color: string): boolean {
		if (!editRates || !myId) return true;
		const deltas = previewColorDeltas(next.values(), editCommitted, editRates, myId);
		const lower = color.toLowerCase();
		const remaining = (editJarAmounts[lower] ?? 0) + (deltas[lower] ?? 0);
		return remaining >= 0;
	}

	/** Push fresh server rows into the LRU cache + reactive mirror. */
	function refreshDistrictPixels(pixels: PixelRow[]) {
		if (!selectedMeta) return;
		pixelStore.set(selectedMeta.id, pixels);
		syncDisplay();
	}

	/** The selected district's tile in world coords. */
	function selectedTile() {
		if (!selectedMeta) return null;
		return {
			x: selectedMeta.x - TILE_SIDE / 2,
			y: selectedMeta.y - TILE_SIDE / 2,
			side: TILE_SIDE,
			cells: selectedMeta.size
		};
	}

	/** Grid cell under a screen point, or null when outside the tile. */
	function cellUnderPointer(sx: number, sy: number) {
		const tile = selectedTile();
		if (!tile) return null;
		const world = screenToWorld(sx, sy);
		return cellFromWorldPoint(world.x, world.y, tile);
	}

	/** Paint/erase the cell under a pointer position (Edit mode only). */
	function paintAt(sx: number, sy: number) {
		if (!selectedMeta || !myId) return;
		const cell = cellUnderPointer(sx, sy);
		if (!cell) return;
		const from = lastPaintCell;
		const segment = from ? cellsAlongLine(from, cell) : [cell];
		for (const point of segment) {
			paintCell(point.x, point.y);
		}
		lastPaintCell = cell;
	}

	/** Apply one edit op to the buffered map (cell-space entry point for drag strokes). */
	function paintCell(x: number, y: number) {
		if (!selectedMeta || !myId) return;
		if (editNotice) editNotice = null;
		const r = applyEdit(
			ops,
			editCommitted,
			x,
			y,
			selectedMeta.size,
			editTool === 'paint' ? { type: 'paint', color: editColor } : { type: 'erase' },
			myId
		);
		if (r.rejected) {
			editNotice = describeError(r.rejected);
			return;
		}
		if (r.changed) {
			if (editTool === 'paint' && !hasEditColorInkAfter(r.ops, editColor)) {
				editNotice = describeError('insufficient_color_ink');
				return;
			}
			ops = r.ops;
		}
	}

	/** Commit buffered changes (one batch request) and reconcile. */
	async function commitBuffer() {
		if (!selectedMeta || committing || ops.size === 0) return;
		committing = true;
		commitProgress = null;
		editNotice = null;
		const districtId = selectedMeta.id;
		const pending = [...ops.values()];
		// Ops the server has confirmed so far; hoisted so the outer catch can
		// drop them from the buffer even if something throws after writes landed.
		let landed: EditOp[] = [];
		try {
			const outcome = await commitEditBuffer(pending, districtId, fetch, (done, total) => {
				commitProgress = { done, total };
			});
			landed = outcome.succeeded;
			// Reconcile against server truth (server wins) — always re-fetch.
			let stateOk = false;
			try {
				await loadDistrictState(districtId);
				stateOk = true;
				if (myId) {
					const still = reconcileOps(pending, editCommitted, myId);
					ops = new Map(still.map((o) => [cellKey(o.x, o.y), o]));
				}
			} catch {
				// State refresh failed: drop the ops the server confirmed so a
				// retry never re-charges them; keep the rest buffered.
				const done = new Set(outcome.succeeded.map((o) => cellKey(o.x, o.y)));
				const still = pending.filter((o) => !done.has(cellKey(o.x, o.y)));
				ops = new Map(still.map((o) => [cellKey(o.x, o.y), o]));
			}
			if (outcome.ok) {
				confirmOpen = false;
				discardOpen = false;
				editNotice = null;
				mode = 'edit';
				void loadJarLevels();
				return;
			}
			const f = outcome.failure;
			const spent = outcome.succeeded.length;
			editNotice =
				(spent > 0 ? `${spent} change${spent === 1 ? '' : 's'} committed, then: ` : '') +
				describeError(f?.error) +
				' Remaining changes are still buffered — fix and commit again, or Cancel.' +
				(stateOk ? '' : ' Map refresh failed — preview may be stale.');
			confirmOpen = false;
		} catch {
			// Mirror the succeeded-drop logic above: if a throw happens after
			// writes landed, keep the retry from re-charging those ops.
			// (Component-only guard; the underlying drop-on-failure behaviour is
			// unit-tested in editBuffer.test.ts.)
			if (landed.length > 0) {
				const done = new Set(landed.map((o) => cellKey(o.x, o.y)));
				const still = pending.filter((o) => !done.has(cellKey(o.x, o.y)));
				ops = new Map(still.map((o) => [cellKey(o.x, o.y), o]));
			}
			editNotice = 'Commit hit an unexpected error — try again.';
			confirmOpen = false;
		} finally {
			committing = false;
			commitProgress = null;
		}
	}

	/** Cancel: discard the buffer — nothing was ever sent to the server. */
	function cancelEdit() {
		if (committing) return;
		ops = new Map();
		confirmOpen = false;
		discardOpen = false;
		editNotice = null;
		mode = 'navigate';
		selectedId = null;
		pinnedOpen = false;
		pinned = null;
	}

	/** Cancel entry point (Escape / Cancel button): confirm before discarding
	 * a non-empty buffer so one stray keypress can't lose all drawing. */
	function requestCancel() {
		if (committing) return;
		if (ops.size > 0) {
			discardOpen = true;
			return;
		}
		cancelEdit();
	}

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
		hoveredId = id;
		mode = 'district';
		editNotice = null;
		pinnedOpen = false;
		pinned = null;
		cam.x = d.x;
		cam.y = d.y;
		cam.zoom = clampZoom((0.9 * Math.min(size.w, size.h)) / TILE_SIDE);
		void ensureDistrictPixels(id);
		if (canEditDistrict(myId, d.owner_profile_id)) {
			void enterEdit();
		}
	}

	/** Focus a district from the menu without opening the separate district page.
	 *  Scroll the plane into view, then animate the camera to that region.
	 */
	export function focusDistrict(id: string) {
		const d = placed.find((p) => p.id === id);
		if (!d) return;

		containerEl?.scrollIntoView({ behavior: 'smooth', block: 'center' });

		mode = 'navigate';
		selectedId = id;
		hoveredId = id;
		pinnedOpen = false;
		pinned = null;
		editNotice = null;

		const startX = cam.x;
		const startY = cam.y;
		const startZoom = cam.zoom;
		const targetZoom = clampZoom((0.9 * Math.min(size.w, size.h)) / TILE_SIDE);
		const startedAt = performance.now();
		const duration = 520;

		const step = (now: number) => {
			const progress = Math.min((now - startedAt) / duration, 1);
			const eased = 1 - Math.pow(1 - progress, 3);
			cam.x = startX + (d.x - startX) * eased;
			cam.y = startY + (d.y - startY) * eased;
			cam.zoom = startZoom + (targetZoom - startZoom) * eased;
			if (progress < 1) requestAnimationFrame(step);
		};

		requestAnimationFrame(step);
	}

	function exitDistrict() {
		// Leaving the district discards any uncommitted buffer (Cancel semantics).
		if (committing) return;
		ops = new Map();
		confirmOpen = false;
		discardOpen = false;
		editNotice = null;
		mode = 'navigate';
		selectedId = null;
		hoveredId = null;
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
	let painting = false;
	let lastPaintCell: { x: number; y: number } | null = null;
	let drag: { startX: number; startY: number; camX: number; camY: number; moved: boolean } | null =
		null;
	let pinch: { dist: number; zoom: number; wx: number; wy: number } | null = null;
	let clickTimer: ReturnType<typeof setTimeout> | null = null;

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
		if (pointers.size === 1 && mode === 'edit') {
			// Edit mode: single-pointer drag PAINTS into the buffer; two-finger
			// drag pans and pinch zooms (the only pan path in Edit mode).
			painting = true;
			lastPaintCell = null;
			paintAt(p.x, p.y);
			drag = null;
			pinch = null;
		} else if (pointers.size === 1) {
			drag = { startX: p.x, startY: p.y, camX: cam.x, camY: cam.y, moved: false };
			pinch = null;
		} else if (pointers.size >= 2) {
			if (clickTimer) {
				clearTimeout(clickTimer);
				clickTimer = null;
			}
			// A second pointer joins: stop painting so lifting one finger
			// mid-gesture never resumes an unintended stroke.
			painting = false;
			lastPaintCell = null;
			drag = null;
			if (pointers.size === 2) {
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
	}

	function onPointerMove(e: PointerEvent) {
		if (!pointers.has(e.pointerId)) return;
		const p = localPoint(e);
		pointers.set(e.pointerId, p);
		if (mode !== 'edit') {
			const world = screenToWorld(p.x, p.y);
			const cell = pixelToAxial(world.x, world.y, PLANE_HEX_RADIUS);
			const district = placed.find((d) => d.cell.q === cell.q && d.cell.r === cell.r);
			hoveredId = district?.id ?? null;
		}
		if (pinch) {
			const pair = twoPointers();
			if (!pair) return;
			const dist = Math.hypot(pair[0].x - pair[1].x, pair[0].y - pair[1].y) || 1;
			const mid = { x: (pair[0].x + pair[1].x) / 2, y: (pair[0].y + pair[1].y) / 2 };
			const nextZoom = clampZoom(pinch.zoom * (dist / pinch.dist));
			cam.zoom = nextZoom;
			// Keep the world point captured at gesture start under the fingers
			// — a moving midpoint is the two-finger pan (Edit mode included).
			cam.x = pinch.wx - (mid.x - size.w / 2) / nextZoom;
			cam.y = pinch.wy - (mid.y - size.h / 2) / nextZoom;
			return;
		}
		if (painting && pointers.size === 1) {
			const cell = cellUnderPointer(p.x, p.y);
			if (cell && (!lastPaintCell || cell.x !== lastPaintCell.x || cell.y !== lastPaintCell.y)) {
				paintAt(p.x, p.y);
			}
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
			if (wasTracked && drag && !drag.moved) {
				if (clickTimer) clearTimeout(clickTimer);
				clickTimer = setTimeout(() => {
					clickTimer = null;
					void handleClick(p.x, p.y);
				}, 240);
			}
			drag = null;
			painting = false;
			lastPaintCell = null;
			if (mode === 'navigate') hoveredId = null;
		}

	}

	/** Double-click: districts open directly; empty map space zooms toward the
	 * clicked world point. The delayed single click is cancelled below. */
	function onDoubleClick(e: MouseEvent) {
		if (mode !== 'navigate' || !containerEl) return;
		e.preventDefault();
		if (clickTimer) {
			clearTimeout(clickTimer);
			clickTimer = null;
		}
		if (e.target instanceof Element && e.target.closest('button, a, input')) return;

		const rect = containerEl.getBoundingClientRect();
		const sx = e.clientX - rect.left;
		const sy = e.clientY - rect.top;
		const world = screenToWorld(sx, sy);
		const cell = pixelToAxial(world.x, world.y, PLANE_HEX_RADIUS);
		const district = placed.find((d) => d.cell.q === cell.q && d.cell.r === cell.r);
		if (district) {
			enterDistrict(district.id);
			return;
		}

		const from = { ...cam };
		const targetZoom = clampZoom(cam.zoom * 2);
		const startedAt = performance.now();
		const duration = 260;
		const step = (now: number) => {
			const progress = Math.min((now - startedAt) / duration, 1);
			const eased = 1 - Math.pow(1 - progress, 3);
			const zoom = from.zoom + (targetZoom - from.zoom) * eased;
			cam.zoom = zoom;
			cam.x = world.x - (sx - size.w / 2) / zoom;
			cam.y = world.y - (sy - size.h / 2) / zoom;
			if (progress < 1) requestAnimationFrame(step);
		};
		requestAnimationFrame(step);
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
		// District mode: pixel pick → pinned owner tooltip.
		// Edit mode clicks are handled by the paint path, never here.
		if (!selectedMeta || mode === 'edit') return;
		const tile = selectedTile();
		if (!tile) return;
		const cell = cellUnderPointer(sx, sy);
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
		if (mode === 'edit') {
			// Escape = Cancel (confirms first when the buffer is non-empty).
			e.preventDefault();
			requestCancel();
			return;
		}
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

	// Persist last camera per session (sessionStorage, debounced).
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
		// Plane metadata: plain polling (realtime covers district pixels only).
		const poll = setInterval(() => void loadMeta(), 15000);
		return () => {
			ro.disconnect();
			containerEl?.removeEventListener('wheel', onWheel);
			window.removeEventListener('keydown', onKeydown, true);
			clearInterval(poll);
			if (clickTimer) clearTimeout(clickTimer);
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

	function showPixels(d: PlacedDistrict) {
		return loadedPixels.has(d.id) && (cam.zoom >= PIXEL_LOAD_ZOOM || d.id === selectedId);
	}

	function showLabel(d: PlacedDistrict) {
		return d.id === selectedId || d.id === hoveredId;
	}

	$effect(() => {
		if (me?.authenticated && me.profile) void loadJarLevels();
		else {
			editJarAmounts = {};
			editJarCapacities = {};
		}
	});

	const pinnedScreen = $derived(pinned ? worldToScreen(pinned.wx, pinned.wy) : null);

</script>

<!-- Live badge markup shared within HexPlane only; extract a <LiveChip>
component (canvas page carries a third variant) under ticket 015. -->
{#snippet liveRow()}
	<div class="live-row">
		{#if liveStatus === 'live' || liveStatus === 'polling'}
			<span class="live-badge {liveStatus}">
				{liveStatus === 'live' ? '● live' : 'polling — reconnecting…'}
			</span>
		{/if}
		{#if painterCount > 0}
			<span class="painters">{painterCount} painting here</span>
		{/if}
	</div>
{/snippet}

<div
	class="hex-plane"
	class:district-mode={mode === 'district'}
	class:edit-mode={mode === 'edit'}
	bind:this={containerEl}
	role="application"
	aria-label="city map"
	onpointerdown={onPointerDown}
	onpointermove={onPointerMove}
	onpointerup={onPointerEnd}
	onpointercancel={onPointerEnd}
	ondblclick={onDoubleClick}
	onpointerleave={() => {
		if (mode === 'navigate') hoveredId = null;
	}}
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
					<rect
						class="district-tile-shell"
						class:selected={selectedId === d.id}
						class:shared-zone={d.zone_type === 'public'}
						x={d.x - TILE_SIDE / 2}
						y={d.y - TILE_SIDE / 2}
						width={TILE_SIDE}
						height={TILE_SIDE}
						rx={2}
						ry={2}
						fill={`#${d.base_color}`}
					/>
					<image
						class="district-thumbnail"
						href={`/api/districts/${encodeURIComponent(d.id)}/thumbnail?v=${d.pixel_version}`}
						x={d.x - TILE_SIDE / 2}
						y={d.y - TILE_SIDE / 2}
						width={TILE_SIDE}
						height={TILE_SIDE}
						preserveAspectRatio="none"
						aria-hidden="true"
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
							{#if mode === 'edit' && d.id === selectedId}
								<!-- Soft-edit buffer: pulsing overlays, nothing server-side yet. -->
								{#each [...ops.values()] as op (op.x + ':' + op.y)}
									<rect
										class={op.kind === 'place' ? 'buffer-place' : 'buffer-erase'}
										x={d.x - TILE_SIDE / 2 + op.x * cellWorld}
										y={d.y - TILE_SIDE / 2 + op.y * cellWorld}
										width={cellWorld}
										height={cellWorld}
										fill={op.kind === 'place' ? `#${op.color}` : 'rgba(255,45,45,0.45)'}
									/>
								{/each}
								{#if bufferOutline}
									<g
										class="buffer-outline"
										stroke="#fff8c4"
										stroke-width={2.5 / cam.zoom}
										fill="none"
										stroke-linecap="round"
									>
										{#each bufferOutline as edge (edge[0] + ':' + edge[1] + ':' + edge[2] + ':' + edge[3])}
											<line
												x1={d.x - TILE_SIDE / 2 + edge[0] * cellWorld}
												y1={d.y - TILE_SIDE / 2 + edge[1] * cellWorld}
												x2={d.x - TILE_SIDE / 2 + edge[2] * cellWorld}
												y2={d.y - TILE_SIDE / 2 + edge[3] * cellWorld}
											/>
										{/each}
									</g>
								{/if}
							{/if}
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
					{#if showLabel(d)}
						<text
							class="district-label"
							x={d.x - TILE_SIDE / 2}
							y={d.y - TILE_SIDE / 2 - 5}
							font-size={5}
							text-anchor="start"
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
									src={`/api/districts/${encodeURIComponent(pinnedOwner.home_district_id)}/thumbnail`}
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

		{#if mode === 'edit'}
			{#if selectedMeta && editRates && editPreview}
				{@const pv = editPreview}
				{@const changeCount = ops.size}
				<section class="edit-sheet" aria-label="edit mode">
					<div class="edit-head">
						<button type="button" class="popup-back" onclick={requestCancel}>← back</button>
						<strong>{selectedMeta.name} — edit</strong>
						<span class="edit-mode-note">soft edits — nothing saved yet</span>
					</div>
					{@render liveRow()}

					{#if !confirmOpen && !discardOpen}
						<div class="tool-row" role="group" aria-label="paint tools">
							<button
								type="button"
								class="tool-erase"
								class:active={editTool === 'erase'}
								onclick={() => (editTool = editTool === 'erase' ? 'paint' : 'erase')}
								aria-pressed={editTool === 'erase'}
							>
								⌫ erase
							</button>
							{#each PALETTE as color (color)}
								{@const level = Math.max(0, Math.min(1, projectedEditJarLevels[color.toLowerCase()] ?? 1))}
								<button
									type="button"
									class="swatch"
									class:active={editTool === 'paint' && editColor === color}
									style={`--swatch-color:#${color}; --jar-level:${Math.round(level * 100)}%;`}
									onclick={() => {
										editColor = color;
										editTool = 'paint';
									}}
									aria-label={`paint ${color}`}
									aria-pressed={editTool === 'paint' && editColor === color}
								>
									<span class="swatch-fill" aria-hidden="true"></span>
								</button>
							{/each}
						</div>

						<div class="cost-preview">
							{#if changeCount === 0}
								<span class="preview-empty">
									drag to draw · two fingers pan/zoom — cost preview appears with changes
								</span>
							{:else}
								<span>
									{changeCount} change{changeCount === 1 ? '' : 's'} ·
									{#if pv.placeCount > 0} {pv.inkSpend} ink cost + {pv.taxSpend} tax{/if}
									{#if pv.reclaimCount > 0}
										 · reclaim {pv.reclaimFees} fee + {pv.reclaimTaxes} tax,
										{pv.inkRefund} ink refunded
									{/if} ·
									{pv.totalInkOut} ink out
								</span>
								{#if pv.unknownReclaims > 0}
									<span class="preview-warn">
										{pv.unknownReclaims} reclaim{pv.unknownReclaims === 1 ? '' : 's'} not in
										the loaded map — totals may be off
									</span>
								{/if}
							{/if}
						</div>
						{#if editNotice}
							<p class="edit-notice" role="status">{editNotice}</p>
						{/if}
						<div class="edit-actions">
							<button type="button" class="edit-cancel" onclick={requestCancel}>Cancel</button>
							<button
								type="button"
								class="edit-commit"
								disabled={changeCount === 0 || committing}
								onclick={() => (confirmOpen = true)}
							>
								Commit…
							</button>
						</div>
					{:else if discardOpen}
						<p class="confirm-line">
							Discard {changeCount} change{changeCount === 1 ? '' : 's'}? Nothing was saved to
							the server.
						</p>
						<div class="edit-actions">
							<button
								type="button"
								class="edit-cancel"
								onclick={() => (discardOpen = false)}
							>
								Keep editing
							</button>
							<button type="button" class="edit-commit" onclick={cancelEdit}>
								Discard
							</button>
						</div>
					{:else}
						<p class="confirm-line">
							Commit {changeCount} change{changeCount === 1 ? '' : 's'}?
							{#if pv.totalInkOut > 0}
								Spend {pv.totalInkOut} ink.
								{#if pv.inkRefund > 0}({pv.inkRefund} ink refunded by reclaims){/if}
							{:else}
								No ink spend.
							{/if}
						</p>
						{#if editNotice}
							<p class="edit-notice" role="status">{editNotice}</p>
						{/if}
						<div class="edit-actions">
							<button
								type="button"
								class="edit-cancel"
								disabled={committing}
								onclick={() => (confirmOpen = false)}
							>
								Keep editing
							</button>
							<button
								type="button"
								class="edit-commit"
								disabled={committing}
								onclick={() => void commitBuffer()}
							>
								{committing
								? commitProgress
									? `Committing ${commitProgress.done}/${commitProgress.total}…`
									: 'Committing…'
								: 'Confirm'}
							</button>
						</div>
					{/if}
				</section>
			{/if}
		{:else if mode === 'district'}
			{#if selectedMeta}
				<section class="district-popup" aria-label="district info">
					<button type="button" class="popup-back" onclick={exitDistrict}>← back</button>
					<h2>{selectedMeta.name}</h2>
					{@render liveRow()}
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
					{#if editNotice}
						<p class="edit-notice" role="alert">{editNotice}</p>
					{/if}
					{#if canEdit}
						<button type="button" class="popup-edit" onclick={() => void enterEdit()}>
							✎ Edit
						</button>
					{/if}
				</section>
			{/if}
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
		background: #808080; /* canvas base tone */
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

	.hex-plane.edit-mode {
		cursor: cell;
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

	.district-tile-shell {
		pointer-events: none; /* hit-testing goes through the global click handler */
		stroke: rgba(244, 231, 206, 0.4);
		stroke-width: 1.25;
		vector-effect: non-scaling-stroke;
		opacity: 0.92;
	}

	.district-tile-shell.selected {
		stroke: #fff8c4;
		stroke-width: 2;
	}

	.district-tile-shell.shared-zone {
		stroke: #ffd23f;
	}

	.district-thumbnail {
		pointer-events: none;
		image-rendering: pixelated;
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
		position: fixed;
		left: 0;
		right: 0;
		bottom: 0;
		z-index: 45;
		max-width: min(52rem, calc(100vw - 1rem));
		margin: 0 auto;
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

	.popup-edit {
		margin-right: 0.75rem;
		background: #3a3a3a;
		color: #ffd23f;
		border: 1px solid #666;
		border-radius: 0.5rem;
		padding: 0.45rem 0.9rem;
		min-height: 2.5rem; /* mobile touch target */
		font-size: 0.875rem;
		cursor: pointer;
	}

	/* --- soft-edit buffer rendering ---------------------------------------- */
	.buffer-place {
		animation: buffer-pulse 1.2s ease-in-out infinite;
		pointer-events: none;
	}

	.buffer-erase {
		animation: buffer-pulse 1.2s ease-in-out infinite;
		pointer-events: none;
	}

	.buffer-outline {
		pointer-events: none;
		animation: buffer-pulse 1.2s ease-in-out infinite;
	}

	@keyframes buffer-pulse {
		0%,
		100% {
			opacity: 1;
		}
		50% {
			opacity: 0.45;
		}
	}

	@media (prefers-reduced-motion: reduce) {
		.buffer-place,
		.buffer-erase,
		.buffer-outline {
			animation: none;
		}
	}

	/* --- edit sheet (cost preview + commit/cancel) -------------------------- */
	.edit-sheet {
		position: fixed;
		left: 0;
		right: 0;
		bottom: 0;
		z-index: 50;
		max-width: min(52rem, calc(100vw - 1rem));
		margin: 0 auto;
		padding: 0.75rem 1rem calc(0.75rem + env(safe-area-inset-bottom, 0px));
		background: rgba(20, 20, 20, 0.94);
		border-top: 1px solid #3a3a3a;
		border-radius: 0.75rem 0.75rem 0 0;
		color: #f4e7ce;
	}

	.edit-head {
		display: flex;
		align-items: baseline;
		gap: 0.5rem;
		margin-bottom: 0.5rem;
	}

	.edit-head .popup-back {
		position: static;
		margin-right: 0.25rem;
		min-height: 2rem;
		padding: 0.3rem 0.6rem;
	}

	.edit-mode-note {
		font-size: 0.6875rem;
		text-transform: uppercase;
		letter-spacing: 0.06em;
		opacity: 0.65;
	}

	/* --- live/presence indicator (ticket 011) ----------------------------- */
	.live-row {
		display: flex;
		align-items: center;
		gap: 0.5rem;
		margin-bottom: 0.4rem;
		font-size: 0.75rem;
	}

	.live-badge {
		padding: 0.1rem 0.45rem;
		border-radius: 999px;
		text-transform: uppercase;
		letter-spacing: 0.06em;
	}

	.live-badge.live {
		color: #7ac74f;
		border: 1px solid #7ac74f55;
	}

	.live-badge.polling {
		color: #ffb04f;
		border: 1px solid #ffb04f55;
	}

	.painters {
		opacity: 0.8;
	}

	.tool-row {
		display: flex;
		flex-wrap: wrap;
		/* Gap must stay ≥ 2× the ::after inset below so neighbour hit areas
		   touch but never overlap; the swatch stays 1.75rem visually. */
		gap: 1rem;
		margin-bottom: 0.5rem;
	}

	.tool-row .swatch {
		position: relative;
		width: 1.75rem;
		height: 1.75rem;
		border-radius: 0.28rem 0.28rem 0.46rem 0.46rem;
		border: 2px solid rgba(255, 255, 255, 0.65);
		background: rgba(0, 0, 0, 0.25);
		cursor: pointer;
		padding: 0;
	}

	.tool-row .swatch .swatch-fill {
		position: absolute;
		inset: auto 0 0 0;
		height: var(--jar-level, 100%);
		background: var(--swatch-color, #808080);
		border-radius: 0.2rem;
	}

	.tool-row .swatch::before {
		content: '';
		position: absolute;
		top: 0.08rem;
		left: 28%;
		width: 44%;
		height: 0.18rem;
		border-radius: 0.22rem;
		border: 1px solid rgba(255, 255, 255, 0.42);
		background: rgba(0, 0, 0, 0.2);
	}

	.tool-row .swatch::after {
		content: '';
		position: absolute;
		left: 0.12rem;
		top: 0.25rem;
		bottom: 0.24rem;
		width: 0.18rem;
		border-radius: 999px;
		background: rgba(255, 255, 255, 0.25);
		pointer-events: none;
	}

	/* Invisible extension to a 44px touch target without changing the swatch
	 * (1.75rem + 2 × 0.5rem = 2.75rem = 44px); the 1rem row gap keeps these
	 * hit areas from overlapping neighbours. */
	.tool-row .swatch::after {
		content: '';
		position: absolute;
		inset: -0.5rem;
	}

	.tool-row .swatch.active {
		border-color: #fff8c4;
	}

	.tool-erase {
		background: #3a3a3a;
		color: #f4e7ce;
		border: 1px solid #666;
		border-radius: 0.375rem;
		min-height: 2.75rem; /* mobile touch target */
		padding: 0 0.75rem;
		font-size: 0.75rem;
		cursor: pointer;
	}

	.tool-erase.active {
		border-color: #ff2d2d;
		color: #ff8f8f;
	}

	.cost-preview {
		font-size: 0.8125rem;
		margin-bottom: 0.5rem;
	}

	.preview-empty {
		opacity: 0.6;
	}

	.preview-warn {
		display: block;
		margin-top: 0.15rem;
		font-size: 0.75rem;
		color: #ffb04f;
	}

	.edit-notice {
		margin: 0 0 0.5rem;
		font-size: 0.8125rem;
		color: #ffb04f;
	}

	.confirm-line {
		margin: 0 0 0.5rem;
		font-size: 0.9375rem;
	}

	.edit-actions {
		display: flex;
		gap: 0.5rem;
	}

	.edit-actions button {
		flex: 1;
		min-height: 2.75rem; /* mobile touch targets */
		border-radius: 0.5rem;
		font-size: 0.9375rem;
		cursor: pointer;
	}

	.edit-cancel {
		background: #3a3a3a;
		color: #eee;
		border: 1px solid #666;
	}

	.edit-commit {
		background: #ffd23f;
		color: #1a1a1a;
		border: 1px solid #d4a800;
		font-weight: 600;
	}

	.edit-commit:disabled {
		opacity: 0.4;
		cursor: default;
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

		.edit-sheet {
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