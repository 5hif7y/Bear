// Flat C wrapper around ufbx for Bear.
#include "bear_ufbx.h"
#include "ufbx.h"

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static char *bear_strdup(const char *s) {
	if (!s) s = "";
	size_t n = strlen(s);
	char *out = (char *)malloc(n + 1);
	if (out) memcpy(out, s, n + 1);
	return out;
}

static float prop_real(const ufbx_props *props, const char *name, float fallback) {
	ufbx_prop *p = ufbx_find_prop(props, name);
	if (!p) return fallback;
	if (p->type == UFBX_PROP_NUMBER || p->type == UFBX_PROP_INTEGER || p->type == UFBX_PROP_BOOLEAN) {
		return (float)p->value_real;
	}
	return fallback;
}

static int32_t prop_bool(const ufbx_props *props, const char *name, int32_t fallback) {
	ufbx_prop *p = ufbx_find_prop(props, name);
	if (!p) return fallback;
	if (p->type == UFBX_PROP_BOOLEAN || p->type == UFBX_PROP_INTEGER || p->type == UFBX_PROP_NUMBER) {
		return p->value_int != 0 || p->value_real != 0.0 ? 1 : 0;
	}
	if (p->type == UFBX_PROP_STRING && p->value_str.data) {
		if (strcmp(p->value_str.data, "true") == 0 || strcmp(p->value_str.data, "1") == 0) return 1;
		if (strcmp(p->value_str.data, "false") == 0 || strcmp(p->value_str.data, "0") == 0) return 0;
	}
	return fallback;
}

static void prop_vec3(const ufbx_props *props, const char *name, float out[3]) {
	ufbx_prop *p = ufbx_find_prop(props, name);
	if (!p) return;
	if (p->type == UFBX_PROP_VECTOR || p->type == UFBX_PROP_COLOR || p->type == UFBX_PROP_COLOR_WITH_ALPHA) {
		out[0] = (float)p->value_vec3.x;
		out[1] = (float)p->value_vec3.y;
		out[2] = (float)p->value_vec3.z;
	}
}

static uint32_t parse_render_flags(const ufbx_props *props, const char *render_stats) {
	uint32_t mask = 0;
	// Bit positions match baker.Render_Flag enum order:
	// 0: Disable_Primary_Visibility, 1: Disable_Cast_Shadows, 2: Disable_Receive_Shadows,
	// 3: Disable_Visible_In_FG, 4: Disable_Cast_GI, 5: Disable_Receive_GI,
	// 6: Disable_Double_Sided, 7: Back_Facing, 8: Disable_Self_Occlusion
	const char *names[9] = {
		"disablePrimaryVisibility",
		"disableCastShadows",
		"disableReceiveShadows",
		"disableVisibleInFG",
		"disableCastGI",
		"disableReceiveGI",
		"disableDoubleSided",
		"backFacing",
		"disableSelfOcclusion",
	};
	for (uint32_t i = 0; i < 9; i++) {
		if (prop_bool(props, names[i], 0)) {
			mask |= (1u << i);
		}
		if (render_stats && strstr(render_stats, names[i]) != NULL) {
			mask |= (1u << i);
		}
	}
	return mask;
}

static ufbx_vec3 norm3(ufbx_vec3 v) {
	double len = sqrt(v.x * v.x + v.y * v.y + v.z * v.z);
	if (len > 1e-12) {
		v.x /= len;
		v.y /= len;
		v.z /= len;
	}
	return v;
}

static const ufbx_uv_set *find_uv_set(const ufbx_mesh *mesh, const char *wanted, size_t fallback_idx) {
	for (size_t i = 0; i < mesh->uv_sets.count; i++) {
		if (mesh->uv_sets.data[i].name.data && strcmp(mesh->uv_sets.data[i].name.data, wanted) == 0) {
			return &mesh->uv_sets.data[i];
		}
	}
	if (fallback_idx < mesh->uv_sets.count) {
		return &mesh->uv_sets.data[fallback_idx];
	}
	if (mesh->uv_sets.count > 0) {
		return &mesh->uv_sets.data[0];
	}
	return NULL;
}

Bear_Fbx_Scene *bear_fbx_load_file(const char *path) {
	Bear_Fbx_Scene *out = (Bear_Fbx_Scene *)calloc(1, sizeof(Bear_Fbx_Scene));
	if (!out) return NULL;

	ufbx_load_opts opts = {0};
	opts.generate_missing_normals = true;
	ufbx_error err = {0};
	ufbx_scene *scene = ufbx_load_file(path, &opts, &err);
	if (!scene) {
		snprintf(out->error_msg, sizeof(out->error_msg), "%s", err.description.data ? err.description.data : "ufbx_load_file failed");
		return out;
	}

	// 1. Materials
	if (scene->materials.count > 0) {
		out->materials = (Bear_Fbx_Material *)calloc(scene->materials.count, sizeof(Bear_Fbx_Material));
		out->material_count = (uint32_t)scene->materials.count;
		for (size_t i = 0; i < scene->materials.count; i++) {
			ufbx_material *m = scene->materials.data[i];
			Bear_Fbx_Material *bm = &out->materials[i];
			bm->name = bear_strdup(m->name.data);
			if (m->fbx.diffuse_color.has_value) {
				bm->diffuse[0] = (float)m->fbx.diffuse_color.value_vec3.x;
				bm->diffuse[1] = (float)m->fbx.diffuse_color.value_vec3.y;
				bm->diffuse[2] = (float)m->fbx.diffuse_color.value_vec3.z;
			} else {
				bm->diffuse[0] = 0.5f; bm->diffuse[1] = 0.5f; bm->diffuse[2] = 0.5f;
			}
			if (m->fbx.emission_color.has_value) {
				bm->emissive[0] = (float)m->fbx.emission_color.value_vec3.x;
				bm->emissive[1] = (float)m->fbx.emission_color.value_vec3.y;
				bm->emissive[2] = (float)m->fbx.emission_color.value_vec3.z;
			}
			bm->opacity = m->fbx.transparency_factor.has_value ? (1.0f - (float)m->fbx.transparency_factor.value_real) : 1.0f;
			bm->diffuse_gi_boost = prop_real(&m->props, "diffuseGIBoost", 1.0f);
			bm->emissive_gi_scale = prop_real(&m->props, "emissiveGIScale", 1.0f);
			bm->two_sided = prop_bool(&m->props, "twoSided", 0);
		}
	}

	// Count mesh nodes and light nodes
	uint32_t mesh_cap = 0;
	uint32_t light_cap = 0;
	for (size_t i = 0; i < scene->nodes.count; i++) {
		ufbx_node *n = scene->nodes.data[i];
		if (n->mesh) mesh_cap++;
		if (n->light) light_cap++;
	}

	if (mesh_cap > 0) {
		out->meshes = (Bear_Fbx_Mesh *)calloc(mesh_cap, sizeof(Bear_Fbx_Mesh));
	}
	if (light_cap > 0) {
		out->lights = (Bear_Fbx_Light *)calloc(light_cap, sizeof(Bear_Fbx_Light));
	}

	// 2. Meshes & Lights
	uint32_t tri_buf_cap = 64;
	uint32_t *tri_buf = (uint32_t *)malloc(tri_buf_cap * sizeof(uint32_t));

	for (size_t ni = 0; ni < scene->nodes.count; ni++) {
		ufbx_node *node = scene->nodes.data[ni];

		if (node->mesh) {
			ufbx_mesh *mesh = node->mesh;
			Bear_Fbx_Mesh *bm = &out->meshes[out->mesh_count++];
			bm->name = bear_strdup(node->name.data);
			if (node->materials.count > 0 && node->materials.data[0]) {
				bm->material_name = bear_strdup(node->materials.data[0]->name.data);
			} else if (mesh->materials.count > 0 && mesh->materials.data[0]) {
				bm->material_name = bear_strdup(mesh->materials.data[0]->name.data);
			} else {
				bm->material_name = bear_strdup("___ilrBoringGray___");
			}

			ufbx_prop *rs_prop = ufbx_find_prop(&node->props, "renderStats");
			const char *rs_str = (rs_prop && rs_prop->type == UFBX_PROP_STRING) ? rs_prop->value_str.data : "";
			bm->render_stats = bear_strdup(rs_str);
			bm->flags_mask = parse_render_flags(&node->props, rs_str);

			ufbx_prop *ll_prop = ufbx_find_prop(&node->props, "lightLinks");
			const char *ll_str = (ll_prop && ll_prop->type == UFBX_PROP_STRING) ? ll_prop->value_str.data : "";
			bm->light_links = bear_strdup(ll_str);
			bm->light_link_inclusive = prop_bool(&node->props, "lightLinkModeInclusive", 0);

			// Total triangle indices needed
			uint32_t total_tris = (uint32_t)mesh->num_triangles;
			if (total_tris == 0) continue;

			bm->vertices = (Bear_Fbx_Vertex *)calloc(total_tris * 3, sizeof(Bear_Fbx_Vertex));
			bm->indices = (uint32_t *)malloc(total_tris * 3 * sizeof(uint32_t));

			const ufbx_uv_set *lm_uv = find_uv_set(mesh, "LightmapUV", 1);
			const ufbx_uv_set *tx_uv = find_uv_set(mesh, "TextureUV", 0);

			ufbx_matrix g2w = node->geometry_to_world;
			ufbx_matrix n2w = ufbx_matrix_for_normals(&g2w);

			uint32_t v_cursor = 0;
			for (size_t fi = 0; fi < mesh->faces.count; fi++) {
				ufbx_face face = mesh->faces.data[fi];
				if (face.num_indices < 3) continue;
				uint32_t need = (face.num_indices - 2) * 3;
				if (need > tri_buf_cap) {
					tri_buf_cap = need * 2;
					tri_buf = (uint32_t *)realloc(tri_buf, tri_buf_cap * sizeof(uint32_t));
				}
				size_t n_tris = ufbx_triangulate_face(tri_buf, tri_buf_cap, mesh, face);
				for (size_t ti = 0; ti < n_tris * 3; ti++) {
					uint32_t idx = tri_buf[ti];
					Bear_Fbx_Vertex *v = &bm->vertices[v_cursor];

					ufbx_vec3 p = ufbx_transform_position(&g2w, ufbx_get_vertex_vec3(&mesh->vertex_position, idx));
					v->px = (float)p.x; v->py = (float)p.y; v->pz = (float)p.z;

					if (mesh->vertex_normal.exists) {
						ufbx_vec3 n = norm3(ufbx_transform_direction(&n2w, ufbx_get_vertex_vec3(&mesh->vertex_normal, idx)));
						v->nx = (float)n.x; v->ny = (float)n.y; v->nz = (float)n.z;
					} else {
						v->nz = 1.0f;
					}

					if (mesh->vertex_tangent.exists) {
						ufbx_vec3 t = norm3(ufbx_transform_direction(&n2w, ufbx_get_vertex_vec3(&mesh->vertex_tangent, idx)));
						v->tx = (float)t.x; v->ty = (float)t.y; v->tz = (float)t.z;
					}
					if (mesh->vertex_bitangent.exists) {
						ufbx_vec3 b = norm3(ufbx_transform_direction(&n2w, ufbx_get_vertex_vec3(&mesh->vertex_bitangent, idx)));
						v->bx = (float)b.x; v->by = (float)b.y; v->bz = (float)b.z;
					}

					if (lm_uv && lm_uv->vertex_uv.exists) {
						ufbx_vec2 uv = ufbx_get_vertex_vec2(&lm_uv->vertex_uv, idx);
						v->lm_u = (float)uv.x; v->lm_v = (float)uv.y;
					}
					if (tx_uv && tx_uv->vertex_uv.exists) {
						ufbx_vec2 uv = ufbx_get_vertex_vec2(&tx_uv->vertex_uv, idx);
						v->tx_u = (float)uv.x; v->tx_v = (float)uv.y;
					}

					bm->indices[v_cursor] = v_cursor;
					v_cursor++;
				}
			}
			bm->vertex_count = v_cursor;
			bm->index_count = v_cursor;
		}

		if (node->light) {
			ufbx_light *l = node->light;
			Bear_Fbx_Light *bl = &out->lights[out->light_count++];
			bl->name = bear_strdup(node->name.data);

			switch (l->type) {
			case UFBX_LIGHT_POINT:       bl->kind = BEAR_LIGHT_POINT; break;
			case UFBX_LIGHT_SPOT:        bl->kind = BEAR_LIGHT_SPOT; break;
			case UFBX_LIGHT_DIRECTIONAL: bl->kind = BEAR_LIGHT_DIRECTIONAL; break;
			case UFBX_LIGHT_AREA:        bl->kind = BEAR_LIGHT_AREA; break;
			default:                     bl->kind = BEAR_LIGHT_POINT; break;
			}
			if (prop_bool(&node->props, "isAreaLight", 0) || prop_bool(&l->props, "isAreaLight", 0)) {
				bl->kind = BEAR_LIGHT_AREA;
			}

			ufbx_vec3 wp = ufbx_transform_position(&node->node_to_world, (ufbx_vec3){0, 0, 0});
			ufbx_vec3 wd = norm3(ufbx_transform_direction(&node->node_to_world, l->local_direction));
			bl->pos[0] = (float)wp.x; bl->pos[1] = (float)wp.y; bl->pos[2] = (float)wp.z;
			bl->dir[0] = (float)wd.x; bl->dir[1] = (float)wd.y; bl->dir[2] = (float)wd.z;

			if (bl->kind == BEAR_LIGHT_AREA) {
				ufbx_vec3 wu = ufbx_transform_direction(&node->node_to_world, (ufbx_vec3){1, 0, 0});
				ufbx_vec3 wv = ufbx_transform_direction(&node->node_to_world, (ufbx_vec3){0, 0, 1});
				float aw = prop_real(&node->props, "areaLightWidth", prop_real(&l->props, "areaLightWidth", 0.0f));
				float ah = prop_real(&node->props, "areaLightHeight", prop_real(&l->props, "areaLightHeight", 0.0f));
				if (aw > 0.0f && ah > 0.0f) {
					wu = norm3(wu);
					wv = norm3(wv);
					bl->area_u[0] = (float)wu.x * (0.5f * aw);
					bl->area_u[1] = (float)wu.y * (0.5f * aw);
					bl->area_u[2] = (float)wu.z * (0.5f * aw);
					bl->area_v[0] = (float)wv.x * (0.5f * ah);
					bl->area_v[1] = (float)wv.y * (0.5f * ah);
					bl->area_v[2] = (float)wv.z * (0.5f * ah);
				} else {
					bl->area_u[0] = (float)wu.x * 0.5f;
					bl->area_u[1] = (float)wu.y * 0.5f;
					bl->area_u[2] = (float)wu.z * 0.5f;
					bl->area_v[0] = (float)wv.x * 0.5f;
					bl->area_v[1] = (float)wv.y * 0.5f;
					bl->area_v[2] = (float)wv.z * 0.5f;
				}
			}

			bl->color[0] = (float)l->color.x;
			bl->color[1] = (float)l->color.y;
			bl->color[2] = (float)l->color.z;
			// ufbx divides FBX Light Intensity by 100.0 (FBX percentage convention),
			// whereas Beast/UE3 exports raw Brightness directly into FBX Intensity.
			bl->intensity = (float)(l->intensity * 100.0);

			bl->direct_scale = prop_real(&node->props, "directLightScale", prop_real(&l->props, "directLightScale", 1.0f));
			bl->indirect_scale = prop_real(&node->props, "indirectLightScale", prop_real(&l->props, "indirectLightScale", 1.0f));
			bl->radius = prop_real(&node->props, "cutoff", prop_real(&l->props, "cutoff", 0.0f));
			bl->unreal_attenuation = prop_bool(&node->props, "unrealAttenuation", prop_bool(&l->props, "unrealAttenuation", 0));
			bl->falloff_exponent = prop_real(&node->props, "customFalloffExponent", prop_real(&l->props, "customFalloffExponent", 2.0f));
			bl->shadow_samples = (int32_t)prop_real(&node->props, "shadowSamples", prop_real(&l->props, "shadowSamples", 4.0f));

			float deg2rad = 3.14159265358979323846f / 180.0f;
			bl->inner_cone_rad = (float)l->inner_angle * deg2rad * 0.5f;
			bl->outer_cone_rad = (float)l->outer_angle * deg2rad * 0.5f;
			bl->penumbra_exponent = prop_real(&node->props, "spotLightPenumbraExponent", 1.0f);

			if (bl->kind == BEAR_LIGHT_SPOT) {
				bl->shadow_radius = prop_real(&node->props, "spotLightShadowRadius", 0.0f);
			} else if (bl->kind == BEAR_LIGHT_POINT) {
				bl->shadow_radius = prop_real(&node->props, "pointLightShadowRadius", 0.0f);
			} else if (bl->kind == BEAR_LIGHT_DIRECTIONAL) {
				bl->shadow_angle_rad = prop_real(&node->props, "directionalLightShadowAngle", 0.0f) * deg2rad;
			}

			bl->is_environment = prop_bool(&node->props, "isEnvironmentLight", prop_bool(&l->props, "isEnvironmentLight", 0));
			prop_vec3(&node->props, "environmentLightLowerColor", bl->env_lower_color);
			bl->env_lower_brightness = prop_real(&node->props, "environmentLightLowerBrightness", 1.0f);
		}
	}

	free(tri_buf);
	ufbx_free_scene(scene);
	return out;
}

void bear_fbx_free(Bear_Fbx_Scene *scene) {
	if (!scene) return;
	for (uint32_t i = 0; i < scene->mesh_count; i++) {
		free((void *)scene->meshes[i].name);
		free((void *)scene->meshes[i].material_name);
		free((void *)scene->meshes[i].render_stats);
		free((void *)scene->meshes[i].light_links);
		free(scene->meshes[i].vertices);
		free(scene->meshes[i].indices);
	}
	free(scene->meshes);

	for (uint32_t i = 0; i < scene->material_count; i++) {
		free((void *)scene->materials[i].name);
	}
	free(scene->materials);

	for (uint32_t i = 0; i < scene->light_count; i++) {
		free((void *)scene->lights[i].name);
	}
	free(scene->lights);

	free(scene);
}
