// Bear: an open replacement for the Beast lighting baker's job interface.
// See docs/spec/. This is the v0.1 skeleton: it accepts the host's command line
// and reports "not implemented" with an exit code the host understands.
package bear

import "core:fmt"
import "core:os"
import "core:strings"

VERSION :: "0.1.0-spec"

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
// Arguments a to d are kept raw: their order is open question #3.
Invocation :: struct {
	raw:      [4]string, // a, b, c, d: three job paths and the renderer executable name
	priority: Priority,  // e: l / n / h
	flag:     bool,      // f: true / false, meaning unknown (open question #8)
}

parse_invocation :: proc(args: []string) -> (inv: Invocation, ok: bool) {
	if len(args) != 6 do return {}, false
	for i in 0 ..< 4 do inv.raw[i] = args[i]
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

main :: proc() {
	args := os.args[1:]
	if len(args) == 1 && (args[0] == "--version" || args[0] == "-v") {
		fmt.println("bear", VERSION)
		return
	}
	inv, ok := parse_invocation(args)
	if !ok {
		fmt.eprintln("bear: expected 6 arguments: <a> <b> <c> <d> <l|n|h> <true|false> (see docs/spec/02-invocation.md)")
		os.exit(exit_code(.Bad_Arguments))
	}
	fmt.eprintfln("bear %s: received job %v", VERSION, inv)
	fmt.eprintln("bear: baking is not implemented yet (v0.1 is the specification only)")
	os.exit(exit_code(.Not_Implemented))
}
