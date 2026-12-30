// Spherical Harmonics (SH) probe grid baking for Bear (2-band / 4-coeff and 3-band / 9-coeff RGB).
// Specification reference: docs/spec/04-job-output.md §4.4 and 06-open-questions.md #7.
package baker

import "core:math"
import "core:math/linalg"

// 3-band (order 2, 9 coefficients) RGB spherical harmonics vector (matches UE3 FSHVectorRGB layout).
SH3_RGB :: struct {
	c: [9]Vec3,
}

// Evaluates the 9 real SH basis functions Y_l^m(dir) for unit vector `dir`.
sh3_eval_basis :: proc(dir: Vec3) -> [9]f32 {
	x := dir.x
	y := dir.y
	z := dir.z

	// Band 0 (l = 0)
	Y00  :: f32(0.28209479177387814) // 1 / (2 * sqrt(pi))
	// Band 1 (l = 1)
	Y1   :: f32(0.48860251190291992) // sqrt(3 / (4 * pi))
	// Band 2 (l = 2)
	Y2_2 :: f32(1.0925484305920792)  // 0.5 * sqrt(15 / pi)
	Y2_0 :: f32(0.31539156525252005) // 0.25 * sqrt(5 / pi)
	Y2_p :: f32(0.5462742152960396)  // 0.25 * sqrt(15 / pi)

	return {
		Y00,
		Y1 * y,
		Y1 * z,
		Y1 * x,
		Y2_2 * x * y,
		Y2_2 * y * z,
		Y2_0 * (3.0 * z * z - 1.0),
		Y2_2 * x * z,
		Y2_p * (x * x - y * y),
	}
}

// Projects incoming radiance `L` from unit direction `dir` with solid-angle weight `weight` into `sh`.
sh3_add :: proc(sh: ^SH3_RGB, dir: Vec3, L: Vec3, weight: f32) {
	basis := sh3_eval_basis(dir)
	for i in 0 ..< 9 {
		sh.c[i] += L * (basis[i] * weight)
	}
}

// Evaluates diffuse irradiance (E / pi) along unit `normal` from a 3-band SH radiance vector
// using Ramamoorthi-Hanrahan cosine convolution weights (A0 = 1, A1 = 2/3, A2 = 1/4 after / pi).
sh3_eval_irradiance :: proc(sh: SH3_RGB, normal: Vec3) -> Vec3 {
	b := sh3_eval_basis(linalg.normalize0(normal))
	A0 :: f32(1.0)
	A1 :: f32(2.0 / 3.0)
	A2 :: f32(0.25)

	res := sh.c[0] * (b[0] * A0)
	res += sh.c[1] * (b[1] * A1)
	res += sh.c[2] * (b[2] * A1)
	res += sh.c[3] * (b[3] * A1)
	res += sh.c[4] * (b[4] * A2)
	res += sh.c[5] * (b[5] * A2)
	res += sh.c[6] * (b[6] * A2)
	res += sh.c[7] * (b[7] * A2)
	res += sh.c[8] * (b[8] * A2)
	return {max(0.0, res.x), max(0.0, res.y), max(0.0, res.z)}
}

// Uniform sample on the full unit sphere S^2, pdf = 1 / (4 * pi).
sample_sphere_uniform :: proc(u1, u2: f32) -> Vec3 {
	z := 1.0 - 2.0 * u1
	r := math.sqrt(max(0.0, 1.0 - z * z))
	phi := 2.0 * math.PI * u2
	return {r * math.cos(phi), r * math.sin(phi), z}
}

// Evaluates full-sphere SH radiance (direct lights + indirect GI/environment) at a 3D probe position.
bake_probe_sh3 :: proc(
	scene: ^Scene,
	bvh: ^BVH,
	pos: Vec3,
	cfg: ^Bake_Config,
	rng: ^RNG,
) -> SH3_RGB {
	sh: SH3_RGB

	// 1. Direct point/spot/directional/area lights projected as delta/directional contributions
	for &light in scene.lights {
		scale := light.direct_scale if light.direct_scale > 0.0 else 1.0
		base_col := light.color * light.intensity * scale
		if base_col.x <= 0 && base_col.y <= 0 && base_col.z <= 0 do continue

		wi: Vec3
		max_t: f32
		radiance := base_col

		switch light.kind {
		case .Point:
			delta := light.position - pos
			dist := linalg.length(delta)
			if dist < 1e-5 do continue
			wi = delta / dist
			max_t = dist - cfg.ray_bias
			radiance *= light_attenuation(&light, dist)

		case .Spot:
			delta := light.position - pos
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
			delta := light.position - pos
			dist := linalg.length(delta)
			if dist < 1e-5 do continue
			wi = delta / dist
			max_t = dist - cfg.ray_bias
			cos_l := linalg.dot(linalg.normalize0(light.direction), -wi)
			if cos_l <= 0.0 do continue
			area := 4.0 * linalg.length(linalg.cross(light.area_u, light.area_v))
			radiance *= (cos_l * area) / max(dist * dist, 1e-4)
		}

		if max_t > cfg.ray_bias {
			sray := make_ray(pos, wi)
			if bvh_intersect_any(bvh, sray, cfg.ray_bias, max_t, .Shadow) {
				continue
			}
		}

		sh3_add(&sh, wi, radiance, 1.0)
	}

	// 2. Indirect GI / environment over the full sphere S^2 using stratified Fibonacci sphere
	//    (dramatically lower variance than pure random sampling on spherical harmonics).
	n_samples := max(16, cfg.gi_samples)
	if cfg.enable_gi && cfg.max_bounces > 0 {
		weight := (4.0 * math.PI) / f32(n_samples)
		GOLDEN_ANGLE :: f32(2.39996322972865332) // pi * (3 - sqrt(5))
		rot := rng_f32(rng) * 2.0 * math.PI
		for s in 0 ..< n_samples {
			u := (f32(s) + rng_f32(rng)) / f32(n_samples)
			z := 1.0 - 2.0 * u
			r := math.sqrt(max(0.0, 1.0 - z * z))
			phi := f32(s) * GOLDEN_ANGLE + rot
			dir := Vec3{r * math.cos(phi), r * math.sin(phi), z}
			ray := make_ray(pos, dir)
			L := trace_indirect_from_point(scene, bvh, ray, cfg, rng)
			sh3_add(&sh, dir, L, weight)
		}
	}

	return sh
}

// Public wrapper around indirect radiance tracing from an arbitrary probe position.
trace_indirect_from_point :: proc(
	scene: ^Scene,
	bvh: ^BVH,
	initial_ray: Ray,
	cfg: ^Bake_Config,
	rng: ^RNG,
) -> Vec3 {
	ray := initial_ray
	throughput := Vec3{1, 1, 1}
	radiance := Vec3{0, 0, 0}
	ignore_comp := -1

	for bounce in 0 ..< cfg.max_bounces {
		hit, ok := bvh_intersect_closest(bvh, ray, cfg.ray_bias, math.INF_F32, .GI_Bounce, ignore_comp)
		if !ok {
			radiance += throughput * eval_environment(scene.environment, ray.dir)
			break
		}

		ignore_comp = hit.component_idx
		mat := default_material("fallback", {0.5, 0.5, 0.5})
		if hit.material_idx >= 0 && hit.material_idx < len(scene.materials) {
			mat = scene.materials[hit.material_idx]
		}
		radiance += throughput * mat.emissive * mat.emissive_gi_scale

		n := hit.normal
		if linalg.dot(n, ray.dir) > 0.0 do n = -n

		albedo := mat.diffuse * mat.diffuse_gi_boost
		// Evaluate direct lights at hit point
		direct := eval_direct_point_lambert(scene, bvh, hit.position, n, hit.component_idx, cfg, rng)
		radiance += throughput * albedo * direct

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

@(private = "file")
eval_direct_point_lambert :: proc(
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
			radiance *= (cos_l * area) / max(dist * dist, 1e-4)
		}

		ndotl := linalg.dot(wi, n_vec)
		if ndotl <= 0.0 do continue
		if max_t > cfg.ray_bias {
			sray := make_ray(origin, wi)
			if bvh_intersect_any(bvh, sray, cfg.ray_bias, max_t, .Shadow, comp_idx) do continue
		}
		total += radiance * (ndotl / math.PI)
	}
	return total
}

// Bakes a batch of 3D probe positions into SH3_RGB coefficients.
bake_probe_grid :: proc(scene: ^Scene, bvh: ^BVH, positions: []Vec3, cfg: ^Bake_Config) -> []SH3_RGB {
	out := make([]SH3_RGB, len(positions))
	for pos, i in positions {
		rng := rng_seed(cfg.seed ~ (u64(i + 1) * 0xBF58_476D_1CE4_E5B9))
		out[i] = bake_probe_sh3(scene, bvh, pos, cfg, &rng)
	}
	return out
}
