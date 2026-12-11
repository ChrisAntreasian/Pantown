// Shared /api/plane read for consumers beyond HexPlane's own polling (the
// drawer's favourites menu). One in-flight fetch per page load; a failed read
// clears the cache so the next caller retries.

import type { PlaneDistrictMeta } from './plane';

let inflight: Promise<PlaneDistrictMeta[]> | null = null;

export function loadPlaneBundle(): Promise<PlaneDistrictMeta[]> {
	if (!inflight) {
		inflight = fetch('/api/plane')
			.then((res) => {
				if (!res.ok) throw new Error(`plane load failed (${res.status})`);
				return res.json() as Promise<PlaneDistrictMeta[]>;
			})
			.catch((err) => {
				inflight = null;
				throw err;
			});
	}
	return inflight;
}
