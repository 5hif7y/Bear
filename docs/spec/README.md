# Beast job interface — specification

This specification describes the contract between a **host** and a **renderer**:

- the **host** is an Unreal Engine 3 editor with a Beast integration;
- the **renderer** is the program the host runs: originally `thebeast.exe`, and Bear in its place.

Everything here comes from observing one host: the editor integration shipped inside a
2011 UE3 game client (engine build 576). Other hosts may differ.

## Confidence marks

| mark | meaning |
| --- | --- |
| **[O]** observed | read directly in the host's behaviour or data |
| **[I]** inferred | deduced from names, order or context; plausible, not proven |
| **[?]** unknown | not known; see [06-open-questions](06-open-questions.md) |

## Chapters

1. [Installation layout](01-installation.md): what the host expects to find on disk.
2. [Invocation](02-invocation.md): command line, synchronous and asynchronous modes, exit codes.
3. [Job input](03-job-input.md): the scene, materials, lights and configuration the host writes.
4. [Job output](04-job-output.md): the files the host reads back, and what it does with them.
5. [Distributed jobs](05-distributed.md): the job queue files.
6. [Open questions](06-open-questions.md).

## The whole exchange

```
host                                              renderer (BEAST_ROOT)
----                                              ---------------------
check BEAST_ROOT\bin\thebeast[-64].exe exists
write job dir: uedit.fbx, lights.fbx, files.xml,
  materials (PNG/HDR), config-*.xml, point clouds
run BEAST_ROOT\bin\render{local|dist}.bat ... --> bake
                                              <-- exit code
read out_* images (TGA/DDS), *.pc point clouds,
  normalisation XML; build UE3 lightmaps,
  shadow maps and probe grids
```
