import { describe, expect, it } from 'vitest';
import { crc32, encodePng, rasterizeThumbnail } from './png';

/** Minimal PNG chunk walker: verifies CRCs and returns the chunks. */
function parsePng(bytes: Uint8Array) {
	expect(Array.from(bytes.subarray(0, 8))).toEqual([137, 80, 78, 71, 13, 10, 26, 10]);
	const chunks: Array<{ type: string; data: Uint8Array }> = [];
	let offset = 8;
	const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
	while (offset < bytes.length) {
		const length = view.getUint32(offset);
		const type = String.fromCharCode(...bytes.subarray(offset + 4, offset + 8));
		const data = bytes.subarray(offset + 8, offset + 8 + length);
		const crcStored = view.getUint32(offset + 8 + length);
		expect(crc32(bytes.subarray(offset + 4, offset + 8 + length))).toBe(crcStored);
		chunks.push({ type, data: Uint8Array.from(data) });
		offset += 12 + length;
	}
	return chunks;
}

async function inflateIdat(chunks: Array<{ type: string; data: Uint8Array }>): Promise<Uint8Array> {
	const ds = new DecompressionStream('deflate-raw');
	const writer = ds.writable.getWriter();
	const writeDone = writer.write(chunks[1].data as BufferSource).then(() => writer.close());
	const out = new Uint8Array(await new Response(ds.readable).arrayBuffer());
	await writeDone;
	return out;
}

describe('crc32', () => {
	it('matches zlib.crc32 on known vectors', () => {
		expect(crc32(new Uint8Array(0))).toBe(0);
		expect(crc32(Uint8Array.of(0, 0, 0, 0))).toBe(0x2144df1c);
		expect(crc32(Uint8Array.from([0x68, 0x65, 0x6c, 0x6c, 0x6f]))).toBe(0x3610a686); // "hello"
	});
});

describe('encodePng', () => {
	it('produces a structurally valid PNG with IHDR/IDAT/IEND', async () => {
		const w = 4;
		const h = 3;
		const rgb = new Uint8Array(w * h * 3).fill(0x80);
		const png = await encodePng(w, h, rgb);
		const chunks = parsePng(png);
		expect(chunks.map((c) => c.type)).toEqual(['IHDR', 'IDAT', 'IEND']);

		const ihdr = chunks[0].data;
		const view = new DataView(ihdr.buffer, ihdr.byteOffset, ihdr.byteLength);
		expect(view.getUint32(0)).toBe(w);
		expect(view.getUint32(4)).toBe(h);
		expect(ihdr[8]).toBe(8); // bit depth
		expect(ihdr[9]).toBe(2); // truecolour
	});

	it('IDAT inflates to filtered scanlines with the right pixel data', async () => {
		const w = 2;
		const h = 2;
		const rgb = Uint8Array.of(
			255, 0, 0, 0, 255, 0, // row 0: red, green
			0, 0, 255, 255, 255, 255 // row 1: blue, white
		);
		const raw = await inflateIdat(parsePng(await encodePng(w, h, rgb)));
		expect(raw.length).toBe(h * (1 + w * 3));
		for (let y = 0; y < h; y++) {
			expect(raw[y * (1 + w * 3)]).toBe(0); // filter byte: None
		}
		expect(Array.from(raw.subarray(1, 7))).toEqual([255, 0, 0, 0, 255, 0]);
		expect(Array.from(raw.subarray(1 + w * 3 + 1, 2 + w * 3 + 1 + w * 3))).toEqual([
			0, 0, 255, 255, 255, 255
		]);
	});

	it('rejects bad dimensions or buffer lengths', async () => {
		await expect(encodePng(0, 4, new Uint8Array(0))).rejects.toThrow();
		await expect(encodePng(2, 2, new Uint8Array(3))).rejects.toThrow();
	});
});

describe('rasterizeThumbnail', () => {
	const district = { size: 64, base_color: '808080' };

	it('fills empty areas with the district base colour', () => {
		const rgb = rasterizeThumbnail(district, [], 64);
		expect(rgb.length).toBe(64 * 64 * 3);
		for (let i = 0; i < 64 * 64; i++) {
			expect(rgb[i * 3]).toBe(0x80);
			expect(rgb[i * 3 + 1]).toBe(0x80);
			expect(rgb[i * 3 + 2]).toBe(0x80);
		}
	});

	it('maps a full-coverage pixel to its bucket with the pixel colour', () => {
		const pixels = [{ x: 0, y: 0, color_hex: 'ff2d2d' }];
		const rgb = rasterizeThumbnail(district, pixels, 64);
		expect(rgb[0]).toBe(0xff);
		expect(rgb[1]).toBe(0x2d);
		expect(rgb[2]).toBe(0x2d);
		// Everything else stays base.
		expect(rgb[3]).toBe(0x80);
	});

	it('averages overlapping bucket contributions with integer math', () => {
		// Both pixels land in bucket (0,0) of a 32×32 thumbnail of a 64 grid.
		const rgb = rasterizeThumbnail(
			{ size: 64, base_color: '000000' },
			[
				{ x: 0, y: 0, color_hex: 'ff0000' },
				{ x: 0, y: 1, color_hex: '0000ff' }
			],
			32
		);
		// floor((255+0)/2) = 127 = 0x7f for red and blue channels.
		expect(rgb[0]).toBe(0x7f);
		expect(rgb[1]).toBe(0);
		expect(rgb[2]).toBe(0x7f);
	});

	it('ignores out-of-bounds pixels and rejects bad inputs', () => {
		const rgb = rasterizeThumbnail(district, [{ x: 64, y: 0, color_hex: 'ff0000' }], 8);
		expect(rgb[0]).toBe(0x80);
		expect(() => rasterizeThumbnail({ size: 0, base_color: '808080' }, [], 8)).toThrow();
		expect(() => rasterizeThumbnail(district, [], 0)).toThrow();
	});
});