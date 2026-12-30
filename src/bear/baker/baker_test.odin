package baker

import "core:math"
import "core:math/linalg"
import "core:testing"

@(test)
test_rnm_basis_properties :: proc(t: ^testing.T) {
	n := Vec3{0, 0, 1}
	for i in 0 ..< 3 {
		len_i := linalg.length(RNM_BASIS[i])
		testing.expectf(t, abs(len_i - 1.0) < 1e-5, "basis %d length = %f, expected 1", i, len_i)

		ndot := linalg.dot(RNM_BASIS[i], n)
		testing.expectf(t, abs(ndot - INV_SQRT_3) < 1e-5, "dot(b%d, N) = %f, expected 1/sqrt(3)", i, ndot)

		for j in i + 1 ..< 3 {
			d := linalg.dot(RNM_BASIS[i], RNM_BASIS[j])
			testing.expectf(t, abs(d) < 1e-5, "dot(b%d, b%d) = %f, expected 0", i, j, d)
		}
	}
}

@(test)
test_rnm_simple_and_quantize_roundtrip :: proc(t: ^testing.T) {
	s: RNM_Sample
	rnm_accumulate(&s, {0.2, 0.4, math.sqrt(f32(1.0 - 0.04 - 0.16))}, {2.5, 1.2, 0.6})
	rnm_accumulate(&s, {-0.5, -0.2, math.sqrt(f32(1.0 - 0.25 - 0.04))}, {0.4, 0.9, 1.8})
	rnm_finalize(&s, 1.0)

	expected_simple := (s.dir[0] + s.dir[1] + s.dir[2]) * INV_SQRT_3
	diff := linalg.length(s.simple - expected_simple)
	testing.expectf(t, diff < 1e-6, "simple mismatch: diff=%f", diff)

	// Verify ratio (L0 + L1 + L2) / simple == sqrt(3)
	sum_x := s.dir[0].x + s.dir[1].x + s.dir[2].x
	ratio := sum_x / s.simple.x
	testing.expectf(t, abs(ratio - SQRT_3) < 1e-4, "ratio = %f, expected sqrt(3)", ratio)

	// Quantisation + decode roundtrip within 8-bit sRGB error
	samples := []RNM_Sample{s}
	scales := compute_component_scales(samples, nil)
	c := rnm_coeffs(s)
	for k in 0 ..< 4 {
		q := quantize_coeff(c[k], scales[k])
		dec := decode_coeff(q, scales[k])
		err := linalg.length(dec - c[k])
		testing.expectf(t, err < 0.05, "coeff %d roundtrip err=%f", k, err)
	}
}

@(test)
test_bvh_matches_bruteforce :: proc(t: ^testing.T) {
	scene := make_cornell_box_scene(16)
	defer destroy_cornell_box_scene(&scene)

	bvh := bvh_build(&scene)
	defer bvh_destroy(&bvh)

	rng := rng_seed(0x1234_5678)
	for i in 0 ..< 128 {
		origin := Vec3{
			rng_f32(&rng) * 1.6 - 0.8,
			rng_f32(&rng) * 1.6 - 0.8,
			rng_f32(&rng) * 1.6 + 0.2,
		}
		dir := linalg.normalize0(Vec3{
			rng_f32(&rng) * 2.0 - 1.0,
			rng_f32(&rng) * 2.0 - 1.0,
			rng_f32(&rng) * 2.0 - 1.0,
		})
		ray := make_ray(origin, dir)

		bvh_hit, bvh_ok := bvh_intersect_closest(&bvh, ray, 1e-3, math.INF_F32, .GI_Bounce)

		bf_t := math.INF_F32
		bf_ok := false
		for &tri in bvh.tris {
			ok, ht, _, _, _ := intersect_triangle(ray, &tri, 1e-3, bf_t)
			if ok {
				bf_t = ht
				bf_ok = true
			}
		}

		testing.expectf(t, bvh_ok == bf_ok, "ray %d: bvh_ok=%v bf_ok=%v", i, bvh_ok, bf_ok)
		if bvh_ok && bf_ok {
			testing.expectf(t, abs(bvh_hit.t - bf_t) < 1e-4, "ray %d: bvh_t=%f bf_t=%f", i, bvh_hit.t, bf_t)
		}
	}
}

@(test)
test_cornell_box_bake_direct_shadow_and_gi :: proc(t: ^testing.T) {
	tile :: 24
	scene := make_cornell_box_scene(tile)
	defer destroy_cornell_box_scene(&scene)

	bvh := bvh_build(&scene)
	defer bvh_destroy(&bvh)

	cfg := default_bake_config()
	cfg.gi_samples = 48
	cfg.max_bounces = 2
	cfg.shadow_samples = 4

	atlases := bake_atlases(&scene, &bvh, &cfg)
	defer {
		for &a in atlases do atlas_output_destroy(&a)
		delete(atlases)
	}

	testing.expect_value(t, len(atlases), 1)
	a := &atlases[0]
	testing.expect_value(t, len(a.components), 6)

	// 1. Verify observed simple = (L0 + L1 + L2) / sqrt(3) on all valid texels
	valid_count := 0
	for idx in 0 ..< a.width * a.height {
		if !a.valid[idx] do continue
		valid_count += 1
		expected := (a.linear[0][idx] + a.linear[1][idx] + a.linear[2][idx]) * INV_SQRT_3
		diff := linalg.length(a.linear[3][idx] - expected)
		testing.expectf(t, diff < 1e-4, "texel %d simple mismatch: %f", idx, diff)
	}
	testing.expect(t, valid_count > tile * tile * 4, "expected most atlas texels to be valid")

	// 2. Shadow test on Floor (region [0..tile, 0..tile]):
	// Center (x=tile/2, y=tile/2) is under the occluder slab; corner near (3, 3) is lit directly.
	shadow_idx := (tile / 2) * a.width + (tile / 2)
	lit_idx := 3 * a.width + 3
	shadow_lum := a.linear[3][shadow_idx].x + a.linear[3][shadow_idx].y + a.linear[3][shadow_idx].z
	lit_lum := a.linear[3][lit_idx].x + a.linear[3][lit_idx].y + a.linear[3][lit_idx].z
	testing.expectf(
		t,
		lit_lum > shadow_lum * 2.0,
		"expected occluded floor center (%.4f) to be much darker than lit floor (%.4f)",
		shadow_lum,
		lit_lum,
	)

	// 3. Indirect GI colour bleeding on BackWall (region [2*tile..3*tile, 0..tile]):
	// Near LeftRedWall (px = 2*tile + 2) should have R > G; near RightGreenWall (px = 3*tile - 3) should have G > R.
	red_side_sum := Vec3{}
	green_side_sum := Vec3{}
	for py in 4 ..< tile - 4 {
		red_side_sum += a.linear[3][py * a.width + (2 * tile + 2)]
		green_side_sum += a.linear[3][py * a.width + (3 * tile - 3)]
	}
	testing.expectf(
		t,
		red_side_sum.x > red_side_sum.y,
		"expected red colour bleeding near red wall: R=%.4f G=%.4f",
		red_side_sum.x,
		red_side_sum.y,
	)
	testing.expectf(
		t,
		green_side_sum.y > green_side_sum.x,
		"expected green colour bleeding near green wall: R=%.4f G=%.4f",
		green_side_sum.x,
		green_side_sum.y,
	)

	// 4. Per-component scales exist and differ across components
	floor_scale := a.components[0].scales[3].x
	occluder_scale := a.components[5].scales[3].x
	testing.expectf(
		t,
		abs(floor_scale - occluder_scale) > 1e-3,
		"expected distinct per-component scales (floor=%.4f, occluder=%.4f)",
		floor_scale,
		occluder_scale,
	)
}

@(test)
test_vertex_bake :: proc(t: ^testing.T) {
	scene := make_cornell_box_scene(8)
	defer destroy_cornell_box_scene(&scene)

	scene.components[0].bake_vertex = true
	bvh := bvh_build(&scene)
	defer bvh_destroy(&bvh)

	cfg := default_bake_config()
	cfg.gi_samples = 16
	cfg.max_bounces = 1

	vouts := bake_vertices(&scene, &bvh, &cfg)
	defer {
		for &vo in vouts do vertex_bake_output_destroy(&vo)
		delete(vouts)
	}

	testing.expect_value(t, len(vouts), 1)
	testing.expect_value(t, len(vouts[0].samples), 4)
	for s, i in vouts[0].samples {
		expected := (s.dir[0] + s.dir[1] + s.dir[2]) * INV_SQRT_3
		testing.expectf(t, linalg.length(s.simple - expected) < 1e-5, "vertex %d simple mismatch", i)
		testing.expectf(t, s.simple.x > 0.0, "vertex %d expected non-zero lighting", i)
	}
}

@(test)
test_shadow_map_texture_and_vertices :: proc(t: ^testing.T) {
	scene := make_cornell_box_scene(16)
	defer destroy_cornell_box_scene(&scene)

	bvh := bvh_build(&scene)
	defer bvh_destroy(&bvh)

	cfg := default_bake_config()
	cfg.shadow_samples = 4

	sm := bake_shadow_map_texture(&scene, &bvh, 0, 0, 32, 32, "Floor_Light0", &cfg)
	defer shadow_map_output_destroy(&sm)

	// Center of floor is occluded by OccluderTop; corner is directly visible to the point light.
	center_vis := sm.values[16 * 32 + 16]
	corner_vis := sm.values[4 * 32 + 4]
	testing.expectf(t, center_vis < 0.1, "expected floor center occluded, got %f", center_vis)
	testing.expectf(t, corner_vis > 0.9, "expected floor corner lit, got %f", corner_vis)

	v_vis := bake_shadow_map_vertices(&scene, &bvh, 0, 0, &cfg)
	defer delete(v_vis)
	testing.expect_value(t, len(v_vis), 4)
	for val, i in v_vis {
		testing.expectf(t, val > 0.9, "floor corner vertex %d expected lit, got %f", i, val)
	}
}

@(test)
test_sh3_uniform_sky_and_cornell_probe :: proc(t: ^testing.T) {
	// 1. Uniform white sky (L = 1) should reconstruct irradiance ~= 1.0 along any normal
	empty_scene := Scene{
		environment = Environment{
			kind         = .Sky_Light,
			sky_color    = {1, 1, 1},
			lower_color  = {1, 1, 1},
			gi_intensity = 1.0,
		},
	}
	empty_bvh := bvh_build(&empty_scene)
	defer bvh_destroy(&empty_bvh)

	cfg := default_bake_config()
	cfg.gi_samples = 256
	cfg.max_bounces = 1
	rng := rng_seed(0xCAFE_BABE)

	sh := bake_probe_sh3(&empty_scene, &empty_bvh, {0, 0, 0}, &cfg, &rng)
	irr_up := sh3_eval_irradiance(sh, {0, 0, 1})
	irr_side := sh3_eval_irradiance(sh, {1, 0, 0})
	testing.expectf(t, abs(irr_up.x - 1.0) < 0.15, "uniform sky SH up irradiance = %f, expected ~1.0", irr_up.x)
	testing.expectf(t, abs(irr_side.x - 1.0) < 0.15, "uniform sky SH side irradiance = %f, expected ~1.0", irr_side.x)

	// 2. Probe inside Cornell box near left red wall should see redder irradiance looking toward -X
	scene := make_cornell_box_scene(8)
	defer destroy_cornell_box_scene(&scene)
	bvh := bvh_build(&scene)
	defer bvh_destroy(&bvh)

	cfg.gi_samples = 128
	cfg.max_bounces = 2
	probes := bake_probe_grid(&scene, &bvh, {{0.0, 0.0, 1.0}}, &cfg)
	defer delete(probes)
	testing.expect_value(t, len(probes), 1)
	up_col := sh3_eval_irradiance(probes[0], {0, 0, 1})
	testing.expectf(t, up_col.x > 0.1, "expected lit probe looking up toward ceiling light, got %v", up_col)
}

@(test)
test_multithreaded_matches_singlethreaded :: proc(t: ^testing.T) {
	scene := make_cornell_box_scene(16)
	defer destroy_cornell_box_scene(&scene)

	bvh := bvh_build(&scene)
	defer bvh_destroy(&bvh)

	cfg1 := default_bake_config()
	cfg1.gi_samples = 16
	cfg1.max_bounces = 2
	cfg1.threads = 1

	cfg4 := cfg1
	cfg4.threads = 4

	a1 := bake_atlases(&scene, &bvh, &cfg1)
	defer {
		for &a in a1 do atlas_output_destroy(&a)
		delete(a1)
	}
	a4 := bake_atlases(&scene, &bvh, &cfg4)
	defer {
		for &a in a4 do atlas_output_destroy(&a)
		delete(a4)
	}

	testing.expect_value(t, len(a1), len(a4))
	for k in 0 ..< 4 {
		for idx in 0 ..< a1[0].width * a1[0].height {
			testing.expect_value(t, a1[0].pixels[k][idx], a4[0].pixels[k][idx])
		}
	}
}

@(test)
test_backend_interface_dispatch :: proc(t: ^testing.T) {
	scene := make_cornell_box_scene(8)
	defer destroy_cornell_box_scene(&scene)

	backend := create_cpu_backend()
	defer backend_destroy(&backend)

	testing.expect_value(t, backend_kind(backend), .CPU)
	testing.expect_value(t, backend_name(backend), "CPU-SAH-PathTracer")

	cfg := default_bake_config()
	cfg.gi_samples = 8
	cfg.max_bounces = 1
	atlases := backend_bake_atlases(backend, &scene, &cfg)
	defer {
		for &a in atlases do atlas_output_destroy(&a)
		delete(atlases)
	}
	testing.expect_value(t, len(atlases), 1)
}

@(test)
test_dxt1_block_roundtrip :: proc(t: ^testing.T) {
	// Smooth warm gradient typical of an RNM lightmap chart
	block: [16][3]u8
	for i in 0 ..< 16 {
		v := u8(40 + i * 12)
		block[i] = {v, u8(min(255, int(v) - 10)), u8(max(0, int(v) - 30))}
	}
	enc := encode_dxt1_block(block)
	dec := decode_dxt1_block(enc)

	max_err := 0
	sum_err := 0
	for i in 0 ..< 16 {
		dr := abs(int(block[i].x) - int(dec[i].x))
		dg := abs(int(block[i].y) - int(dec[i].y))
		db := abs(int(block[i].z) - int(dec[i].z))
		max_err = max(max_err, max(dr, max(dg, db)))
		sum_err += dr + dg + db
	}
	// A 180-unit ramp quantised to 4 DXT1 levels has a theoretical midpoint error of ~30.
	testing.expectf(t, max_err <= 32, "DXT1 gradient max channel error too large: %d", max_err)
	testing.expectf(t, sum_err / 48 <= 16, "DXT1 gradient avg channel error too large: %d", sum_err / 48)
}

@(test)
test_bvh_subdivides_nested_room_scene :: proc(t: ^testing.T) {
	// Outer enclosing room + 200 small interior triangles must subdivide cleanly
	// without stalling on a giant leaf node.
	verts: [dynamic]Vertex
	indices: [dynamic]u32
	defer delete(verts)
	defer delete(indices)

	// Large outer quad
	append(&verts,
		Vertex{position = {-500, -500, 0}, normal = {0, 0, 1}},
		Vertex{position = { 500, -500, 0}, normal = {0, 0, 1}},
		Vertex{position = { 500,  500, 0}, normal = {0, 0, 1}},
		Vertex{position = {-500,  500, 0}, normal = {0, 0, 1}},
	)
	append(&indices, 0, 1, 2, 0, 2, 3)

	// 200 small interior triangles scattered inside [-100, 100]
	for i in 0 ..< 200 {
		fx := f32((i % 20) * 10 - 100)
		fy := f32((i / 20) * 20 - 100)
		base := u32(len(verts))
		append(&verts,
			Vertex{position = {fx, fy, 10}, normal = {0, 0, 1}},
			Vertex{position = {fx + 4, fy, 10}, normal = {0, 0, 1}},
			Vertex{position = {fx, fy + 4, 10}, normal = {0, 0, 1}},
		)
		append(&indices, base, base + 1, base + 2)
	}

	comps := [1]Mesh_Component{{name = "room", vertices = verts[:], indices = indices[:]}}
	scene := Scene{components = comps[:]}
	bvh := bvh_build(&scene)
	defer bvh_destroy(&bvh)

	max_leaf := u32(0)
	for node in bvh.nodes {
		if node.tri_count > max_leaf do max_leaf = node.tri_count
	}
	testing.expectf(t, len(bvh.nodes) > 20, "expected subdivided BVH, got %d nodes", len(bvh.nodes))
	testing.expectf(t, max_leaf <= 16, "BVH stalled with giant leaf of %d tris", max_leaf)
}

@(test)
test_area_light_near_field_bounded :: proc(t: ^testing.T) {
	// An area light very close to a surface must remain bounded (no 1/d^2 firefly)
	lights := [1]Light{{
		guid           = "area",
		kind           = .Area,
		position       = {0, 0, 0.5},
		direction      = {0, 0, -1},
		area_u         = {1, 0, 0},
		area_v         = {0, 1, 0},
		color          = {1, 1, 1},
		intensity      = 2.0,
		shadow_samples = 16,
	}}
	scene := Scene{lights = lights[:]}
	bvh := bvh_build(&scene)
	defer bvh_destroy(&bvh)

	cfg := default_bake_config()
	cfg.enable_gi = false
	rng := rng_seed(42)
	s := bake_point_rnm(&scene, &bvh, {0, 0, 0}, {1, 0, 0}, {0, 1, 0}, {0, 0, 1}, -1, {}, &cfg, &rng)
	flat := (s.dir[0].x + s.dir[1].x + s.dir[2].x) / 3.0
	testing.expectf(t, flat > 0.1 && flat < 10.0, "near-field area light out of physical bounds: %f", flat)
}

@(test)
test_normal_map_perturbs_lighting :: proc(t: ^testing.T) {
	// Tilted tangent-space normal map (+X tilted normal = (0.85, 0.5, 0.85)) vs flat (0.5, 0.5, 1.0)
	flat_px := [1]Vec3{{0.5, 0.5, 1.0}}
	tilt_px := [1]Vec3{{0.9, 0.5, 0.7}}
	m_flat := default_material("flat", {0.8, 0.8, 0.8})
	m_flat.normal_map = Linear_Texture{width = 1, height = 1, pixels = flat_px[:]}
	m_tilt := default_material("tilt", {0.8, 0.8, 0.8})
	m_tilt.normal_map = Linear_Texture{width = 1, height = 1, pixels = tilt_px[:]}

	nf, _, _ := apply_normal_map({0, 0, 1}, {1, 0, 0}, {0, 1, 0}, {0.5, 0.5}, &m_flat)
	nt, _, _ := apply_normal_map({0, 0, 1}, {1, 0, 0}, {0, 1, 0}, {0.5, 0.5}, &m_tilt)
	testing.expectf(t, abs(nf.x) < 1e-4 && nf.z > 0.99, "flat normal map should stay +Z, got %v", nf)
	testing.expectf(t, nt.x > 0.5 && nt.z > 0.2, "tilted normal map should lean toward +X, got %v", nt)
}

@(test)
test_ambient_occlusion_darkens_occluded_surface :: proc(t: ^testing.T) {
	// Occluding ceiling directly above origin should sharply reduce AO visibility
	verts := [4]Vertex{
		{position = {-5, -5, 0.5}, normal = {0, 0, -1}},
		{position = { 5, -5, 0.5}, normal = {0, 0, -1}},
		{position = { 5,  5, 0.5}, normal = {0, 0, -1}},
		{position = {-5,  5, 0.5}, normal = {0, 0, -1}},
	}
	indices := [6]u32{0, 1, 2, 0, 2, 3}
	mats := [1]Material{default_material("wall", {0.5, 0.5, 0.5})}
	comps := [1]Mesh_Component{{name = "ceiling", vertices = verts[:], indices = indices[:], material_index = 0}}
	scene := Scene{materials = mats[:], components = comps[:]}
	bvh := bvh_build(&scene)
	defer bvh_destroy(&bvh)

	cfg := default_bake_config()
	cfg.ao_enabled = true
	cfg.ao_samples = 64
	cfg.ao_distance = 2.0
	rng := rng_seed(99)
	ao_occluded := eval_ambient_occlusion(&bvh, {0, 0, 0}, {1, 0, 0}, {0, 1, 0}, {0, 0, 1}, -1, &cfg, &rng)
	ao_open := eval_ambient_occlusion(&bvh, {0, 0, 2.0}, {1, 0, 0}, {0, 1, 0}, {0, 0, 1}, -1, &cfg, &rng)
	testing.expectf(t, ao_occluded < 0.2, "expected heavily occluded AO < 0.2, got %f", ao_occluded)
	testing.expectf(t, ao_open > 0.99, "expected unoccluded AO ~ 1.0, got %f", ao_open)
}

@(test)
test_surface_transfer_projects_high_poly_normal :: proc(t: ^testing.T) {
	// High-poly source quad slightly above Z=0 with a tilted normal
	src_n := Vec3{0.6, 0.0, 0.8}
	src_verts := [4]Vertex{
		{position = {-2, -2, 0.25}, normal = src_n},
		{position = { 2, -2, 0.25}, normal = src_n},
		{position = { 2,  2, 0.25}, normal = src_n},
		{position = {-2,  2, 0.25}, normal = src_n},
	}
	src_idx := [6]u32{0, 1, 2, 0, 2, 3}
	mats := [1]Material{default_material("m", {0.7, 0.7, 0.7})}
	comps := [1]Mesh_Component{{name = "HighPoly", vertices = src_verts[:], indices = src_idx[:], material_index = 0}}
	scene := Scene{materials = mats[:], components = comps[:]}
	bvh := bvh_build(&scene)
	defer bvh_destroy(&bvh)

	tp, tn, ok := project_surface_transfer(&bvh, {0, 0, 0}, {0, 0, 1}, 0, 1.0, 1e-3)
	testing.expect(t, ok, "surface transfer projection should hit high-poly source")
	testing.expectf(t, abs(tp.z - 0.25) < 1e-3, "projected Z should be 0.25, got %f", tp.z)
	testing.expectf(t, abs(tn.x - 0.6) < 1e-3 && abs(tn.z - 0.8) < 1e-3, "projected normal should match source, got %v", tn)
}
