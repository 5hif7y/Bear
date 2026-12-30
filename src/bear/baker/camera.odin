// Software pinhole camera preview renderer for Beast `config-render.xml` jobs.
package baker

import "core:math"
import "core:math/linalg"

Camera_Desc :: struct {
	position:  Vec3,
	target:    Vec3,
	up:        Vec3,
	fov_y_deg: f32,
	width:     int,
	height:    int,
}

// Auto-frames a camera looking at the centre of the scene bounding box.
auto_frame_camera :: proc(scene: ^Scene, width, height: int) -> Camera_Desc {
	bmin := Vec3{math.INF_F32, math.INF_F32, math.INF_F32}
	bmax := Vec3{-math.INF_F32, -math.INF_F32, -math.INF_F32}
	has_v := false
	for comp in scene.components {
		for v in comp.vertices {
			bmin.x = min(bmin.x, v.position.x)
			bmin.y = min(bmin.y, v.position.y)
			bmin.z = min(bmin.z, v.position.z)
			bmax.x = max(bmax.x, v.position.x)
			bmax.y = max(bmax.y, v.position.y)
			bmax.z = max(bmax.z, v.position.z)
			has_v = true
		}
	}
	if !has_v {
		return Camera_Desc{
			position  = {0, -4, 2},
			target    = {0, 0, 0},
			up        = {0, 0, 1},
			fov_y_deg = 60.0,
			width     = width,
			height    = height,
		}
	}
	center := (bmin + bmax) * 0.5
	ext := bmax - bmin
	radius := max(linalg.length(ext) * 0.5, 1.0)
	return Camera_Desc{
		position  = center + Vec3{radius * 1.4, -radius * 1.8, radius * 1.1},
		target    = center,
		up        = {0, 0, 1},
		fov_y_deg = 60.0,
		width     = width,
		height    = height,
	}
}

// Renders a camera preview image into an sRGB RGB8 buffer (row-major top-down).
render_camera_preview :: proc(
	scene: ^Scene,
	bvh: ^BVH,
	cam: Camera_Desc,
	cfg: ^Bake_Config,
) -> [][3]u8 {
	w := max(cam.width, 1)
	h := max(cam.height, 1)
	pixels := make([][3]u8, w * h)

	fwd := linalg.normalize0(cam.target - cam.position)
	if linalg.length2(fwd) < 1e-6 do fwd = {0, 1, 0}
	up_hint := cam.up if linalg.length2(cam.up) > 1e-6 else Vec3{0, 0, 1}
	right := linalg.normalize0(linalg.cross(fwd, up_hint))
	if linalg.length2(right) < 1e-6 {
		right, _ = orthonormal_basis(fwd)
	}
	up := linalg.cross(right, fwd)

	fov := cam.fov_y_deg if cam.fov_y_deg > 1.0 && cam.fov_y_deg < 179.0 else 60.0
	half_h := math.tan(fov * (math.PI / 360.0))
	half_w := half_h * (f32(w) / f32(h))

	preview_cfg := cfg^
	if preview_cfg.gi_samples > 16 do preview_cfg.gi_samples = 16
	if preview_cfg.shadow_samples > 2 do preview_cfg.shadow_samples = 2

	for y in 0 ..< h {
		ndc_y := 1.0 - 2.0 * ((f32(y) + 0.5) / f32(h))
		for x in 0 ..< w {
			ndc_x := 2.0 * ((f32(x) + 0.5) / f32(w)) - 1.0
			dir := linalg.normalize0(fwd + right * (ndc_x * half_w) + up * (ndc_y * half_h))
			ray := make_ray(cam.position, dir)

			hit, ok := bvh_intersect_closest(bvh, ray, preview_cfg.ray_bias, math.INF_F32, .GI_Bounce, -1)
			col: Vec3
			if !ok {
				col = eval_environment(scene.environment, dir)
			} else {
				mat := default_material("fallback", {0.5, 0.5, 0.5})
				if hit.material_idx >= 0 && hit.material_idx < len(scene.materials) {
					mat = scene.materials[hit.material_idx]
				}
				n := hit.normal
				if linalg.dot(n, dir) > 0.0 do n = -n
				t_vec, b_vec := orthonormal_basis(n)

				seed := preview_cfg.seed ~ (u64(y) * 0x9E37_79B9 + u64(x) * 0xBF58_476D + 1)
				rng := rng_seed(seed)
				flags := scene.components[hit.component_idx].flags if hit.component_idx >= 0 && hit.component_idx < len(scene.components) else Render_Flags{}
				rnm := bake_point_rnm(scene, bvh, hit.position, t_vec, b_vec, n, hit.component_idx, flags, &preview_cfg, &rng)

				diff := sample_texture_bilinear(mat.diffuse_map, hit.tex_uv) if len(mat.diffuse_map.pixels) > 0 else mat.diffuse
				emis := sample_texture_bilinear(mat.emissive_map, hit.tex_uv) if len(mat.emissive_map.pixels) > 0 else mat.emissive
				col = diff * rnm.simple + emis
			}
			// Simple Reinhard tone mapping for HDR preview
			mapped := Vec3{
				col.x / (1.0 + col.x),
				col.y / (1.0 + col.y),
				col.z / (1.0 + col.z),
			}
			pixels[y * w + x] = linear_to_srgb_u8(mapped)
		}
	}
	return pixels
}
