// Texture and per-vertex shadow map baking for Bear.
// Specification reference: docs/spec/04-job-output.md §4.2 (out_<name>_LightPass 0.tga) and §4.3.
package baker

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:path/filepath"

Shadow_Map_Output :: struct {
	name:       string,
	light_guid: string,
	width:      int,
	height:     int,
	// Visibility factor in [0..1] per texel (0 = fully occluded, 1 = fully lit).
	values:     []f32,
	valid:      []bool,
}

shadow_map_output_destroy :: proc(sm: ^Shadow_Map_Output) {
	delete(sm.values)
	delete(sm.valid)
}

// Evaluates visibility [0..1] from `pos` (with normal `n_vec`) to `light`.
eval_light_visibility :: proc(
	bvh: ^BVH,
	light: ^Light,
	pos, n_vec: Vec3,
	comp_idx: int,
	cfg: ^Bake_Config,
	rng: ^RNG,
) -> f32 {
	origin := pos + n_vec * cfg.ray_bias

	n_samples := light.shadow_samples if light.shadow_samples > 0 else cfg.shadow_samples
	if n_samples < 1 do n_samples = 1
	if light.kind == .Point && light.shadow_radius <= 0.0 do n_samples = 1
	if light.kind == .Spot && light.shadow_radius <= 0.0 do n_samples = 1
	if light.kind == .Directional && light.shadow_angle_rad <= 0.0 do n_samples = 1

	visible_hits := 0
	for _ in 0 ..< n_samples {
		wi: Vec3
		max_t: f32

		switch light.kind {
		case .Point:
			target := light.position
			if light.shadow_radius > 0.0 {
				to_l := linalg.normalize0(light.position - pos)
				lt, lb := orthonormal_basis(to_l)
				d := sample_disk(rng_f32(rng), rng_f32(rng)) * light.shadow_radius
				target += lt * d.x + lb * d.y
			}
			delta := target - origin
			dist := linalg.length(delta)
			if dist < 1e-5 {
				visible_hits += 1
				continue
			}
			if light.radius > 0.0 && dist >= light.radius do continue
			wi = delta / dist
			max_t = dist - cfg.ray_bias

		case .Spot:
			target := light.position
			if light.shadow_radius > 0.0 {
				to_l := linalg.normalize0(light.position - pos)
				lt, lb := orthonormal_basis(to_l)
				d := sample_disk(rng_f32(rng), rng_f32(rng)) * light.shadow_radius
				target += lt * d.x + lb * d.y
			}
			delta := target - origin
			dist := linalg.length(delta)
			if dist < 1e-5 {
				visible_hits += 1
				continue
			}
			if light.radius > 0.0 && dist >= light.radius do continue
			wi = delta / dist
			max_t = dist - cfg.ray_bias
			if spot_cone_attenuation(light, -wi) <= 0.0 do continue

		case .Directional:
			dir := linalg.normalize0(-light.direction)
			if light.shadow_angle_rad > 0.0 {
				lt, lb := orthonormal_basis(dir)
				d := sample_disk(rng_f32(rng), rng_f32(rng)) * math.tan(light.shadow_angle_rad)
				dir = linalg.normalize0(dir + lt * d.x + lb * d.y)
			}
			wi = dir
			max_t = math.INF_F32

		case .Area:
			su := rng_f32(rng) * 2.0 - 1.0
			sv := rng_f32(rng) * 2.0 - 1.0
			target := light.position + light.area_u * su + light.area_v * sv
			delta := target - origin
			dist := linalg.length(delta)
			if dist < 1e-5 {
				visible_hits += 1
				continue
			}
			wi = delta / dist
			max_t = dist - cfg.ray_bias
			if linalg.dot(linalg.normalize0(light.direction), -wi) <= 0.0 do continue
		}

		if linalg.dot(wi, n_vec) <= 0.0 do continue

		if max_t > cfg.ray_bias {
			sray := make_ray(origin, wi)
			if bvh_intersect_any(bvh, sray, cfg.ray_bias, max_t, .Shadow, comp_idx) {
				continue
			}
		}
		visible_hits += 1
	}

	return f32(visible_hits) / f32(n_samples)
}

@(private = "file")
dilate_scalar :: proc(vals: []f32, valid: []bool, w, h, passes: int) {
	if passes <= 0 do return
	next_vals := make([]f32, w * h)
	next_valid := make([]bool, w * h)
	defer delete(next_vals)
	defer delete(next_valid)

	offsets := [8][2]int{{-1, 0}, {1, 0}, {0, -1}, {0, 1}, {-1, -1}, {1, -1}, {-1, 1}, {1, 1}}

	for _ in 0 ..< passes {
		copy(next_vals, vals)
		copy(next_valid, valid)
		changed := false

		for y in 0 ..< h {
			for x in 0 ..< w {
				idx := y * w + x
				if valid[idx] do continue
				sum := f32(0.0)
				count := 0
				for off in offsets {
					nx := x + off[0]
					ny := y + off[1]
					if nx < 0 || nx >= w || ny < 0 || ny >= h do continue
					nidx := ny * w + nx
					if !valid[nidx] do continue
					sum += vals[nidx]
					count += 1
				}
				if count > 0 {
					next_vals[idx] = sum / f32(count)
					next_valid[idx] = true
					changed = true
				}
			}
		}

		copy(vals, next_vals)
		copy(valid, next_valid)
		if !changed do break
	}
}

@(private = "file")
barycentric_2d_shadow :: proc(p, a, b, c: Vec2) -> (w0, w1, w2: f32, ok: bool) {
	v0 := b - a
	v1 := c - a
	v2 := p - a
	denom := v0.x * v1.y - v1.x * v0.y
	if abs(denom) < 1e-10 do return 0, 0, 0, false
	inv := 1.0 / denom
	w1 = (v2.x * v1.y - v1.x * v2.y) * inv
	w2 = (v0.x * v2.y - v2.x * v0.y) * inv
	w0 = 1.0 - w1 - w2
	EPS :: f32(-1e-4)
	return w0, w1, w2, (w0 >= EPS && w1 >= EPS && w2 >= EPS)
}

// Bakes a texture shadow map for a (component, light) pair.
bake_shadow_map_texture :: proc(
	scene: ^Scene,
	bvh: ^BVH,
	comp_idx: int,
	light_idx: int,
	width, height: int,
	name: string,
	cfg: ^Bake_Config,
) -> Shadow_Map_Output {
	comp := &scene.components[comp_idx]
	light := &scene.lights[light_idx]

	sm := Shadow_Map_Output{
		name       = name,
		light_guid = light.guid,
		width      = width,
		height     = height,
		values     = make([]f32, width * height),
		valid      = make([]bool, width * height),
	}

	receive_shadows := !(.Disable_Receive_Shadows in comp.flags)
	tri_n := len(comp.indices) / 3
	sx := comp.uv_scale.x if comp.uv_scale.x != 0.0 else 1.0
	sy := comp.uv_scale.y if comp.uv_scale.y != 0.0 else 1.0
	bx := comp.uv_bias.x
	by := comp.uv_bias.y

	for ti in 0 ..< tri_n {
		v0 := comp.vertices[comp.indices[ti * 3 + 0]]
		v1 := comp.vertices[comp.indices[ti * 3 + 1]]
		v2 := comp.vertices[comp.indices[ti * 3 + 2]]

		uv0 := Vec2{(v0.lightmap_uv.x * sx + bx) * f32(width), (v0.lightmap_uv.y * sy + by) * f32(height)}
		uv1 := Vec2{(v1.lightmap_uv.x * sx + bx) * f32(width), (v1.lightmap_uv.y * sy + by) * f32(height)}
		uv2 := Vec2{(v2.lightmap_uv.x * sx + bx) * f32(width), (v2.lightmap_uv.y * sy + by) * f32(height)}

		min_x := clamp(int(math.floor(min(uv0.x, min(uv1.x, uv2.x)))), 0, width - 1)
		max_x := clamp(int(math.ceil(max(uv0.x, max(uv1.x, uv2.x)))), 0, width - 1)
		min_y := clamp(int(math.floor(min(uv0.y, min(uv1.y, uv2.y)))), 0, height - 1)
		max_y := clamp(int(math.ceil(max(uv0.y, max(uv1.y, uv2.y)))), 0, height - 1)

		for py in min_y ..= max_y {
			for px in min_x ..= max_x {
				p := Vec2{f32(px) + 0.5, f32(py) + 0.5}
				w0, w1, w2, inside := barycentric_2d_shadow(p, uv0, uv1, uv2)
				if !inside do continue
				w0 = max(0.0, w0); w1 = max(0.0, w1); w2 = max(0.0, w2)
				wsum := w0 + w1 + w2
				if wsum <= 0.0 do continue
				w0 /= wsum; w1 /= wsum; w2 /= wsum

				idx := py * width + px
				if !receive_shadows {
					sm.values[idx] = 1.0
					sm.valid[idx] = true
					continue
				}

				pos := v0.position * w0 + v1.position * w1 + v2.position * w2
				nrm := linalg.normalize0(v0.normal * w0 + v1.normal * w1 + v2.normal * w2)
				seed := cfg.seed ~ (u64(light_idx + 1) * 0x9E37_79B9) ~ (u64(idx + 1) * 0xBF58_476D)
				rng := rng_seed(seed)
				sm.values[idx] = eval_light_visibility(bvh, light, pos, nrm, comp_idx, cfg, &rng)
				sm.valid[idx] = true
			}
		}
	}

	dilate_scalar(sm.values, sm.valid, width, height, cfg.gutter_dilation)
	return sm
}

// Bakes per-vertex shadow factors [0..1] for a (component, light) pair.
bake_shadow_map_vertices :: proc(
	scene: ^Scene,
	bvh: ^BVH,
	comp_idx: int,
	light_idx: int,
	cfg: ^Bake_Config,
) -> []f32 {
	comp := &scene.components[comp_idx]
	light := &scene.lights[light_idx]
	vals := make([]f32, len(comp.vertices))
	receive_shadows := !(.Disable_Receive_Shadows in comp.flags)

	for v, vi in comp.vertices {
		if !receive_shadows {
			vals[vi] = 1.0
			continue
		}
		seed := cfg.seed ~ (u64(light_idx + 1) * 0x517C_C1B7) ~ (u64(vi + 1) * 0x94D0_49BB)
		rng := rng_seed(seed)
		vals[vi] = eval_light_visibility(bvh, light, v.position, linalg.normalize0(v.normal), comp_idx, cfg, &rng)
	}
	return vals
}

// Writes `out_<sm.name>_LightPass 0.tga` (docs/spec/04-job-output.md §4.2).
write_shadow_map_tga :: proc(output_dir: string, sm: ^Shadow_Map_Output) -> bool {
	pixels := make([][3]u8, sm.width * sm.height)
	defer delete(pixels)
	for i in 0 ..< sm.width * sm.height {
		v := u8(math.round(clamp(sm.values[i], 0.0, 1.0) * 255.0))
		pixels[i] = {v, v, v}
	}
	filename := fmt.tprintf("out_%s_LightPass 0.tga", sm.name)
	full_path, _ := filepath.join({output_dir, filename}, context.temp_allocator)
	return write_tga_rgb8(full_path, sm.width, sm.height, pixels)
}
