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
