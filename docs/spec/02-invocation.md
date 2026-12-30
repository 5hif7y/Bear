# 2. Invocation

## Command line

- **[O]** The host runs a launcher: `BEAST_ROOT\bin\renderdist.bat` for distributed jobs,
  otherwise `BEAST_ROOT\bin\renderlocal.bat`.
- **[O]** It passes **six arguments**, joined by single spaces:

| position | content | confidence |
| --- | --- | --- |
| 0 (`a`) | job root directory (`<job_dir>`, containing `config-*.xml`, `data\`, `result\`) | **[O]** |
| 1 (`b`) | Beast binary directory (`BEAST_ROOT\bin\`) | **[O]** |
| 2 (`c`) | renderer executable name: `thebeast-64.exe` (64-bit OS) or `thebeast.exe` (32-bit OS) | **[O]** |
| 3 (`d`) | process priority: `l` (low), `n` (normal) or `h` (high) | **[O]** |
| 4 (`e`) | scene file list path (`<job_dir>\data\files.xml`) | **[O]** |
| 5 (`f`) | DDS output flag: `true` (`.dds` lightmaps) or `false` (`.tga` lightmaps) | **[O]** |

Paths are passed without quotes **[O]**. Hosts on paths with spaces were probably fragile.

**[O]** The `.bat` launcher receives the job directory and `files.xml` rather than a single
`config-*.xml`; it runs the renderer executable (`c`) over each `config-*.xml` present in the job
directory. Bear's launchers forward all six arguments directly to `thebeast-64.exe` / `bear.exe`,
which accepts both the host's exact 6-argument order (discovering all `config-*.xml` in the job
directory) and direct single-config invocations.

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
