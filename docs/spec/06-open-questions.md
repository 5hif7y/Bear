# 6. Open questions

Ordered by how much they block a working Bear.

| # | question | blocks | how to resolve |
| --- | --- | --- | --- |
| 1 | **No host to test against.** The only host studied (a 2011 UE3 game editor) does not currently start. | end-to-end validation | find another UE3 build with a working Beast integration; or write a minimal *host emulator* that produces a job directory from our own scenes and checks Bear's outputs against the spec |
| 2 | ~~Binary layout of `.pc` point clouds~~ **Resolved** by behavioral testing against the redistributed point-cloud reader: v1 `"IL Point Cloud"` 176-byte header, 40-byte `"values"` attribute entry, and `32 + 4*N`-byte records (`position`, `index`, `normal`, `size`, `values[N]`) ([04](04-job-output.md) §4.3) | — | — |
| 3 | Order of the command-line arguments a–d | invocation | confirm from the host's behaviour; until then, Bear can identify each argument by content (a directory, an `.xml`, an `.exe` name) |
| 4 | Required content of `etc\template.xml` | every job | the host only edits sections it knows. Bear's template can be minimal, but which root element and which sections the host *requires* to exist is unknown |
| 5 | Structure and arithmetic of the `_tpRnm.xml` normalisation file | texture lightmaps | needs a real sample, or the host's import arithmetic observed with controlled inputs |
| 6 | ~~Number, order and basis of the RNM coefficients, and the meaning of the "simple" coefficient~~ **Resolved** from baked data: 4 coefficients, 0–2 RNM, 3 = (L₀+L₁+L₂)/√3; scales per component ([04](04-job-output.md) §4.1) | — | — |
| 7 | SH order and convention of probe results | probes | same as 6 |
| 8 | Meaning of argument `f` (`true`/`false`) | — | observe which host setting toggles it |
| 9 | Whether other hosts (other UE3 licensees, other engines) used the same interface | scope | survey |

Item 1 decides the project's direction. Without a host, the first useful Bear is a **baking
core** whose outputs can be compared with the original levels' baked lighting. The
Beast-compatible front end then becomes a thin adapter around that core.
