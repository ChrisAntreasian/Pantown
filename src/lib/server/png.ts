// Server-only PNG baking for district home-base thumbnails (ticket 018,
// design brief §3 decision 9: "thumbnails are pre-baked snapshots").
//
// Dependency-free PNG encoder: the platform CompressionStream ('deflate-raw'
// — Node 22+/all target browsers) for DEFLATE + a hand rolled CRC32. No new
// npm deps authorized (AGENTS.md), and no node: imports (the repo has no
// @types/node). The thumbnail route renders once per pixel_version change
// and memoises the bytes, so the cost is paid on commit, not per request.

// ---------------------------------------------------------------------------
// CRC32 (PNG spec: every chunk is length + type + data + CRC32(type+data))
// ---------------------------------------------------------------------------

const CRC_TABLE = (() => {
	const table = new Uint32Array(256);
	for (let n = 0; n < 256; n++) {
		let c = n;
		for (let k = 0; k < 8; k++) {
			c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
		}
		table[n] = c >>> 0;
	}
	return table;
})();

export function crc32(bytes: Uint8Array): number {
	let c = 0xffffffff;
	for (let i = 0; i < bytes.length; i++) {
		c = CRC_TABLE[(c ^ bytes[i]) & 0xff] ^ (c >>> 8);
	}
	return (c ^ 0xffffffff) >>> 0;
}

function chunk(type: string, data: Uint8Array): Uint8Array {
	const out = new Uint8Array(12 + data.length);
	const view = new DataView(out.buffer);
	view.setUint32(0, data.length);
	for (let i = 0; i < 4; i++) out[4 + i] = type.charCodeAt(i);
	out.set(data, 8);
	view.setUint32(8 + data.length, crc32(out.subarray(4, 8 + data.length)));
	return out;
}

const PNG_SIGNATURE = Uint8Array.of(137, 80, 78, 71, 13, 10, 26, 10);

/**
 * Encode an 8-bit RGB raster (row-major, 3 bytes/pixel, no alpha) as PNG.
 * Async only because DEFLATE goes through CompressionStream (no node: deps).
 */
export async function encodePng(width: number, height: number, rgb: Uint8Array): Promise<Uint8Array> {
	if (!Number.isInteger(width) || !Number.isInteger(height) || width <= 0 || height <= 0) {
		throw new Error('encodePng: positive integer dimensions required');
	}
	if (rgb.length !== width * height * 3) {
		throw new Error('encodePng: rgb buffer length mismatch');
	}

	const ihdr = new Uint8Array(13);
	const iv = new DataView(ihdr.buffer);
	iv.setUint32(0, width);
	iv.setUint32(4, height);
	ihdr[8] = 8; // bit depth
	ihdr[9] = 2; // colour type: truecolour
	// 10..12: compression 0, filter 0, interlace 0 (defaults)

	// IDAT: each scanline prefixed with filter byte 0 (None).
	const raw = new Uint8Array(height * (1 + width * 3));
	for (let y = 0; y < height; y++) {
		const rowStart = y * (1 + width * 3);
		raw[rowStart] = 0;
		raw.set(rgb.subarray(y * width * 3, (y + 1) * width * 3), rowStart + 1);
	}

	const compressed = new CompressionStream('deflate-raw');
	const writer = compressed.writable.getWriter();
	const writeDone = writer.write(raw as BufferSource).then(() => writer.close());
	const idat = new Uint8Array(
		await new Response(compressed.readable).arrayBuffer()
	);
	await writeDone;

	const parts = [
		PNG_SIGNATURE,
		chunk('IHDR', ihdr),
		chunk('IDAT', idat),
		chunk('IEND', new Uint8Array(0))
	];
	const total = parts.reduce((n, p) => n + p.length, 0);
	const out = new Uint8Array(total);
	let offset = 0;
	for (const p of parts) {
		out.set(p, offset);
		offset += p.length;
	}
	return out;
}

// ---------------------------------------------------------------------------
// Thumbnail rasterisation
// ---------------------------------------------------------------------------

export interface ThumbnailSource {
	/** District grid side (pixels are size×size). */
	size: number;
	/** District base colour, 6-char hex. */
	base_color: string;
}

export interface ThumbnailPixel {
	x: number;
	y: number;
	color_hex: string;
}

function hexToRgb(hex: string): [number, number, number] {
	const n = parseInt(hex.replace(/^#/, ''), 16);
	return [(n >> 16) & 255, (n >> 8) & 255, n & 255];
}

/**
 * Downsample a district's pixels into a `target`×`target` RGB raster.
 * Integer math only (AGENTS.md): each target cell averages the channel sums
 * of every district pixel that lands in its bucket; empty buckets show the
 * district's base colour. Buckets are computed with integer floor division —
 * no floats touch the output.
 */
export function rasterizeThumbnail(
	district: ThumbnailSource,
	pixels: ThumbnailPixel[],
	target = 64
): Uint8Array {
	if (district.size <= 0) throw new Error('rasterizeThumbnail: district.size must be positive');
	if (target <= 0) throw new Error('rasterizeThumbnail: target must be positive');

	const base = hexToRgb(district.base_color);
	const rSum = new Uint32Array(target * target);
	const gSum = new Uint32Array(target * target);
	const bSum = new Uint32Array(target * target);
	const count = new Uint32Array(target * target);

	for (const p of pixels) {
		if (p.x < 0 || p.y < 0 || p.x >= district.size || p.y >= district.size) continue;
		const bx = Math.floor((p.x * target) / district.size);
		const by = Math.floor((p.y * target) / district.size);
		const idx = by * target + bx;
		const [r, g, b] = hexToRgb(p.color_hex);
		rSum[idx] += r;
		gSum[idx] += g;
		bSum[idx] += b;
		count[idx] += 1;
	}

	const rgb = new Uint8Array(target * target * 3);
	for (let i = 0; i < target * target; i++) {
		const n = count[i];
		rgb[i * 3] = n > 0 ? Math.floor(rSum[i] / n) : base[0];
		rgb[i * 3 + 1] = n > 0 ? Math.floor(gSum[i] / n) : base[1];
		rgb[i * 3 + 2] = n > 0 ? Math.floor(bSum[i] / n) : base[2];
	}
	return rgb;
}