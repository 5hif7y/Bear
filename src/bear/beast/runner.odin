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

// Executes a Beast job directory from `config_xml_path` and writes outputs to `result_dir`.
// When `use_dds` is true, texture lightmaps are written as DXT1 `.dds` (the host's default);
// when false, uncompressed `.tga` is written instead.
run_job :: proc(config_xml_path: string, job_dir: string, result_dir: string, use_dds := true) -> Job_Run_Result {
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

	// Parse atlases and explicit splits from config + XIncludes
	atlases: [dynamic]baker.Atlas_Desc
	splits: [dynamic]Texture_Split
	defer {
		for a in atlases do delete(a.name)
		delete(atlases)
		for sp in splits do delete(sp.target_id)
		delete(splits)
	}
	parse_texture_targets(string(cfg_bytes), &atlases, &splits)
	for inc in pc.xincludes {
		inc_path, _ := filepath.join({cfg_dir, inc}, context.temp_allocator)
		if !os.exists(inc_path) {
			inc_path, _ = filepath.join({base_dir, inc}, context.temp_allocator)
		}
		if inc_bytes, ierr := os.read_entire_file(inc_path, context.allocator); ierr == nil {
			parse_texture_targets(string(inc_bytes), &atlases, &splits)
			delete(inc_bytes)
		}
	}

	// Read files.xml to discover scene FBX files
	files_xml_path, _ := filepath.join({base_dir, "files.xml"}, context.temp_allocator)
	if !os.exists(files_xml_path) {
		files_xml_path, _ = filepath.join({cfg_dir, "files.xml"}, context.temp_allocator)
	}

	fbx_files: [dynamic]string
	defer {
		for f in fbx_files do delete(f)
		delete(fbx_files)
	}

	if fbytes, ferr := os.read_entire_file(files_xml_path, context.allocator); ferr == nil {
		parsed := parse_files_xml(string(fbytes))
		for f in parsed do append(&fbx_files, f)
		delete(parsed)
		delete(fbytes)
	} else {
		// Fallback to standard names if files.xml is absent
		for name in ([2]string{"lights.fbx", "uedit.fbx"}) {
			p, _ := filepath.join({base_dir, name}, context.temp_allocator)
			if os.exists(p) do append(&fbx_files, strings.clone(name))
		}
	}

	if len(fbx_files) == 0 {
		return Job_Run_Result{error_msg = "no FBX scene files found in job directory", ok = false}
	}

	ls: fbx.Loaded_Scene
	defer fbx.loaded_scene_destroy(&ls)

	for rel in fbx_files {
		full := rel
		if !filepath.is_abs(rel) {
			full, _ = filepath.join({base_dir, rel}, context.temp_allocator)
			if !os.exists(full) {
				full, _ = filepath.join({cfg_dir, rel}, context.temp_allocator)
			}
		}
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

	// Enrich materials from PNGs if a materials/ folder exists
	mat_dir, _ := filepath.join({base_dir, "materials"}, context.temp_allocator)
	enrich_materials_from_dir(mat_dir, ls.materials[:])

	// Apply diffuseBoost from GISettings
	if pc.diffuse_boost != 1.0 {
		for &m in ls.materials {
			m.diffuse_gi_boost *= pc.diffuse_boost
		}
	}

	apply_texture_splits(ls.components[:], splits[:])
	if len(splits) == 0 {
		assign_default_atlas_regions(ls.components[:], &atlases)
	}

	env := pc.env
	if env.kind == .None && ls.environment.kind != .None {
		env = ls.environment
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
			in_path := inp
			if !filepath.is_abs(in_path) {
				in_path, _ = filepath.join({base_dir, inp}, context.temp_allocator)
			}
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
