// Scene representation for Bear's independent baking core.
// Covers the concepts observed in docs/spec/03-job-input.md without tying the core
// to any specific host file format.
package baker

import "core:math/linalg"

Render_Flag :: enum u32 {
	Disable_Primary_Visibility,
	Disable_Cast_Shadows,
	Disable_Receive_Shadows,
	Disable_Visible_In_FG,
	Disable_Cast_GI,
	Disable_Receive_GI,
	Disable_Double_Sided,
	Back_Facing,
	Disable_Self_Occlusion,
}

Render_Flags :: bit_set[Render_Flag; u32]

Material :: struct {
	name:              string,
	diffuse:           Vec3, // linear RGB albedo [0..1]
	emissive:          Vec3, // linear RGB radiance
	opacity:           f32,  // [0..1], default 1
	diffuse_gi_boost:  f32,  // default 1
	emissive_gi_scale: f32,  // default 1
	two_sided:         bool,
}

default_material :: proc(name: string, diffuse: Vec3) -> Material {
	return Material{
		name              = name,
		diffuse           = diffuse,
		emissive          = {0, 0, 0},
		opacity           = 1.0,
		diffuse_gi_boost  = 1.0,
		emissive_gi_scale = 1.0,
		two_sided         = false,
	}
}

Vertex :: struct {
	position:    Vec3,
	normal:      Vec3,
	tangent:     Vec3,
	bitangent:   Vec3,
	lightmap_uv: Vec2,
	texture_uv:  Vec2,
}

// Region of a lightmap atlas texture assigned to a single mesh component.
// Coordinates are pixel bounds [x0, x1) x [y0, y1) inside the atlas texture.
Atlas_Region :: struct {
	atlas_index: int,
	x0, y0:      int,
	x1, y1:      int,
}

Mesh_Component :: struct {
	name:           string,
	vertices:       []Vertex,
	indices:        []u32, // triangle list (len % 3 == 0)
	material_index: int,
	flags:          Render_Flags,
	atlas_region:   Atlas_Region,
	bake_vertex:    bool,
}

Light_Kind :: enum {
	Point,
	Spot,
	Directional,
	Area,
}

Light :: struct {
	guid:                string,
	kind:                Light_Kind,
	position:            Vec3,
	direction:           Vec3, // unit vector pointing where the light shines
	color:               Vec3, // linear RGB
	intensity:           f32,
	direct_scale:        f32,  // default 1
	indirect_scale:      f32,  // default 1
	radius:              f32,  // attenuation radius / cutoff distance (0 = infinite)
	unreal_attenuation:  bool, // UE3 smooth radial falloff: pow(clamp(1 - (d/R)^2, 0, 1), exp)
	falloff_exponent:    f32,  // default 2
	// Soft shadows
	shadow_radius:       f32,  // point/spot source radius
	shadow_angle_rad:    f32,  // directional light angular radius in radians
	// Spot cone (radians)
	inner_cone_rad:      f32,
	outer_cone_rad:      f32,
	penumbra_exponent:   f32,
	// Area light rectangle half-extents (in plane orthogonal to direction)
	area_u:              Vec3,
	area_v:              Vec3,
	shadow_samples:      int,
}

Environment_Kind :: enum {
	None,
	Sky_Light,
}

Environment :: struct {
	kind:           Environment_Kind,
	sky_color:      Vec3,
	lower_color:    Vec3,
	gi_intensity:   f32,
	direct_visible: bool,
}

Atlas_Desc :: struct {
	name:   string, // e.g. "arena01.LightMapTexture2D_0"
	width:  int,
	height: int,
}

Scene :: struct {
	materials:   []Material,
	components:  []Mesh_Component,
	lights:      []Light,
	atlases:     []Atlas_Desc,
	environment: Environment,
}

Bake_Config :: struct {
	enable_gi:       bool,
	gi_samples:      int, // hemisphere samples per texel / vertex
	max_bounces:     int, // indirect bounces (1..8)
	shadow_samples:  int, // default direct-light shadow rays per light
	texel_samples:   int, // supersampling per texel (1, 2, 4...)
	ray_bias:        f32, // self-intersection epsilon
	gutter_dilation: int, // dilation passes in texels around UV islands
	threads:         int, // 0 = auto (all logical CPU cores), 1 = single-threaded
	seed:            u64,
}

default_bake_config :: proc() -> Bake_Config {
	return Bake_Config{
		enable_gi       = true,
		gi_samples      = 64,
		max_bounces     = 3,
		shadow_samples  = 4,
		texel_samples   = 1,
		ray_bias        = 1e-3,
		gutter_dilation = 4,
		seed            = 0xBEA2_2026_0001,
	}
}

// Builds an orthonormal tangent basis (T, B, N) from a surface normal when a mesh
// does not supply explicit tangents.
orthonormal_basis :: proc(n: Vec3) -> (t: Vec3, b: Vec3) {
	nn := linalg.normalize0(n)
	up := Vec3{0, 0, 1} if abs(nn.z) < 0.999 else Vec3{1, 0, 0}
	t = linalg.normalize0(linalg.cross(up, nn))
	b = linalg.cross(nn, t)
	return t, b
}

// Helper: populates tangent/bitangent on vertices that have zero tangents.
ensure_vertex_tangents :: proc(verts: []Vertex) {
	for &v in verts {
		v.normal = linalg.normalize0(v.normal)
		if linalg.length2(v.tangent) < 1e-6 || linalg.length2(v.bitangent) < 1e-6 {
			v.tangent, v.bitangent = orthonormal_basis(v.normal)
		} else {
			v.tangent = linalg.normalize0(v.tangent)
			v.bitangent = linalg.normalize0(v.bitangent)
		}
	}
}
