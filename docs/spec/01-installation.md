# 1. Installation layout

## Root

- **[O]** The host reads the environment variable **`BEAST_ROOT`**. A trailing `\` is added if
  it is missing.
- **[O]** If the variable is not set, the host falls back to a default directory. **[I]** That
  directory is derived from the editor's own install path.
- **[O]** Baked levels record where their results came from (see [04](04-job-output.md) §4.1).
  In one game's 121 baked levels, all 8 recorded installs have the form
  `<project>\Unreal\Beast\`, next to the engine tree, on different machines.

## Files the host checks for

| path, relative to the root | role | when the host checks it |
| --- | --- | --- |
| `bin\thebeast-64.exe` | renderer, 64-bit | **[O]** preferred on 64-bit Windows |
| `bin\thebeast.exe` | renderer, 32-bit | **[O]** preferred on 32-bit Windows |
| `bin\renderlocal.bat` | launcher for local jobs | **[O]** before every local run |
| `bin\renderdist.bat` | launcher for distributed jobs | **[O]** before every distributed run |
| `etc\template.xml` | base configuration the host edits | **[O]** read for every job |
| `etc\shlighting.lua` | script copied into probe jobs | **[O]** copied for jobs with probe volumes |

- **[O]** The host detects a 64-bit OS when `PROCESSOR_ARCHITECTURE` or
  `PROCESSOR_ARCHITEW6432` equals `AMD64`.
- **[O]** It tries the preferred executable first, then the other one.
- **[O]** The checks only open each file for reading: they test that it **exists**, nothing
  more. If the executable is missing, the host reports that no valid installation was found and
  stops.

## What Bear must ship

To be found, Bear installs the same layout:

- `bin\thebeast.exe` and `bin\thebeast-64.exe`, which may be the same Bear binary under both
  names, or thin forwarders to it;
- the two `.bat` launchers;
- an `etc\template.xml` of its own (**[?]** its required content, see
  [06](06-open-questions.md));
- an `etc\shlighting.lua`. Bear can implement probe baking natively and ignore it, but the file
  must exist, because the host fails if the copy fails.

The user then sets `BEAST_ROOT` to the Bear directory.

## Licensing

**[O]** The host performs **no licence check of its own**. It only maps one exit code of the
renderer to a "no valid licence" message (see [02](02-invocation.md)). Bear never returns that
code.
