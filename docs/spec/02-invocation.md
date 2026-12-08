# 2. Invocation

## Command line

- **[O]** The host runs a launcher: `BEAST_ROOT\bin\renderdist.bat` for distributed jobs,
  otherwise `BEAST_ROOT\bin\renderlocal.bat`.
- **[O]** It passes **six arguments**, joined by single spaces:

| arg | content | confidence |
| --- | --- | --- |
| a | a path taken from the job | **[O]** a job string; **[I]** the job directory |
| b | a path taken from the job | **[O]** a job string; **[I]** a data or result directory |
| c | the renderer executable name: `thebeast-64.exe` or `thebeast.exe` | **[O]** value; **[I]** position |
| d | a path taken from the job | **[O]** a job string; **[I]** the configuration file to run |
| e | process priority: `l` (low), `n` (normal) or `h` (high) | **[O]** values; **[I]** meaning |
| f | `true` or `false` | **[O]** values; **[?]** meaning |

**[?]** The exact order of a–d. The host builds the line by concatenation, and the mapping of
each piece to its position has not been confirmed. See [06](06-open-questions.md).

Paths are passed without quotes **[I]**. Hosts on paths with spaces were probably fragile.

**[I]** The `.bat` launcher forwards its arguments to the executable named in `c`, and that is
why the host passes the name at all. Bear's launchers can do the same, or ignore `c`.

## Synchronous and asynchronous runs

| mode | how the host starts the launcher | what the host does next |
| --- | --- | --- |
| synchronous | **[O]** through the command interpreter (C `system()`) | waits, then reads the exit code |
| asynchronous, local | **[O]** spawned detached | does not wait |
| asynchronous, distributed | **[O]** spawned without waiting | polls the job status files ([05](05-distributed.md)) |

## Exit codes (synchronous mode)

The host interprets the launcher's exit code as follows. **All observed [O].**

| exit code | host's interpretation |
| --- | --- |
| `0` | success: import the results |
| `0xC000013A` or `0x000004C7` | cancelled by the user |
| `0x20000001` | "could not find a valid licence file". **Bear never returns it.** |
| `0x20000000 + n` (any value ≥ `0x20000000` other than the above) | renderer error *n*, reported as "Beast error code *n*" |
| any other non-zero value | generic failure, reported with the raw code |
| `-1` from `system()` | the command interpreter itself failed |

Bear reports its own errors as `0x20000000 + n`. The values of *n* are Bear's to define; see
`src/bear/main.odin`.
