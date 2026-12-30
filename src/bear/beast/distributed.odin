// Distributed/queued job files: jobs.xml, job.xml, resubmit.bat and abort.bat.
// Specification reference: docs/spec/05-distributed.md.
package beast

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"

Job_Status :: enum {
	Unknown,
	Starting,
	Running,
	Paused,
	Done,
	Aborting,
	Aborted,
	Failed,
}

job_status_string :: proc(s: Job_Status) -> string {
	switch s {
	case .Unknown:  return "Unknown"
	case .Starting: return "Starting"
	case .Running:  return "Running"
	case .Paused:   return "Paused"
	case .Done:     return "Done"
	case .Aborting: return "Aborting"
	case .Aborted:  return "Aborted"
	case .Failed:   return "Failed"
	}
	return "Unknown"
}

parse_job_status :: proc(s: string) -> Job_Status {
	switch strings.trim_space(s) {
	case "Starting": return .Starting
	case "Running":  return .Running
	case "Paused":   return .Paused
	case "Done":     return .Done
	case "Aborting": return .Aborting
	case "Aborted":  return .Aborted
	case "Failed":   return .Failed
	case:            return .Unknown
	}
}

Job_Record :: struct {
	guid:     string,
	status:   Job_Status,
	progress: int, // 0..100
	start:    string,
	finish:   string,
	level:    string,
	started:  string,
	setup:    string,
}

// Writes `<job_dir>/job.xml` with all observed fields from docs/spec/05-distributed.md.
write_job_xml :: proc(job_dir: string, rec: Job_Record) -> bool {
	b: strings.Builder
	strings.builder_init(&b)
	defer strings.builder_destroy(&b)

	strings.write_string(&b, "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n")
	fmt.sbprintf(&b, "<job guid=\"%s\">\n", rec.guid)
	fmt.sbprintf(&b, "  <status>%s</status>\n", job_status_string(rec.status))
	fmt.sbprintf(&b, "  <progress>%d</progress>\n", clamp(rec.progress, 0, 100))
	fmt.sbprintf(&b, "  <start>%s</start>\n", rec.start)
	fmt.sbprintf(&b, "  <finish>%s</finish>\n", rec.finish)
	fmt.sbprintf(&b, "  <level>%s</level>\n", rec.level)
	fmt.sbprintf(&b, "  <started>%s</started>\n", rec.started)
	fmt.sbprintf(&b, "  <setup>%s</setup>\n", rec.setup)
	strings.write_string(&b, "</job>\n")

	path, _ := filepath.join({job_dir, "job.xml"}, context.temp_allocator)
	return os.write_entire_file(path, transmute([]u8)strings.to_string(b)) == nil
}

// Parses `<job_dir>/job.xml`.
parse_job_xml :: proc(xml_text: string) -> Job_Record {
	rec: Job_Record
	if idx := strings.index(xml_text, "guid=\""); idx >= 0 {
		rest := xml_text[idx + 6:]
		if end := strings.index_byte(rest, '"'); end >= 0 {
			rec.guid = rest[:end]
		}
	}
	if v, ok := extract_xml_tag_first(xml_text, "status"); ok do rec.status = parse_job_status(v)
	if v, ok := extract_xml_tag_first(xml_text, "progress"); ok {
		if n, nok := strconv.parse_int(v); nok do rec.progress = n
	}
	if v, ok := extract_xml_tag_first(xml_text, "start"); ok do rec.start = v
	if v, ok := extract_xml_tag_first(xml_text, "finish"); ok do rec.finish = v
	if v, ok := extract_xml_tag_first(xml_text, "level"); ok do rec.level = v
	if v, ok := extract_xml_tag_first(xml_text, "started"); ok do rec.started = v
	if v, ok := extract_xml_tag_first(xml_text, "setup"); ok do rec.setup = v
	return rec
}

// Writes `<jobs_dir>/jobs.xml` listing the given job records:
//   <jobs><job guid="...">...</job></jobs>
write_jobs_xml :: proc(jobs_dir: string, jobs: []Job_Record) -> bool {
	b: strings.Builder
	strings.builder_init(&b)
	defer strings.builder_destroy(&b)

	strings.write_string(&b, "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n")
	strings.write_string(&b, "<jobs>\n")
	for j in jobs {
		fmt.sbprintf(&b, "  <job guid=\"%s\">%s</job>\n", j.guid, j.level)
	}
	strings.write_string(&b, "</jobs>\n")

	path, _ := filepath.join({jobs_dir, "jobs.xml"}, context.temp_allocator)
	return os.write_entire_file(path, transmute([]u8)strings.to_string(b)) == nil
}

// Creates `<job_dir>/resubmit.bat` and `<job_dir>/abort.bat` as expected by the host
// (docs/spec/05-distributed.md).
write_job_control_scripts :: proc(job_dir: string, launcher_cmd: string) -> bool {
	resubmit := fmt.tprintf("@echo off\r\n%s\r\nexit /b %%ERRORLEVEL%%\r\n", launcher_cmd)
	resubmit_path, _ := filepath.join({job_dir, "resubmit.bat"}, context.temp_allocator)
	if os.write_entire_file(resubmit_path, transmute([]u8)resubmit) != nil {
		return false
	}

	abort_script := "@echo off\r\necho Aborted > \"%~dp0abort.flag\"\r\nexit /b 0\r\n"
	abort_path, _ := filepath.join({job_dir, "abort.bat"}, context.temp_allocator)
	return os.write_entire_file(abort_path, transmute([]u8)abort_script) == nil
}

// Writes queue metadata so a remote/background worker (`bear --worker <queue_dir>`) can execute the job.
submit_queued_job :: proc(job_dir: string, explicit_files_xml: string, use_dds: bool) -> bool {
	job_guid := filepath.base(strings.trim_right(job_dir, "\\/"))
	rec := Job_Record{
		guid     = job_guid,
		status   = .Starting,
		progress = 0,
		level    = job_guid,
		setup    = "bear-queue",
	}
	if !write_job_xml(job_dir, rec) do return false

	meta := fmt.tprintf("files_xml=%s\nuse_dds=%v\n", explicit_files_xml, use_dds)
	meta_path, _ := filepath.join({job_dir, "bear_queue_task.txt"}, context.temp_allocator)
	if os.write_entire_file(meta_path, transmute([]u8)meta) != nil do return false

	parent_dir := filepath.dir(strings.trim_right(job_dir, "\\/"))
	if len(parent_dir) > 0 && os.exists(parent_dir) {
		recs := [1]Job_Record{rec}
		write_jobs_xml(parent_dir, recs[:])
	}
	return true
}

// Attempts an atomic exclusive lock on `<job_dir>/job.lock` (safe over local FS and SMB/UNC shares).
try_claim_job_lock :: proc(job_dir: string) -> bool {
	lock_path, _ := filepath.join({job_dir, "job.lock"}, context.temp_allocator)
	f, err := os.open(lock_path, {.Write, .Create, .Excl})
	if err != nil do return false
	os.close(f)
	return true
}

release_job_lock :: proc(job_dir: string) {
	lock_path, _ := filepath.join({job_dir, "job.lock"}, context.temp_allocator)
	os.remove(lock_path)
}

// Scans `queue_dir` for the first queued (`Starting`) job, claims it atomically, executes all
// `config-*.xml` files in it, updates `job.xml` progress/status, and releases the lock.
run_worker_once :: proc(queue_dir: string) -> (processed: bool, ok: bool) {
	entries, err := os.read_all_directory_by_path(queue_dir, context.temp_allocator)
	if err != nil do return false, false

	for ent in entries {
		if ent.type != .Directory do continue
		job_dir := ent.fullpath
		job_xml_path, _ := filepath.join({job_dir, "job.xml"}, context.temp_allocator)
		if !os.exists(job_xml_path) do continue

		raw, rerr := os.read_entire_file(job_xml_path, context.temp_allocator)
		if rerr != nil do continue
		rec := parse_job_xml(string(raw))
		if rec.status != .Starting do continue

		abort_flag, _ := filepath.join({job_dir, "abort.flag"}, context.temp_allocator)
		if os.exists(abort_flag) {
			rec.status = .Aborted
			write_job_xml(job_dir, rec)
			return true, true
		}

		if !try_claim_job_lock(job_dir) do continue
		defer release_job_lock(job_dir)

		rec.status = .Running
		rec.progress = 0
		write_job_xml(job_dir, rec)

		// Read optional bear_queue_task.txt
		explicit_files_xml := ""
		use_dds := false
		meta_path, _ := filepath.join({job_dir, "bear_queue_task.txt"}, context.temp_allocator)
		if mbytes, merr := os.read_entire_file(meta_path, context.temp_allocator); merr == nil {
			for line in strings.split_lines(string(mbytes), context.temp_allocator) {
				if strings.has_prefix(line, "files_xml=") {
					explicit_files_xml = strings.trim_space(line[len("files_xml="):])
				} else if strings.has_prefix(line, "use_dds=") {
					use_dds = strings.equal_fold(strings.trim_space(line[len("use_dds="):]), "true")
				}
			}
		}

		known := [6]string{
			"config-texture.xml",
			"config-vertex.xml",
			"config-shadowmaps.xml",
			"config-shadowmapsvertex.xml",
			"config-lightprobe.xml",
			"config-render.xml",
		}
		configs: [dynamic]string
		defer delete(configs)
		for name in known {
			cand, _ := filepath.join({job_dir, name}, context.temp_allocator)
			if os.exists(cand) {
				append(&configs, cand)
			}
		}
		if len(configs) == 0 {
			rec.status = .Failed
			write_job_xml(job_dir, rec)
			return true, false
		}

		for cfg_path, idx in configs {
			if os.exists(abort_flag) {
				rec.status = .Aborted
				write_job_xml(job_dir, rec)
				return true, true
			}
			res := run_job(cfg_path, job_dir, "", use_dds, explicit_files_xml)
			if !res.ok {
				rec.status = .Failed
				write_job_xml(job_dir, rec)
				return true, false
			}
			rec.progress = ((idx + 1) * 100) / len(configs)
			write_job_xml(job_dir, rec)
		}

		rec.status = .Done
		rec.progress = 100
		write_job_xml(job_dir, rec)
		return true, true
	}

	return false, true
}
