// Bounding Volume Hierarchy (BVH) and ray-triangle intersection for Bear's CPU baker.
package baker

import "core:math"
import "core:math/linalg"

AABB :: struct {
	min_p: Vec3,
	max_p: Vec3,
}

aabb_empty :: proc() -> AABB {
	inf := math.INF_F32
	return AABB{min_p = {inf, inf, inf}, max_p = {-inf, -inf, -inf}}
}

aabb_grow_point :: proc(b: ^AABB, p: Vec3) {
	b.min_p.x = min(b.min_p.x, p.x)
	b.min_p.y = min(b.min_p.y, p.y)
	b.min_p.z = min(b.min_p.z, p.z)
	b.max_p.x = max(b.max_p.x, p.x)
	b.max_p.y = max(b.max_p.y, p.y)
	b.max_p.z = max(b.max_p.z, p.z)
}

aabb_grow_box :: proc(b: ^AABB, o: AABB) {
	aabb_grow_point(b, o.min_p)
	aabb_grow_point(b, o.max_p)
}

aabb_surface_area :: proc(b: AABB) -> f32 {
	e := b.max_p - b.min_p
	if e.x < 0 || e.y < 0 || e.z < 0 do return 0
	return 2.0 * (e.x * e.y + e.y * e.z + e.z * e.x)
}

BVH_Tri :: struct {
	p0, p1, p2:     Vec3,
	n0, n1, n2:     Vec3,
	uv0, uv1, uv2:  Vec2,
	centroid:       Vec3,
	bounds:         AABB,
	component_idx:  int,
	material_idx:   int,
	flags:          Render_Flags,
	two_sided:      bool,
}

BVH_Node :: struct {
	bounds:      AABB,
	left_first:  u32, // if tri_count > 0: first index in tri_indices; else: left child index
	tri_count:   u32, // > 0 means leaf
}

BVH :: struct {
	tris:        [dynamic]BVH_Tri,
	tri_indices: [dynamic]u32,
	nodes:       [dynamic]BVH_Node,
}

Ray :: struct {
	origin: Vec3,
	dir:    Vec3,
	inv_d:  Vec3,
}

make_ray :: proc(origin, dir: Vec3) -> Ray {
	d := linalg.normalize0(dir)
	inv := Vec3{
		1.0 / d.x if abs(d.x) > 1e-12 else math.INF_F32,
		1.0 / d.y if abs(d.y) > 1e-12 else math.INF_F32,
		1.0 / d.z if abs(d.z) > 1e-12 else math.INF_F32,
	}
	return Ray{origin = origin, dir = d, inv_d = inv}
}

Hit :: struct {
	t:             f32,
	u, v:          f32,
	position:      Vec3,
	normal:        Vec3,
	geom_normal:   Vec3,
	tex_uv:        Vec2,
	component_idx: int,
	material_idx:  int,
	tri_idx:       u32,
}

Ray_Filter :: enum {
	GI_Bounce,
	Shadow,
}

bvh_destroy :: proc(bvh: ^BVH) {
	delete(bvh.tris)
	delete(bvh.tri_indices)
	delete(bvh.nodes)
}

bvh_build :: proc(scene: ^Scene) -> BVH {
	bvh: BVH
	for comp, c_idx in scene.components {
		two_sided := false
		if comp.material_index >= 0 && comp.material_index < len(scene.materials) {
			two_sided = scene.materials[comp.material_index].two_sided
		}
		if .Disable_Double_Sided in comp.flags {
			two_sided = false
		}
		tri_n := len(comp.indices) / 3
		for i in 0 ..< tri_n {
			v0 := comp.vertices[comp.indices[i * 3 + 0]]
			v1 := comp.vertices[comp.indices[i * 3 + 1]]
			v2 := comp.vertices[comp.indices[i * 3 + 2]]
			box := aabb_empty()
			aabb_grow_point(&box, v0.position)
			aabb_grow_point(&box, v1.position)
			aabb_grow_point(&box, v2.position)
			tri := BVH_Tri{
				p0            = v0.position,
				p1            = v1.position,
				p2            = v2.position,
				n0            = v0.normal,
				n1            = v1.normal,
				n2            = v2.normal,
				uv0           = v0.texture_uv,
				uv1           = v1.texture_uv,
				uv2           = v2.texture_uv,
				centroid      = (v0.position + v1.position + v2.position) * (1.0 / 3.0),
				bounds        = box,
				component_idx = c_idx,
				material_idx  = comp.material_index,
				flags         = comp.flags,
				two_sided     = two_sided,
			}
			idx := u32(len(bvh.tris))
			append(&bvh.tris, tri)
			append(&bvh.tri_indices, idx)
		}
	}

	if len(bvh.tris) == 0 do return bvh

	reserve(&bvh.nodes, len(bvh.tris) * 2)
	root := BVH_Node{
		left_first = 0,
		tri_count  = u32(len(bvh.tris)),
	}
	append(&bvh.nodes, root)
	bvh_update_bounds(&bvh, 0)
	bvh_subdivide(&bvh, 0)
	return bvh
}

@(private = "file")
bvh_update_bounds :: proc(bvh: ^BVH, node_idx: u32) {
	node := &bvh.nodes[node_idx]
	box := aabb_empty()
	first := node.left_first
	for i in 0 ..< node.tri_count {
		tri := &bvh.tris[bvh.tri_indices[first + i]]
		aabb_grow_box(&box, tri.bounds)
	}
	node.bounds = box
}

@(private = "file")
SAH_BINS :: 8

@(private = "file")
bvh_subdivide :: proc(bvh: ^BVH, node_idx: u32) {
	node := bvh.nodes[node_idx]
	if node.tri_count <= 4 do return

	first := node.left_first
	count := node.tri_count

	// Centroid bounds
	c_bounds := aabb_empty()
	for i in 0 ..< count {
		aabb_grow_point(&c_bounds, bvh.tris[bvh.tri_indices[first + i]].centroid)
	}

	parent_cost := f32(count) * aabb_surface_area(node.bounds)
	best_cost := parent_cost if count <= 16 else math.INF_F32
	best_axis := -1
	best_split_pos := f32(0.0)

	for axis in 0 ..< 3 {
		lo := c_bounds.min_p[axis]
		hi := c_bounds.max_p[axis]
		if hi - lo < 1e-6 do continue

		Bin :: struct {
			bounds: AABB,
			count:  u32,
		}
		bins: [SAH_BINS]Bin
		for &bn in bins do bn.bounds = aabb_empty()

		scale := f32(SAH_BINS) / (hi - lo)
		for i in 0 ..< count {
			tri := &bvh.tris[bvh.tri_indices[first + i]]
			bi := clamp(int((tri.centroid[axis] - lo) * scale), 0, SAH_BINS - 1)
			bins[bi].count += 1
			aabb_grow_box(&bins[bi].bounds, tri.bounds)
		}

		left_area: [SAH_BINS - 1]f32
		left_count: [SAH_BINS - 1]u32
		l_box := aabb_empty()
		l_sum := u32(0)
		for i in 0 ..< SAH_BINS - 1 {
			l_sum += bins[i].count
			aabb_grow_box(&l_box, bins[i].bounds)
			left_count[i] = l_sum
			left_area[i] = aabb_surface_area(l_box)
		}

		r_box := aabb_empty()
		r_sum := u32(0)
		for i := SAH_BINS - 2; i >= 0; i -= 1 {
			r_sum += bins[i + 1].count
			aabb_grow_box(&r_box, bins[i + 1].bounds)
			cost := f32(left_count[i]) * left_area[i] + f32(r_sum) * aabb_surface_area(r_box)
			if left_count[i] > 0 && r_sum > 0 && cost < best_cost {
				best_cost = cost
				best_axis = axis
				best_split_pos = lo + (hi - lo) * (f32(i + 1) / f32(SAH_BINS))
			}
		}
	}

	if best_axis < 0 {
		if count <= 8 do return
		// Fallback: midpoint split along longest centroid-bounds axis
		ext := c_bounds.max_p - c_bounds.min_p
		best_axis = 0
		if ext.y > ext.x do best_axis = 1
		if ext.z > ext[best_axis] do best_axis = 2
		if ext[best_axis] < 1e-6 do return
		best_split_pos = 0.5 * (c_bounds.min_p[best_axis] + c_bounds.max_p[best_axis])
	}

	// Partition tri_indices in place
	i := first
	j := first + count - 1
	for i <= j {
		if bvh.tris[bvh.tri_indices[i]].centroid[best_axis] < best_split_pos {
			i += 1
		} else {
			bvh.tri_indices[i], bvh.tri_indices[j] = bvh.tri_indices[j], bvh.tri_indices[i]
			if j == 0 do break
			j -= 1
		}
	}

	left_count := i - first
	if left_count == 0 || left_count == count {
		if count <= 8 do return
		// Guarantee balanced progress when centroids coincide
		left_count = count / 2
		i = first + left_count
	}

	left_idx := u32(len(bvh.nodes))
	right_idx := left_idx + 1
	append(&bvh.nodes, BVH_Node{left_first = first, tri_count = left_count})
	append(&bvh.nodes, BVH_Node{left_first = i, tri_count = count - left_count})

	bvh.nodes[node_idx].left_first = left_idx
	bvh.nodes[node_idx].tri_count = 0

	bvh_update_bounds(bvh, left_idx)
	bvh_update_bounds(bvh, right_idx)
	bvh_subdivide(bvh, left_idx)
	bvh_subdivide(bvh, right_idx)
}

@(private = "file")
intersect_aabb :: proc(ray: Ray, b: AABB, t_min, t_max: f32) -> (hit: bool, t_near: f32) {
	tx1 := (b.min_p.x - ray.origin.x) * ray.inv_d.x
	tx2 := (b.max_p.x - ray.origin.x) * ray.inv_d.x
	tmin := max(t_min, min(tx1, tx2))
	tmax := min(t_max, max(tx1, tx2))

	ty1 := (b.min_p.y - ray.origin.y) * ray.inv_d.y
	ty2 := (b.max_p.y - ray.origin.y) * ray.inv_d.y
	tmin = max(tmin, min(ty1, ty2))
	tmax = min(tmax, max(ty1, ty2))

	tz1 := (b.min_p.z - ray.origin.z) * ray.inv_d.z
	tz2 := (b.max_p.z - ray.origin.z) * ray.inv_d.z
	tmin = max(tmin, min(tz1, tz2))
	tmax = min(tmax, max(tz1, tz2))

	return tmax >= tmin && tmax > 0.0, tmin
}

// Möller-Trumbore ray-triangle intersection.
intersect_triangle :: proc(
	ray: Ray,
	tri: ^BVH_Tri,
	t_min, t_max: f32,
) -> (ok: bool, t, u, v: f32, geom_normal: Vec3) {
	e1 := tri.p1 - tri.p0
	e2 := tri.p2 - tri.p0
	pvec := linalg.cross(ray.dir, e2)
	det := linalg.dot(e1, pvec)

	if abs(det) < 1e-8 do return false, 0, 0, 0, {}
	inv_det := 1.0 / det

	tvec := ray.origin - tri.p0
	u = linalg.dot(tvec, pvec) * inv_det
	if u < 0.0 || u > 1.0 do return false, 0, 0, 0, {}

	qvec := linalg.cross(tvec, e1)
	v = linalg.dot(ray.dir, qvec) * inv_det
	if v < 0.0 || u + v > 1.0 do return false, 0, 0, 0, {}

	t = linalg.dot(e2, qvec) * inv_det
	if t < t_min || t > t_max do return false, 0, 0, 0, {}

	geom_normal = linalg.normalize0(linalg.cross(e1, e2))
	return true, t, u, v, geom_normal
}

@(private = "file")
tri_passes_filter :: proc(tri: ^BVH_Tri, filter: Ray_Filter, ignore_comp: int) -> bool {
	if ignore_comp >= 0 && tri.component_idx == ignore_comp && .Disable_Self_Occlusion in tri.flags {
		return false
	}
	switch filter {
	case .Shadow:
		return !(.Disable_Cast_Shadows in tri.flags)
	case .GI_Bounce:
		return !(.Disable_Cast_GI in tri.flags)
	}
	return true
}

bvh_intersect_closest :: proc(
	bvh: ^BVH,
	ray: Ray,
	t_min, t_max: f32,
	filter: Ray_Filter,
	ignore_comp := -1,
) -> (hit: Hit, ok: bool) {
	if len(bvh.nodes) == 0 do return {}, false

	closest_t := t_max
	stack: [128]u32
	sp := 0
	stack[sp] = 0
	sp += 1

	for sp > 0 {
		sp -= 1
		node := &bvh.nodes[stack[sp]]
		box_hit, _ := intersect_aabb(ray, node.bounds, t_min, closest_t)
		if !box_hit do continue

		if node.tri_count > 0 {
			for i in 0 ..< node.tri_count {
				tri_idx := bvh.tri_indices[node.left_first + i]
				tri := &bvh.tris[tri_idx]
				if !tri_passes_filter(tri, filter, ignore_comp) do continue
				thit, t, u, v, gn := intersect_triangle(ray, tri, t_min, closest_t)
				if thit {
					closest_t = t
					w := 1.0 - u - v
					n := linalg.normalize0(tri.n0 * w + tri.n1 * u + tri.n2 * v)
					if linalg.dot(n, ray.dir) > 0.0 && tri.two_sided {
						n = -n
					}
					hit = Hit{
						t             = t,
						u             = u,
						v             = v,
						position      = ray.origin + ray.dir * t,
						normal        = n,
						geom_normal   = gn,
						tex_uv        = tri.uv0 * w + tri.uv1 * u + tri.uv2 * v,
						component_idx = tri.component_idx,
						material_idx  = tri.material_idx,
						tri_idx       = tri_idx,
					}
					ok = true
				}
			}
		} else {
			left_idx := node.left_first
			right_idx := left_idx + 1
			lh, lt := intersect_aabb(ray, bvh.nodes[left_idx].bounds, t_min, closest_t)
			rh, rt := intersect_aabb(ray, bvh.nodes[right_idx].bounds, t_min, closest_t)
			if lh && rh {
				// Push farther child first so nearer is popped first.
				if lt < rt {
					if sp < len(stack) { stack[sp] = right_idx; sp += 1 }
					if sp < len(stack) { stack[sp] = left_idx; sp += 1 }
				} else {
					if sp < len(stack) { stack[sp] = left_idx; sp += 1 }
					if sp < len(stack) { stack[sp] = right_idx; sp += 1 }
				}
			} else if lh {
				if sp < len(stack) { stack[sp] = left_idx; sp += 1 }
			} else if rh {
				if sp < len(stack) { stack[sp] = right_idx; sp += 1 }
			}
		}
	}

	return hit, ok
}

bvh_intersect_any :: proc(
	bvh: ^BVH,
	ray: Ray,
	t_min, t_max: f32,
	filter: Ray_Filter,
	ignore_comp := -1,
) -> bool {
	if len(bvh.nodes) == 0 do return false

	stack: [128]u32
	sp := 0
	stack[sp] = 0
	sp += 1

	for sp > 0 {
		sp -= 1
		node := &bvh.nodes[stack[sp]]
		box_hit, _ := intersect_aabb(ray, node.bounds, t_min, t_max)
		if !box_hit do continue

		if node.tri_count > 0 {
			for i in 0 ..< node.tri_count {
				tri_idx := bvh.tri_indices[node.left_first + i]
				tri := &bvh.tris[tri_idx]
				if !tri_passes_filter(tri, filter, ignore_comp) do continue
				thit, _, _, _, _ := intersect_triangle(ray, tri, t_min, t_max)
				if thit do return true
			}
		} else {
			left_idx := node.left_first
			right_idx := left_idx + 1
			lh, _ := intersect_aabb(ray, bvh.nodes[left_idx].bounds, t_min, t_max)
			rh, _ := intersect_aabb(ray, bvh.nodes[right_idx].bounds, t_min, t_max)
			if rh && sp < len(stack) {
				stack[sp] = right_idx; sp += 1
			}
			if lh && sp < len(stack) {
				stack[sp] = left_idx; sp += 1
			}
		}
	}

	return false
}
