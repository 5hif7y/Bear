// Material PNG and Radiance HDR (RGBE) loaders for Beast job directories.
// Specification reference: docs/spec/03-job-input.md §3.4.
package beast

import "../baker"
import "core:fmt"
import "core:image"
import "core:image/png"
import "core:math"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"

// Loads a PNG file as a linear RGB Linear_Texture (converting sRGB -> linear) and also
// computes its average linear colour.
load_png_linear_texture :: proc(path: string, allocator := context.allocator) -> (tex: baker.Linear_Texture, avg: baker.Vec3, ok: bool) {
	img, err := png.load_from_file(path)
	if err != nil || img == nil do return {}, {}, false
	defer image.destroy(img)

	if img.width <= 0 || img.height <= 0 || img.channels < 1 do return {}, {}, false
	n_px := img.width * img.height
	pixels := make([]baker.Vec3, n_px, allocator)
	sum: baker.Vec3
	bytes := img.pixels[:]
	ch := img.channels

	for i in 0 ..< n_px {
		off := i * ch
		if off + ch > len(bytes) do break
		r := bytes[off]
		g := bytes[off + 1] if ch >= 2 else r
		b := bytes[off + 2] if ch >= 3 else r
		lin := baker.srgb_u8_to_linear({r, g, b})
		pixels[i] = lin
		sum += lin
	}
	tex = baker.Linear_Texture{width = img.width, height = img.height, pixels = pixels}
	return tex, sum * (1.0 / f32(n_px)), true
}

// Loads a PNG file as a raw linear [0..1] RGB texture without sRGB gamma conversion (for normal maps).
load_png_raw_texture :: proc(path: string, allocator := context.allocator) -> (tex: baker.Linear_Texture, ok: bool) {
	img, err := png.load_from_file(path)
	if err != nil || img == nil do return {}, false
	defer image.destroy(img)

	if img.width <= 0 || img.height <= 0 || img.channels < 1 do return {}, false
	n_px := img.width * img.height
	pixels := make([]baker.Vec3, n_px, allocator)
	bytes := img.pixels[:]
	ch := img.channels

	for i in 0 ..< n_px {
		off := i * ch
		if off + ch > len(bytes) do break
		r := f32(bytes[off]) * (1.0 / 255.0)
		g := (f32(bytes[off + 1]) * (1.0 / 255.0)) if ch >= 2 else r
		b := (f32(bytes[off + 2]) * (1.0 / 255.0)) if ch >= 3 else 1.0
		pixels[i] = {r, g, b}
	}
	return baker.Linear_Texture{width = img.width, height = img.height, pixels = pixels}, true
}

// Loads a PNG file and returns its average linear RGB colour (converting sRGB -> linear).
load_png_average_linear :: proc(path: string) -> (col: baker.Vec3, ok: bool) {
	tex, avg, ok_t := load_png_linear_texture(path)
	if !ok_t do return {}, false
	delete(tex.pixels)
	return avg, true
}

// Enriches a scene's materials from `<materials_dir>/<name>_{diffuse,emissive,transparency}.png`,
// populating both per-texel Linear_Texture maps (for TextureUV lookup) and scalar fallbacks.
// Call `free_enriched_materials(materials)` when the scene is no longer needed.
enrich_materials_from_dir :: proc(materials_dir: string, materials: []baker.Material) {
	if !os.exists(materials_dir) do return

	fallback_path, _ := filepath.join({materials_dir, "___ilrBoringGray____diffuse.png"}, context.temp_allocator)
	fallback_diff, has_fallback := load_png_average_linear(fallback_path)

	for &m in materials {
		if len(m.diffuse_map.pixels) == 0 {
			diff_path, _ := filepath.join({materials_dir, fmt.tprintf("%s_diffuse.png", m.name)}, context.temp_allocator)
			if tex, avg, ok := load_png_linear_texture(diff_path); ok {
				m.diffuse = avg
				m.diffuse_map = tex
			} else if has_fallback {
				m.diffuse = fallback_diff
			}
		}

		if len(m.emissive_map.pixels) == 0 {
			emis_path, _ := filepath.join({materials_dir, fmt.tprintf("%s_emissive.png", m.name)}, context.temp_allocator)
			if tex, avg, ok := load_png_linear_texture(emis_path); ok {
				m.emissive = avg
				m.emissive_map = tex
			}
		}

		if len(m.normal_map.pixels) == 0 {
			norm_path, _ := filepath.join({materials_dir, fmt.tprintf("%s_normal.png", m.name)}, context.temp_allocator)
			if tex, ok := load_png_raw_texture(norm_path); ok {
				m.normal_map = tex
			}
		}

		trans_path, _ := filepath.join({materials_dir, fmt.tprintf("%s_transparency.png", m.name)}, context.temp_allocator)
		if c, ok := load_png_average_linear(trans_path); ok {
			m.opacity = clamp((c.x + c.y + c.z) * (1.0 / 3.0), 0.0, 1.0)
		}
	}
}

free_enriched_materials :: proc(materials: []baker.Material) {
	for &m in materials {
		if len(m.diffuse_map.pixels) > 0 {
			delete(m.diffuse_map.pixels)
			m.diffuse_map = {}
		}
		if len(m.emissive_map.pixels) > 0 {
			delete(m.emissive_map.pixels)
			m.emissive_map = {}
		}
		if len(m.normal_map.pixels) > 0 {
			delete(m.normal_map.pixels)
			m.normal_map = {}
		}
	}
}

HDR_Image :: struct {
	width:  int,
	height: int,
	pixels: []baker.Vec3, // linear RGB
}

hdr_image_destroy :: proc(h: ^HDR_Image) {
	delete(h.pixels)
}

@(private = "file")
rgbe_to_vec3 :: proc(r, g, b, e: u8) -> baker.Vec3 {
	if e == 0 do return {0, 0, 0}
	scale := math.ldexp(f32(1.0), int(e) - (128 + 8))
	return {f32(r) * scale, f32(g) * scale, f32(b) * scale}
}

// Loads a Radiance `.hdr` (32-bit_rle_rgbe) image for IBL environments.
load_radiance_hdr :: proc(path: string) -> (out: HDR_Image, ok: bool) {
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil do return {}, false
	defer delete(data)

	// Find empty line separating header from resolution line
	pos := 0
	for pos + 1 < len(data) {
		if data[pos] == '\n' && data[pos + 1] == '\n' {
			pos += 2
			break
		}
		if pos + 3 < len(data) && data[pos] == '\r' && data[pos + 1] == '\n' && data[pos + 2] == '\r' && data[pos + 3] == '\n' {
			pos += 4
			break
		}
		pos += 1
	}
	if pos >= len(data) do return {}, false

	// Read resolution line: "-Y <H> +X <W>"
	line_end := pos
	for line_end < len(data) && data[line_end] != '\n' do line_end += 1
	res_line := strings.trim_space(string(data[pos:line_end]))
	parts := strings.fields(res_line, context.temp_allocator)
	if len(parts) < 4 do return {}, false
	h, hok := strconv.parse_int(parts[1])
	w, wok := strconv.parse_int(parts[3])
	if !hok || !wok || w <= 0 || h <= 0 do return {}, false

	pos = line_end + 1
	pixels := make([]baker.Vec3, w * h)
	scanline := make([]u8, w * 4)
	defer delete(scanline)

	for y in 0 ..< h {
		if pos + 4 > len(data) {
			delete(pixels)
			return {}, false
		}
		// New-style RLE scanline starts with 2, 2, high(w), low(w)
		if data[pos] == 2 && data[pos + 1] == 2 && (int(data[pos + 2]) << 8 | int(data[pos + 3])) == w {
			pos += 4
			for ch in 0 ..< 4 {
				x := 0
				for x < w {
					if pos >= len(data) {
						delete(pixels)
						return {}, false
					}
					count := int(data[pos])
					pos += 1
					if count > 128 {
						run := count - 128
						if pos >= len(data) || x + run > w {
							delete(pixels)
							return {}, false
						}
						val := data[pos]
						pos += 1
						for _ in 0 ..< run {
							scanline[x * 4 + ch] = val
							x += 1
						}
					} else {
						if pos + count > len(data) || x + count > w {
							delete(pixels)
							return {}, false
						}
						for _ in 0 ..< count {
							scanline[x * 4 + ch] = data[pos]
							pos += 1
							x += 1
						}
					}
				}
			}
			for x in 0 ..< w {
				pixels[y * w + x] = rgbe_to_vec3(
					scanline[x * 4 + 0],
					scanline[x * 4 + 1],
					scanline[x * 4 + 2],
					scanline[x * 4 + 3],
				)
			}
		} else {
			// Uncompressed RGBE scanline
			for x in 0 ..< w {
				if pos + 4 > len(data) {
					delete(pixels)
					return {}, false
				}
				pixels[y * w + x] = rgbe_to_vec3(data[pos], data[pos + 1], data[pos + 2], data[pos + 3])
				pos += 4
			}
		}
	}

	return HDR_Image{width = w, height = h, pixels = pixels}, true
}
