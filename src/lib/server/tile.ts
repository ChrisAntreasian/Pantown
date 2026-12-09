// Server-side tile rendering: one tile = one district, rendered as an SVG
// from the base color + painted pixel rows. SVG keeps this dependency-free;
// the client still gets a real <img> tile — no per-pixel DOM.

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