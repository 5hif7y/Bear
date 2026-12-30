// End-to-end Beast job runner: reads files.xml, config-*.xml (+ XIncludes), FBX scene,
// PNG/HDR materials, bakes RNM lightmaps/vertices/shadows, and writes host-compatible outputs.
package beast

import "../baker"
import "../fbx"
import "core:fmt"
import "core:math"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"

Job_Run_Result :: struct {
	atlases_written: int,
	error_msg:       string,
	ok:              bool,
}

Texture_Split :: struct {
	atlas_index: int,
	target_id:   string,
	x0, y0:      int,
	x1, y1:      int,
}

Surface_Target_UV :: struct {
	target_name: string,
	uv_bias:     baker.Vec2,
	uv_scale:    baker.Vec2,
}

Light_Pass_Entry :: struct {
	light_guids: [dynamic]string,
	targets:     [dynamic]string,
	bake_type:   string,
}

light_pass_entries_destroy :: proc(entries: ^[dynamic]Light_Pass_Entry) {
	for &e in entries {
		for s in e.light_guids do delete(s)
		delete(e.light_guids)
		for s in e.targets do delete(s)
		delete(e.targets)
		delete(e.bake_type)
	}
	delete(entries^)
}

@(private = "file")
parse_vec2_xml :: proc(block: string) -> (v: baker.Vec2, ok: bool) {
	has_any := false
	if sx, xok := extract_xml_tag_first(block, "x"); xok {
		if fx, fok := strconv.parse_f32(sx); fok {
			v.x = fx
			has_any = true
		}
	}
	if sy, yok := extract_xml_tag_first(block, "y"); yok {
		if fy, fok := strconv.parse_f32(sy); fok {
			v.y = fy
			has_any = true
		}
	}
	return v, has_any
}

// Parses `<SurfaceTransferTarget>` blocks for per-target `UVBias` and `UVScale`.
parse_surface_transfer_targets :: proc(xml_text: string, out: ^[dynamic]Surface_Target_UV) {
	rest := xml_text
	for {
		idx := strings.index(rest, "<SurfaceTransferTarget")
		if idx < 0 do break
		after := rest[idx + len("<SurfaceTransferTarget"):]
		end := strings.index(after, "</SurfaceTransferTarget>")
		if end < 0 do break
		block := after[:end]
		rest = after[end + len("</SurfaceTransferTarget>"):]

		name := ""
		if src_block, ok := extract_xml_tag_first(block, "sourceSurfaces"); ok {
			if el, eok := extract_xml_tag_first(src_block, "element"); eok && len(el) > 0 {
				name = el
			}
		}
		if len(name) == 0 {
			if tgt, ok := extract_xml_tag_first(block, "target"); ok && len(tgt) > 0 {
				name = tgt
			}
		}
		if len(name) == 0 do continue

		rec := Surface_Target_UV{
			target_name = strings.clone(name),
			uv_scale    = {1, 1},
		}
		if bb, ok := extract_xml_tag_first(block, "UVBias"); ok {
			if v, vok := parse_vec2_xml(bb); vok do rec.uv_bias = v
		}
		if sb, ok := extract_xml_tag_first(block, "UVScale"); ok {
			if v, vok := parse_vec2_xml(sb); vok do rec.uv_scale = v
		}
		append(out, rec)
	}
}

@(private = "file")
apply_surface_target_uvs :: proc(comps: []baker.Mesh_Component, uvs: []Surface_Target_UV) {
	for u in uvs {
		for &c in comps {
			if c.name == u.target_name || strings.contains(c.name, u.target_name) {
				c.uv_bias = u.uv_bias
				c.uv_scale = u.uv_scale
				break
			}
		}
	}
}

// Parses `<LightPassEntry>` blocks used by `config-shadowmaps.xml` and `config-shadowmapsvertex.xml`.
parse_light_pass_entries :: proc(xml_text: string) -> [dynamic]Light_Pass_Entry {
	entries: [dynamic]Light_Pass_Entry
	rest := xml_text
	for {
		idx := strings.index(rest, "<LightPassEntry")
		if idx < 0 do break
		after := rest[idx + len("<LightPassEntry"):]
		end := strings.index(after, "</LightPassEntry>")
		if end < 0 do break
		block := after[:end]
		rest = after[end + len("</LightPassEntry>"):]

		e: Light_Pass_Entry
		if lb, ok := extract_xml_tag_first(block, "lights"); ok {
			e.light_guids = extract_xml_tags(lb, "element")
		}
		if tb, ok := extract_xml_tag_first(block, "affectedTargets"); ok {
			e.targets = extract_xml_tags(tb, "element")
		}
		if bt, ok := extract_xml_tag_first(block, "bakeType"); ok {
			e.bake_type = strings.clone(bt)
		}
		append(&entries, e)
	}
	return entries
}

@(private = "file")
find_light_index_by_guid :: proc(lights: []baker.Light, guid: string) -> int {
	for l, i in lights {
		if l.guid == guid || strings.contains(l.guid, guid) || strings.contains(guid, l.guid) {
			return i
		}
	}
	return -1
}

@(private = "file")
find_component_index_by_name :: proc(comps: []baker.Mesh_Component, target: string) -> int {
	for c, i in comps {
		if c.name == target || strings.contains(c.name, target) || strings.contains(target, c.name) {
			return i
		}
	}
	return -1
}

parse_texture_targets :: proc(
	xml_text: string,
	atlases: ^[dynamic]baker.Atlas_Desc,
	splits: ^[dynamic]Texture_Split,
) {
	// Look for <texture> blocks with <name>/<targetfile>, <textureresolution>, and <split>/<textureregion>
	rest := xml_text
	for {
		idx := strings.index(rest, "<texture")
		if idx < 0 do break
		after := rest[idx + len("<texture"):]
		if len(after) == 0 do break
		ch := after[0]
		if ch != '>' && ch != ' ' && ch != '\t' && ch != '\r' && ch != '\n' {
			rest = after
			continue
		}
		end := strings.index(after, "</texture>")
		if end < 0 do break
		block := after[:end]
		rest = after[end + len("</texture>"):]

		name := ""
		if v, ok := extract_xml_tag_first(block, "name"); ok && len(v) > 0 {
			name = v
		} else if v2, ok2 := extract_xml_tag_first(block, "targetfile"); ok2 && len(v2) > 0 {
			name = v2
		}
		if len(name) == 0 do continue

		w := 128
		h := 128
		if v, ok := extract_xml_tag_first(block, "width"); ok {
			if n, nok := strconv.parse_int(v); nok && n > 0 do w = n
		}
		if v, ok := extract_xml_tag_first(block, "height"); ok {
			if n, nok := strconv.parse_int(v); nok && n > 0 do h = n
		}

		atlas_idx := len(atlases)
		append(atlases, baker.Atlas_Desc{
			name   = strings.clone(name),
			width  = w,
			height = h,
		})

		// Parse optional <split> entries with <id> and <textureregion>(x0, y0, x1, y1)
		s_rest := block
		for {
			si := strings.index(s_rest, "<split")
			if si < 0 do break
			s_after := s_rest[si + len("<split"):]
			s_end := strings.index(s_after, "</split>")
			if s_end < 0 do break
			s_block := s_after[:s_end]
			s_rest = s_after[s_end + len("</split>"):]

			sp := Texture_Split{atlas_index = atlas_idx}
			if id_v, ok := extract_xml_tag_first(s_block, "id"); ok {
				sp.target_id = strings.clone(id_v)
			}
			if v, ok := extract_xml_tag_first(s_block, "x0"); ok {
				if n, nok := strconv.parse_int(v); nok do sp.x0 = n
			}
			if v, ok := extract_xml_tag_first(s_block, "y0"); ok {
				if n, nok := strconv.parse_int(v); nok do sp.y0 = n
			}
			if v, ok := extract_xml_tag_first(s_block, "x1"); ok {
				if n, nok := strconv.parse_int(v); nok do sp.x1 = n
			}
			if v, ok := extract_xml_tag_first(s_block, "y1"); ok {
				if n, nok := strconv.parse_int(v); nok do sp.y1 = n
			}
			if sp.x1 > sp.x0 && sp.y1 > sp.y0 {
				append(splits, sp)
			} else {
				delete(sp.target_id)
			}
		}
	}
}

@(private = "file")
apply_texture_splits :: proc(comps: []baker.Mesh_Component, splits: []Texture_Split) {
	for sp in splits {
		for &c in comps {
			if len(sp.target_id) > 0 && (c.name == sp.target_id || strings.contains(c.name, sp.target_id)) {
				c.atlas_region = baker.Atlas_Region{
					atlas_index = sp.atlas_index,
					x0          = sp.x0,
					y0          = sp.y0,
					x1          = sp.x1,
					y1          = sp.y1,
				}
				break
			}
		}
	}
}

@(private = "file")
assign_default_atlas_regions :: proc(comps: []baker.Mesh_Component, atlases: ^[dynamic]baker.Atlas_Desc) {
	if len(comps) == 0 do return
	if len(atlases) == 0 {
		append(atlases, baker.Atlas_Desc{
			name   = strings.clone("bear.LightMapTexture2D_0"),
			width  = 256,
			height = 256,
		})
	}

	// Pack components into a simple grid on atlas 0 if they don't already have a valid region.
	unassigned := 0
	for c in comps {
		if !c.bake_vertex && (c.atlas_region.x1 <= c.atlas_region.x0 || c.atlas_region.y1 <= c.atlas_region.y0) {
			unassigned += 1
		}
	}
	if unassigned == 0 do return

	cols := int(math.ceil(math.sqrt(f64(unassigned))))
	if cols < 1 do cols = 1
	rows := (unassigned + cols - 1) / cols
	a := atlases[0]
	cell_w := max(1, a.width / cols)
	cell_h := max(1, a.height / rows)

	slot := 0
	for &c in comps {
		if c.bake_vertex do continue
		if c.atlas_region.x1 > c.atlas_region.x0 && c.atlas_region.y1 > c.atlas_region.y0 do continue
		col := slot % cols
		row := slot / cols
		c.atlas_region = baker.Atlas_Region{
			atlas_index = 0,
			x0          = col * cell_w,
			y0          = row * cell_h,
			x1          = min(a.width, (col + 1) * cell_w),
			y1          = min(a.height, (row + 1) * cell_h),
		}
		slot += 1
	}
}

// Resolves a relative file path across candidate directories in priority order.
@(private = "file")
resolve_existing_path :: proc(rel: string, dirs: []string) -> string {
	if filepath.is_abs(rel) do return rel
	for d in dirs {
		if len(d) == 0 do continue
		cand, _ := filepath.join({d, rel}, context.temp_allocator)
		if os.exists(cand) do return cand
	}
	if len(dirs) > 0 && len(dirs[0]) > 0 {
		fallback, _ := filepath.join({dirs[0], rel}, context.temp_allocator)
		return fallback
	}
	return rel
}

// Enriches materials from `<dir>/materials` and optional `<root>/cache/<GUID>/materials` session caches.
@(private = "file")
enrich_materials_from_job :: proc(base_dir, files_dir, cfg_dir: string, materials: []baker.Material) {
	cand_dirs := [3]string{base_dir, files_dir, cfg_dir}
	for d in cand_dirs {
		if len(d) == 0 do continue
		mat_dir, _ := filepath.join({d, "materials"}, context.temp_allocator)
		enrich_materials_from_dir(mat_dir, materials)
	}
	// Check host session cache layout: <base_dir>/cache/<GUID>/materials or <parent>/cache/<GUID>/materials
	cache_roots := [2]string{base_dir, filepath.dir(base_dir)}
	for root in cache_roots {
		if len(root) == 0 do continue
		cache_dir, _ := filepath.join({root, "cache"}, context.temp_allocator)
		if !os.exists(cache_dir) do continue
		if entries, err := os.read_all_directory_by_path(cache_dir, context.temp_allocator); err == nil {
			for ent in entries {
				if ent.type != .Directory do continue
				mat_dir, _ := filepath.join({ent.fullpath, "materials"}, context.temp_allocator)
				enrich_materials_from_dir(mat_dir, materials)
			}
		}
	}
}

// Executes a Beast job directory from `config_xml_path` and writes outputs to `result_dir`.
// When `use_dds` is true, texture lightmaps are written as DXT1 `.dds` (the host's default);
// when false, uncompressed `.tga` is written instead.
// `files_xml_override`, if non-empty, specifies the explicit `files.xml` path passed by the host
// (typically `<job_dir>\data\files.xml`).
run_job :: proc(config_xml_path: string, job_dir: string, result_dir: string, use_dds := true, files_xml_override := "") -> Job_Run_Result {
	cfg_bytes, cfg_err := os.read_entire_file(config_xml_path, context.allocator)
	if cfg_err != nil {
		return Job_Run_Result{error_msg = fmt.tprintf("failed to read config %q", config_xml_path), ok = false}
	}
	defer delete(cfg_bytes)

	cfg_dir := filepath.dir(config_xml_path)
	base_dir := job_dir if len(job_dir) > 0 && os.exists(job_dir) else cfg_dir
	out_dir := result_dir
	if len(out_dir) == 0 {
		out_dir, _ = filepath.join({base_dir, "result"}, context.temp_allocator)
	}
	if !os.exists(out_dir) {
		if os.make_directory_all(out_dir) != nil {
			return Job_Run_Result{error_msg = fmt.tprintf("failed to create result dir %q", out_dir), ok = false}
		}
	}

	pc := parse_config_xml(string(cfg_bytes))
	defer parsed_config_destroy(&pc)

	// Parse atlases, explicit splits, and SurfaceTransferTarget UVBias/UVScale from config + XIncludes
	atlases: [dynamic]baker.Atlas_Desc
	splits: [dynamic]Texture_Split
	target_uvs: [dynamic]Surface_Target_UV
	defer {
		for a in atlases do delete(a.name)
		delete(atlases)
		for sp in splits do delete(sp.target_id)
		delete(splits)
		for u in target_uvs do delete(u.target_name)
		delete(target_uvs)
	}
	parse_texture_targets(string(cfg_bytes), &atlases, &splits)
	parse_surface_transfer_targets(string(cfg_bytes), &target_uvs)
	for inc in pc.xincludes {
		inc_path, _ := filepath.join({cfg_dir, inc}, context.temp_allocator)
		if !os.exists(inc_path) {
			inc_path, _ = filepath.join({base_dir, inc}, context.temp_allocator)
		}
		if inc_bytes, ierr := os.read_entire_file(inc_path, context.allocator); ierr == nil {
			parse_texture_targets(string(inc_bytes), &atlases, &splits)
			parse_surface_transfer_targets(string(inc_bytes), &target_uvs)
			delete(inc_bytes)
		}
	}

	// Read files.xml to discover scene FBX files.
	// Host passes `<job_dir>\data\files.xml` explicitly; also probe `data\files.xml` and root `files.xml`.
	files_xml_path := ""
	if len(files_xml_override) > 0 && os.exists(files_xml_override) {
		files_xml_path = files_xml_override
	} else {
		data_dir_base, _ := filepath.join({base_dir, "data"}, context.temp_allocator)
		data_dir_cfg, _ := filepath.join({cfg_dir, "data"}, context.temp_allocator)
		probe_dirs := [4]string{data_dir_base, base_dir, data_dir_cfg, cfg_dir}
		cand := resolve_existing_path("files.xml", probe_dirs[:])
		if os.exists(cand) {
			files_xml_path = cand
		}
	}
	files_dir := filepath.dir(files_xml_path) if len(files_xml_path) > 0 else ""
	data_dir, _ := filepath.join({base_dir, "data"}, context.temp_allocator)
	search_dirs := [4]string{files_dir, base_dir, data_dir, cfg_dir}

	fbx_files: [dynamic]string
	defer {
		for f in fbx_files do delete(f)
		delete(fbx_files)
	}

	if len(files_xml_path) > 0 {
		if fbytes, ferr := os.read_entire_file(files_xml_path, context.allocator); ferr == nil {
			parsed := parse_files_xml(string(fbytes))
			for f in parsed do append(&fbx_files, f)
			delete(parsed)
			delete(fbytes)
		}
	}
	if len(fbx_files) == 0 {
		// Fallback to standard names if files.xml is absent or empty
		for name in ([2]string{"lights.fbx", "uedit.fbx"}) {
			p := resolve_existing_path(name, search_dirs[:])
			if os.exists(p) do append(&fbx_files, strings.clone(name))
		}
	}

	if len(fbx_files) == 0 {
		return Job_Run_Result{error_msg = "no FBX scene files found in job directory", ok = false}
	}

	ls: fbx.Loaded_Scene
	defer fbx.loaded_scene_destroy(&ls)

	for rel in fbx_files {
		full := resolve_existing_path(rel, search_dirs[:])
		if !os.exists(full) {
			return Job_Run_Result{error_msg = fmt.tprintf("scene file not found: %s", full), ok = false}
		}
		fmt.eprintfln("bear: loading FBX %s...", full)
		emsg, ok := fbx.load_into_scene(full, &ls)
		if !ok {
			return Job_Run_Result{error_msg = fmt.tprintf("failed loading %s: %s", full, emsg), ok = false}
		}
	}
	fmt.eprintfln("bear: loaded %d components, %d lights, %d atlases (enable_gi=%v, gi_samples=%d)",
		len(ls.components), len(ls.lights), len(atlases), pc.bake.enable_gi, pc.bake.gi_samples)

	// Enrich materials from PNGs in materials/ or host cache/<GUID>/materials/ folders
	enrich_materials_from_job(base_dir, files_dir, cfg_dir, ls.materials[:])
	defer free_enriched_materials(ls.materials[:])

	// Apply diffuseBoost from GISettings
	if pc.diffuse_boost != 1.0 {
		for &m in ls.materials {
			m.diffuse_gi_boost *= pc.diffuse_boost
		}
	}

	apply_texture_splits(ls.components[:], splits[:])
	apply_surface_target_uvs(ls.components[:], target_uvs[:])
	if len(splits) == 0 {
		assign_default_atlas_regions(ls.components[:], &atlases)
	}

	env := pc.env
	if env.kind == .None && ls.environment.kind != .None {
		env = ls.environment
	}

	// Load IBL dome image (.hdr or .png) when EnvironmentSettings specifies IBL
	ibl_pixels: []baker.Vec3
	defer delete(ibl_pixels)
	if env.kind == .IBL && len(pc.ibl_image_file) > 0 {
		ibl_path := resolve_existing_path(pc.ibl_image_file, search_dirs[:])
		if os.exists(ibl_path) {
			lower_ibl := strings.to_lower(ibl_path, context.temp_allocator)
			if strings.has_suffix(lower_ibl, ".hdr") {
				if hdr, hok := load_radiance_hdr(ibl_path); hok {
					ibl_pixels = hdr.pixels
					env.ibl_map = baker.Linear_Texture{width = hdr.width, height = hdr.height, pixels = hdr.pixels}
				}
			} else if strings.has_suffix(lower_ibl, ".png") {
				if tex, _, pok := load_png_linear_texture(ibl_path); pok {
					ibl_pixels = tex.pixels
					env.ibl_map = tex
				}
			}
		}
	}

	scene := baker.Scene{
		materials   = ls.materials[:],
		components  = ls.components[:],
		lights      = ls.lights[:],
		atlases     = atlases[:],
		environment = env,
	}

	backend := baker.create_cpu_backend()
	defer baker.backend_destroy(&backend)

	cfg_lower := strings.to_lower(filepath.base(config_xml_path), context.temp_allocator)

	// Camera render preview job (`config-render.xml`)
	if strings.contains(cfg_lower, "render") || strings.contains(string(cfg_bytes), "<FrameSettings") {
		w := 256
		h := 256
		if v, ok := extract_xml_tag_first(string(cfg_bytes), "width"); ok {
			if n, nok := strconv.parse_int(v); nok && n > 0 do w = n
		}
		if v, ok := extract_xml_tag_first(string(cfg_bytes), "height"); ok {
			if n, nok := strconv.parse_int(v); nok && n > 0 do h = n
		}
		out_name := "render_preview.tga"
		if v, ok := extract_xml_tag_first(string(cfg_bytes), "outputFile"); ok && len(v) > 0 {
			out_name = v
		} else if v2, ok2 := extract_xml_tag_first(string(cfg_bytes), "targetfile"); ok2 && len(v2) > 0 {
			out_name = v2
		}
		out_path := out_name
		if !filepath.is_abs(out_path) {
			out_path, _ = filepath.join({out_dir, out_name}, context.temp_allocator)
		}

		bvh := baker.bvh_build(&scene)
		defer baker.bvh_destroy(&bvh)

		cam := baker.auto_frame_camera(&scene, w, h)
		pixels := baker.render_camera_preview(&scene, &bvh, cam, &pc.bake)
		defer delete(pixels)
		if !baker.write_tga_rgb8(out_path, w, h, pixels) {
			return Job_Run_Result{error_msg = fmt.tprintf("failed writing camera preview %q", out_path), ok = false}
		}
		return Job_Run_Result{atlases_written = 1, ok = true}
	}

	// Probe volume job (`config-lightprobe.xml` or `<PointCloudBake>`)
	if strings.contains(cfg_lower, "lightprobe") || strings.contains(string(cfg_bytes), "PointCloudBake") {
		inputs := extract_xml_tags(string(cfg_bytes), "input")
		outputs := extract_xml_tags(string(cfg_bytes), "outputFile")
		defer {
			for s in inputs do delete(s)
			delete(inputs)
			for s in outputs do delete(s)
			delete(outputs)
		}
		written := 0
		for inp, idx in inputs {
			in_path := resolve_existing_path(inp, search_dirs[:])
			dbytes, derr := os.read_entire_file(in_path, context.allocator)
			if derr != nil do continue
			dc := parse_dough_xml(string(dbytes))
			delete(dbytes)

			positions := make([]baker.Vec3, len(dc.points))
			for pt, pi in dc.points do positions[pi] = pt.position
			probes := baker.backend_bake_probes(backend, &scene, positions, &pc.bake)
			delete(positions)

			out_pc := outputs[idx] if idx < len(outputs) else fmt.tprintf("probe_%d_result.pc", idx)
			if !filepath.is_abs(out_pc) {
				out_pc, _ = filepath.join({out_dir, out_pc}, context.temp_allocator)
			}
			if write_sh3_probes_pc(out_pc, dc.points[:], probes) {
				written += 1
			}
			delete(probes)
			dough_cloud_destroy(&dc)
		}
		return Job_Run_Result{atlases_written = written, ok = true}
	}

	// Vertex shadow map job (`config-shadowmapsvertex.xml`)
	if strings.contains(cfg_lower, "shadowmapsvertex") ||
	   (strings.contains(cfg_lower, "shadow") && strings.contains(cfg_lower, "vertex")) {
		entries := parse_light_pass_entries(string(cfg_bytes))
		defer light_pass_entries_destroy(&entries)

		bvh := baker.bvh_build(&scene)
		defer baker.bvh_destroy(&bvh)

		written := 0
		for e in entries {
			for lg in e.light_guids {
				li := find_light_index_by_guid(scene.lights, lg)
				if li < 0 do continue
				for tgt in e.targets {
					ci := find_component_index_by_name(scene.components, tgt)
					if ci < 0 do continue
					factors := baker.bake_shadow_map_vertices(&scene, &bvh, ci, li, &pc.bake)
					pc_name := fmt.tprintf("out_%s_LightPass.pc", tgt)
					pc_path, _ := filepath.join({out_dir, pc_name}, context.temp_allocator)
					if write_vertex_shadow_pc(pc_path, scene.components[ci].vertices, factors) {
						written += 1
					}
					delete(factors)
				}
			}
		}
		return Job_Run_Result{atlases_written = written, ok = true}
	}

	// Texture shadow map job (`config-shadowmaps.xml`)
	if strings.contains(cfg_lower, "shadowmap") || strings.contains(string(cfg_bytes), "<bakeType>ShadowMap</bakeType>") {
		entries := parse_light_pass_entries(string(cfg_bytes))
		defer light_pass_entries_destroy(&entries)

		bvh := baker.bvh_build(&scene)
		defer baker.bvh_destroy(&bvh)

		written := 0
		for e in entries {
			for lg in e.light_guids {
				li := find_light_index_by_guid(scene.lights, lg)
				if li < 0 do continue
				for tgt in e.targets {
					ci := find_component_index_by_name(scene.components, tgt)
					if ci < 0 do continue
					w := 64
					h := 64
					r := scene.components[ci].atlas_region
					if r.x1 > r.x0 && r.y1 > r.y0 {
						w = r.x1 - r.x0
						h = r.y1 - r.y0
					} else if len(scene.atlases) > 0 {
						w = scene.atlases[0].width
						h = scene.atlases[0].height
					}
					sm := baker.bake_shadow_map_texture(&scene, &bvh, ci, li, w, h, tgt, &pc.bake)
					if baker.write_shadow_map_tga(out_dir, &sm) {
						written += 1
					}
					baker.shadow_map_output_destroy(&sm)
				}
			}
		}
		return Job_Run_Result{atlases_written = written, ok = true}
	}

	// Vertex lightmap job (`config-vertex.xml` or `<VertexTransfer>`)
	if strings.contains(cfg_lower, "vertex") && !strings.contains(cfg_lower, "shadow") {
		for &c in scene.components do c.bake_vertex = true
		vouts := baker.backend_bake_vertices(backend, &scene, &pc.bake)
		defer {
			for &vo in vouts do baker.vertex_bake_output_destroy(&vo)
			delete(vouts)
		}
		written := 0
		for &vo, idx in vouts {
			pc_name := fmt.tprintf("out_%s_tpRnm.pc", vo.component_name)
			pc_path, _ := filepath.join({out_dir, pc_name}, context.temp_allocator)
			if write_vertex_rnm_pc(pc_path, scene.components[idx].vertices, vo.samples) {
				written += 1
			}
		}
		return Job_Run_Result{atlases_written = written, ok = true}
	}

	fmt.eprintfln("bear: baking %d atlases...", len(scene.atlases))
	baked := baker.backend_bake_atlases(backend, &scene, &pc.bake)
	fmt.eprintfln("bear: bake complete, writing outputs...")
	defer {
		for &a in baked do baker.atlas_output_destroy(&a)
		delete(baked)
	}

	for &a in baked {
		if use_dds {
			if !baker.write_atlas_outputs(out_dir, &a, .DDS_DXT1, false) {
				return Job_Run_Result{error_msg = fmt.tprintf("failed writing DXT1 DDS for %q", a.name), ok = false}
			}
		} else {
			if !baker.write_atlas_outputs(out_dir, &a, .TGA, false) {
				return Job_Run_Result{error_msg = fmt.tprintf("failed writing TGA for %q", a.name), ok = false}
			}
		}
		if !write_rnm_scales_xml(out_dir, &a) {
			return Job_Run_Result{error_msg = fmt.tprintf("failed writing scales XML for %q", a.name), ok = false}
		}
	}

	return Job_Run_Result{atlases_written = len(baked), ok = true}
}
