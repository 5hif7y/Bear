// CPU Monte Carlo path tracer and RNM lightmap baker (atlas + per-vertex).
package baker

import "core:math"
import "core:math/linalg"
import "core:os"
import "core:strconv"
import "core:thread"

// Deterministic SplitMix64 PRNG (fast, zero allocations, reproducible per texel).
RNG :: struct {
	state: u64,
}

rng_seed :: proc(seed: u64) -> RNG {
	s := seed
	if s == 0 do s = 0x9E37_79B9_7F4A_7C15
	return RNG{state = s}
}

rng_next_u64 :: proc(r: ^RNG) -> u64 {
	r.state += 0x9E37_79B9_7F4A_7C15
	z := r.state
	z = (z ~ (z >> 30)) * 0xBF58_476D_1CE4_E5B9
	z = (z ~ (z >> 27)) * 0x94D0_49BB_1331_11EB
	return z ~ (z >> 31)
}

rng_f32 :: proc(r: ^RNG) -> f32 {
	return f32(rng_next_u64(r) >> 40) * (1.0 / 16777216.0)
}

// Uniform hemisphere sample in tangent space (z >= 0), pdf = 1 / (2*pi).
sample_hemisphere_uniform :: proc(u1, u2: f32) -> Vec3 {
	z := u1
	r := math.sqrt(max(0.0, 1.0 - z * z))
	phi := 2.0 * math.PI * u2
	return {r * math.cos(phi), r * math.sin(phi), z}
}

// Cosine-weighted hemisphere sample in tangent space (z >= 0), pdf = z / pi.
sample_hemisphere_cosine :: proc(u1, u2: f32) -> Vec3 {
	r := math.sqrt(max(0.0, u1))
	phi := 2.0 * math.PI * u2
	x := r * math.cos(phi)
	y := r * math.sin(phi)
	z := math.sqrt(max(0.0, 1.0 - x * x - y * y))
	return {x, y, z}
}

// Uniform point on unit disk (for soft shadow sampling).
sample_disk :: proc(u1, u2: f32) -> Vec2 {
	r := math.sqrt(max(0.0, u1))
	phi := 2.0 * math.PI * u2
	return {r * math.cos(phi), r * math.sin(phi)}
}

// Evaluates environment sky or equirectangular IBL radiance in a world direction.
eval_environment :: proc(env: Environment, dir: Vec3) -> Vec3 {
	switch env.kind {
	case .None:
		return {0, 0, 0}
	case .Sky_Light:
		if dir.z >= 0.0 {
			return env.sky_color * env.gi_intensity
		}
		return env.lower_color * env.gi_intensity
	case .IBL:
		if len(env.ibl_map.pixels) > 0 {
			d := linalg.normalize0(dir)
			phi := math.atan2(d.y, d.x) + env.ibl_turn_dome_rad
			u := 0.5 + phi * (1.0 / (2.0 * math.PI))
			v := math.acos(clamp(d.z, -1.0, 1.0)) * (1.0 / math.PI)
			return sample_texture_bilinear(env.ibl_map, {u, v}) * env.gi_intensity
		}
		if dir.z >= 0.0 {
			return env.sky_color * env.gi_intensity
		}
		return env.lower_color * env.gi_intensity
	}
	return {0, 0, 0}
}

// Distance attenuation supporting UE3's smooth radial falloff (`unrealAttenuation`).
light_attenuation :: proc(light: ^Light, dist: f32) -> f32 {
	if light.radius > 0.0 && dist >= light.radius do return 0.0
	if light.unreal_attenuation && light.radius > 0.0 {
		ratio := dist / light.radius
		base := clamp(1.0 - ratio * ratio, 0.0, 1.0)
		exp := light.falloff_exponent if light.falloff_exponent > 0.0 else 2.0
		return math.pow(base, exp)
	}
	inv_sq := 1.0 / max(dist * dist, 1e-4)
	if light.radius > 0.0 {
		// Smooth window to zero at cutoff radius
		r4 := (dist / light.radius)
		r4 = r4 * r4
		r4 = r4 * r4
		window := clamp(1.0 - r4, 0.0, 1.0)
		return inv_sq * window * window
	}
	return inv_sq
}

// Spot cone angular attenuation.
spot_cone_attenuation :: proc(light: ^Light, light_to_point: Vec3) -> f32 {
	cos_theta := linalg.dot(linalg.normalize0(light.direction), light_to_point)
	cos_outer := math.cos(light.outer_cone_rad)
	if cos_theta <= cos_outer do return 0.0
	cos_inner := math.cos(light.inner_cone_rad)
	if cos_theta >= cos_inner do return 1.0
	t := clamp((cos_theta - cos_outer) / max(cos_inner - cos_outer, 1e-6), 0.0, 1.0)
	exp := light.penumbra_exponent if light.penumbra_exponent > 0.0 else 1.0
	return math.pow(t, exp)
}

// Evaluates Beast light channel linking (`lightLinks` + `lightLinkModeInclusive`).
light_affects_component :: proc(scene: ^Scene, comp_idx: int, light: ^Light) -> bool {
	if comp_idx < 0 || comp_idx >= len(scene.components) do return true
	comp := &scene.components[comp_idx]
	if !comp.light_link_inclusive && len(comp.light_links) == 0 do return true
	found := false
	for link in comp.light_links {
		if link == light.guid {
			found = true
			break
		}
	}
	return found if comp.light_link_inclusive else !found
}

// Evaluates direct lighting at a surface point into an RNM_Sample (for the primary bake point).
eval_direct_rnm :: proc(
	scene: ^Scene,
	bvh: ^BVH,
	pos, t_vec, b_vec, n_vec: Vec3,
	comp_idx: int,
	receive_shadows: bool,
	cfg: ^Bake_Config,
	rng: ^RNG,
	out: ^RNM_Sample,
) {
	origin := pos + n_vec * cfg.ray_bias

	for &light in scene.lights {
		if !light_affects_component(scene, comp_idx, &light) do continue
		scale := light.direct_scale if light.direct_scale > 0.0 else 1.0
		base_col := light.color * light.intensity * scale
		if base_col.x <= 0 && base_col.y <= 0 && base_col.z <= 0 do continue

		n_samples := light.shadow_samples if light.shadow_samples > 0 else cfg.shadow_samples
		if n_samples < 1 do n_samples = 1
		if light.kind == .Point && light.shadow_radius <= 0.0 do n_samples = 1
		if light.kind == .Spot && light.shadow_radius <= 0.0 do n_samples = 1
		if light.kind == .Directional && light.shadow_angle_rad <= 0.0 do n_samples = 1

		inv_s := 1.0 / f32(n_samples)

		for _ in 0 ..< n_samples {
			wi: Vec3
			max_t: f32
			radiance := base_col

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
				if dist < 1e-5 do continue
				wi = delta / dist
				max_t = dist - cfg.ray_bias
				radiance *= light_attenuation(&light, dist)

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
				if dist < 1e-5 do continue
				wi = delta / dist
				max_t = dist - cfg.ray_bias
				cone := spot_cone_attenuation(&light, -wi)
				if cone <= 0.0 do continue
				radiance *= light_attenuation(&light, dist) * cone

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
				if dist < 1e-5 do continue
				wi = delta / dist
				max_t = dist - cfg.ray_bias
				l_norm := linalg.normalize0(light.direction)
				cos_l := linalg.dot(l_norm, -wi)
				if cos_l <= 0.0 do continue
				area := 4.0 * linalg.length(linalg.cross(light.area_u, light.area_v))
				// Regularised solid-angle approximation avoids 1/d^2 singularities at contact
				// while converging to (cos_l * area) / d^2 in the far field.
				radiance *= (cos_l * area) / max(dist * dist + area * (1.0 / math.PI), 1e-4)
			}

			ndotl := linalg.dot(wi, n_vec)
			if ndotl <= 0.0 do continue
			if radiance.x <= 0 && radiance.y <= 0 && radiance.z <= 0 do continue

			if receive_shadows && max_t > cfg.ray_bias {
				sray := make_ray(origin, wi)
				if bvh_intersect_any(bvh, sray, cfg.ray_bias, max_t, .Shadow, comp_idx) {
					continue
				}
			}

			w_tan := Vec3{linalg.dot(wi, t_vec), linalg.dot(wi, b_vec), ndotl}
			rnm_accumulate(out, w_tan, radiance * inv_s)
		}
	}
}

// Evaluates direct Lambertian irradiance (E / pi) at a secondary GI bounce hit point.
@(private = "file")
eval_direct_bounce :: proc(
	scene: ^Scene,
	bvh: ^BVH,
	pos, n_vec: Vec3,
	comp_idx: int,
	cfg: ^Bake_Config,
	rng: ^RNG,
) -> Vec3 {
	origin := pos + n_vec * cfg.ray_bias
	total: Vec3

	for &light in scene.lights {
		if !light_affects_component(scene, comp_idx, &light) do continue
		scale := light.indirect_scale if light.indirect_scale > 0.0 else 1.0
		base_col := light.color * light.intensity * scale
		if base_col.x <= 0 && base_col.y <= 0 && base_col.z <= 0 do continue

		wi: Vec3
		max_t: f32
		radiance := base_col

		switch light.kind {
		case .Point:
			delta := light.position - origin
			dist := linalg.length(delta)
			if dist < 1e-5 do continue
			wi = delta / dist
			max_t = dist - cfg.ray_bias
			radiance *= light_attenuation(&light, dist)

		case .Spot:
			delta := light.position - origin
			dist := linalg.length(delta)
			if dist < 1e-5 do continue
			wi = delta / dist
			max_t = dist - cfg.ray_bias
			cone := spot_cone_attenuation(&light, -wi)
			if cone <= 0.0 do continue
			radiance *= light_attenuation(&light, dist) * cone

		case .Directional:
			wi = linalg.normalize0(-light.direction)
			max_t = math.INF_F32

		case .Area:
			su := rng_f32(rng) * 2.0 - 1.0
			sv := rng_f32(rng) * 2.0 - 1.0
			target := light.position + light.area_u * su + light.area_v * sv
			delta := target - origin
			dist := linalg.length(delta)
			if dist < 1e-5 do continue
			wi = delta / dist
			max_t = dist - cfg.ray_bias
			cos_l := linalg.dot(linalg.normalize0(light.direction), -wi)
			if cos_l <= 0.0 do continue
			area := 4.0 * linalg.length(linalg.cross(light.area_u, light.area_v))
			radiance *= (cos_l * area) / max(dist * dist + area * (1.0 / math.PI), 1e-4)
		}

		ndotl := linalg.dot(wi, n_vec)
		if ndotl <= 0.0 do continue
		if max_t > cfg.ray_bias {
			sray := make_ray(origin, wi)
			if bvh_intersect_any(bvh, sray, cfg.ray_bias, max_t, .Shadow, comp_idx) {
				continue
			}
		}

		total += radiance * (ndotl / math.PI)
	}

	return total
}

// Adjusts linear RGB colour saturation around Rec.709 luminance.
apply_saturation :: proc(c: Vec3, sat: f32) -> Vec3 {
	if sat == 1.0 do return c
	luma := c.x * 0.2126 + c.y * 0.7152 + c.z * 0.0722
	return {
		max(0.0, luma + (c.x - luma) * sat),
		max(0.0, luma + (c.y - luma) * sat),
		max(0.0, luma + (c.z - luma) * sat),
	}
}

// Traces an indirect GI path starting from `ray` and returns incoming radiance L.
@(private = "file")
trace_indirect_radiance :: proc(
	scene: ^Scene,
	bvh: ^BVH,
	initial_ray: Ray,
	start_comp_idx: int,
	cfg: ^Bake_Config,
	rng: ^RNG,
) -> Vec3 {
	ray := initial_ray
	throughput := Vec3{1, 1, 1}
	radiance := Vec3{0, 0, 0}
	ignore_comp := start_comp_idx

	p_int := cfg.primary_intensity if cfg.primary_intensity > 0.0 else 1.0
	s_int := cfg.secondary_intensity if cfg.secondary_intensity > 0.0 else 1.0
	p_sat := cfg.primary_saturation if cfg.primary_saturation >= 0.0 else 1.0
	s_sat := cfg.secondary_saturation if cfg.secondary_saturation >= 0.0 else 1.0

	for bounce in 0 ..< cfg.max_bounces {
		b_int := p_int if bounce == 0 else s_int
		b_sat := p_sat if bounce == 0 else s_sat

		hit, ok := bvh_intersect_closest(bvh, ray, cfg.ray_bias, math.INF_F32, .GI_Bounce, ignore_comp)
		if !ok {
			env_c := apply_saturation(eval_environment(scene.environment, ray.dir), b_sat) * b_int
			radiance += throughput * env_c
			break
		}

		ignore_comp = hit.component_idx
		mat := default_material("fallback", {0.5, 0.5, 0.5})
		if hit.material_idx >= 0 && hit.material_idx < len(scene.materials) {
			mat = scene.materials[hit.material_idx]
		}

		// Emissive contribution (per-texel emissive map if available, else scalar fallback)
		emis := sample_texture_bilinear(mat.emissive_map, hit.tex_uv) if len(mat.emissive_map.pixels) > 0 else mat.emissive
		radiance += throughput * apply_saturation(emis * mat.emissive_gi_scale, b_sat) * b_int

		// Orient normal toward incoming ray
		n := hit.normal
		if linalg.dot(n, ray.dir) > 0.0 {
			n = -n
		}

		// Direct lighting at hit point (next-event estimation)
		diff := sample_texture_bilinear(mat.diffuse_map, hit.tex_uv) if len(mat.diffuse_map.pixels) > 0 else mat.diffuse
		albedo := diff * mat.diffuse_gi_boost
		direct := eval_direct_bounce(scene, bvh, hit.position, n, hit.component_idx, cfg, rng)
		radiance += throughput * apply_saturation(albedo * direct, b_sat) * b_int

		// Prepare next bounce
		throughput *= albedo
		if bounce >= 1 {
			p := clamp(max(throughput.x, max(throughput.y, throughput.z)), 0.05, 0.95)
			if rng_f32(rng) > p do break
			throughput *= (1.0 / p)
		}

		ht, hb := orthonormal_basis(n)
		local_dir := sample_hemisphere_cosine(rng_f32(rng), rng_f32(rng))
		next_dir := linalg.normalize0(ht * local_dir.x + hb * local_dir.y + n * local_dir.z)
		ray = make_ray(hit.position + n * cfg.ray_bias, next_dir)
	}

	return radiance
}

// Evaluates hemisphere Ambient Occlusion visibility factor in [0..1].
eval_ambient_occlusion :: proc(
	bvh: ^BVH,
	pos, t_vec, b_vec, n_vec: Vec3,
	comp_idx: int,
	cfg: ^Bake_Config,
	rng: ^RNG,
) -> f32 {
	n_samples := cfg.ao_samples if cfg.ao_samples > 0 else 16
	max_t := cfg.ao_distance if cfg.ao_distance > 0.0 else math.INF_F32
	origin := pos + n_vec * cfg.ray_bias
	unoccluded := 0
	for _ in 0 ..< n_samples {
		w_tan := sample_hemisphere_cosine(rng_f32(rng), rng_f32(rng))
		w_world := linalg.normalize0(t_vec * w_tan.x + b_vec * w_tan.y + n_vec * w_tan.z)
		ray := make_ray(origin, w_world)
		if !bvh_intersect_any(bvh, ray, cfg.ray_bias, max_t, .GI_Bounce, comp_idx) {
			unoccluded += 1
		}
	}
	vis := f32(unoccluded) / f32(n_samples)
	contrast := cfg.ao_contrast if cfg.ao_contrast > 0.0 else 1.0
	if contrast != 1.0 {
		vis = math.pow(clamp(vis, 0.0, 1.0), contrast)
	}
	return vis
}

// Projects a low-poly target surface point onto a high-poly source component along +/- normal
// (Beast SurfaceTransferSettings). Returns hit position & normal if found within max_dist.
project_surface_transfer :: proc(
	bvh: ^BVH,
	pos, nrm: Vec3,
	source_comp: int,
	max_dist, bias: f32,
) -> (out_pos, out_nrm: Vec3, ok: bool) {
	limit := max_dist if max_dist > 0.0 else 10.0
	best_t := limit + 1.0
	found := false

	dirs := [2]Vec3{nrm, -nrm}
	for d in dirs {
		// Offset slightly backwards so coplanar source triangles are still captured.
		start := pos - d * (bias * 2.0)
		ray := make_ray(start, d)
		hit, hit_ok := bvh_intersect_closest(bvh, ray, 0.0, limit + bias * 2.0, .GI_Bounce, -1)
		if hit_ok && hit.component_idx == source_comp {
			dist := abs(hit.t - bias * 2.0)
			if dist <= limit && dist < best_t {
				best_t = dist
				out_pos = hit.position
				out_nrm = hit.normal
				if linalg.dot(out_nrm, nrm) < 0.0 {
					out_nrm = -out_nrm
				}
				found = true
			}
		}
	}
	return out_pos, out_nrm, found
}

// Evaluates full RNM lighting (direct + optional indirect GI + optional AO) at a surface point.
bake_point_rnm :: proc(
	scene: ^Scene,
	bvh: ^BVH,
	pos, t_vec, b_vec, n_vec: Vec3,
	comp_idx: int,
	flags: Render_Flags,
	cfg: ^Bake_Config,
	rng: ^RNG,
) -> RNM_Sample {
	sample: RNM_Sample

	// 1. Direct lighting
	receive_shadows := !(.Disable_Receive_Shadows in flags)
	eval_direct_rnm(scene, bvh, pos, t_vec, b_vec, n_vec, comp_idx, receive_shadows, cfg, rng, &sample)

	// 2. Indirect GI (uniform hemisphere sampling on primary bounce avoids grazing singularities)
	if cfg.enable_gi && !(.Disable_Receive_GI in flags) && cfg.gi_samples > 0 && cfg.max_bounces > 0 {
		origin := pos + n_vec * cfg.ray_bias
		// Integral of L(w) * max(0, dot(w, b_i)) dw with pdf = 1/(2*pi), normalised by 1/pi => factor = 2 / N
		weight := 2.0 / f32(cfg.gi_samples)
		ao_scale: f32 = 1.0
		if cfg.ao_enabled {
			ao_scale = eval_ambient_occlusion(bvh, pos, t_vec, b_vec, n_vec, comp_idx, cfg, rng)
		}
		for _ in 0 ..< cfg.gi_samples {
			w_tan := sample_hemisphere_uniform(rng_f32(rng), rng_f32(rng))
			w_world := linalg.normalize0(t_vec * w_tan.x + b_vec * w_tan.y + n_vec * w_tan.z)
			ray := make_ray(origin, w_world)
			L := trace_indirect_radiance(scene, bvh, ray, comp_idx, cfg, rng)
			rnm_accumulate(&sample, w_tan, L * (weight * ao_scale))
		}
	} else if cfg.ao_enabled {
		ao := eval_ambient_occlusion(bvh, pos, t_vec, b_vec, n_vec, comp_idx, cfg, rng)
		for k in 0 ..< 3 do sample.dir[k] *= ao
	}

	// Finalise: compute observed 4th "simple" coefficient = (L0 + L1 + L2) / sqrt(3)
	rnm_finalize(&sample, 1.0)
	return sample
}

// Per-component quantisation record (maps to ComponentMinMaxVec in _tpRnm.xml).
Component_Scale_Record :: struct {
	component_name: string,
	region:         Atlas_Region,
	scales:         [4]Vec3,
}

// Baked output for a single lightmap atlas texture.
Atlas_Output :: struct {
	name:       string,
	width:      int,
	height:     int,
	// 4 sRGB-quantised RGB8 images (coeff 0..2 directional, 3 simple), row-major top-down.
	pixels:     [4][][3]u8,
	// 4 linear HDR images (optional diagnostic / oracle comparison), row-major top-down.
	linear:     [4][]Vec3,
	// Validity mask (true for texels belonging to at least one rasterised triangle or dilated gutter).
	valid:      []bool,
	// Independent scales computed per component (docs/spec/04-job-output.md §4.1).
	components: [dynamic]Component_Scale_Record,
}

atlas_output_destroy :: proc(a: ^Atlas_Output) {
	for k in 0 ..< 4 {
		delete(a.pixels[k])
		delete(a.linear[k])
	}
	delete(a.valid)
	delete(a.components)
}

// Point-in-triangle barycentric coordinates in 2D.
@(private = "file")
barycentric_2d :: proc(p, a, b, c: Vec2) -> (w0, w1, w2: f32, ok: bool) {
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

// Dilates valid texels into adjacent invalid gutter texels to prevent dark seams on UV borders.
@(private = "file")
dilate_region :: proc(samples: []RNM_Sample, valid: []bool, rw, rh, passes: int) {
	if passes <= 0 do return
	next_samples := make([]RNM_Sample, rw * rh)
	next_valid := make([]bool, rw * rh)
	defer delete(next_samples)
	defer delete(next_valid)

	offsets := [8][2]int{{-1, 0}, {1, 0}, {0, -1}, {0, 1}, {-1, -1}, {1, -1}, {-1, 1}, {1, 1}}

	for _ in 0 ..< passes {
		copy(next_samples, samples)
		copy(next_valid, valid)
		changed := false

		for y in 0 ..< rh {
			for x in 0 ..< rw {
				idx := y * rw + x
				if valid[idx] do continue
				acc: RNM_Sample
				count := 0
				for off in offsets {
					nx := x + off[0]
					ny := y + off[1]
					if nx < 0 || nx >= rw || ny < 0 || ny >= rh do continue
					nidx := ny * rw + nx
					if !valid[nidx] do continue
					for k in 0 ..< 3 do acc.dir[k] += samples[nidx].dir[k]
					acc.simple += samples[nidx].simple
					count += 1
				}
				if count > 0 {
					inv := 1.0 / f32(count)
					for k in 0 ..< 3 do acc.dir[k] *= inv
					acc.simple *= inv
					next_samples[idx] = acc
					next_valid[idx] = true
					changed = true
				}
			}
		}

		copy(samples, next_samples)
		copy(valid, next_valid)
		if !changed do break
	}
}

// Bakes all texture-mapped components in `scene` into one Atlas_Output per Atlas_Desc.
bake_atlases :: proc(scene: ^Scene, bvh: ^BVH, cfg: ^Bake_Config) -> []Atlas_Output {
	outputs := make([]Atlas_Output, len(scene.atlases))
	for desc, ai in scene.atlases {
		n := desc.width * desc.height
		out := &outputs[ai]
		out.name = desc.name
		out.width = desc.width
		out.height = desc.height
		for k in 0 ..< 4 {
			out.pixels[k] = make([][3]u8, n)
			out.linear[k] = make([]Vec3, n)
		}
		out.valid = make([]bool, n)
	}

	for &comp, c_idx in scene.components {
		if comp.bake_vertex do continue
		r := comp.atlas_region
		if r.atlas_index < 0 || r.atlas_index >= len(outputs) do continue
		rw := r.x1 - r.x0
		rh := r.y1 - r.y0
		if rw <= 0 || rh <= 0 do continue

		out := &outputs[r.atlas_index]
		region_samples := make([]RNM_Sample, rw * rh)
		region_valid := make([]bool, rw * rh)
		defer delete(region_samples)
		defer delete(region_valid)

		tri_n := len(comp.indices) / 3
		Texel_Job :: struct {
			idx: int,
			px:  int,
			py:  int,
			pos: Vec3,
			nrm: Vec3,
			tan: Vec3,
			bit: Vec3,
		}
		jobs: [dynamic]Texel_Job
		defer delete(jobs)
		reserve(&jobs, rw * rh)

		sx := comp.uv_scale.x if comp.uv_scale.x != 0.0 else 1.0
		sy := comp.uv_scale.y if comp.uv_scale.y != 0.0 else 1.0
		bx := comp.uv_bias.x
		by := comp.uv_bias.y

		for ti in 0 ..< tri_n {
			v0 := comp.vertices[comp.indices[ti * 3 + 0]]
			v1 := comp.vertices[comp.indices[ti * 3 + 1]]
			v2 := comp.vertices[comp.indices[ti * 3 + 2]]

			// Map LightmapUV (with optional UVScale/UVBias) into local region pixel space [0..rw) x [0..rh)
			uv0 := Vec2{(v0.lightmap_uv.x * sx + bx) * f32(rw), (v0.lightmap_uv.y * sy + by) * f32(rh)}
			uv1 := Vec2{(v1.lightmap_uv.x * sx + bx) * f32(rw), (v1.lightmap_uv.y * sy + by) * f32(rh)}
			uv2 := Vec2{(v2.lightmap_uv.x * sx + bx) * f32(rw), (v2.lightmap_uv.y * sy + by) * f32(rh)}

			min_x := clamp(int(math.floor(min(uv0.x, min(uv1.x, uv2.x)))), 0, rw - 1)
			max_x := clamp(int(math.ceil(max(uv0.x, max(uv1.x, uv2.x)))), 0, rw - 1)
			min_y := clamp(int(math.floor(min(uv0.y, min(uv1.y, uv2.y)))), 0, rh - 1)
			max_y := clamp(int(math.ceil(max(uv0.y, max(uv1.y, uv2.y)))), 0, rh - 1)

			for py in min_y ..= max_y {
				for px in min_x ..= max_x {
					idx := py * rw + px
					if region_valid[idx] do continue
					p := Vec2{f32(px) + 0.5, f32(py) + 0.5}
					w0, w1, w2, inside := barycentric_2d(p, uv0, uv1, uv2)
					if !inside do continue

					w0 = max(0.0, w0)
					w1 = max(0.0, w1)
					w2 = max(0.0, w2)
					wsum := w0 + w1 + w2
					if wsum <= 0.0 do continue
					w0 /= wsum; w1 /= wsum; w2 /= wsum

					pos := v0.position * w0 + v1.position * w1 + v2.position * w2
					nrm := linalg.normalize0(v0.normal * w0 + v1.normal * w1 + v2.normal * w2)
					tan := linalg.normalize0(v0.tangent * w0 + v1.tangent * w1 + v2.tangent * w2)
					bit := linalg.normalize0(v0.bitangent * w0 + v1.bitangent * w1 + v2.bitangent * w2)
					tuv := v0.texture_uv * w0 + v1.texture_uv * w1 + v2.texture_uv * w2
					if linalg.length2(tan) < 1e-6 || linalg.length2(bit) < 1e-6 {
						tan, bit = orthonormal_basis(nrm)
					}

					// Optional high-poly -> low-poly Surface Transfer projection
					if comp.has_transfer_source && comp.transfer_source >= 0 && comp.transfer_source < len(scene.components) {
						if tp, tn, tok := project_surface_transfer(bvh, pos, nrm, comp.transfer_source, comp.transfer_max_dist, cfg.ray_bias); tok {
							pos = tp
							nrm = tn
							tan, bit = orthonormal_basis(nrm)
						}
					}

					// Optional tangent-space normal map perturbation
					if comp.material_index >= 0 && comp.material_index < len(scene.materials) {
						mat := &scene.materials[comp.material_index]
						if len(mat.normal_map.pixels) > 0 {
							nrm, tan, bit = apply_normal_map(nrm, tan, bit, tuv, mat)
						}
					}

					region_valid[idx] = true
					append(&jobs, Texel_Job{idx = idx, px = px, py = py, pos = pos, nrm = nrm, tan = tan, bit = bit})
				}
			}
		}

		// Execute texel jobs across CPU worker threads (bit-exact deterministic per texel seed).
		Worker_Ctx :: struct {
			scene:          ^Scene,
			bvh:            ^BVH,
			cfg:            ^Bake_Config,
			comp_idx:       int,
			flags:          Render_Flags,
			rw:             int,
			jobs:           []Texel_Job,
			region_samples: []RNM_Sample,
			start:          int,
			end:            int,
		}

		run_slice :: proc(ctx: ^Worker_Ctx) {
			for ji in ctx.start ..< ctx.end {
				j := ctx.jobs[ji]
				texel_seed := ctx.cfg.seed ~ (u64(ctx.comp_idx + 1) * 0x9E37_79B9) ~ (u64(j.py * ctx.rw + j.px + 1) * 0xBF58_476D)
				rng := rng_seed(texel_seed)
				ctx.region_samples[j.idx] = bake_point_rnm(
					ctx.scene,
					ctx.bvh,
					j.pos,
					j.tan,
					j.bit,
					j.nrm,
					ctx.comp_idx,
					ctx.flags,
					ctx.cfg,
					&rng,
				)
			}
		}

		n_threads := cfg.threads
		if n_threads <= 0 {
			n_threads = 4
			if env_n, ok_n := os.lookup_env("NUMBER_OF_PROCESSORS", context.temp_allocator); ok_n {
				if parsed, pok := strconv.parse_int(env_n); pok && parsed > 0 {
					n_threads = parsed
				}
			}
		}
		if n_threads < 1 do n_threads = 1
		if n_threads > len(jobs) do n_threads = len(jobs)

		if n_threads <= 1 || len(jobs) < 64 {
			wctx := Worker_Ctx{
				scene          = scene,
				bvh            = bvh,
				cfg            = cfg,
				comp_idx       = c_idx,
				flags          = comp.flags,
				rw             = rw,
				jobs           = jobs[:],
				region_samples = region_samples,
				start          = 0,
				end            = len(jobs),
			}
			run_slice(&wctx)
		} else {
			ctxs := make([]Worker_Ctx, n_threads)
			workers := make([]^thread.Thread, n_threads)
			defer delete(ctxs)
			defer delete(workers)

			chunk := (len(jobs) + n_threads - 1) / n_threads
			spawned := 0
			for ti_w in 0 ..< n_threads {
				s := ti_w * chunk
				if s >= len(jobs) do break
				e := min(len(jobs), s + chunk)
				ctxs[ti_w] = Worker_Ctx{
					scene          = scene,
					bvh            = bvh,
					cfg            = cfg,
					comp_idx       = c_idx,
					flags          = comp.flags,
					rw             = rw,
					jobs           = jobs[:],
					region_samples = region_samples,
					start          = s,
					end            = e,
				}
				workers[ti_w] = thread.create_and_start_with_poly_data(&ctxs[ti_w], run_slice)
				spawned += 1
			}
			for ti_w in 0 ..< spawned {
				thread.destroy(workers[ti_w])
			}
		}

		dilate_region(region_samples, region_valid, rw, rh, cfg.gutter_dilation)

		// Per-component normalisation scales (observed in docs/spec/04-job-output.md §4.1)
		scales := compute_component_scales(region_samples, region_valid)
		append(&out.components, Component_Scale_Record{
			component_name = comp.name,
			region         = r,
			scales         = scales,
		})

		for py in 0 ..< rh {
			ay := r.y0 + py
			if ay < 0 || ay >= out.height do continue
			for px in 0 ..< rw {
				ax := r.x0 + px
				if ax < 0 || ax >= out.width do continue
				lidx := py * rw + px
				if !region_valid[lidx] do continue
				aidx := ay * out.width + ax
				c := rnm_coeffs(region_samples[lidx])
				for k in 0 ..< 4 {
					out.linear[k][aidx] = c[k]
					out.pixels[k][aidx] = quantize_coeff(c[k], scales[k])
				}
				out.valid[aidx] = true
			}
		}
	}

	return outputs
}

// Per-vertex RNM lightmap output for a single vertex-lit component.
Vertex_Bake_Output :: struct {
	component_name: string,
	samples:        []RNM_Sample,
	scales:         [4]Vec3,
}

vertex_bake_output_destroy :: proc(v: ^Vertex_Bake_Output) {
	delete(v.samples)
}

// Bakes per-vertex RNM lightmaps for all components with `bake_vertex == true`.
bake_vertices :: proc(scene: ^Scene, bvh: ^BVH, cfg: ^Bake_Config) -> [dynamic]Vertex_Bake_Output {
	results: [dynamic]Vertex_Bake_Output

	for &comp, c_idx in scene.components {
		if !comp.bake_vertex do continue
		samples := make([]RNM_Sample, len(comp.vertices))
		for v, vi in comp.vertices {
			nrm := linalg.normalize0(v.normal)
			tan := v.tangent
			bit := v.bitangent
			if linalg.length2(tan) < 1e-6 || linalg.length2(bit) < 1e-6 {
				tan, bit = orthonormal_basis(nrm)
			}
			v_seed := cfg.seed ~ (u64(c_idx + 1) * 0x517C_C1B7) ~ (u64(vi + 1) * 0x94D0_49BB)
			rng := rng_seed(v_seed)
			samples[vi] = bake_point_rnm(scene, bvh, v.position, tan, bit, nrm, c_idx, comp.flags, cfg, &rng)
		}
		scales := compute_component_scales(samples, nil)
		append(&results, Vertex_Bake_Output{
			component_name = comp.name,
			samples        = samples,
			scales         = scales,
		})
	}

	return results
}
