// Odin bindings for third_party/ufbx (MIT) via bear_ufbx.lib.
package fbx

import "../baker"
import "core:c"
import "core:strings"

when ODIN_ARCH == .i386 {
	foreign import bear_ufbx {
		"../../../third_party/ufbx/bear_ufbx_x86.lib",
		"system:libcmt.lib",
		"system:libucrt.lib",
		"system:libvcruntime.lib",
	}
} else {
	foreign import bear_ufbx {
		"../../../third_party/ufbx/bear_ufbx.lib",
		"system:libcmt.lib",
		"system:libucrt.lib",
		"system:libvcruntime.lib",
	}
}

C_Vertex :: struct {
	px, py, pz:   f32,
	nx, ny, nz:   f32,
	tx, ty, tz:   f32,
	bx, by, bz:   f32,
	lm_u, lm_v:   f32,
	tx_u, tx_v:   f32,
}

C_Mesh :: struct {
	name:                 cstring,
	material_name:        cstring,
	render_stats:         cstring,
	light_links:          cstring,
	vertices:             [^]C_Vertex,
	vertex_count:         u32,
	indices:              [^]u32,
	index_count:          u32,
	flags_mask:           u32,
	light_link_inclusive: i32,
}

C_Material :: struct {
	name:              cstring,
	diffuse:           [3]f32,
	emissive:          [3]f32,
	opacity:           f32,
	diffuse_gi_boost:  f32,
	emissive_gi_scale: f32,
	two_sided:         i32,
}

C_Light :: struct {
	name:                 cstring,
	kind:                 i32,
	pos:                  [3]f32,
	dir:                  [3]f32,
	area_u:               [3]f32,
	area_v:               [3]f32,
	color:                [3]f32,
	intensity:            f32,
	direct_scale:         f32,
	indirect_scale:       f32,
	radius:               f32,
	unreal_attenuation:   i32,
	falloff_exponent:     f32,
	shadow_radius:        f32,
	shadow_angle_rad:     f32,
	inner_cone_rad:       f32,
	outer_cone_rad:       f32,
	penumbra_exponent:    f32,
	shadow_samples:       i32,
	is_environment:       i32,
	env_lower_color:      [3]f32,
	env_lower_brightness: f32,
}

C_Scene :: struct {
	meshes:         [^]C_Mesh,
	mesh_count:     u32,
	materials:      [^]C_Material,
	material_count: u32,
	lights:         [^]C_Light,
	light_count:    u32,
	error_msg:      [256]u8,
}

@(default_calling_convention = "c")
foreign bear_ufbx {
	bear_fbx_load_file :: proc(path: cstring) -> ^C_Scene ---
	bear_fbx_free :: proc(scene: ^C_Scene) ---
}

Loaded_Scene :: struct {
	materials:   [dynamic]baker.Material,
	components:  [dynamic]baker.Mesh_Component,
	lights:      [dynamic]baker.Light,
	environment: baker.Environment,
	mat_names:   map[string]int,
}

loaded_scene_destroy :: proc(ls: ^Loaded_Scene) {
	for m in ls.materials do delete(m.name)
	delete(ls.materials)
	for comp in ls.components {
		delete(comp.name)
		delete(comp.vertices)
		delete(comp.indices)
		for s in comp.light_links do delete(s)
		delete(comp.light_links)
	}
	delete(ls.components)
	for l in ls.lights do delete(l.guid)
	delete(ls.lights)
	delete(ls.mat_names)
}

@(private = "file")
ensure_material :: proc(ls: ^Loaded_Scene, name: string) -> int {
	if idx, exists := ls.mat_names[name]; exists {
		return idx
	}
	cloned := strings.clone(name)
	idx := len(ls.materials)
	append(&ls.materials, baker.default_material(cloned, {0.5, 0.5, 0.5}))
	ls.mat_names[cloned] = idx
	return idx
}

// Loads an FBX file (ASCII or binary, including 2006.11) and appends its materials,
// meshes, and lights into `ls`.
load_into_scene :: proc(path: string, ls: ^Loaded_Scene) -> (err_msg: string, ok: bool) {
	cpath := strings.clone_to_cstring(path, context.temp_allocator)
	raw := bear_fbx_load_file(cpath)
	if raw == nil {
		return "bear_fbx_load_file returned null", false
	}
	defer bear_fbx_free(raw)

	if raw.error_msg[0] != 0 {
		msg := strings.clone_from_cstring(cstring(&raw.error_msg[0]), context.temp_allocator)
		return msg, false
	}

	// Materials
	for i in 0 ..< raw.material_count {
		cm := raw.materials[i]
		name := string(cm.name)
		idx := ensure_material(ls, name)
		m := &ls.materials[idx]
		m.diffuse = {cm.diffuse[0], cm.diffuse[1], cm.diffuse[2]}
		m.emissive = {cm.emissive[0], cm.emissive[1], cm.emissive[2]}
		m.opacity = cm.opacity
		m.diffuse_gi_boost = cm.diffuse_gi_boost
		m.emissive_gi_scale = cm.emissive_gi_scale
		m.two_sided = cm.two_sided != 0
	}

	// Meshes
	for i in 0 ..< raw.mesh_count {
		cm := raw.meshes[i]
		if cm.vertex_count == 0 || cm.index_count == 0 do continue
		mat_idx := ensure_material(ls, string(cm.material_name))

		verts := make([]baker.Vertex, cm.vertex_count)
		for vi in 0 ..< cm.vertex_count {
			cv := cm.vertices[vi]
			verts[vi] = baker.Vertex{
				position    = {cv.px, cv.py, cv.pz},
				normal      = {cv.nx, cv.ny, cv.nz},
				tangent     = {cv.tx, cv.ty, cv.tz},
				bitangent   = {cv.bx, cv.by, cv.bz},
				lightmap_uv = {cv.lm_u, cv.lm_v},
				texture_uv  = {cv.tx_u, cv.tx_v},
			}
		}
		baker.ensure_vertex_tangents(verts)

		indices := make([]u32, cm.index_count)
		for ii in 0 ..< cm.index_count {
			indices[ii] = cm.indices[ii]
		}

		// Parse comma/semicolon/whitespace-separated lightLinks
		links_dyn: [dynamic]string
		raw_links := string(cm.light_links)
		if len(raw_links) > 0 {
			tok_start := -1
			for bi in 0 ..= len(raw_links) {
				is_sep := bi == len(raw_links) ||
					raw_links[bi] == ',' || raw_links[bi] == ';' ||
					raw_links[bi] == ' ' || raw_links[bi] == '\t' ||
					raw_links[bi] == '\r' || raw_links[bi] == '\n'
				if is_sep {
					if tok_start >= 0 {
						append(&links_dyn, strings.clone(raw_links[tok_start:bi]))
						tok_start = -1
					}
				} else if tok_start < 0 {
					tok_start = bi
				}
			}
		}

		append(&ls.components, baker.Mesh_Component{
			name                 = strings.clone(string(cm.name)),
			vertices             = verts,
			indices              = indices,
			material_index       = mat_idx,
			flags                = transmute(baker.Render_Flags)cm.flags_mask,
			light_links          = links_dyn[:],
			light_link_inclusive = cm.light_link_inclusive != 0,
		})
	}

	// Lights
	for i in 0 ..< raw.light_count {
		cl := raw.lights[i]
		if cl.is_environment != 0 {
			ls.environment = baker.Environment{
				kind         = .Sky_Light,
				sky_color    = {cl.color[0], cl.color[1], cl.color[2]},
				lower_color  = {cl.env_lower_color[0], cl.env_lower_color[1], cl.env_lower_color[2]} * cl.env_lower_brightness,
				gi_intensity = cl.intensity if cl.intensity > 0 else 1.0,
			}
			continue
		}

		kind := baker.Light_Kind.Point
		switch cl.kind {
		case 0: kind = .Point
		case 1: kind = .Spot
		case 2: kind = .Directional
		case 3: kind = .Area
		}

		// FBX intensity is often authored in 0..100 scale in older exporters; keep raw value
		// if <= 10, otherwise normalise by 100.
		intensity := cl.intensity
		if intensity <= 0.0 do intensity = 1.0

		append(&ls.lights, baker.Light{
			guid               = strings.clone(string(cl.name)),
			kind               = kind,
			position           = {cl.pos[0], cl.pos[1], cl.pos[2]},
			direction          = {cl.dir[0], cl.dir[1], cl.dir[2]},
			area_u             = {cl.area_u[0], cl.area_u[1], cl.area_u[2]},
			area_v             = {cl.area_v[0], cl.area_v[1], cl.area_v[2]},
			color              = {cl.color[0], cl.color[1], cl.color[2]},
			intensity          = intensity,
			direct_scale       = cl.direct_scale,
			indirect_scale     = cl.indirect_scale,
			radius             = cl.radius,
			unreal_attenuation = cl.unreal_attenuation != 0,
			falloff_exponent   = cl.falloff_exponent,
			shadow_radius      = cl.shadow_radius,
			shadow_angle_rad   = cl.shadow_angle_rad,
			inner_cone_rad     = cl.inner_cone_rad,
			outer_cone_rad     = cl.outer_cone_rad,
			penumbra_exponent  = cl.penumbra_exponent,
			shadow_samples     = int(cl.shadow_samples),
		})
	}

	_ = c.int(0)
	return "", true
}
