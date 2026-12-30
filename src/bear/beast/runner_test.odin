package beast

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
	r := run_job(cfg_path, tmp_dir, res_dir)
	testing.expectf(t, r.ok, "run_job failed: %s", r.error_msg)
	testing.expect_value(t, r.atlases_written, 1)

	// Verify all 4 DDS, 4 TGA, and _tpRnm.xml exist
	for name in ([9]string{
		"out_testmap.LightMapTexture2D_0_tpRnm 0.dds",
		"out_testmap.LightMapTexture2D_0_tpRnm 1.dds",
		"out_testmap.LightMapTexture2D_0_tpRnm 2.dds",
		"out_testmap.LightMapTexture2D_0_tpRnm 3.dds",
		"out_testmap.LightMapTexture2D_0_tpRnm 0.tga",
		"out_testmap.LightMapTexture2D_0_tpRnm 1.tga",
		"out_testmap.LightMapTexture2D_0_tpRnm 2.tga",
		"out_testmap.LightMapTexture2D_0_tpRnm 3.tga",
		"out_testmap.LightMapTexture2D_0_tpRnm.xml",
	}) {
		p, _ := filepath.join({res_dir, name}, context.temp_allocator)
		testing.expectf(t, os.exists(p), "missing expected output: %s", name)
	}
}
