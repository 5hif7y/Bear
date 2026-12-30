// Beast job-interface adapter: argument classification, XML parsing (files.xml, config-*.xml
// with XInclude), and _tpRnm.xml normalisation output.
// Specification reference: docs/spec/02-invocation.md, 03-job-input.md, 04-job-output.md.
package beast

import "../baker"
import "core:fmt"
import "core:math"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"

// Result of classifying the 4 positional arguments a..d by content (open question #3).
Resolved_Args :: struct {
	renderer_exe: string,   // e.g. "thebeast-64.exe" or "thebeast.exe"
	config_xml:   string,   // path ending in .xml
	dirs:         [2]string, // remaining two job/result directory paths
	dir_count:    int,
}

// Identifies each of the four raw arguments a..d by its shape, so Bear works regardless
// of the exact positional order until open question #3 is closed.
resolve_raw_args :: proc(raw: [4]string) -> Resolved_Args {
	res: Resolved_Args
	for arg in raw {
		lower := strings.to_lower(arg, context.temp_allocator)
		if strings.has_suffix(lower, ".exe") && res.renderer_exe == "" {
			res.renderer_exe = arg
		} else if strings.has_suffix(lower, ".xml") && res.config_xml == "" {
			res.config_xml = arg
		} else if res.dir_count < 2 {
			res.dirs[res.dir_count] = arg
			res.dir_count += 1
		}
	}
	return res
}

// Extracts all inner text values of `<tag>value</tag>` (case-sensitive, non-nested).
extract_xml_tags :: proc(xml_text: string, tag: string, allocator := context.allocator) -> [dynamic]string {
	results := make([dynamic]string, allocator)
	open_pat := fmt.tprintf("<%s", tag)
	close_pat := fmt.tprintf("</%s>", tag)

	rest := xml_text
	for {
		idx := strings.index(rest, open_pat)
		if idx < 0 do break
		after_open := rest[idx + len(open_pat):]
		// Ensure exact tag name boundary ('>', whitespace, or '/')
		if len(after_open) == 0 do break
		ch := after_open[0]
		if ch != '>' && ch != ' ' && ch != '\t' && ch != '\r' && ch != '\n' && ch != '/' {
			rest = after_open
			continue
		}
		gt := strings.index_byte(after_open, '>')
		if gt < 0 do break
		if gt > 0 && after_open[gt - 1] == '/' {
			// Self-closing tag
			rest = after_open[gt + 1:]
			continue
		}
		body_start := after_open[gt + 1:]
		end_idx := strings.index(body_start, close_pat)
		if end_idx < 0 do break
		val := strings.trim_space(body_start[:end_idx])
		append(&results, strings.clone(val, allocator))
		rest = body_start[end_idx + len(close_pat):]
	}

	return results
}

// Extracts the first occurrence of `<tag>value</tag>`.
extract_xml_tag_first :: proc(xml_text: string, tag: string) -> (val: string, ok: bool) {
	open_pat := fmt.tprintf("<%s", tag)
	close_pat := fmt.tprintf("</%s>", tag)
	rest := xml_text
	for {
		idx := strings.index(rest, open_pat)
		if idx < 0 do return "", false
		after_open := rest[idx + len(open_pat):]
		if len(after_open) == 0 do return "", false
		ch := after_open[0]
		if ch != '>' && ch != ' ' && ch != '\t' && ch != '\r' && ch != '\n' && ch != '/' {
			rest = after_open
			continue
		}
		gt := strings.index_byte(after_open, '>')
		if gt < 0 do return "", false
		if gt > 0 && after_open[gt - 1] == '/' {
			rest = after_open[gt + 1:]
			continue
		}
		body_start := after_open[gt + 1:]
		end_idx := strings.index(body_start, close_pat)
		if end_idx < 0 do return "", false
		return strings.trim_space(body_start[:end_idx]), true
	}
}

// Parses `files.xml` (docs/spec/03-job-input.md §3.2) and returns the listed scene files.
parse_files_xml :: proc(xml_text: string, allocator := context.allocator) -> [dynamic]string {
	return extract_xml_tags(xml_text, "file", allocator)
}

// Parses observed settings from a `config-*.xml` file into Bear's Bake_Config and Environment.
Parsed_Config :: struct {
	bake:            baker.Bake_Config,
	env:             baker.Environment,
	diffuse_boost:   f32,
	ibl_image_file:  string,
	xincludes:       [dynamic]string,
}

parsed_config_destroy :: proc(pc: ^Parsed_Config) {
	delete(pc.ibl_image_file)
	for s in pc.xincludes do delete(s)
	delete(pc.xincludes)
}

@(private = "file")
parse_bool_xml :: proc(s: string, fallback: bool) -> bool {
	lower := strings.to_lower(strings.trim_space(s), context.temp_allocator)
	if lower == "true" || lower == "1" do return true
	if lower == "false" || lower == "0" do return false
	return fallback
}

// Extracts `href="..."` attributes from `<include ... href="..."/>` (XInclude).
extract_xincludes :: proc(xml_text: string, allocator := context.allocator) -> [dynamic]string {
	results := make([dynamic]string, allocator)
	rest := xml_text
	for {
		idx := strings.index(rest, "include")
		if idx < 0 do break
		after := rest[idx + len("include"):]
		gt := strings.index_byte(after, '>')
		if gt < 0 do break
		tag_body := after[:gt]
		href_idx := strings.index(tag_body, "href=")
		if href_idx >= 0 {
			q := tag_body[href_idx + 5:]
			if len(q) >= 2 && (q[0] == '"' || q[0] == '\'') {
				quote := q[0]
				end_q := strings.index_byte(q[1:], quote)
				if end_q >= 0 {
					append(&results, strings.clone(q[1:1 + end_q], allocator))
				}
			}
		}
		rest = after[gt + 1:]
	}
	return results
}

parse_config_xml :: proc(xml_text: string, allocator := context.allocator) -> Parsed_Config {
	pc := Parsed_Config{
		bake          = baker.default_bake_config(),
		diffuse_boost = 1.0,
		xincludes     = extract_xincludes(xml_text, allocator),
	}

	if v, ok := extract_xml_tag_first(xml_text, "enableGI"); ok {
		pc.bake.enable_gi = parse_bool_xml(v, pc.bake.enable_gi)
	}
	if v, ok := extract_xml_tag_first(xml_text, "fgRays"); ok {
		if n, nok := strconv.parse_int(v); nok && n > 0 do pc.bake.gi_samples = n
	} else if v2, ok2 := extract_xml_tag_first(xml_text, "mcRays"); ok2 {
		if n, nok := strconv.parse_int(v2); nok && n > 0 do pc.bake.gi_samples = n
	} else if v3, ok3 := extract_xml_tag_first(xml_text, "ptNumPaths"); ok3 {
		if n, nok := strconv.parse_int(v3); nok && n > 0 do pc.bake.gi_samples = n
	}
	if v, ok := extract_xml_tag_first(xml_text, "fgDepth"); ok {
		if n, nok := strconv.parse_int(v); nok && n > 0 do pc.bake.max_bounces = n
	} else if v2, ok2 := extract_xml_tag_first(xml_text, "mcDepth"); ok2 {
		if n, nok := strconv.parse_int(v2); nok && n > 0 do pc.bake.max_bounces = n
	}
	if v, ok := extract_xml_tag_first(xml_text, "bias"); ok {
		if f, fok := strconv.parse_f32(v); fok && f > 0 do pc.bake.ray_bias = f
	}
	if v, ok := extract_xml_tag_first(xml_text, "maxShadowRays"); ok {
		if n, nok := strconv.parse_int(v); nok && n > 0 do pc.bake.shadow_samples = n
	}
	if v, ok := extract_xml_tag_first(xml_text, "diffuseBoost"); ok {
		if f, fok := strconv.parse_f32(v); fok && f > 0 do pc.diffuse_boost = f
	}
	if v, ok := extract_xml_tag_first(xml_text, "primaryIntensity"); ok {
		if f, fok := strconv.parse_f32(v); fok && f >= 0 do pc.bake.primary_intensity = f
	}
	if v, ok := extract_xml_tag_first(xml_text, "secondaryIntensity"); ok {
		if f, fok := strconv.parse_f32(v); fok && f >= 0 do pc.bake.secondary_intensity = f
	}
	if v, ok := extract_xml_tag_first(xml_text, "primarySaturation"); ok {
		if f, fok := strconv.parse_f32(v); fok && f >= 0 do pc.bake.primary_saturation = f
	}
	if v, ok := extract_xml_tag_first(xml_text, "secondarySaturation"); ok {
		if f, fok := strconv.parse_f32(v); fok && f >= 0 do pc.bake.secondary_saturation = f
	}
	if v, ok := extract_xml_tag_first(xml_text, "aoEnabled"); ok {
		pc.bake.ao_enabled = parse_bool_xml(v, pc.bake.ao_enabled)
	} else if strings.contains(xml_text, "AmbientOcclusion") {
		pc.bake.ao_enabled = true
	}
	if v, ok := extract_xml_tag_first(xml_text, "aoRays"); ok {
		if n, nok := strconv.parse_int(v); nok && n > 0 do pc.bake.ao_samples = n
	}
	if v, ok := extract_xml_tag_first(xml_text, "aoMaxDistance"); ok {
		if f, fok := strconv.parse_f32(v); fok && f >= 0 do pc.bake.ao_distance = f
	}
	if v, ok := extract_xml_tag_first(xml_text, "aoContrast"); ok {
		if f, fok := strconv.parse_f32(v); fok && f > 0 do pc.bake.ao_contrast = f
	}

	if v, ok := extract_xml_tag_first(xml_text, "giEnvironment"); ok {
		if strings.equal_fold(v, "SkyLight") {
			pc.env.kind = .Sky_Light
			pc.env.gi_intensity = 1.0
		} else if strings.equal_fold(v, "IBL") {
			pc.env.kind = .IBL
			pc.env.gi_intensity = 1.0
		} else {
			pc.env.kind = .None
		}
	}
	if v, ok := extract_xml_tag_first(xml_text, "iblImageFile"); ok && len(v) > 0 {
		pc.ibl_image_file = strings.clone(v, allocator)
	}
	if v, ok := extract_xml_tag_first(xml_text, "iblTurnDome"); ok {
		if deg, dok := strconv.parse_f32(v); dok {
			pc.env.ibl_turn_dome_rad = deg * (math.PI / 180.0)
		}
	}
	if v, ok := extract_xml_tag_first(xml_text, "giEnvironmentIntensity"); ok {
		if f, fok := strconv.parse_f32(v); fok && f >= 0 do pc.env.gi_intensity = f
	}
	if sky_block, ok := extract_xml_tag_first(xml_text, "skyLightColor"); ok {
		if r, rok := extract_xml_tag_first(sky_block, "r"); rok {
			if f, fok := strconv.parse_f32(r); fok do pc.env.sky_color.x = f
		}
		if g, gok := extract_xml_tag_first(sky_block, "g"); gok {
			if f, fok := strconv.parse_f32(g); fok do pc.env.sky_color.y = f
		}
		if b, bok := extract_xml_tag_first(sky_block, "b"); bok {
			if f, fok := strconv.parse_f32(b); fok do pc.env.sky_color.z = f
		}
	}

	return pc
}

// Optional scalar overrides parsed from a custom `shlighting.lua` script.
Lua_SH_Overrides :: struct {
	intensity: f32, // default 1.0
	samples:   int, // 0 = use config default
}

parse_shlighting_lua :: proc(lua_text: string) -> Lua_SH_Overrides {
	out := Lua_SH_Overrides{intensity = 1.0}
	lines := strings.split_lines(lua_text, context.temp_allocator)
	for raw_line in lines {
		line := raw_line
		if ci := strings.index(line, "--"); ci >= 0 {
			line = line[:ci]
		}
		line = strings.trim_space(line)
		if len(line) == 0 do continue
		eq := strings.index_byte(line, '=')
		if eq < 0 do continue
		key := strings.trim_space(line[:eq])
		key = strings.trim_prefix(key, "local ")
		key = strings.trim_space(key)
		val := strings.trim_space(line[eq + 1:])
		val = strings.trim_right(val, ";")
		switch key {
		case "shIntensity", "intensity":
			if f, ok := strconv.parse_f32(val); ok && f >= 0 do out.intensity = f
		case "shSamples", "samples":
			if n, ok := strconv.parse_int(val); ok && n > 0 do out.samples = n
		}
	}
	return out
}

// Writes `out_<mapping>_tpRnm.xml` containing per-component and atlas-wide normalisation scales
// in the exact structure expected by the host (docs/spec/04-job-output.md §4.1):
//   <RnmMinMax>
//     <imgMinMaxVec>
//       <ComponentMinMax><maxVal>...</maxVal></ComponentMinMax>  (12 floats: c0..c3 RGB)
//     </imgMinMaxVec>
//     <minMaxVec>
//       <ShapeMinMax>
//         <shape>ComponentName</shape>
//         <ComponentMinMaxVec>
//           <ComponentMinMax><maxVal>...</maxVal></ComponentMinMax>  (12 floats: c0..c3 RGB)
//         </ComponentMinMaxVec>
//       </ShapeMinMax>
//     </minMaxVec>
//   </RnmMinMax>
write_rnm_scales_xml :: proc(output_dir: string, atlas: ^baker.Atlas_Output) -> bool {
	b: strings.Builder
	strings.builder_init(&b)
	defer strings.builder_destroy(&b)

	// Compute atlas-wide maximum across all components for the "___image___" entry.
	img_max: [4]baker.Vec3
	for k in 0 ..< 4 {
		img_max[k] = {1e-4, 1e-4, 1e-4}
	}
	for comp in atlas.components {
		for k in 0 ..< 4 {
			img_max[k].x = max(img_max[k].x, comp.scales[k].x)
			img_max[k].y = max(img_max[k].y, comp.scales[k].y)
			img_max[k].z = max(img_max[k].z, comp.scales[k].z)
		}
	}

	strings.write_string(&b, "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n")
	strings.write_string(&b, "<RnmMinMax>\n")
	strings.write_string(&b, "  <imgMinMaxVec>\n")
	for k in 0 ..< 4 {
		s := img_max[k]
		fmt.sbprintf(&b, "    <ComponentMinMax><maxVal>%.6f</maxVal></ComponentMinMax>\n", s.x)
		fmt.sbprintf(&b, "    <ComponentMinMax><maxVal>%.6f</maxVal></ComponentMinMax>\n", s.y)
		fmt.sbprintf(&b, "    <ComponentMinMax><maxVal>%.6f</maxVal></ComponentMinMax>\n", s.z)
	}
	strings.write_string(&b, "  </imgMinMaxVec>\n")
	strings.write_string(&b, "  <minMaxVec>\n")
	for comp in atlas.components {
		strings.write_string(&b, "    <ShapeMinMax>\n")
		fmt.sbprintf(&b, "      <shape>%s</shape>\n", comp.component_name)
		strings.write_string(&b, "      <ComponentMinMaxVec>\n")
		for k in 0 ..< 4 {
			s := comp.scales[k]
			fmt.sbprintf(&b, "        <ComponentMinMax><maxVal>%.6f</maxVal></ComponentMinMax>\n", s.x)
			fmt.sbprintf(&b, "        <ComponentMinMax><maxVal>%.6f</maxVal></ComponentMinMax>\n", s.y)
			fmt.sbprintf(&b, "        <ComponentMinMax><maxVal>%.6f</maxVal></ComponentMinMax>\n", s.z)
		}
		strings.write_string(&b, "      </ComponentMinMaxVec>\n")
		strings.write_string(&b, "    </ShapeMinMax>\n")
	}
	strings.write_string(&b, "  </minMaxVec>\n")
	strings.write_string(&b, "</RnmMinMax>\n")

	filename := fmt.tprintf("out_%s_tpRnm.xml", atlas.name)
	full_path, _ := filepath.join({output_dir, filename}, context.temp_allocator)
	return os.write_entire_file(full_path, transmute([]u8)strings.to_string(b)) == nil
}
