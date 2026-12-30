// Zero-dependency image writers for Bear: TGA (24-bit RGB), DDS (RGBA8), and PFM (HDR float32).
// Output naming follows docs/spec/04-job-output.md §4.1:
//   out_<mapping>_tpRnm <i>.tga  or  out_<mapping>_tpRnm <i>.dds   (note the space before i = 0..3)
package baker

import "core:encoding/endian"
import "core:fmt"
import "core:os"
import "core:path/filepath"

Output_Format :: enum {
	TGA,
	DDS,
	DDS_DXT1,
}

// Writes an uncompressed 24-bit BGR TGA image with top-left origin.
write_tga_rgb8 :: proc(path: string, width, height: int, pixels: [][3]u8) -> bool {
	if width <= 0 || height <= 0 || len(pixels) < width * height do return false

	buf := make([]u8, 18 + width * height * 3)
	defer delete(buf)

	buf[2] = 2 // uncompressed true-color
	endian.put_u16(buf[12:14], .Little, u16(width))
	endian.put_u16(buf[14:16], .Little, u16(height))
	buf[16] = 24     // 24 bits per pixel
	buf[17] = 1 << 5 // top-left origin

	off := 18
	for i in 0 ..< width * height {
		px := pixels[i]
		buf[off + 0] = px.z // B
		buf[off + 1] = px.y // G
		buf[off + 2] = px.x // R
		off += 3
	}

	return os.write_entire_file(path, buf) == nil
}

// Writes an uncompressed RGBA8 DDS file (128-byte standard header + pixel data).
write_dds_rgba8 :: proc(path: string, width, height: int, pixels: [][3]u8) -> bool {
	if width <= 0 || height <= 0 || len(pixels) < width * height do return false

	HEADER_SIZE :: 128
	buf := make([]u8, HEADER_SIZE + width * height * 4)
	defer delete(buf)

	// Magic "DDS "
	buf[0] = 'D'; buf[1] = 'D'; buf[2] = 'S'; buf[3] = ' '

	// DDS_HEADER (124 bytes starting at offset 4)
	// dwSize = 124
	endian.put_u32(buf[4:8], .Little, 124)
	// dwFlags = CAPS | HEIGHT | WIDTH | PIXELFORMAT | PITCH
	DDSD_CAPS        :: u32(0x1)
	DDSD_HEIGHT      :: u32(0x2)
	DDSD_WIDTH       :: u32(0x4)
	DDSD_PITCH       :: u32(0x8)
	DDSD_PIXELFORMAT :: u32(0x1000)
	endian.put_u32(buf[8:12], .Little, DDSD_CAPS | DDSD_HEIGHT | DDSD_WIDTH | DDSD_PIXELFORMAT | DDSD_PITCH)
	endian.put_u32(buf[12:16], .Little, u32(height))
	endian.put_u32(buf[16:20], .Little, u32(width))
	endian.put_u32(buf[20:24], .Little, u32(width * 4)) // dwPitchOrLinearSize
	endian.put_u32(buf[28:32], .Little, 1)              // dwMipMapCount = 1

	// DDS_PIXELFORMAT (32 bytes at offset 76)
	DDPF_ALPHAPIXELS :: u32(0x1)
	DDPF_RGB         :: u32(0x40)
	endian.put_u32(buf[76:80], .Little, 32)
	endian.put_u32(buf[80:84], .Little, DDPF_RGB | DDPF_ALPHAPIXELS)
	endian.put_u32(buf[88:92], .Little, 32)          // dwRGBBitCount
	endian.put_u32(buf[92:96], .Little, 0x0000_00FF) // R mask
	endian.put_u32(buf[96:100], .Little, 0x0000_FF00) // G mask
	endian.put_u32(buf[100:104], .Little, 0x00FF_0000) // B mask
	endian.put_u32(buf[104:108], .Little, 0xFF00_0000) // A mask

	// dwCaps = DDSCAPS_TEXTURE (0x1000)
	endian.put_u32(buf[108:112], .Little, 0x1000)

	off := HEADER_SIZE
	for i in 0 ..< width * height {
		px := pixels[i]
		buf[off + 0] = px.x
		buf[off + 1] = px.y
		buf[off + 2] = px.z
		buf[off + 3] = 255
		off += 4
	}

	return os.write_entire_file(path, buf) == nil
}

// Writes a Portable FloatMap (PFM, little-endian RGB32F, bottom-to-top) for HDR inspection
// and exact comparison with the lightmap oracle.
write_pfm_rgb32f :: proc(path: string, width, height: int, linear: []Vec3) -> bool {
	if width <= 0 || height <= 0 || len(linear) < width * height do return false

	header := fmt.tprintf("PF\n%d %d\n-1.0\n", width, height)
	buf := make([]u8, len(header) + width * height * 12)
	defer delete(buf)

	copy(buf[:len(header)], transmute([]u8)header)
	off := len(header)

	// PFM stores scanlines bottom-to-top.
	for y := height - 1; y >= 0; y -= 1 {
		for x in 0 ..< width {
			v := linear[y * width + x]
			endian.put_f32(buf[off + 0:off + 4], .Little, v.x)
			endian.put_f32(buf[off + 4:off + 8], .Little, v.y)
			endian.put_f32(buf[off + 8:off + 12], .Little, v.z)
			off += 12
		}
	}

	return os.write_entire_file(path, buf) == nil
}

// Writes all 4 RNM coefficient images for `atlas` using the host's observed naming convention:
//   out_<atlas.name>_tpRnm <i>.<ext>   (i = 0, 1, 2, 3)
write_atlas_outputs :: proc(
	output_dir: string,
	atlas: ^Atlas_Output,
	format: Output_Format = .TGA,
	also_write_pfm := false,
) -> bool {
	ext := "tga" if format == .TGA else "dds"
	for k in 0 ..< 4 {
		filename := fmt.tprintf("out_%s_tpRnm %d.%s", atlas.name, k, ext)
		full_path, _ := filepath.join({output_dir, filename}, context.temp_allocator)
		ok: bool
		switch format {
		case .TGA:
			ok = write_tga_rgb8(full_path, atlas.width, atlas.height, atlas.pixels[k])
		case .DDS:
			ok = write_dds_rgba8(full_path, atlas.width, atlas.height, atlas.pixels[k])
		case .DDS_DXT1:
			ok = write_dds_dxt1(full_path, atlas.width, atlas.height, atlas.pixels[k])
		}
		if !ok do return false

		if also_write_pfm {
			pfm_name := fmt.tprintf("out_%s_tpRnm %d.pfm", atlas.name, k)
			pfm_path, _ := filepath.join({output_dir, pfm_name}, context.temp_allocator)
			if !write_pfm_rgb32f(pfm_path, atlas.width, atlas.height, atlas.linear[k]) {
				return false
			}
		}
	}
	return true
}
