// Pure map-plane helpers — district placement resolution, viewport-driven
// lazy-loading culling, and pixel perimeter outlines. No Svelte, no network;
// the plane component and the API routes share these.

import { axialKey, axialToPixel, hexNeighbors, type Axial } from './hex';

/** One district's plane metadata, as returned by /api/plane. */
export interface PlaneDistrictMeta {
	id: string;
	name: string;
	size: number;
	zone_type: string;
	base_color: string;
	pixel_version: number;
	/** Axial plane coords; null until the banker places the district (021/010). */
	plane_q: number | null;
	plane_r: number | null;
	owner_profile_id: string | null;
	owner_name: string | null;
	pixel_count: number;
	/** Lifetime rent tokens earned by this district (ledger sum, fee_kind=rent). */
	lifetime_rent_tokens: number;
}

/** A district resolved to a world position + its plane cell. */
export interface PlacedDistrict extends PlaneDistrictMeta {
	cell: Axial;
	/** World-space hex centre. */
	x: number;
	y: number;
}

/**
 * World-space circumradius of one plane hex cell. Shared constant so the
 * grid spacing ("small even gaps") matches between placement and rendering:
 * districts are drawn at DRAW_RADIUS < CELL_RADIUS, leaving the gap.
 */
export const PLANE_HEX_RADIUS = 30;
export const PLANE_DRAW_RADIUS = 27;

/**
 * Resolve every district to a plane cell. Districts with persisted coords
 * (plane_q/plane_r) keep them; the rest are placed on a deterministic spiral
 * from the origin, in metadata order (the API returns created_at order),
 * skipping cells already claimed by persisted coords.
 */
export function resolvePlanePositions(metas: PlaneDistrictMeta[]): PlacedDistrict[] {
	const taken = new Set<string>();
	let need = 0;
	for (const m of metas) {
		if (m.plane_q !== null && m.plane_r !== null) taken.add(axialKey({ q: m.plane_q, r: m.plane_r }));
		else need++;
	}
	// Spiral candidates, skipping taken cells, in ring order.
	const free: Axial[] = [];
	outer: for (let ring = 0; free.length < need; ring++) {
		if (ring === 0) {
			if (!taken.has('0,0')) free.push({ q: 0, r: 0 });
			continue;
		}
		// Enumerate ring `ring` cells (same clockwise walk as spiralPositions).
		const sideDirs: Axial[] = [
			{ q: 1, r: 0 },
			{ q: 0, r: 1 },
			{ q: -1, r: 1 },
			{ q: -1, r: 0 },
			{ q: 0, r: -1 },
			{ q: 1, r: -1 }
		];
		let cell: Axial = { q: 0, r: -ring };
		for (const dir of sideDirs) {
			for (let step = 0; step < ring; step++) {
				const k = axialKey(cell);
				if (!taken.has(k)) {
					free.push(cell);
					if (free.length >= need) break outer;
				}
				cell = { q: cell.q + dir.q, r: cell.r + dir.r };
			}
		}
	}

	let nextFree = 0;
	return metas.map((m) => {
		let cell: Axial;
		if (m.plane_q !== null && m.plane_r !== null) {
			cell = { q: m.plane_q, r: m.plane_r };
		} else {
			cell = free[nextFree++];
		}
		const { x, y } = axialToPixel(cell.q, cell.r, PLANE_HEX_RADIUS);
		return { ...m, cell, x, y };
	});
}

/** World-space axis-aligned rectangle (top-left + extent). */
export interface WorldRect {
	x: number;
	y: number;
	width: number;
	height: number;
}

/**
 * Viewport culling for lazy loading: which districts must have their pixel
 * data right now? A district is "in view" when its hex centre lies inside the
 * viewport rect expanded by `margin` (world units — caller passes ~1 hex so
 * partially-visible districts count). The +1 hex lookahead then adds the
 * six-neighbour ring around every in-view district, so scrolling doesn't
 * blank while the next layer streams in.
 */
export function visibleDistrictIds(
	placed: PlacedDistrict[],
	view: WorldRect,
	margin: number,
	lookahead = 1
): Set<string> {
	const inView = new Set<string>();
	for (const d of placed) {
		if (
			d.x >= view.x - margin &&
			d.x <= view.x + view.width + margin &&
			d.y >= view.y - margin &&
			d.y <= view.y + view.height + margin
		) {
			inView.add(d.id);
		}
	}
	if (lookahead <= 0) return inView;
	const out = new Set(inView);
	for (const d of placed) {
		if (!inView.has(d.id)) continue;
		for (const n of hexNeighbors(d.cell)) {
			const neighbour = placed.find((p) => p.cell.q === n.q && p.cell.r === n.r);
			if (neighbour) out.add(neighbour.id);
		}
	}
	return out;
}

/**
 * Perimeter outline of a set of painted cells: the edge segments where a cell
 * in the set borders a cell outside it (or the grid edge). Returned in cell
 * units — [x1, y1, x2, y2] — so the renderer scales them by the district's
 * pixel size. Edges shared by two set-members cancel, so the outline is
 * exactly the silhouette of the user's pixels (design brief §7).
 */
export function pixelPerimeterEdges(cells: Set<string>): Array<[number, number, number, number]> {
	const edges: Array<[number, number, number, number]> = [];
	for (const key of cells) {
		const comma = key.indexOf(',');
		const x = Number(key.slice(0, comma));
		const y = Number(key.slice(comma + 1));
		// Four edges: top, right, bottom, left. Emit only if the neighbour cell
		// is NOT in the set.
		if (!cells.has(`${x},${y - 1}`)) edges.push([x, y, x + 1, y]);
		if (!cells.has(`${x + 1},${y}`)) edges.push([x + 1, y, x + 1, y + 1]);
		if (!cells.has(`${x},${y + 1}`)) edges.push([x, y + 1, x + 1, y + 1]);
		if (!cells.has(`${x - 1},${y}`)) edges.push([x, y, x, y + 1]);
	}
	return edges;
}

/**
 * Map a screen-space click inside a district's pixel tile to a grid cell.
 * `tile` is the tile's world-space top-left + side length; returns null when
 * the point falls outside the square tile.
 */
export function cellFromWorldPoint(
	wx: number,
	wy: number,
	tile: { x: number; y: number; side: number; cells: number }
): { x: number; y: number } | null {
	if (tile.side <= 0 || tile.cells <= 0) return null;
	const cx = Math.floor(((wx - tile.x) / tile.side) * tile.cells);
	const cy = Math.floor(((wy - tile.y) / tile.side) * tile.cells);
	if (cx < 0 || cy < 0 || cx >= tile.cells || cy >= tile.cells) return null;
	return { x: cx, y: cy };
}