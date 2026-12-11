// Pure hex-grid math for the map plane (ticket 018, design brief §3).
//
// COORDINATE SYSTEM DECISION: **axial coordinates (q, r), pointy-top hexes.**
// Why axial over offset ("odd-q"/"odd-r"): offset rows need per-row parity
// juggling for every neighbour/distance query and are painful to interpolate;
// axial is a plain 2D lattice — neighbours are +1 in one of six fixed
// directions, distance is one formula, and pixel conversion is a linear map.
// The design doc locks the *adjacency model* (offset honeycomb = 6-neighbour
// hex adjacency), not the indexing scheme; axial realises exactly that.
//
// Orientation: pointy-top, with
//   x = size · √3 · (q + r/2)
//   y = size · 3/2 · r
// (Red Blob Games "pointy top" axial layout — the plane's hexes stand on a
// vertex so rows interlock honeycomb-style, matching the offset-honeycomb
// adjacency decision.)

/** A hex cell in axial coordinates. */
export interface Axial {
	q: number;
	r: number;
}

/** The six axial neighbour directions (pointy-top honeycomb). */
export const HEX_NEIGHBOR_DIRECTIONS: readonly Axial[] = [
	{ q: 1, r: 0 },
	{ q: 1, r: -1 },
	{ q: 0, r: -1 },
	{ q: -1, r: 0 },
	{ q: -1, r: 1 },
	{ q: 0, r: 1 }
];

/** Axial → world pixel centre (pointy-top, `size` = circumradius). */
export function axialToPixel(q: number, r: number, size: number): { x: number; y: number } {
	return {
		x: size * Math.sqrt(3) * (q + r / 2),
		y: size * 1.5 * r
	};
}

/** World pixel → nearest axial cell (inverse of {@link axialToPixel} + cube rounding). */
export function pixelToAxial(x: number, y: number, size: number): Axial {
	const qq = ((Math.sqrt(3) / 3) * x - y / 3) / size;
	const rr = ((2 / 3) * y) / size;
	return cubeRound(qq, rr);
}

/** Fractional axial → integer axial via cube-coordinate rounding. */
function cubeRound(qf: number, rf: number): Axial {
	const sf = -qf - rf;
	let q = Math.round(qf);
	let r = Math.round(rf);
	const s = Math.round(sf);
	const dq = Math.abs(q - qf);
	const dr = Math.abs(r - rf);
	const ds = Math.abs(s - sf);
	// The largest rounding error wins; the third coordinate is derived.
	if (dq > dr && dq > ds) q = -r - s;
	else if (dr > ds) r = -q - s;
	// Normalise -0 → 0 so keys/equality stay stable.
	return { q: q === 0 ? 0 : q, r: r === 0 ? 0 : r };
}

/** Hex distance (steps between cells) — equals the cube distance. */
export function hexDistance(a: Axial, b: Axial): number {
	const dq = a.q - b.q;
	const dr = a.r - b.r;
	return (Math.abs(dq) + Math.abs(dq + dr) + Math.abs(dr)) / 2;
}

/** The six neighbours of a cell. */
export function hexNeighbors(cell: Axial): Axial[] {
	return HEX_NEIGHBOR_DIRECTIONS.map((d) => ({ q: cell.q + d.q, r: cell.r + d.r }));
}

/**
 * Corner points of a pointy-top hexagon centred at (cx, cy) with circumradius
 * `size`. Corners sit at -30° + 60°·k (vertex up/down), returned in CW screen
 * order so they can be fed straight to an SVG polygon.
 */
export function hexCorners(cx: number, cy: number, size: number): Array<[number, number]> {
	const pts: Array<[number, number]> = [];
	for (let i = 0; i < 6; i++) {
		const angle = (Math.PI / 180) * (60 * i - 30);
		pts.push([cx + size * Math.cos(angle), cy + size * Math.sin(angle)]);
	}
	return pts;
}

/** Flat "q,r" string key for axial cells (Map/Set membership). */
export function axialKey(cell: Axial): string {
	return `${cell.q},${cell.r}`;
}

/**
 * Deterministic ring-based spiral of axial positions: (0,0), then ring 1,
 * ring 2, … walked clockwise from the top vertex. Used to place districts
 * that have no persisted plane coords (migration 20261212120000 leaves
 * unplaced districts NULL; the plane falls back to this so layout is stable
 * across clients).
 *
 * Invariant: the first `count` entries are distinct, and entry i (i ≥ 1) sits
 * at hex-distance ceil-of-its-ring from the origin — contiguous rings, no
 * gaps, small even spacing (every adjacent pair is one hex apart).
 */
export function spiralPositions(count: number): Axial[] {
	const n = Math.max(0, count);
	const out: Axial[] = [{ q: 0, r: 0 }];
	if (n <= 1) return out.slice(0, n);
	// Clockwise walk from the top-left corner of the ring: six sides of `ring`
	// cells each, exactly 6·ring cells per ring, no repeats.
	const sideDirections: Axial[] = [
		{ q: 1, r: 0 }, // along the top edge, east
		{ q: 0, r: 1 }, // down the south-east edge
		{ q: -1, r: 1 }, // along the bottom edge, west
		{ q: -1, r: 0 }, // up the north-west edge
		{ q: 0, r: -1 }, // up the west side, north-west
		{ q: 1, r: -1 } // closing the ring back to the start corner
	];
	let ring = 1;
	while (out.length < n) {
		let cell: Axial = { q: 0, r: -ring }; // ring's top-left corner
		for (const dir of sideDirections) {
			for (let step = 0; step < ring && out.length < n; step++) {
				out.push(cell);
				cell = { q: cell.q + dir.q, r: cell.r + dir.r };
			}
		}
		ring += 1;
	}
	return out.slice(0, n);
}