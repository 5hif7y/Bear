package beast

import "../baker"
import "../fbx"
import "core:os"
import "core:path/filepath"
import "core:testing"

// Minimal valid FBX 6.1 (2006.11) ASCII file with one lit quad mesh and LightmapUV.
@(private = "file")
SAMPLE_UEDIT_FBX :: `; FBX 6.1.0 project file
FBXHeaderExtension:  {
    FBXHeaderVersion: 1003
    FBXVersion: 6100
}
Objects:  {
    Model: "Model::FloorQuad", "Mesh" {
        Version: 232
        Properties60:  {
            Property: "Lcl Translation", "Lcl Translation", "A+",0,0,0
        }
        Vertices: -1,-1,0, 1,-1,0, 1,1,0, -1,1,0
        PolygonVertexIndex: 0,1,2,-4
        LayerElementNormal: 0 {
            Version: 101
            Name: ""
            MappingInformationType: "ByVertice"
            ReferenceInformationType: "Direct"
            Normals: 0,0,1, 0,0,1, 0,0,1, 0,0,1
        }
        LayerElementUV: 0 {
            Version: 101
            Name: "LightmapUV"
            MappingInformationType: "ByVertice"
            ReferenceInformationType: "Direct"
            UV: 0.05,0.05, 0.95,0.05, 0.95,0.95, 0.05,0.95
        }
        Layer: 0 {
            Version: 100
            LayerElement:  {
                Type: "LayerElementNormal"
                TypedIndex: 0
            }
            LayerElement:  {
                Type: "LayerElementUV"
                TypedIndex: 0
            }
        }
    }
}
Connections:  {
    Connect: "OO", "Model::FloorQuad", "Model::Scene"
}
`

// Minimal valid FBX 6.1 ASCII file with one point light above the quad.
@(private = "file")
SAMPLE_LIGHTS_FBX :: `; FBX 6.1.0 project file
FBXHeaderExtension:  {
    FBXHeaderVersion: 1003
    FBXVersion: 6100
}
Objects:  {
    Model: "Model::00000000-0000-0000-0000-000000000001", "Light" {
        Version: 232
        Properties60:  {
            Property: "Lcl Translation", "Lcl Translation", "A+",0,0,2
            Property: "LightType", "enum", "",0
            Property: "Color", "ColorRGB", "",1,1,1
            Property: "Intensity", "double", "",4
        }
        TypeFlags: "Light"
    }
}
Connections:  {
    Connect: "OO", "Model::00000000-0000-0000-0000-000000000001", "Model::Scene"
}
`

@(test)
test_end_to_end_beast_job_runner :: proc(t: ^testing.T) {
	tmp_root, _ := os.temp_dir(context.temp_allocator)
	tmp_dir, _ := filepath.join({tmp_root, "bear_e2e_job_test"}, context.temp_allocator)
	res_dir, _ := filepath.join({tmp_dir, "result"}, context.temp_allocator)
	os.make_directory_all(res_dir)
	defer os.remove_all(tmp_dir)

	write_f :: proc(dir, name, content: string) -> bool {
		p, _ := filepath.join({dir, name}, context.temp_allocator)
		return os.write_entire_file(p, transmute([]u8)content) == nil
	}

	testing.expect(t, write_f(tmp_dir, "uedit.fbx", SAMPLE_UEDIT_FBX), "write uedit.fbx")
	testing.expect(t, write_f(tmp_dir, "lights.fbx", SAMPLE_LIGHTS_FBX), "write lights.fbx")
	testing.expect(t, write_f(tmp_dir, "files.xml", `<inputspecification version="1"><filelist><file>lights.fbx</file><file>uedit.fbx</file></filelist></inputspecification>`), "write files.xml")
	testing.expect(t, write_f(tmp_dir, "texture_alltextures.xml", `<textures><texture><name>testmap.LightMapTexture2D_0</name><textureresolution><width>32</width><height>32</height></textureresolution></texture></textures>`), "write texture_alltextures.xml")
	testing.expect(t, write_f(tmp_dir, "config-texture.xml", `<ILConfig xmlns:xi="http://www.w3.org/2001/XInclude"><GISettings><enableGI>true</enableGI><fgRays>8</fgRays><fgDepth>1</fgDepth></GISettings><SurfaceTransfer><xi:include href="texture_alltextures.xml"/></SurfaceTransfer></ILConfig>`), "write config-texture.xml")

	cfg_path, _ := filepath.join({tmp_dir, "config-texture.xml"}, context.temp_allocator)
	r := run_job(cfg_path, tmp_dir, res_dir, true)
	testing.expectf(t, r.ok, "run_job (DDS) failed: %s", r.error_msg)
	testing.expect_value(t, r.atlases_written, 1)

	// Verify all 4 DDS and _tpRnm.xml exist when use_dds = true
	for name in ([5]string{
		"out_testmap.LightMapTexture2D_0_tpRnm 0.dds",
		"out_testmap.LightMapTexture2D_0_tpRnm 1.dds",
		"out_testmap.LightMapTexture2D_0_tpRnm 2.dds",
		"out_testmap.LightMapTexture2D_0_tpRnm 3.dds",
		"out_testmap.LightMapTexture2D_0_tpRnm.xml",
	}) {
		p, _ := filepath.join({res_dir, name}, context.temp_allocator)
		testing.expectf(t, os.exists(p), "missing expected DDS output: %s", name)
	}

	// Verify TGA path when use_dds = false (flag f = "false")
	r_tga := run_job(cfg_path, tmp_dir, res_dir, false)
	testing.expectf(t, r_tga.ok, "run_job (TGA) failed: %s", r_tga.error_msg)
	for name in ([4]string{
		"out_testmap.LightMapTexture2D_0_tpRnm 0.tga",
		"out_testmap.LightMapTexture2D_0_tpRnm 1.tga",
		"out_testmap.LightMapTexture2D_0_tpRnm 2.tga",
		"out_testmap.LightMapTexture2D_0_tpRnm 3.tga",
	}) {
		p, _ := filepath.join({res_dir, name}, context.temp_allocator)
		testing.expectf(t, os.exists(p), "missing expected TGA output: %s", name)
	}
}

@(test)
test_fbx_light_raw_intensity_and_area_extents :: proc(t: ^testing.T) {
	tmp_root, _ := os.temp_dir(context.temp_allocator)
	tmp_dir, _ := filepath.join({tmp_root, "bear_fbx_area_test"}, context.temp_allocator)
	os.make_directory_all(tmp_dir)
	defer os.remove_all(tmp_dir)

	area_fbx :: `; FBX 6.1.0 project file
FBXHeaderExtension:  {
    FBXHeaderVersion: 1003
    FBXVersion: 6100
}
Objects:  {
    Model: "Model::Area01", "Light" {
        Version: 232
        Properties60:  {
            Property: "Lcl Translation", "Lcl Translation", "A+",0,0,100
            Property: "LightType", "enum", "",3
            Property: "Color", "ColorRGB", "A+",1,1,1
            Property: "Intensity", "Number", "A+",8.0
            Property: "isAreaLight", "bool", "U",1
            Property: "areaLightWidth", "Number", "U",38.0
            Property: "areaLightHeight", "Number", "U",20.0
        }
    }
}
Connections:  {
    Connect: "OO", "Model::Area01", "Model::Scene"
}
`
	p, _ := filepath.join({tmp_dir, "lights.fbx"}, context.temp_allocator)
	testing.expect(t, os.write_entire_file(p, transmute([]u8)string(area_fbx)) == nil, "write area lights.fbx")

	ls: fbx.Loaded_Scene
	defer fbx.loaded_scene_destroy(&ls)
	emsg, ok := fbx.load_into_scene(p, &ls)
	testing.expectf(t, ok, "load_into_scene failed: %s", emsg)
	testing.expect_value(t, len(ls.lights), 1)
	testing.expectf(t, abs(ls.lights[0].intensity - 8.0) < 1e-3, "expected raw FBX intensity 8.0, got %f", ls.lights[0].intensity)
	testing.expect_value(t, ls.lights[0].kind, .Area)
	// Half-extents should be 19.0 and 10.0
	u_len := ls.lights[0].area_u.x * ls.lights[0].area_u.x + ls.lights[0].area_u.y * ls.lights[0].area_u.y + ls.lights[0].area_u.z * ls.lights[0].area_u.z
	v_len := ls.lights[0].area_v.x * ls.lights[0].area_v.x + ls.lights[0].area_v.y * ls.lights[0].area_v.y + ls.lights[0].area_v.z * ls.lights[0].area_v.z
	testing.expectf(t, abs(u_len - 361.0) < 1e-2, "expected |area_u|^2 = 361, got %f", u_len)
	testing.expectf(t, abs(v_len - 100.0) < 1e-2, "expected |area_v|^2 = 100, got %f", v_len)
}

@(test)
test_shadowmaps_texture_and_vertex_dispatch :: proc(t: ^testing.T) {
	tmp_root, _ := os.temp_dir(context.temp_allocator)
	tmp_dir, _ := filepath.join({tmp_root, "bear_shadowmap_dispatch_test"}, context.temp_allocator)
	res_dir, _ := filepath.join({tmp_dir, "result"}, context.temp_allocator)
	os.make_directory_all(res_dir)
	defer os.remove_all(tmp_dir)

	write_f :: proc(dir, name, content: string) -> bool {
		p, _ := filepath.join({dir, name}, context.temp_allocator)
		return os.write_entire_file(p, transmute([]u8)content) == nil
	}

	testing.expect(t, write_f(tmp_dir, "uedit.fbx", SAMPLE_UEDIT_FBX), "write uedit.fbx")
	testing.expect(t, write_f(tmp_dir, "lights.fbx", SAMPLE_LIGHTS_FBX), "write lights.fbx")
	testing.expect(t, write_f(tmp_dir, "files.xml", `<inputspecification version="1"><filelist><file>lights.fbx</file><file>uedit.fbx</file></filelist></inputspecification>`), "write files.xml")

	sm_tex_xml :: `<ILConfig>
  <GISettings><enableGI>false</enableGI></GISettings>
  <TextureBakeSettings>
    <RenderComponents>
      <lightPass>
        <LightPassEntry>
          <lights><element>00000000-0000-0000-0000-000000000001</element></lights>
          <bakeType>ShadowMap</bakeType>
          <affectedTargets><element>FloorQuad</element></affectedTargets>
        </LightPassEntry>
      </lightPass>
    </RenderComponents>
  </TextureBakeSettings>
</ILConfig>`

	sm_vtx_xml :: `<ILConfig>
  <GISettings><enableGI>false</enableGI></GISettings>
  <VertexBakeSettings>
    <VertexBakeComponents>
      <lightPass>
        <LightPassEntry>
          <lights><element>00000000-0000-0000-0000-000000000001</element></lights>
          <bakeType>ShadowMap</bakeType>
          <affectedTargets><element>FloorQuad</element></affectedTargets>
        </LightPassEntry>
      </lightPass>
    </VertexBakeComponents>
  </VertexBakeSettings>
</ILConfig>`

	testing.expect(t, write_f(tmp_dir, "config-shadowmaps.xml", sm_tex_xml), "write config-shadowmaps.xml")
	testing.expect(t, write_f(tmp_dir, "config-shadowmapsvertex.xml", sm_vtx_xml), "write config-shadowmapsvertex.xml")

	cfg_tex, _ := filepath.join({tmp_dir, "config-shadowmaps.xml"}, context.temp_allocator)
	r1 := run_job(cfg_tex, tmp_dir, res_dir, true)
	testing.expectf(t, r1.ok, "texture shadowmap run_job failed: %s", r1.error_msg)
	testing.expect_value(t, r1.atlases_written, 1)
	tga_out, _ := filepath.join({res_dir, "out_FloorQuad_LightPass 0.tga"}, context.temp_allocator)
	testing.expect(t, os.exists(tga_out), "missing texture shadowmap TGA")

	cfg_vtx, _ := filepath.join({tmp_dir, "config-shadowmapsvertex.xml"}, context.temp_allocator)
	r2 := run_job(cfg_vtx, tmp_dir, res_dir, true)
	testing.expectf(t, r2.ok, "vertex shadowmap run_job failed: %s", r2.error_msg)
	testing.expect_value(t, r2.atlases_written, 1)
	pc_out, _ := filepath.join({res_dir, "out_FloorQuad_LightPass.pc"}, context.temp_allocator)
	testing.expect(t, os.exists(pc_out), "missing vertex shadowmap .pc")

	raw_pc, perr := os.read_entire_file(pc_out, context.temp_allocator)
	testing.expect(t, perr == nil, "read vertex shadowmap .pc")
	parsed, pok := read_point_cloud_bin(raw_pc)
	defer parsed_point_cloud_destroy(&parsed)
	testing.expect(t, pok, "parse vertex shadowmap .pc")
	testing.expect_value(t, parsed.floats_per_point, u32(1))
	testing.expect_value(t, len(parsed.records), 6)
	testing.expect(t, parsed.records[0].floats[0] > 0.9, "unoccluded vertex should have visibility ~1.0")
}

@(test)
test_surface_transfer_uv_and_ibl_sampling :: proc(t: ^testing.T) {
	xml := `<SurfaceTransferSettings><targets>
  <SurfaceTransferTexture>
    <targetSurfaces>
      <SurfaceTransferTarget>
        <sourceSurfaces><element>FloorQuad</element></sourceSurfaces>
        <UVBias><x>0.25</x><y>0.5</y></UVBias>
        <UVScale><x>0.5</x><y>0.25</y></UVScale>
      </SurfaceTransferTarget>
    </targetSurfaces>
  </SurfaceTransferTexture>
</targets></SurfaceTransferSettings>`

	uvs: [dynamic]Surface_Target_UV
	defer {
		for u in uvs do delete(u.target_name)
		delete(uvs)
	}
	parse_surface_transfer_targets(xml, &uvs)
	testing.expect_value(t, len(uvs), 1)
	testing.expect_value(t, uvs[0].target_name, "FloorQuad")
	testing.expect(t, abs(uvs[0].uv_bias.x - 0.25) < 1e-6, "UVBias.x")
	testing.expect(t, abs(uvs[0].uv_scale.y - 0.25) < 1e-6, "UVScale.y")

	// Verify IBL equirectangular sampling with a 2x2 synthetic Linear_Texture
	px := [4]baker.Vec3{
		{1, 0, 0}, {0, 1, 0},
		{0, 0, 1}, {1, 1, 0},
	}
	env := baker.Environment{
		kind         = .IBL,
		gi_intensity = 2.0,
		ibl_map      = baker.Linear_Texture{width = 2, height = 2, pixels = px[:]},
	}
	top := baker.eval_environment(env, {0, 0, 1})
	bot := baker.eval_environment(env, {0, 0, -1})
	testing.expect(t, top.x + top.y + top.z > 0.5, "IBL zenith should be lit")
	testing.expect(t, bot.x + bot.y + bot.z > 0.5, "IBL nadir should be lit")
}

@(test)
test_host_data_files_xml_layout :: proc(t: ^testing.T) {
	tmp_root, _ := os.temp_dir(context.temp_allocator)
	tmp_dir, _ := filepath.join({tmp_root, "bear_data_files_layout_test"}, context.temp_allocator)
	data_dir, _ := filepath.join({tmp_dir, "data"}, context.temp_allocator)
	res_dir, _ := filepath.join({tmp_dir, "result"}, context.temp_allocator)
	os.make_directory_all(data_dir)
	os.make_directory_all(res_dir)
	defer os.remove_all(tmp_dir)

	write_f :: proc(dir, name, content: string) -> bool {
		p, _ := filepath.join({dir, name}, context.temp_allocator)
		return os.write_entire_file(p, transmute([]u8)content) == nil
	}

	// Host layout: FBX and files.xml live inside <job_dir>/data/, config-texture.xml in <job_dir>/
	testing.expect(t, write_f(data_dir, "uedit.fbx", SAMPLE_UEDIT_FBX), "write data/uedit.fbx")
	testing.expect(t, write_f(data_dir, "lights.fbx", SAMPLE_LIGHTS_FBX), "write data/lights.fbx")
	testing.expect(t, write_f(data_dir, "files.xml", `<inputspecification version="1"><filelist><file>lights.fbx</file><file>uedit.fbx</file></filelist></inputspecification>`), "write data/files.xml")
	testing.expect(t, write_f(tmp_dir, "config-texture.xml", `<ILConfig><GISettings><enableGI>false</enableGI></GISettings><textures><texture><name>datamap.LightMapTexture2D_0</name><textureresolution><width>16</width><height>16</height></textureresolution></texture></textures></ILConfig>`), "write config-texture.xml")

	cfg_path, _ := filepath.join({tmp_dir, "config-texture.xml"}, context.temp_allocator)
	files_path, _ := filepath.join({data_dir, "files.xml"}, context.temp_allocator)

	// Test both explicit override (host arg 4) and auto-discovery of data/files.xml
	r1 := run_job(cfg_path, tmp_dir, res_dir, true, files_path)
	testing.expectf(t, r1.ok, "run_job with explicit data/files.xml failed: %s", r1.error_msg)
	testing.expect_value(t, r1.atlases_written, 1)

	r2 := run_job(cfg_path, tmp_dir, res_dir, true)
	testing.expectf(t, r2.ok, "run_job with auto-discovered data/files.xml failed: %s", r2.error_msg)
	testing.expect_value(t, r2.atlases_written, 1)
}

@(test)
test_fbx_light_channels_inclusive_and_exclusive :: proc(t: ^testing.T) {
	tmp_root, _ := os.temp_dir(context.temp_allocator)
	tmp_dir, _ := filepath.join({tmp_root, "bear_light_links_test"}, context.temp_allocator)
	os.make_directory_all(tmp_dir)
	defer os.remove_all(tmp_dir)

	ll_fbx :: `; FBX 6.1.0 project file
FBXHeaderExtension:  {
    FBXHeaderVersion: 1003
    FBXVersion: 6100
}
Objects:  {
    Model: "Model::InclQuad", "Mesh" {
        Version: 232
        Properties60:  {
            Property: "lightLinks", "KString", "U", "LightA"
            Property: "lightLinkModeInclusive", "bool", "U", 1
        }
        Vertices: -1,-1,0, 1,-1,0, 1,1,0, -1,1,0
        PolygonVertexIndex: 0,1,2,-4
    }
    Model: "Model::ExclQuad", "Mesh" {
        Version: 232
        Properties60:  {
            Property: "lightLinks", "KString", "U", "LightA"
            Property: "lightLinkModeInclusive", "bool", "U", 0
        }
        Vertices: -1,-1,0, 1,-1,0, 1,1,0, -1,1,0
        PolygonVertexIndex: 0,1,2,-4
    }
}
Connections:  {
    Connect: "OO", "Model::InclQuad", "Model::Scene"
    Connect: "OO", "Model::ExclQuad", "Model::Scene"
}
`
	p, _ := filepath.join({tmp_dir, "links.fbx"}, context.temp_allocator)
	testing.expect(t, os.write_entire_file(p, transmute([]u8)string(ll_fbx)) == nil, "write links.fbx")

	ls: fbx.Loaded_Scene
	defer fbx.loaded_scene_destroy(&ls)
	emsg, ok := fbx.load_into_scene(p, &ls)
	testing.expectf(t, ok, "load_into_scene failed: %s", emsg)
	testing.expect_value(t, len(ls.components), 2)

	light_a := baker.Light{guid = "LightA"}
	light_b := baker.Light{guid = "LightB"}
	scene := baker.Scene{components = ls.components[:]}

	// InclQuad (idx 0): inclusive "LightA" -> accepts LightA, rejects LightB
	testing.expect(t, baker.light_affects_component(&scene, 0, &light_a), "inclusive accepts LightA")
	testing.expect(t, !baker.light_affects_component(&scene, 0, &light_b), "inclusive rejects LightB")
	// ExclQuad (idx 1): exclusive "LightA" -> rejects LightA, accepts LightB
	testing.expect(t, !baker.light_affects_component(&scene, 1, &light_a), "exclusive rejects LightA")
	testing.expect(t, baker.light_affects_component(&scene, 1, &light_b), "exclusive accepts LightB")
}

@(test)
test_gi_settings_intensity_and_saturation :: proc(t: ^testing.T) {
	xml := `<ILConfig><GISettings>
  <enableGI>true</enableGI>
  <primaryIntensity>1.5</primaryIntensity>
  <secondaryIntensity>0.75</secondaryIntensity>
  <primarySaturation>0.5</primarySaturation>
  <secondarySaturation>0.0</secondarySaturation>
</GISettings></ILConfig>`

	pc := parse_config_xml(xml)
	defer parsed_config_destroy(&pc)

	testing.expect(t, abs(pc.bake.primary_intensity - 1.5) < 1e-6, "primaryIntensity")
	testing.expect(t, abs(pc.bake.secondary_intensity - 0.75) < 1e-6, "secondaryIntensity")
	testing.expect(t, abs(pc.bake.primary_saturation - 0.5) < 1e-6, "primarySaturation")
	testing.expect(t, abs(pc.bake.secondary_saturation - 0.0) < 1e-6, "secondarySaturation")

	// Saturation 0.0 should desaturate pure red to Rec.709 luminance (0.2126)
	gray := baker.apply_saturation({1, 0, 0}, 0.0)
	testing.expect(t, abs(gray.x - 0.2126) < 1e-4 && abs(gray.y - 0.2126) < 1e-4 && abs(gray.z - 0.2126) < 1e-4, "desaturated red")
}

@(test)
test_config_render_camera_preview :: proc(t: ^testing.T) {
	tmp_root, _ := os.temp_dir(context.temp_allocator)
	tmp_dir, _ := filepath.join({tmp_root, "bear_cam_render_test"}, context.temp_allocator)
	res_dir, _ := filepath.join({tmp_dir, "result"}, context.temp_allocator)
	os.make_directory_all(res_dir)
	defer os.remove_all(tmp_dir)

	write_f :: proc(dir, name, content: string) -> bool {
		p, _ := filepath.join({dir, name}, context.temp_allocator)
		return os.write_entire_file(p, transmute([]u8)content) == nil
	}

	testing.expect(t, write_f(tmp_dir, "uedit.fbx", SAMPLE_UEDIT_FBX), "write uedit.fbx")
	testing.expect(t, write_f(tmp_dir, "lights.fbx", SAMPLE_LIGHTS_FBX), "write lights.fbx")
	testing.expect(t, write_f(tmp_dir, "files.xml", `<inputspecification version="1"><filelist><file>lights.fbx</file><file>uedit.fbx</file></filelist></inputspecification>`), "write files.xml")
	testing.expect(t, write_f(tmp_dir, "config-render.xml", `<ILConfig><GISettings><enableGI>false</enableGI></GISettings><FrameSettings><width>32</width><height>32</height><outputFile>cam_test.tga</outputFile></FrameSettings></ILConfig>`), "write config-render.xml")

	cfg_path, _ := filepath.join({tmp_dir, "config-render.xml"}, context.temp_allocator)
	r := run_job(cfg_path, tmp_dir, res_dir, true)
	testing.expectf(t, r.ok, "camera preview run_job failed: %s", r.error_msg)
	testing.expect_value(t, r.atlases_written, 1)

	out_tga, _ := filepath.join({res_dir, "cam_test.tga"}, context.temp_allocator)
	testing.expect(t, os.exists(out_tga), "missing camera preview TGA")
}

@(test)
test_distributed_worker_claims_and_completes_queued_job :: proc(t: ^testing.T) {
	tmp_base, _ := os.temp_dir(context.temp_allocator)
	queue_dir, _ := filepath.join({tmp_base, "bear_worker_queue_test"}, context.temp_allocator)
	job_dir, _ := filepath.join({queue_dir, "job_0001"}, context.temp_allocator)
	os.remove_all(queue_dir)
	defer os.remove_all(queue_dir)

	testing.expect(t, os.make_directory_all(job_dir) == nil, "mkdir job_dir")
	write_local := proc(dir, name, content: string) -> bool {
		p, _ := filepath.join({dir, name}, context.temp_allocator)
		return os.write_entire_file(p, transmute([]u8)content) == nil
	}
	testing.expect(t, write_local(job_dir, "uedit.fbx", SAMPLE_UEDIT_FBX), "write uedit.fbx")
	testing.expect(t, write_local(job_dir, "lights.fbx", SAMPLE_LIGHTS_FBX), "write lights.fbx")
	testing.expect(t, write_local(job_dir, "files.xml", `<inputspecification version="1"><filelist><file>lights.fbx</file><file>uedit.fbx</file></filelist></inputspecification>`), "write files.xml")
	testing.expect(t, write_local(job_dir, "config-render.xml", `<ILConfig><GISettings><enableGI>false</enableGI></GISettings><FrameSettings><width>16</width><height>16</height><outputFile>worker_cam.tga</outputFile></FrameSettings></ILConfig>`), "write config-render.xml")

	testing.expect(t, submit_queued_job(job_dir, "", false), "submit_queued_job")

	processed, ok := run_worker_once(queue_dir)
	testing.expect(t, processed && ok, "worker should process queued job cleanly")

	// Verify job.xml is Done / 100 and job.lock was released
	jxml_path, _ := filepath.join({job_dir, "job.xml"}, context.temp_allocator)
	jbytes, err := os.read_entire_file(jxml_path, context.temp_allocator)
	testing.expect(t, err == nil, "read job.xml")
	rec := parse_job_xml(string(jbytes))
	testing.expect_value(t, rec.status, Job_Status.Done)
	testing.expect_value(t, rec.progress, 100)

	lock_path, _ := filepath.join({job_dir, "job.lock"}, context.temp_allocator)
	testing.expect(t, !os.exists(lock_path), "job.lock must be released after completion")

	out_tga, _ := filepath.join({job_dir, "result", "worker_cam.tga"}, context.temp_allocator)
	testing.expect(t, os.exists(out_tga), "worker must produce result/worker_cam.tga")
}
