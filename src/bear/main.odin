// Bear: an open replacement for the Beast lighting baker's job interface.
// See docs/spec/.
package bear

import "baker"
import "beast"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import win32 "core:sys/windows"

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

// Invocation holds the six arguments the host passes (docs/spec/02-invocation.md):
//   host order:    <job_dir> <bin_dir> <thebeast[-64].exe> <l|n|h> <files.xml> <true|false>
//   direct config: <job_dir> <result_dir> <thebeast[-64].exe> <config-*.xml> <l|n|h> <true|false>
Invocation :: struct {
	raw:      [4]string, // non-priority/non-flag arguments
	resolved: beast.Resolved_Args,
	priority: Priority,  // l / n / h
	use_dds:  bool,      // f: true (.dds) / false (.tga)
}

@(private = "file")
parse_priority :: proc(s: string) -> (Priority, bool) {
	switch s {
	case "l": return .Low, true
	case "n": return .Normal, true
	case "h": return .High, true
	}
	return .Normal, false
}

parse_invocation :: proc(args: []string) -> (inv: Invocation, ok: bool) {
	if len(args) != 6 do return {}, false
	// Check host order first: priority at args[3]
	if prio, pok := parse_priority(args[3]); pok {
		inv.priority = prio
		inv.raw = {args[0], args[1], args[2], args[4]}
	} else if prio2, pok2 := parse_priority(args[4]); pok2 {
		// Backward-compatible direct-config order: priority at args[4]
		inv.priority = prio2
		inv.raw = {args[0], args[1], args[2], args[3]}
	} else {
		return {}, false
	}
	inv.resolved = beast.resolve_raw_args(inv.raw)
	switch strings.to_lower(args[5], context.temp_allocator) {
	case "true":  inv.use_dds = true
	case "false": inv.use_dds = false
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

when ODIN_OS == .Windows {
	foreign import kernel32 "system:Kernel32.lib"
	@(default_calling_convention = "system")
	foreign kernel32 {
		SetPriorityClass :: proc(hProcess: win32.HANDLE, dwPriorityClass: win32.DWORD) -> win32.BOOL ---
	}
}

@(private = "file")
apply_process_priority :: proc(p: Priority) {
	when ODIN_OS == .Windows {
		cls: win32.DWORD = win32.NORMAL_PRIORITY_CLASS
		switch p {
		case .Low:    cls = win32.BELOW_NORMAL_PRIORITY_CLASS
		case .Normal: cls = win32.NORMAL_PRIORITY_CLASS
		case .High:   cls = win32.ABOVE_NORMAL_PRIORITY_CLASS
		}
		SetPriorityClass(win32.GetCurrentProcess(), cls)
	}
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

	distributed := false
	if len(args) >= 1 && args[0] == "--distributed" {
		distributed = true
		args = args[1:]
	}

	inv, ok := parse_invocation(args)
	if !ok {
		fmt.eprintln("bear: expected 6 arguments: [--distributed] <job_dir> <bin_dir> <exe> <l|n|h> <files.xml|config.xml> <true|false>")
		fmt.eprintln("      or: bear --demo <output_dir>")
		os.exit(exit_code(.Bad_Arguments))
	}

	apply_process_priority(inv.priority)

	fmt.eprintfln("bear %s: received job xml=%q exe=%q priority=%v use_dds=%v",
		VERSION, inv.resolved.config_xml, inv.resolved.renderer_exe, inv.priority, inv.use_dds)

	job_dir := inv.resolved.dirs[0] if inv.resolved.dir_count >= 1 else ""
	result_dir := ""
	if inv.resolved.dir_count >= 2 {
		// In host order dirs[1] is BEAST_ROOT\bin\; only treat dirs[1] as result_dir if it isn't a bin dir.
		d1_base := strings.to_lower(filepath.base(strings.trim_right(inv.resolved.dirs[1], "\\/")), context.temp_allocator)
		if d1_base != "bin" {
			result_dir = inv.resolved.dirs[1]
		}
	}

	// Collect config files to execute: either a single explicit config-*.xml, or all
	// config-*.xml files present in job_dir when invoked with files.xml (real host flow).
	configs: [dynamic]string
	explicit_files_xml := ""

	xml_base := strings.to_lower(filepath.base(inv.resolved.config_xml), context.temp_allocator)
	if len(inv.resolved.config_xml) > 0 && xml_base != "files.xml" {
		if !os.exists(inv.resolved.config_xml) {
			fmt.eprintfln("bear: config file not found: %s", inv.resolved.config_xml)
			os.exit(exit_code(.Missing_Input))
		}
		append(&configs, inv.resolved.config_xml)
	} else {
		if xml_base == "files.xml" {
			explicit_files_xml = inv.resolved.config_xml
		}
		if len(job_dir) > 0 {
			known := [6]string{
				"config-texture.xml",
				"config-vertex.xml",
				"config-shadowmaps.xml",
				"config-shadowmapsvertex.xml",
				"config-lightprobe.xml",
				"config-render.xml",
			}
			for name in known {
				cand, _ := filepath.join({job_dir, name}, context.temp_allocator)
				if os.exists(cand) {
					append(&configs, cand)
				}
			}
		}
	}

	if len(configs) == 0 {
		fmt.eprintfln("bear: no config-*.xml found (xml=%q job_dir=%q)", inv.resolved.config_xml, job_dir)
		os.exit(exit_code(.Missing_Input))
	}

	dist_rec: beast.Job_Record
	if distributed && len(job_dir) > 0 {
		job_guid := filepath.base(strings.trim_right(job_dir, "\\/"))
		dist_rec = beast.Job_Record{
			guid     = job_guid,
			status   = .Running,
			progress = 0,
			level    = job_guid,
			setup    = "bear-dist",
		}
		beast.write_job_xml(job_dir, dist_rec)
		launcher := fmt.tprintf("\"%s\" --distributed \"%s\" \"%s\" \"%s\" \"%s\" \"%s\" \"%s\"",
			os.args[0], args[0], args[1], args[2], args[3], args[4], args[5])
		beast.write_job_control_scripts(job_dir, launcher)
	}

	total_written := 0
	for cfg_path, cfg_idx in configs {
		if distributed && len(job_dir) > 0 {
			abort_flag, _ := filepath.join({job_dir, "abort.flag"}, context.temp_allocator)
			if os.exists(abort_flag) {
				dist_rec.status = .Aborted
				beast.write_job_xml(job_dir, dist_rec)
				fmt.eprintln("bear: distributed job aborted via abort.flag")
				delete(configs)
				os.exit(exit_code(.None))
			}
		}

		res := beast.run_job(cfg_path, job_dir, result_dir, inv.use_dds, explicit_files_xml)
		if !res.ok {
			if distributed && len(job_dir) > 0 {
				dist_rec.status = .Failed
				beast.write_job_xml(job_dir, dist_rec)
			}
			fmt.eprintfln("bear: job failed (%s): %s", cfg_path, res.error_msg)
			os.exit(exit_code(.Missing_Input))
		}
		total_written += res.atlases_written

		if distributed && len(job_dir) > 0 {
			dist_rec.progress = ((cfg_idx + 1) * 100) / len(configs)
			beast.write_job_xml(job_dir, dist_rec)
		}
	}

	if distributed && len(job_dir) > 0 {
		dist_rec.status = .Done
		dist_rec.progress = 100
		beast.write_job_xml(job_dir, dist_rec)
		parent_dir := filepath.dir(strings.trim_right(job_dir, "\\/"))
		if len(parent_dir) > 0 && os.exists(parent_dir) {
			recs := [1]beast.Job_Record{dist_rec}
			beast.write_jobs_xml(parent_dir, recs[:])
		}
	}

	fmt.printfln("bear %s: completed %d config(s), %d output(s) written", VERSION, len(configs), total_written)
	delete(configs)
	os.exit(exit_code(.None))
}
