/**
 * Same-origin API JSON read: resolves `undefined` on any failure (network
 * error, non-2xx, or a `success: false` body) so callers can distinguish
 * error from empty.
 */
export async function loadJson<T>(url: string): Promise<T | undefined> {
	try {
		const res = await fetch(url);
		if (!res.ok) return undefined;
		const data = (await res.json()) as T & { success?: boolean };
		if (data !== null && typeof data === 'object' && data.success === false) return undefined;
		return data;
	} catch {
		return undefined;
	}
}
