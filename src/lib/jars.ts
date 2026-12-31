// Ink-jar data shapes (design §5): one jar per colour the user owns;
// fill % = deployed / total, display-only. total = 0 renders an empty jar.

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
 * Jar fill fraction in [0, 1]. total <= 0 is an empty jar; over-deployed
 * clamps to full. Display-only float — never economy math (integers only).
 */
export function jarFillFraction(jar: InkJar | undefined): number {
	if (!jar || jar.total <= 0) return 0;
	return Math.min(jar.deployed / jar.total, 1);
}

/** Remaining jar fraction in [0, 1] (empties as ink is used). */
export function jarRemainingFraction(jar: InkJar | undefined): number {
	if (!jar || jar.total <= 0) return 0;
	return Math.max(0, (jar.total - jar.deployed) / jar.total);
}

/** True for a 6-digit hex colour key — guards inline-style interpolation. */
export function isColorKey(key: string): boolean {
	return /^[0-9a-f]{6}$/i.test(key);
}
