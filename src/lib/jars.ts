// Ink-jar data shapes (design §5): one jar per colour the user owns;
// display-only. `total` is current remaining ink for that colour.

/** One colour's jar numbers, as returned by the get_ink_jars RPC. */
export interface InkJar {
	total: number;
	deployed: number;
}

/** Shape of the /api/ink-jars response (get_ink_jars jsonb result). */
export interface InkJarsResponse {
	success: boolean;
	error?: string;
	message?: string;
	profile_id?: string;
	/** Map of lowercase colour hex -> jar numbers; missing colours are empty. */
	jars?: Record<string, InkJar>;
}

/**
 * Jar fill fraction in [0, 1]. We infer a visual capacity as
 * remaining + deployed, so the jar empties as remaining decreases.
 */
export function jarFillFraction(jar: InkJar | undefined): number {
	if (!jar) return 0;
	const capacity = jar.total + jar.deployed;
	if (capacity <= 0) return 0;
	return Math.max(0, Math.min(jar.total / capacity, 1));
}

/** Remaining jar amount (integer units). */
export function jarRemainingAmount(jar: InkJar | undefined): number {
	return Math.max(0, jar?.total ?? 0);
}

/** True for a 6-digit hex colour key — guards inline-style interpolation. */
export function isColorKey(key: string): boolean {
	return /^[0-9a-f]{6}$/i.test(key);
}
