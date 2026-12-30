// Synthetic Cornell-box test scene (clean-room self-made geometry for unit tests and --demo).
package baker

import "core:math/linalg"

@(private = "file")
make_quad_component :: proc(
	name: string,
	p0, p1, p2, p3: Vec3,
	normal: Vec3,
	mat_idx: int,
	region: Atlas_Region,
) -> Mesh_Component {
	n := linalg.normalize0(normal)
	t, b := orthonormal_basis(n)

	verts := make([]Vertex, 4)
	verts[0] = Vertex{position = p0, normal = n, tangent = t, bitangent = b, lightmap_uv = {0.05, 0.05}, texture_uv = {0, 0}}
	verts[1] = Vertex{position = p1, normal = n, tangent = t, bitangent = b, lightmap_uv = {0.95, 0.05}, texture_uv = {1, 0}}
	verts[2] = Vertex{position = p2, normal = n, tangent = t, bitangent = b, lightmap_uv = {0.95, 0.95}, texture_uv = {1, 1}}
	verts[3] = Vertex{position = p3, normal = n, tangent = t, bitangent = b, lightmap_uv = {0.05, 0.95}, texture_uv = {0, 1}}

	indices := make([]u32, 6)
	indices[0] = 0; indices[1] = 1; indices[2] = 2
	indices[3] = 0; indices[4] = 2; indices[5] = 3

	return Mesh_Component{
		name           = name,
		vertices       = verts,
		indices        = indices,
		material_index = mat_idx,
		atlas_region   = region,
	}
}

// Creates a synthetic 2x2x2 Cornell box centered at (0, 0, 1) (Z-up, like UE3):
//   X in [-1, 1] (left red wall at X=-1, right green wall at X=+1)
//   Y in [-1, 1] (back wall at Y=+1)
//   Z in [ 0, 2] (floor at Z=0, ceiling at Z=2)
// Includes a floating/raised white occluder slab above the floor center to cast a clear shadow.
make_cornell_box_scene :: proc(tile_size: int) -> Scene {
	mats := make([]Material, 4)
	mats[0] = default_material("White", {0.75, 0.75, 0.75})
	mats[1] = default_material("Red",   {0.80, 0.10, 0.08})
	mats[2] = default_material("Green", {0.10, 0.75, 0.12})
	mats[3] = default_material("Block", {0.70, 0.70, 0.70})

	// 3x2 grid of non-overlapping component regions inside one atlas texture.
	atlases := make([]Atlas_Desc, 1)
	atlases[0] = Atlas_Desc{
		name   = "cornell.LightMapTexture2D_0",
		width  = tile_size * 3,
		height = tile_size * 2,
	}

	reg :: proc(col, row, ts: int) -> Atlas_Region {
		return Atlas_Region{
			atlas_index = 0,
			x0          = col * ts,
			y0          = row * ts,
			x1          = (col + 1) * ts,
			y1          = (row + 1) * ts,
		}
	}

	comps := make([]Mesh_Component, 6)
	// 0: Floor (Z = 0, normal +Z)
	comps[0] = make_quad_component(
		"Floor",
		{-1, -1, 0}, {1, -1, 0}, {1, 1, 0}, {-1, 1, 0},
		{0, 0, 1},
		0,
		reg(0, 0, tile_size),
	)
	// 1: Ceiling (Z = 2, normal -Z)
	comps[1] = make_quad_component(
		"Ceiling",
		{-1, 1, 2}, {1, 1, 2}, {1, -1, 2}, {-1, -1, 2},
		{0, 0, -1},
		0,
		reg(1, 0, tile_size),
	)
	// 2: Back wall (Y = +1, normal -Y)
	comps[2] = make_quad_component(
		"BackWall",
		{-1, 1, 0}, {1, 1, 0}, {1, 1, 2}, {-1, 1, 2},
		{0, -1, 0},
		0,
		reg(2, 0, tile_size),
	)
	// 3: Left red wall (X = -1, normal +X)
	comps[3] = make_quad_component(
		"LeftRedWall",
		{-1, -1, 0}, {-1, 1, 0}, {-1, 1, 2}, {-1, -1, 2},
		{1, 0, 0},
		1,
		reg(0, 1, tile_size),
	)
	// 4: Right green wall (X = +1, normal -X)
	comps[4] = make_quad_component(
		"RightGreenWall",
		{1, 1, 0}, {1, -1, 0}, {1, -1, 2}, {1, 1, 2},
		{-1, 0, 0},
		2,
		reg(1, 1, tile_size),
	)
	// 5: Horizontal occluder plate at Z = 0.6 over center (casts shadow onto floor center)
	comps[5] = make_quad_component(
		"OccluderTop",
		{-0.35, -0.35, 0.6}, {0.35, -0.35, 0.6}, {0.35, 0.35, 0.6}, {-0.35, 0.35, 0.6},
		{0, 0, 1},
		3,
		reg(2, 1, tile_size),
	)

	lights := make([]Light, 1)
	lights[0] = Light{
		guid               = "00000000-0000-0000-0000-000000000001",
		kind               = .Point,
		position           = {0.0, 0.0, 1.85},
		color              = {1.0, 0.98, 0.92},
		intensity          = 4.0,
		direct_scale       = 1.0,
		indirect_scale     = 1.0,
		radius             = 6.0,
		unreal_attenuation = true,
		falloff_exponent   = 2.0,
		shadow_radius      = 0.08,
		shadow_samples     = 4,
	}

	return Scene{
		materials  = mats,
		components = comps,
		lights     = lights,
		atlases    = atlases,
	}
}

destroy_cornell_box_scene :: proc(s: ^Scene) {
	for c in s.components {
		delete(c.vertices)
		delete(c.indices)
	}
	delete(s.components)
	delete(s.materials)
	delete(s.lights)
	delete(s.atlases)
}
