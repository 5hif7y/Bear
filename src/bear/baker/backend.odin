// Backend interface for Bear's baking engine (Odin equivalent of an IRenderer interface).
// Decouples the Beast job adapter and scene model from the compute implementation so
// CPU (default, works with any DirectX 9.0c / UE3 host), Vulkan, or future GPU backends
// can be swapped without touching the host contract.
package baker

Backend_Kind :: enum {
	CPU,
	Vulkan, // deferred: focus is replacing Beast for DirectX 9.0c / UE3 576 first
}

// Virtual table implemented by every baking backend.
Backend_VTable :: struct {
	name:           proc(impl: rawptr) -> string,
	kind:           proc(impl: rawptr) -> Backend_Kind,
	bake_atlases:   proc(impl: rawptr, scene: ^Scene, cfg: ^Bake_Config) -> []Atlas_Output,
	bake_vertices:  proc(impl: rawptr, scene: ^Scene, cfg: ^Bake_Config) -> [dynamic]Vertex_Bake_Output,
	bake_shadow:    proc(impl: rawptr, scene: ^Scene, comp_idx, light_idx, w, h: int, name: string, cfg: ^Bake_Config) -> Shadow_Map_Output,
	bake_probes:    proc(impl: rawptr, scene: ^Scene, positions: []Vec3, cfg: ^Bake_Config) -> []SH3_RGB,
	destroy:        proc(impl: rawptr),
}

// Polymorphic handle to any baking backend.
Baker_Backend :: struct {
	impl:   rawptr,
	vtable: ^Backend_VTable,
}

backend_name :: proc(b: Baker_Backend) -> string {
	return b.vtable.name(b.impl)
}

backend_kind :: proc(b: Baker_Backend) -> Backend_Kind {
	return b.vtable.kind(b.impl)
}

backend_bake_atlases :: proc(b: Baker_Backend, scene: ^Scene, cfg: ^Bake_Config) -> []Atlas_Output {
	return b.vtable.bake_atlases(b.impl, scene, cfg)
}

backend_bake_vertices :: proc(b: Baker_Backend, scene: ^Scene, cfg: ^Bake_Config) -> [dynamic]Vertex_Bake_Output {
	return b.vtable.bake_vertices(b.impl, scene, cfg)
}

backend_bake_shadow :: proc(
	b: Baker_Backend,
	scene: ^Scene,
	comp_idx, light_idx, w, h: int,
	name: string,
	cfg: ^Bake_Config,
) -> Shadow_Map_Output {
	return b.vtable.bake_shadow(b.impl, scene, comp_idx, light_idx, w, h, name, cfg)
}

backend_bake_probes :: proc(b: Baker_Backend, scene: ^Scene, positions: []Vec3, cfg: ^Bake_Config) -> []SH3_RGB {
	return b.vtable.bake_probes(b.impl, scene, positions, cfg)
}

backend_destroy :: proc(b: ^Baker_Backend) {
	if b.vtable != nil && b.vtable.destroy != nil {
		b.vtable.destroy(b.impl)
	}
	b.impl = nil
	b.vtable = nil
}

// --- Built-in CPU Backend ---

CPU_Backend_State :: struct {
	// Reserved for future cached acceleration structures or thread-pool reuse.
	jobs_completed: int,
}

@(private = "file")
cpu_name :: proc(_: rawptr) -> string {
	return "CPU-SAH-PathTracer"
}

@(private = "file")
cpu_kind :: proc(_: rawptr) -> Backend_Kind {
	return .CPU
}

@(private = "file")
cpu_bake_atlases :: proc(impl: rawptr, scene: ^Scene, cfg: ^Bake_Config) -> []Atlas_Output {
	state := (^CPU_Backend_State)(impl)
	bvh := bvh_build(scene)
	defer bvh_destroy(&bvh)
	state.jobs_completed += 1
	return bake_atlases(scene, &bvh, cfg)
}

@(private = "file")
cpu_bake_vertices :: proc(impl: rawptr, scene: ^Scene, cfg: ^Bake_Config) -> [dynamic]Vertex_Bake_Output {
	state := (^CPU_Backend_State)(impl)
	bvh := bvh_build(scene)
	defer bvh_destroy(&bvh)
	state.jobs_completed += 1
	return bake_vertices(scene, &bvh, cfg)
}

@(private = "file")
cpu_bake_shadow :: proc(
	impl: rawptr,
	scene: ^Scene,
	comp_idx, light_idx, w, h: int,
	name: string,
	cfg: ^Bake_Config,
) -> Shadow_Map_Output {
	state := (^CPU_Backend_State)(impl)
	bvh := bvh_build(scene)
	defer bvh_destroy(&bvh)
	state.jobs_completed += 1
	return bake_shadow_map_texture(scene, &bvh, comp_idx, light_idx, w, h, name, cfg)
}

@(private = "file")
cpu_bake_probes :: proc(impl: rawptr, scene: ^Scene, positions: []Vec3, cfg: ^Bake_Config) -> []SH3_RGB {
	state := (^CPU_Backend_State)(impl)
	bvh := bvh_build(scene)
	defer bvh_destroy(&bvh)
	state.jobs_completed += 1
	return bake_probe_grid(scene, &bvh, positions, cfg)
}

@(private = "file")
cpu_destroy :: proc(impl: rawptr) {
	if impl != nil {
		free(impl)
	}
}

@(rodata)
CPU_BACKEND_VTABLE := Backend_VTable{
	name          = cpu_name,
	kind          = cpu_kind,
	bake_atlases  = cpu_bake_atlases,
	bake_vertices = cpu_bake_vertices,
	bake_shadow   = cpu_bake_shadow,
	bake_probes   = cpu_bake_probes,
	destroy       = cpu_destroy,
}

create_cpu_backend :: proc() -> Baker_Backend {
	state := new(CPU_Backend_State)
	return Baker_Backend{
		impl   = state,
		vtable = &CPU_BACKEND_VTABLE,
	}
}
