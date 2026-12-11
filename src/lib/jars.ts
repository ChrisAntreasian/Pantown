// Ink-jar data shapes (ticket 020, design brief §5): one jar per colour the
// user owns; fill % = deployed / total. total = 0 renders an empty jar — the
// server never divides by zero, and the client guards the same way.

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
 * Jar fill fraction in [0, 1]. total <= 0 is an empty jar (design §5:
 * "Total = 0 → jar empty"); deployed above total clamps to full.
 */
export function jarFillFraction(jar: InkJar | undefined): number {
	if (!jar || jar.total <= 0) return 0;
	return Math.min(jar.deployed / jar.total, 1);
}