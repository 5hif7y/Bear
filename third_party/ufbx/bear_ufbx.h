// Flat C wrapper around ufbx for Odin FFI (src/bear/fbx/fbx.odin).
// Extracts triangulated world-space meshes (with LightmapUV/TextureUV and Beast node flags),
// materials, and lights (with Beast user properties from docs/spec/03-job-input.md §3.3).
#ifndef BEAR_UFBX_H
#define BEAR_UFBX_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct Bear_Fbx_Vertex {
	float px, py, pz;
	float nx, ny, nz;
	float tx, ty, tz;
	float bx, by, bz;
	float lm_u, lm_v;
	float tx_u, tx_v;
} Bear_Fbx_Vertex;

typedef struct Bear_Fbx_Mesh {
	const char *name;
	const char *material_name;
	const char *render_stats; // comma-separated Beast render flags if present
	const char *light_links;  // comma/space-separated light GUIDs/names if present
	Bear_Fbx_Vertex *vertices;
	uint32_t vertex_count;
	uint32_t *indices;
	uint32_t index_count;
	uint32_t flags_mask; // bitmask matching baker.Render_Flag
	int32_t light_link_inclusive;
} Bear_Fbx_Mesh;

typedef struct Bear_Fbx_Material {
	const char *name;
	float diffuse[3];
	float emissive[3];
	float opacity;
	float diffuse_gi_boost;
	float emissive_gi_scale;
	int32_t two_sided;
} Bear_Fbx_Material;

// Light kind matches baker.Light_Kind
enum {
	BEAR_LIGHT_POINT       = 0,
	BEAR_LIGHT_SPOT        = 1,
	BEAR_LIGHT_DIRECTIONAL = 2,
	BEAR_LIGHT_AREA        = 3,
};

typedef struct Bear_Fbx_Light {
	const char *name; // often the light GUID
	int32_t kind;
	float pos[3];
	float dir[3];
	float area_u[3];
	float area_v[3];
	float color[3];
	float intensity;
	float direct_scale;
	float indirect_scale;
	float radius;
	int32_t unreal_attenuation;
	float falloff_exponent;
	float shadow_radius;
	float shadow_angle_rad;
	float inner_cone_rad;
	float outer_cone_rad;
	float penumbra_exponent;
	int32_t shadow_samples;
	int32_t is_environment;
	float env_lower_color[3];
	float env_lower_brightness;
} Bear_Fbx_Light;

typedef struct Bear_Fbx_Scene {
	Bear_Fbx_Mesh *meshes;
	uint32_t mesh_count;
	Bear_Fbx_Material *materials;
	uint32_t material_count;
	Bear_Fbx_Light *lights;
	uint32_t light_count;
	char error_msg[256];
} Bear_Fbx_Scene;

Bear_Fbx_Scene *bear_fbx_load_file(const char *path);
void bear_fbx_free(Bear_Fbx_Scene *scene);

#ifdef __cplusplus
}
#endif

#endif
