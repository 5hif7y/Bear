// Bear: an open replacement for the Beast lighting baker's job interface.
// See docs/spec/.
package bear

import "baker"
import "beast"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:time"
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

// Invocation holds the parsed arguments from either:
//   1. UE3 host positional order:
//        <job_dir> <bin_dir> <thebeast[-64].exe> <l|n|h> <files.xml> <true|false>
//   2. Direct-config positional order:
//        <job_dir> <result_dir> <thebeast[-64].exe> <config-*.xml> <l|n|h> <true|false>
//   3. Direct Beast-style CLI flags:
//        -cfg <config.xml> [-job <dir>] [-files <files.xml>] [-out <dir>]
//        [-priority <l|n|h>] [-dds|-tga] [-dist] [-threads <N>] [-lic <ignored>]
Invocation :: struct {
	raw:                [4]string, // non-priority/non-flag arguments (positional mode)
	resolved:           beast.Resolved_Args,
	priority:           Priority,  // l / n / h
	use_dds:            bool,      // f: true (.dds) / false (.tga)
	distributed:        bool,
	explicit_files_xml: string,
	result_dir:         string,
	job_dir:            string,
	flag_configs:       [dynamic]string,
	used_flags:         bool,
}

invocation_destroy :: proc(inv: ^Invocation) {
	delete(inv.flag_configs)
}

@(private = "file")
parse_priority :: proc(s: string) -> (Priority, bool) {
	switch strings.to_lower(s, context.temp_allocator) {
	case "l", "low":    return .Low, true
	case "n", "normal": return .Normal, true
	case "h", "high":   return .High, true
	}
	return .Normal, false
}

parse_cli_flags :: proc(args: []string) -> (inv: Invocation, ok: bool) {
	if len(args) == 0 do return {}, false
	inv.priority = .Normal
	inv.used_flags = true

	i := 0
	for i < len(args) {
		a := args[i]
		lower := strings.to_lower(a, context.temp_allocator)
		switch lower {
		case "-cfg", "--cfg", "-config", "--config", "-c":
			if i + 1 >= len(args) {
				invocation_destroy(&inv)
				return {}, false
			}
			append(&inv.flag_configs, args[i + 1])
			i += 2
		case "-job", "--job", "-j", "-dir", "--dir":
			if i + 1 >= len(args) {
				invocation_destroy(&inv)
				return {}, false
			}
			inv.job_dir = args[i + 1]
			i += 2
		case "-files", "--files", "-f":
			if i + 1 >= len(args) {
				invocation_destroy(&inv)
				return {}, false
			}
			inv.explicit_files_xml = args[i + 1]
			i += 2
		case "-out", "--out", "-o", "-result", "--result":
			if i + 1 >= len(args) {
				invocation_destroy(&inv)
				return {}, false
			}
			inv.result_dir = args[i + 1]
			i += 2
		case "-priority", "--priority", "-p":
			if i + 1 >= len(args) {
				invocation_destroy(&inv)
				return {}, false
			}
			prio, pok := parse_priority(args[i + 1])
			if !pok {
				invocation_destroy(&inv)
				return {}, false
			}
			inv.priority = prio
			i += 2
		case "-dds", "--dds", "-usedds", "--use-dds":
			inv.use_dds = true
			i += 1
		case "-tga", "--tga", "-nodds", "--no-dds":
			inv.use_dds = false
			i += 1
		case "-dist", "--dist", "-distributed", "--distributed":
			inv.distributed = true
			i += 1
		case "-threads", "--threads", "-t", "-lic", "--lic", "-license", "--license":
			// Accepted for compatibility with legacy Beast scripts; ignored.
			if i + 1 >= len(args) {
				invocation_destroy(&inv)
				return {}, false
			}
			i += 2
		case "-verbose", "--verbose", "-quiet", "--quiet":
			i += 1
		case:
			// Bare .xml argument treated as config or files.xml
			if strings.has_suffix(lower, ".xml") {
				if strings.to_lower(filepath.base(a), context.temp_allocator) == "files.xml" {
					inv.explicit_files_xml = a
				} else {
					append(&inv.flag_configs, a)
				}
				i += 1
			} else {
				invocation_destroy(&inv)
				return {}, false
			}
		}
	}

	if len(inv.flag_configs) == 0 && len(inv.job_dir) == 0 && len(inv.explicit_files_xml) == 0 {
		invocation_destroy(&inv)
		return {}, false
	}
	return inv, true
}

parse_invocation :: proc(args: []string) -> (inv: Invocation, ok: bool) {
	// Flag-style invocation if any argument starts with '-' (excluding leading --distributed handled in main).
	if len(args) > 0 && strings.has_prefix(args[0], "-") {
		return parse_cli_flags(args)
	}
	if len(args) != 6 {
		// Also try flag parser if later args contain flags (e.g. mixed bare xml + flags).
		for a in args {
			if strings.has_prefix(a, "-") {
				return parse_cli_flags(args)
			}
		}
		return {}, false
	}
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
	if len(args) == 1 && (args[0] == "--help" || args[0] == "-h") {
		fmt.println("bear", VERSION, "- open-source Beast lighting baker replacement")
		fmt.println("Usage:")
		fmt.println("  UE3 host:  bear [--distributed] <job_dir> <bin_dir> <exe> <l|n|h> <files.xml|config.xml> <true|false>")
		fmt.println("  Beast CLI: bear -cfg <config.xml> [-job <dir>] [-files <files.xml>] [-out <dir>] [-priority <l|n|h>] [-dds|-tga] [-dist]")
		fmt.println("  Worker:    bear --worker <queue_dir> [--once]")
		fmt.println("  Demo:      bear --demo <output_dir>")
		return
	}
	if len(args) >= 2 && args[0] == "--worker" {
		queue_dir := args[1]
		once := len(args) >= 3 && args[2] == "--once"
		fmt.eprintfln("bear %s: worker watching queue %q (once=%v)", VERSION, queue_dir, once)
		for {
			processed, wok := beast.run_worker_once(queue_dir)
			if processed {
				fmt.eprintfln("bear: worker finished queued job (ok=%v)", wok)
				if once {
					os.exit(exit_code(.None if wok else .Missing_Input))
				}
			} else if once {
				os.exit(exit_code(.None))
			} else {
				time.sleep(500 * time.Millisecond)
			}
		}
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
		fmt.eprintln("bear: expected 6 positional args or Beast CLI flags (-cfg, -job, -files, -out, -priority, -dds/-tga, -dist)")
		fmt.eprintln("      run 'bear --help' for usage")
		os.exit(exit_code(.Bad_Arguments))
	}

	if inv.distributed {
		distributed = true
	}

	apply_process_priority(inv.priority)

	job_dir := inv.job_dir
	result_dir := inv.result_dir
	explicit_files_xml := inv.explicit_files_xml
	configs: [dynamic]string

	if inv.used_flags {
		fmt.eprintfln("bear %s: received CLI flags configs=%d job_dir=%q priority=%v use_dds=%v",
			VERSION, len(inv.flag_configs), job_dir, inv.priority, inv.use_dds)
		for c in inv.flag_configs {
			if !os.exists(c) {
				fmt.eprintfln("bear: config file not found: %s", c)
				delete(configs)
				os.exit(exit_code(.Missing_Input))
			}
			append(&configs, c)
		}
		if len(configs) == 0 && len(job_dir) == 0 && len(explicit_files_xml) > 0 {
			job_dir = filepath.dir(explicit_files_xml)
		}
	} else {
		fmt.eprintfln("bear %s: received job xml=%q exe=%q priority=%v use_dds=%v",
			VERSION, inv.resolved.config_xml, inv.resolved.renderer_exe, inv.priority, inv.use_dds)

		job_dir = inv.resolved.dirs[0] if inv.resolved.dir_count >= 1 else ""
		if inv.resolved.dir_count >= 2 {
			// In host order dirs[1] is BEAST_ROOT\bin\; only treat dirs[1] as result_dir if it isn't a bin dir.
			d1_base := strings.to_lower(filepath.base(strings.trim_right(inv.resolved.dirs[1], "\\/")), context.temp_allocator)
			if d1_base != "bin" {
				result_dir = inv.resolved.dirs[1]
			}
		}

		xml_base := strings.to_lower(filepath.base(inv.resolved.config_xml), context.temp_allocator)
		if len(inv.resolved.config_xml) > 0 && xml_base != "files.xml" {
			if !os.exists(inv.resolved.config_xml) {
				fmt.eprintfln("bear: config file not found: %s", inv.resolved.config_xml)
				delete(configs)
				os.exit(exit_code(.Missing_Input))
			}
			append(&configs, inv.resolved.config_xml)
		} else if xml_base == "files.xml" {
			explicit_files_xml = inv.resolved.config_xml
		}
	}

	if len(configs) == 0 && len(job_dir) > 0 {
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

	if len(configs) == 0 {
		fmt.eprintfln("bear: no config-*.xml found (xml=%q job_dir=%q)", inv.resolved.config_xml, job_dir)
		os.exit(exit_code(.Missing_Input))
	}

	if distributed && len(job_dir) > 0 {
		queue_only, has_qo := os.lookup_env("BEAR_DIST_QUEUE_ONLY", context.temp_allocator)
		if has_qo && (queue_only == "1" || strings.equal_fold(queue_only, "true")) {
			if beast.submit_queued_job(job_dir, explicit_files_xml, inv.use_dds) {
				fmt.eprintfln("bear %s: queued job in %q for distributed worker", VERSION, job_dir)
				invocation_destroy(&inv)
				delete(configs)
				os.exit(exit_code(.None))
			}
		}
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
		launcher_b := strings.builder_make(context.temp_allocator)
		fmt.sbprintf(&launcher_b, "\"%s\" --distributed", os.args[0])
		for a in args {
			fmt.sbprintf(&launcher_b, " \"%s\"", a)
		}
		beast.write_job_control_scripts(job_dir, strings.to_string(launcher_b))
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
	invocation_destroy(&inv)
	delete(configs)
	os.exit(exit_code(.None))
}
