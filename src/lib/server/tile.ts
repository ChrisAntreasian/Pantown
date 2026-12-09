// Server-side tile rendering (ticket 004, architecture §A): one tile = one
// district, rendered as an SVG from the base color + painted pixel rows.
// SVG (not PNG) keeps this dependency-free; it is still a real <img> tile on
// the client — no per-pixel DOM.

import type { DistrictInfo, PixelRow } from '#lib/canvas';

export function renderTileSvg(district: DistrictInfo, pixels: PixelRow[]): string {
	const n = district.size;
	const rects = pixels
		.map(
			(p) =>
				`<rect x="${p.x}" y="${p.y}" width="1" height="1" fill="#${p.color_hex}"/>`
		)
		.join('');
	return (
		`<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${n} ${n}" ` +
		`shape-rendering="crispEdges" role="img" aria-label="${district.name} tile">` +
		`<rect width="${n}" height="${n}" fill="#${district.base_color}"/>` +
		rects +
		'</svg>'
	);
}