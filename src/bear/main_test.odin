package bear

import "core:testing"

@(test)
test_parse_invocation_ue3_host_order :: proc(t: ^testing.T) {
	args := []string{
		"C:\\jobs\\temp",
		"C:\\beast\\bin",
		"thebeast-64.exe",
		"h",
		"C:\\jobs\\temp\\data\\files.xml",
		"true",
	}
	inv, ok := parse_invocation(args)
	defer invocation_destroy(&inv)
	testing.expect(t, ok, "UE3 host positional args should parse")
	testing.expect(t, !inv.used_flags)
	testing.expect_value(t, inv.priority, Priority.High)
	testing.expect_value(t, inv.use_dds, true)
}

@(test)
test_parse_invocation_direct_beast_cli_flags :: proc(t: ^testing.T) {
	args := []string{
		"-cfg", "C:\\job\\config-texture.xml",
		"-cfg", "C:\\job\\config-vertex.xml",
		"-job", "C:\\job",
		"-files", "C:\\job\\data\\files.xml",
		"-out", "C:\\job\\result",
		"-priority", "l",
		"-dds",
		"-dist",
		"-threads", "8",
		"-lic", "ignored-server",
	}
	inv, ok := parse_invocation(args)
	defer invocation_destroy(&inv)
	testing.expect(t, ok, "direct Beast CLI flags should parse")
	testing.expect(t, inv.used_flags)
	testing.expect_value(t, len(inv.flag_configs), 2)
	testing.expect_value(t, inv.job_dir, "C:\\job")
	testing.expect_value(t, inv.explicit_files_xml, "C:\\job\\data\\files.xml")
	testing.expect_value(t, inv.result_dir, "C:\\job\\result")
	testing.expect_value(t, inv.priority, Priority.Low)
	testing.expect_value(t, inv.use_dds, true)
	testing.expect_value(t, inv.distributed, true)
}

@(test)
test_parse_invocation_rejects_unknown_flag :: proc(t: ^testing.T) {
	args := []string{"-not-a-real-flag", "foo"}
	inv, ok := parse_invocation(args)
	defer invocation_destroy(&inv)
	testing.expect(t, !ok, "unknown flag must fail")
}
