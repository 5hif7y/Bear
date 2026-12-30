package beast

import "../baker"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"

@(test)
test_resolve_raw_args_any_order :: proc(t: ^testing.T) {
	raw1 := [4]string{"C:\\jobs\\temp", "C:\\jobs\\temp\\result", "thebeast-64.exe", "C:\\jobs\\temp\\config-texture.xml"}
	r1 := resolve_raw_args(raw1)
	testing.expect_value(t, r1.renderer_exe, "thebeast-64.exe")
	testing.expect_value(t, r1.config_xml, "C:\\jobs\\temp\\config-texture.xml")
	testing.expect_value(t, r1.dir_count, 2)

	// Permuted order (open question #3 resilience)
	raw2 := [4]string{"config-vertex.xml", "thebeast.exe", "C:\\jobs\\data", "C:\\jobs\\result"}
	r2 := resolve_raw_args(raw2)
	testing.expect_value(t, r2.renderer_exe, "thebeast.exe")
	testing.expect_value(t, r2.config_xml, "config-vertex.xml")
	testing.expect_value(t, r2.dir_count, 2)
}

@(test)
test_parse_files_xml :: proc(t: ^testing.T) {
	sample := `<inputspecification version="1">
  <filelist>
    <file>lights.fbx</file>
    <file>uedit.fbx</file>
  </filelist>
</inputspecification>`

	files := parse_files_xml(sample)
	defer {
		for f in files do delete(f)
		delete(files)
	}

	testing.expect_value(t, len(files), 2)
	testing.expect_value(t, files[0], "lights.fbx")
	testing.expect_value(t, files[1], "uedit.fbx")
}

@(test)
test_parse_config_xml_and_xinclude :: proc(t: ^testing.T) {
	sample := `<ILConfig xmlns:xi="http://www.w3.org/2001/XInclude">
  <GISettings>
    <enableGI>true</enableGI>
    <fgRays>128</fgRays>
    <fgDepth>4</fgDepth>
    <diffuseBoost>1.25</diffuseBoost>
  </GISettings>
  <EnvironmentSettings>
    <giEnvironment>SkyLight</giEnvironment>
    <giEnvironmentIntensity>0.75</giEnvironmentIntensity>
    <skyLightColor><r>0.4</r><g>0.6</g><b>1.0</b><a>1.0</a></skyLightColor>
  </EnvironmentSettings>
  <RenderSettings>
    <bias>0.005</bias>
    <maxShadowRays>8</maxShadowRays>
  </RenderSettings>
  <SurfaceTransfer>
    <xi:include href="texture_alltextures.xml"/>
  </SurfaceTransfer>
</ILConfig>`

	pc := parse_config_xml(sample)
	defer parsed_config_destroy(&pc)

	testing.expect_value(t, pc.bake.enable_gi, true)
	testing.expect_value(t, pc.bake.gi_samples, 128)
	testing.expect_value(t, pc.bake.max_bounces, 4)
	testing.expect_value(t, pc.bake.shadow_samples, 8)
	testing.expect(t, abs(pc.bake.ray_bias - 0.005) < 1e-6, "bias mismatch")
	testing.expect(t, abs(pc.diffuse_boost - 1.25) < 1e-6, "diffuseBoost mismatch")
	testing.expect_value(t, pc.env.kind, .Sky_Light)
	testing.expect(t, abs(pc.env.sky_color.z - 1.0) < 1e-6, "sky blue mismatch")
	testing.expect_value(t, len(pc.xincludes), 1)
	testing.expect_value(t, pc.xincludes[0], "texture_alltextures.xml")
}

@(test)
test_distributed_job_xml_roundtrip :: proc(t: ^testing.T) {
	xml := `<?xml version="1.0" encoding="utf-8"?>
<job guid="11111111-2222-3333-4444-555555555555">
  <status>Running</status>
  <progress>65</progress>
  <start>2026-12-30T14:00:00</start>
  <finish></finish>
  <level>arena01</level>
  <started>true</started>
  <setup>config-texture.xml</setup>
</job>`

	rec := parse_job_xml(xml)
	testing.expect_value(t, rec.guid, "11111111-2222-3333-4444-555555555555")
	testing.expect_value(t, rec.status, .Running)
	testing.expect_value(t, rec.progress, 65)
	testing.expect_value(t, rec.level, "arena01")
	testing.expect_value(t, rec.setup, "config-texture.xml")
}

@(test)
test_parse_dough_xml :: proc(t: ^testing.T) {
	xml := `<pointCloud>
  <header>
    <version>1.0</version>
    <description>IL Point Cloud</description>
    <numPoints>2</numPoints>
  </header>
  <body>
    <doughPoint>
      <position>1.0 2.0 3.0</position>
      <normal>0 0 1</normal>
      <index>10</index>
    </doughPoint>
    <doughPoint>
      <position>-1.5, 0.5, 4.0</position>
      <normal>0 1 0</normal>
      <index>11</index>
    </doughPoint>
  </body>
</pointCloud>`

	dc := parse_dough_xml(xml)
	defer dough_cloud_destroy(&dc)

	testing.expect_value(t, dc.version, "1.0")
	testing.expect_value(t, dc.description, "IL Point Cloud")
	testing.expect_value(t, len(dc.points), 2)
	testing.expect_value(t, dc.points[0].index, u32(10))
	testing.expect(t, abs(dc.points[0].position.z - 3.0) < 1e-6, "p0.z")
	testing.expect_value(t, dc.points[1].index, u32(11))
	testing.expect(t, abs(dc.points[1].position.x - (-1.5)) < 1e-6, "p1.x")
}

@(test)
test_parse_texture_splits_regions :: proc(t: ^testing.T) {
	xml := `<textures>
  <texture>
    <name>arena01.LightMapTexture2D_0</name>
    <textureresolution><width>64</width><height>64</height></textureresolution>
    <split>
      <id>FloorQuad</id>
      <textureregion><x0>4</x0><y0>8</y0><x1>36</x1><y1>40</y1></textureregion>
    </split>
  </texture>
</textures>`

	atlases: [dynamic]baker.Atlas_Desc
	splits: [dynamic]Texture_Split
	defer {
		for a in atlases do delete(a.name)
		delete(atlases)
		for sp in splits do delete(sp.target_id)
		delete(splits)
	}

	parse_texture_targets(xml, &atlases, &splits)
	testing.expect_value(t, len(atlases), 1)
	testing.expect_value(t, atlases[0].width, 64)
	testing.expect_value(t, len(splits), 1)
	testing.expect_value(t, splits[0].target_id, "FloorQuad")
	testing.expect_value(t, splits[0].x0, 4)
	testing.expect_value(t, splits[0].y0, 8)
	testing.expect_value(t, splits[0].x1, 36)
	testing.expect_value(t, splits[0].y1, 40)
}

@(test)
test_point_cloud_bin_roundtrip :: proc(t: ^testing.T) {
	tmp_root, _ := os.temp_dir(context.temp_allocator)
	pc_path, _ := filepath.join({tmp_root, "bear_il_pc_roundtrip.pc"}, context.temp_allocator)
	defer os.remove(pc_path)

	v0 := [12]f32{0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9, 1.0, 1.1, 1.2}
	v1 := [12]f32{2.1, 2.2, 2.3, 2.4, 2.5, 2.6, 2.7, 2.8, 2.9, 3.0, 3.1, 3.2}
	recs := [2]Point_Cloud_Record{
		{index = 42, position = {10, 20, 30}, normal = {0, 0, 1}, floats = v0[:]},
		{index = 99, position = {100, 200, 300}, normal = {0, 1, 0}, floats = v1[:]},
	}

	testing.expect(t, write_point_cloud_bin(pc_path, 12, recs[:]), "write_point_cloud_bin failed")

	raw, err := os.read_entire_file(pc_path, context.temp_allocator)
	testing.expect(t, err == nil, "read back .pc")
	// 176 header + 40 attribute + 2 * (32 + 12*4) = 216 + 160 = 376 bytes
	testing.expect_value(t, len(raw), 376)

	pc, ok := read_point_cloud_bin(raw)
	defer parsed_point_cloud_destroy(&pc)
	testing.expect(t, ok, "read_point_cloud_bin failed")
	testing.expect_value(t, pc.version, u32(1))
	testing.expect_value(t, pc.point_type, u32(7))
	testing.expect_value(t, pc.floats_per_point, u32(12))
	testing.expect_value(t, len(pc.records), 2)
	testing.expect_value(t, pc.records[0].index, u32(42))
	testing.expect(t, abs(pc.records[0].position.y - 20.0) < 1e-6, "p0.y")
	testing.expect(t, abs(pc.records[0].normal.z - 1.0) < 1e-6, "n0.z")
	testing.expect(t, abs(pc.records[0].floats[11] - 1.2) < 1e-6, "v0[11]")
	testing.expect_value(t, pc.records[1].index, u32(99))
	testing.expect(t, abs(pc.records[1].floats[0] - 2.1) < 1e-6, "v1[0]")
}

@(test)
test_write_rnm_scales_xml_host_schema :: proc(t: ^testing.T) {
	tmp_root, _ := os.temp_dir(context.temp_allocator)
	atlas: baker.Atlas_Output
	atlas.name = "test_level.LightMapTexture2D_0"
	comps := [2]baker.Component_Scale_Record{
		{
			component_name = "FloorMesh",
			scales = {
				{1.0, 2.0, 3.0},
				{0.5, 0.6, 0.7},
				{0.8, 0.9, 1.1},
				{1.2, 1.3, 1.4},
			},
		},
		{
			component_name = "WallMesh",
			scales = {
				{4.0, 1.0, 2.0},
				{0.2, 0.3, 0.4},
				{0.5, 0.6, 0.7},
				{0.8, 0.9, 1.0},
			},
		},
	}
	atlas.components = make([dynamic]baker.Component_Scale_Record)
	defer delete(atlas.components)
	append(&atlas.components, comps[0], comps[1])

	xml_path, _ := filepath.join({tmp_root, "out_test_level.LightMapTexture2D_0_tpRnm.xml"}, context.temp_allocator)
	defer os.remove(xml_path)

	testing.expect(t, write_rnm_scales_xml(tmp_root, &atlas), "write_rnm_scales_xml failed")
	raw, err := os.read_entire_file(xml_path, context.temp_allocator)
	testing.expect(t, err == nil, "read scales xml")
	text := string(raw)

	// Host expects <imgMinMaxVec> and <minMaxVec> as siblings under the root element.
	testing.expect(t, strings.contains(text, "<RnmMinMax>"), "missing root element")
	img_block, img_ok := extract_xml_tag_first(text, "imgMinMaxVec")
	testing.expect(t, img_ok, "missing <imgMinMaxVec>")
	img_vals := extract_xml_tags(img_block, "maxVal", context.temp_allocator)
	testing.expect_value(t, len(img_vals), 12)
	testing.expect_value(t, img_vals[0], "4.000000") // max(1.0, 4.0)
	testing.expect_value(t, img_vals[1], "2.000000") // max(2.0, 1.0)

	mm_block, mm_ok := extract_xml_tag_first(text, "minMaxVec")
	testing.expect(t, mm_ok, "missing <minMaxVec>")
	shapes := extract_xml_tags(mm_block, "shape", context.temp_allocator)
	testing.expect_value(t, len(shapes), 2)
	testing.expect_value(t, shapes[0], "FloorMesh")
	testing.expect_value(t, shapes[1], "WallMesh")
	comp_blocks := extract_xml_tags(mm_block, "ComponentMinMaxVec", context.temp_allocator)
	testing.expect_value(t, len(comp_blocks), 2)
	c0_vals := extract_xml_tags(comp_blocks[0], "maxVal", context.temp_allocator)
	testing.expect_value(t, len(c0_vals), 12)
	testing.expect_value(t, c0_vals[0], "1.000000")
	testing.expect_value(t, c0_vals[11], "1.400000")
}

@(test)
test_parse_ao_config_and_shlighting_lua :: proc(t: ^testing.T) {
	cfg_xml := `<ILConfig>
  <GISettings>
    <aoEnabled>true</aoEnabled>
    <aoRays>32</aoRays>
    <aoMaxDistance>250.0</aoMaxDistance>
    <aoContrast>1.5</aoContrast>
  </GISettings>
</ILConfig>`
	pc := parse_config_xml(cfg_xml)
	defer parsed_config_destroy(&pc)
	testing.expect_value(t, pc.bake.ao_enabled, true)
	testing.expect_value(t, pc.bake.ao_samples, 32)
	testing.expect(t, abs(pc.bake.ao_distance - 250.0) < 1e-4, "aoMaxDistance")
	testing.expect(t, abs(pc.bake.ao_contrast - 1.5) < 1e-4, "aoContrast")

	lua := `-- custom shlighting.lua
local shIntensity = 1.75
shSamples = 128 -- override
`
	ov := parse_shlighting_lua(lua)
	testing.expect(t, abs(ov.intensity - 1.75) < 1e-5, "shIntensity")
	testing.expect_value(t, ov.samples, 128)
}
