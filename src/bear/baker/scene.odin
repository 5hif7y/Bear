// Scene representation for Bear's independent baking core.
// Covers the concepts observed in docs/spec/03-job-input.md without tying the core
// to any specific host file format.
package baker

import "core:math"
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

// Linear RGB 2D texture (row-major top-down) used for per-texel material maps and IBL domes.
Linear_Texture :: struct {
	width:  int,
	height: int,
	pixels: []Vec3,
}

// Bilinearly samples a Linear_Texture with wrap-around UV coordinates.
sample_texture_bilinear :: proc(tex: Linear_Texture, uv: Vec2) -> Vec3 {
	if tex.width <= 0 || tex.height <= 0 || len(tex.pixels) < tex.width * tex.height {
		return {0, 0, 0}
	}
	u := uv.x - math.floor(uv.x)
	v := uv.y - math.floor(uv.y)
	fx := u * f32(tex.width) - 0.5
	fy := v * f32(tex.height) - 0.5
	x0 := int(math.floor(fx))
	y0 := int(math.floor(fy))
	tx := fx - f32(x0)
	ty := fy - f32(y0)

	ix0 := ((x0 % tex.width) + tex.width) % tex.width
	iy0 := ((y0 % tex.height) + tex.height) % tex.height
	ix1 := (ix0 + 1) % tex.width
	iy1 := (iy0 + 1) % tex.height

	c00 := tex.pixels[iy0 * tex.width + ix0]
	c10 := tex.pixels[iy0 * tex.width + ix1]
	c01 := tex.pixels[iy1 * tex.width + ix0]
	c11 := tex.pixels[iy1 * tex.width + ix1]

	top := c00 * (1.0 - tx) + c10 * tx
	bot := c01 * (1.0 - tx) + c11 * tx
	return top * (1.0 - ty) + bot * ty
}

Material :: struct {
	name:              string,
	diffuse:           Vec3, // linear RGB albedo [0..1] (fallback when diffuse_map is empty)
	emissive:          Vec3, // linear RGB radiance (fallback when emissive_map is empty)
	diffuse_map:       Linear_Texture,
	emissive_map:      Linear_Texture,
	normal_map:        Linear_Texture, // tangent-space normal map in [0..1] RGB
	opacity:           f32,  // [0..1], default 1
	diffuse_gi_boost:  f32,  // default 1
	emissive_gi_scale: f32,  // default 1
	two_sided:         bool,
}

// Perturbs (n, t, b) using a tangent-space normal map if present on `mat`.
apply_normal_map :: proc(n, t, b: Vec3, uv: Vec2, mat: ^Material) -> (out_n, out_t, out_b: Vec3) {
	if mat == nil || len(mat.normal_map.pixels) == 0 {
		return n, t, b
	}
	raw := sample_texture_bilinear(mat.normal_map, uv)
	tn := linalg.normalize0(raw * 2.0 - Vec3{1, 1, 1})
	if linalg.length2(tn) < 1e-6 {
		return n, t, b
	}
	wn := linalg.normalize0(t * tn.x + b * tn.y + n * tn.z)
	if linalg.length2(wn) < 1e-6 {
		return n, t, b
	}
	// Re-orthogonalize tangent basis around perturbed normal (Gram-Schmidt)
	wt := linalg.normalize0(t - wn * linalg.dot(t, wn))
	if linalg.length2(wt) < 1e-6 {
		wt, out_b = orthonormal_basis(wn)
		return wn, wt, out_b
	}
	wb := linalg.normalize0(linalg.cross(wn, wt))
	return wn, wt, wb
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
	name:                 string,
	vertices:             []Vertex,
	indices:              []u32, // triangle list (len % 3 == 0)
	material_index:       int,
	flags:                Render_Flags,
	atlas_region:         Atlas_Region,
	uv_bias:              Vec2, // optional SurfaceTransferTarget UVBias
	uv_scale:             Vec2, // optional SurfaceTransferTarget UVScale ({0,0} treated as {1,1})
	light_links:          []string, // Beast lightLinks (light GUIDs/names)
	light_link_inclusive: bool,     // Beast lightLinkModeInclusive
	has_transfer_source:  bool,     // Beast SurfaceTransferSettings high->low projection
	transfer_source:      int,      // component index of high-poly source mesh
	transfer_max_dist:    f32,      // max projection distance along +/- normal
	bake_vertex:          bool,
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
	IBL,
}

Environment :: struct {
	kind:              Environment_Kind,
	sky_color:         Vec3,
	lower_color:       Vec3,
	gi_intensity:      f32,
	direct_visible:    bool,
	ibl_map:           Linear_Texture,
	ibl_turn_dome_rad: f32,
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
	enable_gi:            bool,
	gi_samples:           int, // hemisphere samples per texel / vertex
	max_bounces:          int, // indirect bounces (1..8)
	shadow_samples:       int, // default direct-light shadow rays per light
	texel_samples:        int, // supersampling per texel (1, 2, 4...)
	ray_bias:             f32, // self-intersection epsilon
	gutter_dilation:      int, // dilation passes in texels around UV islands
	primary_intensity:    f32, // GISettings primaryIntensity (default 1.0)
	secondary_intensity:  f32, // GISettings secondaryIntensity (default 1.0)
	primary_saturation:   f32, // GISettings primarySaturation (default 1.0)
	secondary_saturation: f32, // GISettings secondarySaturation (default 1.0)
	ao_enabled:           bool, // Ambient Occlusion modulation
	ao_samples:           int,  // hemisphere AO rays per bake point
	ao_distance:          f32,  // max AO ray distance (0 = infinite)
	ao_contrast:          f32,  // AO contrast exponent (default 1.0)
	threads:              int,  // 0 = auto (all logical CPU cores), 1 = single-threaded
	seed:                 u64,
}

default_bake_config :: proc() -> Bake_Config {
	return Bake_Config{
		enable_gi            = true,
		gi_samples           = 64,
		max_bounces          = 3,
		shadow_samples       = 4,
		texel_samples        = 1,
		ray_bias             = 1e-3,
		gutter_dilation      = 4,
		primary_intensity    = 1.0,
		secondary_intensity  = 1.0,
		primary_saturation   = 1.0,
		secondary_saturation = 1.0,
		ao_enabled           = false,
		ao_samples           = 16,
		ao_distance          = 0.0,
		ao_contrast          = 1.0,
		seed                 = 0xBEA2_2026_0001,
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
