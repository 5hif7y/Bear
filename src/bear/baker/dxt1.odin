// Pure-Odin DXT1 (BC1) block compressor and DDS writer for DirectX 9.0c / UE3 build 576.
// Baked UE3 576 lightmaps observed in docs/spec/04-job-output.md §4.1 are 4-colour opaque DXT1 DDS.
package baker

import "core:encoding/endian"
import "core:os"

@(private = "file")
rgb8_to_rgb565 :: proc(r, g, b: u8) -> u16 {
	r5 := u16(r >> 3)
	g6 := u16(g >> 2)
	b5 := u16(b >> 3)
	return (r5 << 11) | (g6 << 5) | b5
}

@(private = "file")
rgb565_to_rgb8 :: proc(c: u16) -> [3]u8 {
	r5 := u8((c >> 11) & 0x1F)
	g6 := u8((c >> 5) & 0x3F)
	b5 := u8(c & 0x1F)
	return {
		(r5 << 3) | (r5 >> 2),
		(g6 << 2) | (g6 >> 4),
		(b5 << 3) | (b5 >> 2),
	}
}

// Encodes a 4x4 RGB8 block into an 8-byte opaque DXT1 (BC1) block.
encode_dxt1_block :: proc(block: [16][3]u8) -> [8]u8 {
	min_c := [3]u8{255, 255, 255}
	max_c := [3]u8{0, 0, 0}
	for px in block {
		min_c.x = min(min_c.x, px.x)
		min_c.y = min(min_c.y, px.y)
		min_c.z = min(min_c.z, px.z)
		max_c.x = max(max_c.x, px.x)
		max_c.y = max(max_c.y, px.y)
		max_c.z = max(max_c.z, px.z)
	}

	// Inset bounding box by 1/16 to reduce quantisation error on smooth lightmap gradients.
	inset := [3]u8{
		(max_c.x - min_c.x) >> 4,
		(max_c.y - min_c.y) >> 4,
		(max_c.z - min_c.z) >> 4,
	}
	min_c = {
		min(u8(255), min_c.x + inset.x),
		min(u8(255), min_c.y + inset.y),
		min(u8(255), min_c.z + inset.z),
	}
	max_c = {
		max_c.x - inset.x if max_c.x >= inset.x else 0,
		max_c.y - inset.y if max_c.y >= inset.y else 0,
		max_c.z - inset.z if max_c.z >= inset.z else 0,
	}

	c0 := rgb8_to_rgb565(max_c.x, max_c.y, max_c.z)
	c1 := rgb8_to_rgb565(min_c.x, min_c.y, min_c.z)

	out: [8]u8
	if c0 < c1 {
		c0, c1 = c1, c0
	}
	if c0 == c1 {
		// Solid-colour block: all indices point to c0.
		endian.put_u16(out[0:2], .Little, c0)
		endian.put_u16(out[2:4], .Little, c1)
		return out
	}

	p0 := rgb565_to_rgb8(c0)
	p1 := rgb565_to_rgb8(c1)
	palette := [4][3]i32{
		{i32(p0.x), i32(p0.y), i32(p0.z)},
		{i32(p1.x), i32(p1.y), i32(p1.z)},
		{(2 * i32(p0.x) + i32(p1.x) + 1) / 3, (2 * i32(p0.y) + i32(p1.y) + 1) / 3, (2 * i32(p0.z) + i32(p1.z) + 1) / 3},
		{(i32(p0.x) + 2 * i32(p1.x) + 1) / 3, (i32(p0.y) + 2 * i32(p1.y) + 1) / 3, (i32(p0.z) + 2 * i32(p1.z) + 1) / 3},
	}

	indices := u32(0)
	for i in 0 ..< 16 {
		px := [3]i32{i32(block[i].x), i32(block[i].y), i32(block[i].z)}
		best_idx := u32(0)
		best_err := i32(0x7FFF_FFFF)
		for pi in 0 ..< 4 {
			dr := px.x - palette[pi].x
			dg := px.y - palette[pi].y
			db := px.z - palette[pi].z
			err := dr * dr + dg * dg + db * db
			if err < best_err {
				best_err = err
				best_idx = u32(pi)
			}
		}
		indices |= best_idx << (u32(i) * 2)
	}

	endian.put_u16(out[0:2], .Little, c0)
	endian.put_u16(out[2:4], .Little, c1)
	endian.put_u32(out[4:8], .Little, indices)
	return out
}

// Decodes an 8-byte DXT1 block back to 16 RGB8 pixels (used for verification/tests).
decode_dxt1_block :: proc(data: [8]u8) -> [16][3]u8 {
	c0 := u16(data[0]) | (u16(data[1]) << 8)
	c1 := u16(data[2]) | (u16(data[3]) << 8)
	indices := u32(data[4]) | (u32(data[5]) << 8) | (u32(data[6]) << 16) | (u32(data[7]) << 24)

	p0 := rgb565_to_rgb8(c0)
	p1 := rgb565_to_rgb8(c1)
	palette: [4][3]u8
	palette[0] = p0
	palette[1] = p1
	if c0 > c1 {
		palette[2] = {
			u8((2 * u32(p0.x) + u32(p1.x) + 1) / 3),
			u8((2 * u32(p0.y) + u32(p1.y) + 1) / 3),
			u8((2 * u32(p0.z) + u32(p1.z) + 1) / 3),
		}
		palette[3] = {
			u8((u32(p0.x) + 2 * u32(p1.x) + 1) / 3),
			u8((u32(p0.y) + 2 * u32(p1.y) + 1) / 3),
			u8((u32(p0.z) + 2 * u32(p1.z) + 1) / 3),
		}
	} else {
		palette[2] = {
			u8((u32(p0.x) + u32(p1.x)) / 2),
			u8((u32(p0.y) + u32(p1.y)) / 2),
			u8((u32(p0.z) + u32(p1.z)) / 2),
		}
		palette[3] = {0, 0, 0}
	}

	out: [16][3]u8
	for i in 0 ..< 16 {
		idx := (indices >> (u32(i) * 2)) & 0x3
		out[i] = palette[idx]
	}
	return out
}

// Writes a DirectX 9.0c / UE3 compatible DXT1 (BC1) compressed DDS file.
write_dds_dxt1 :: proc(path: string, width, height: int, pixels: [][3]u8) -> bool {
	if width <= 0 || height <= 0 || len(pixels) < width * height do return false

	HEADER_SIZE :: 128
	blocks_x := max(1, (width + 3) / 4)
	blocks_y := max(1, (height + 3) / 4)
	linear_size := blocks_x * blocks_y * 8

	buf := make([]u8, HEADER_SIZE + linear_size)
	defer delete(buf)

	// Magic "DDS "
	buf[0] = 'D'; buf[1] = 'D'; buf[2] = 'S'; buf[3] = ' '

	// DDS_HEADER (124 bytes)
	endian.put_u32(buf[4:8], .Little, 124)
	DDSD_CAPS        :: u32(0x1)
	DDSD_HEIGHT      :: u32(0x2)
	DDSD_WIDTH       :: u32(0x4)
	DDSD_PIXELFORMAT :: u32(0x1000)
	DDSD_LINEARSIZE  :: u32(0x80000)
	endian.put_u32(buf[8:12], .Little, DDSD_CAPS | DDSD_HEIGHT | DDSD_WIDTH | DDSD_PIXELFORMAT | DDSD_LINEARSIZE)
	endian.put_u32(buf[12:16], .Little, u32(height))
	endian.put_u32(buf[16:20], .Little, u32(width))
	endian.put_u32(buf[20:24], .Little, u32(linear_size))
	endian.put_u32(buf[28:32], .Little, 1) // dwMipMapCount = 1

	// DDS_PIXELFORMAT (32 bytes at offset 76)
	DDPF_FOURCC :: u32(0x4)
	endian.put_u32(buf[76:80], .Little, 32)
	endian.put_u32(buf[80:84], .Little, DDPF_FOURCC)
	buf[84] = 'D'; buf[85] = 'X'; buf[86] = 'T'; buf[87] = '1'

	// dwCaps = DDSCAPS_TEXTURE (0x1000)
	endian.put_u32(buf[108:112], .Little, 0x1000)

	off := HEADER_SIZE
	for by in 0 ..< blocks_y {
		for bx in 0 ..< blocks_x {
			block: [16][3]u8
			for ly in 0 ..< 4 {
				py := min(height - 1, by * 4 + ly)
				for lx in 0 ..< 4 {
					px := min(width - 1, bx * 4 + lx)
					block[ly * 4 + lx] = pixels[py * width + px]
				}
			}
			enc := encode_dxt1_block(block)
			copy(buf[off:off + 8], enc[:])
			off += 8
		}
	}

	return os.write_entire_file(path, buf) == nil
}
