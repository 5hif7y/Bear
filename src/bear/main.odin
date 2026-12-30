// Bear: an open replacement for the Beast lighting baker's job interface.
// See docs/spec/.
package bear

import "baker"
import "beast"
import "core:fmt"
import "core:os"
import "core:strings"

VERSION :: "0.2.0-dev"

// Exit codes. See docs/spec/02-invocation.md.
// The host reads 0x20000000 + n as "renderer error n", and 0x20000001 as a licence
// failure. Bear has no licence, so n = 1 is never used.
RENDERER_ERROR_BASE :: 0x2000_0000

Error :: enum u32 {
	None            = 0,
	// 1 is reserved: the host treats it as "no valid licence".
	Not_Implemented = 2,
	Bad_Arguments   = 3,
	Missing_Input   = 4,
	Write_Failed    = 5,
}

exit_code :: proc(e: Error) -> int {
	if e == .None do return 0
	return int(RENDERER_ERROR_BASE + u32(e))
}

Priority :: enum {
	Normal,
	Low,
	High,
}

// Invocation holds the six arguments the host passes (docs/spec/02-invocation.md).
// Arguments a to d are kept raw and also classified heuristically (open question #3).
Invocation :: struct {
	raw:      [4]string, // a, b, c, d: three job paths and the renderer executable name
	resolved: beast.Resolved_Args,
	priority: Priority,  // e: l / n / h
	flag:     bool,      // f: true / false, meaning unknown (open question #8)
}

parse_invocation :: proc(args: []string) -> (inv: Invocation, ok: bool) {
	if len(args) != 6 do return {}, false
	for i in 0 ..< 4 do inv.raw[i] = args[i]
	inv.resolved = beast.resolve_raw_args(inv.raw)
	switch args[4] {
	case "l": inv.priority = .Low
	case "n": inv.priority = .Normal
	case "h": inv.priority = .High
	case: return {}, false
	}
	switch strings.to_lower(args[5], context.temp_allocator) {
	case "true":  inv.flag = true
	case "false": inv.flag = false
	case: return {}, false
	}
	return inv, true
}

run_demo_bake :: proc(out_dir: string) -> Error {
	if !os.exists(out_dir) {
		if os.make_directory_all(out_dir) != nil {
			fmt.eprintfln("bear: failed to create output directory %q", out_dir)
			return .Write_Failed
		}
	}

	scene := baker.make_cornell_box_scene(64)
	defer baker.destroy_cornell_box_scene(&scene)

	backend := baker.create_cpu_backend()
	defer baker.backend_destroy(&backend)

	cfg := baker.default_bake_config()
	cfg.gi_samples = 64
	cfg.max_bounces = 3
	cfg.shadow_samples = 4

	atlases := baker.backend_bake_atlases(backend, &scene, &cfg)
	defer {
		for &a in atlases do baker.atlas_output_destroy(&a)
		delete(atlases)
	}

	for &a in atlases {
		if !baker.write_atlas_outputs(out_dir, &a, .TGA, true) {
			fmt.eprintfln("bear: failed writing TGA/PFM outputs for %q", a.name)
			return .Write_Failed
		}
		if !baker.write_atlas_outputs(out_dir, &a, .DDS, false) {
			fmt.eprintfln("bear: failed writing DDS outputs for %q", a.name)
			return .Write_Failed
		}
		if !beast.write_rnm_scales_xml(out_dir, &a) {
			fmt.eprintfln("bear: failed writing scales XML for %q", a.name)
			return .Write_Failed
		}
	}

	fmt.printfln("bear %s: baked synthetic Cornell box (%d atlas) -> %s", VERSION, len(atlases), out_dir)
	return .None
}

main :: proc() {
	args := os.args[1:]
	if len(args) == 1 && (args[0] == "--version" || args[0] == "-v") {
		fmt.println("bear", VERSION)
		return
	}
	if len(args) == 2 && args[0] == "--demo" {
		err := run_demo_bake(args[1])
		os.exit(exit_code(err))
	}

	inv, ok := parse_invocation(args)
	if !ok {
		fmt.eprintln("bear: expected 6 arguments: <a> <b> <c> <d> <l|n|h> <true|false> (see docs/spec/02-invocation.md)")
		fmt.eprintln("      or: bear --demo <output_dir>")
		os.exit(exit_code(.Bad_Arguments))
	}

	fmt.eprintfln("bear %s: received job config=%q exe=%q priority=%v", VERSION, inv.resolved.config_xml, inv.resolved.renderer_exe, inv.priority)
	if inv.resolved.config_xml == "" || !os.exists(inv.resolved.config_xml) {
		fmt.eprintfln("bear: config file not found: %s", inv.resolved.config_xml)
		os.exit(exit_code(.Missing_Input))
	}

	job_dir := inv.resolved.dirs[0] if inv.resolved.dir_count >= 1 else ""
	result_dir := inv.resolved.dirs[1] if inv.resolved.dir_count >= 2 else ""
	res := beast.run_job(inv.resolved.config_xml, job_dir, result_dir)
	if !res.ok {
		fmt.eprintfln("bear: job failed: %s", res.error_msg)
		os.exit(exit_code(.Missing_Input))
	}
	fmt.printfln("bear %s: completed job (%d atlas(es) written)", VERSION, res.atlases_written)
	os.exit(exit_code(.None))
}
