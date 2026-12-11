// Dependency-free PNG generator for the PWA raster icons (CR PR #10 nit 15:
// iOS/some Android ignore SVG-only manifests). Renders the static/icon.svg
// design (grey rounded base, dark ink drop, yellow highlight) as RGBA PNGs at
// 192 and 512 px, supersampled 4x for smooth edges. Also emits maskable
// variants (CR PR #10 round-2 R10): full-bleed opaque background with the
// design scaled into the central safe zone, so circle/squircle masks never
// clip the drop. Run: node scripts/generate-icons.mjs
import { deflateSync } from 'node:zlib';
import { writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const outDir = join(dirname(fileURLToPath(import.meta.url)), '..', 'static');

// --- minimal PNG encoder (8-bit RGBA, filter 0) -----------------------------
const CRC_TABLE = Array.from({ length: 256 }, (_, n) => {
	let c = n;
	for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
	return c >>> 0;
});
function crc32(buf) {
	let c = 0xffffffff;
	for (const b of buf) c = CRC_TABLE[(c ^ b) & 0xff] ^ (c >>> 8);
	return (c ^ 0xffffffff) >>> 0;
}
function chunk(type, data) {
	const len = Buffer.alloc(4);
	len.writeUInt32BE(data.length);
	const body = Buffer.concat([Buffer.from(type, 'ascii'), data]);
	const crc = Buffer.alloc(4);
	crc.writeUInt32BE(crc32(body));
	return Buffer.concat([len, body, crc]);
}
function encodePng(width, height, rgba) {
	const sig = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
	const ihdr = Buffer.alloc(13);
	ihdr.writeUInt32BE(width, 0);
	ihdr.writeUInt32BE(height, 4);
	ihdr[8] = 8; // bit depth
	ihdr[9] = 6; // color type RGBA
	const raw = Buffer.alloc(height * (1 + width * 4));
	for (let y = 0; y < height; y++) {
		raw[y * (1 + width * 4)] = 0; // filter: none
		rgba.copy(raw, y * (1 + width * 4) + 1, y * width * 4, (y + 1) * width * 4);
	}
	return Buffer.concat([
		sig,
		chunk('IHDR', ihdr),
		chunk('IDAT', deflateSync(raw, { level: 9 })),
		chunk('IEND', Buffer.alloc(0))
	]);
}

// --- the icon design, on a 64x64 grid (matches static/icon.svg) -------------
const hex = (h) => [parseInt(h.slice(1, 3), 16), parseInt(h.slice(3, 5), 16), parseInt(h.slice(5, 7), 16)];
const GREY = hex('#808080');
const INK = hex('#1a1a2e');
const GOLD = hex('#ffd23f');

function dist(x, y, cx, cy) {
	return Math.hypot(x - cx, y - cy);
}
function inDrop(x, y) {
	// circle part of the teardrop
	if (dist(x, y, 32, 37) <= 14) return true;
	// tapered tip: triangle from (32,10) down to the circle's top chord
	if (y < 10 || y > 37) return false;
	const t = (y - 10) / 27; // 0 at tip, 1 at chord
	const half = 14 * t; // widen linearly to the circle radius
	return Math.abs(x - 32) <= half;
}
function inRounded(x, y, r = 12) {
	if (x < 0 || y < 0 || x > 64 || y > 64) return false;
	const cx = x < r ? r : x > 64 - r ? 64 - r : null;
	const cy = y < r ? r : y > 64 - r ? 64 - r : null;
	if (cx !== null && cy !== null) return dist(x, y, cx, cy) <= r;
	return true;
}
function colorAt(x, y) {
	if (!inRounded(x, y)) return [0, 0, 0, 0];
	if (dist(x, y, 27, 38) <= 4) return [...GOLD, 255];
	if (inDrop(x, y)) return [...INK, 255];
	return [...GREY, 255];
}

// Maskable variant: opaque full-bleed background (masks crop the edges),
// design scaled to 62.5% about the centre so all content stays inside the
// inner 80%-diameter safe zone.
function maskableColorAt(x, y) {
	const s = 0.625;
	const dx = 32 + (x - 32) / s;
	const dy = 32 + (y - 32) / s;
	if (dx < 0 || dx > 64 || dy < 0 || dy > 64) return [...GREY, 255];
	if (dist(dx, dy, 27, 38) <= 4) return [...GOLD, 255];
	if (inDrop(dx, dy)) return [...INK, 255];
	return [...GREY, 255];
}

function render(size, colorFn = colorAt) {
	const ss = 4; // supersampling
	const px = Buffer.alloc(size * size * 4);
	for (let py = 0; py < size; py++) {
		for (let pxx = 0; pxx < size; pxx++) {
			let r = 0, g = 0, b = 0, a = 0;
			for (let sy = 0; sy < ss; sy++) {
				for (let sx = 0; sx < ss; sx++) {
					const x = ((pxx + (sx + 0.5) / ss) * 64) / size;
					const y = ((py + (sy + 0.5) / ss) * 64) / size;
					const [cr, cg, cb, ca] = colorFn(x, y);
					r += cr; g += cg; b += cb; a += ca;
				}
			}
			const n = ss * ss;
			const o = (py * size + pxx) * 4;
			px[o] = Math.round(r / n);
			px[o + 1] = Math.round(g / n);
			px[o + 2] = Math.round(b / n);
			px[o + 3] = Math.round(a / n);
		}
	}
	return px;
}

for (const size of [192, 512]) {
	writeFileSync(join(outDir, `icon-${size}.png`), encodePng(size, size, render(size)));
	console.log(`wrote static/icon-${size}.png`);
	writeFileSync(
		join(outDir, `icon-maskable-${size}.png`),
		encodePng(size, size, render(size, maskableColorAt))
	);
	console.log(`wrote static/icon-maskable-${size}.png`);
}
