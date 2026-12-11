// Pure tooltip helpers — no Svelte, no DOM. Consumed by
// `src/routes/_components/Tooltip.svelte` (ticket 017). Kept dependency-free so
// they are unit-testable under vitest without the SvelteKit plugin.

/** Side a tooltip bubble can be placed on. */
export type TooltipSide = 'top' | 'bottom' | 'left' | 'right';

/** Preferred placement; `auto` resolves at runtime via {@link choosePlacement}. */
export type TooltipPlacement = TooltipSide | 'auto';

/** Free pixels of space around the anchor, in the four cardinal directions. */
export interface ViewportSpace {
	top: number;
	bottom: number;
	left: number;
	right: number;
}

/**
 * Resolve the side a tooltip bubble is drawn on.
 *
 * - An explicit side (`top|bottom|left|right`) is returned unchanged.
 * - `auto` walks a preferred order (top → bottom → right → left) and returns
 *   the first side with at least `minFit` pixels of space; if none fits, falls
 *   back to `top` (tooltips above the anchor are the least surprising default).
 */
export function choosePlacement(
	placement: TooltipPlacement,
	space: ViewportSpace,
	minFit = 48
): TooltipSide {
	if (placement !== 'auto') return placement;
	const order: TooltipSide[] = ['top', 'bottom', 'right', 'left'];
	for (const side of order) {
		if (space[side] >= minFit) return side;
	}
	return 'top';
}

/**
 * Colour names for the playable palette — mirrors the comments in `PALETTE`
 * (src/lib/canvas.ts). Keys are lowercase, hash-free hex.
 */
export const PALETTE_COLOR_NAMES: Readonly<Record<string, string>> = {
	ff2d2d: 'red',
	ff8f1f: 'orange',
	ffd23f: 'yellow',
	'7ac74f': 'green',
	'1f9e89': 'teal',
	'2d7dd2': 'blue',
	'7b5fe0': 'violet',
	e84f99: 'pink',
	'8b5a2b': 'brown',
	a8a8a8: 'light grey',
	525252: 'dark grey',
	f4e7ce: 'cream'
};

/** Normalise a colour to lowercase hash-free hex (tolerates a leading `#`). */
function normaliseHex(hex: string): string {
	return hex.replace(/^#/, '').toLowerCase();
}

/**
 * Tooltip text for a colour, per design doc §7: plain colour → hex value plus
 * the palette name where one is known.
 *
 * `options.properties` is the documented slot for future colour-property text
 * (§9, "Ink colour properties") — when a property registry ships, callers pass
 * a short description here and it is appended to the label. Empty/whitespace
 * values are ignored so the slot can stay wired without showing anything.
 *
 * Returns e.g. `#ff2d2d — red`, `#0abcde`, or
 * `#ffd23f — yellow · synergy: speeds up home-colour neighbours` (§9 placeholder).
 */
export function formatColorTooltip(
	hex: string,
	options?: { properties?: string }
): string {
	const norm = normaliseHex(hex);
	const base = `#${norm}`;
	const name = PALETTE_COLOR_NAMES[norm];
	let label = name ? `${base} — ${name}` : base;
	const properties = options?.properties?.trim();
	if (properties) label += ` · ${properties}`;
	return label;
}