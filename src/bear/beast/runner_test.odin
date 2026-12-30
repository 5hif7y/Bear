package beast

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
