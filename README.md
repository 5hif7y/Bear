# Bear

**Bear** is an open-source, modern replacement for the *Beast* global-illumination baker
(Illuminate Labs, later Autodesk), as it was integrated into some Unreal Engine 3 editors around
2009–2011. Beast has been discontinued, and its licence checks no longer work. Games and demos
whose editors depended on it can no longer rebuild their lighting.

Bear's goal is to make those editors bake light again. It does that by implementing the **same
job interface** the editor used to talk to Beast:

- the files it writes,
- the command line it runs,
- the exit codes it expects,
- the files it reads back.

Bear is written in [Odin](https://odin-lang.org/).

> **Status: working CPU baker & Beast job-interface adapter (v0.2-dev).** Bear includes a
> multithreaded CPU Monte Carlo RNM baker, SAH BVH, texture/vertex shadow maps, 3-band SH
> probes, `ufbx` FBX 2006.11 scene import, PNG/HDR material loading, TGA/DDS/PFM output, and
> a drop-in `BEAST_ROOT` layout. See [`docs/spec/06-open-questions.md`](docs/spec/06-open-questions.md)
> for the remaining host-format details to validate against a live editor.

## Why an interface specification first

An editor integration does not link against Beast. It runs an external program on a job
directory and imports the results. Anything that honours that contract can take Beast's place,
with no change to the editor. The specification records what the contract is known to contain,
and marks every point by how it is known:

- **observed**: read in a client that implements the contract;
- **inferred**: deduced from names or call order;
- **unknown**.

The specification is written from observed **behaviour**, for interoperability. See
[`docs/clean-room.md`](docs/clean-room.md) for the rules contributors follow.

## Plan

1. **Specification** (this version): close the *unknown* items listed in
   [`docs/spec/06-open-questions.md`](docs/spec/06-open-questions.md).
2. **Baking core behind a `Baker_Backend` vtable interface** (`src/bear/baker/backend.odin`,
   Odin's equivalent of an `IRenderer` interface): scene → directional (RNM) lightmaps (DDS DXT1
   for DirectX 9.0c / UE3 build 576, TGA, PFM), shadow maps and 3-band spherical-harmonics probe
   grids. Uses a multithreaded CPU path tracer first (zero GPU API assumptions, works with any
   DirectX 9.0c host); Vulkan/GPU backends are deferred behind the same interface.
3. **Beast-compatible front end**: read the job directory, run the core, write the files the
   editor imports, and return the exit codes it understands.

## Building

First compile the bundled MIT `ufbx` static library (requires MSVC x64 Build Tools on Windows),
then build Bear with Odin:

```powershell
.\scripts\build-ufbx.ps1
odin build src/bear -out:bin/bear.exe -o:speed -vet -strict-style
```

Run the test suite:

```powershell
odin test src/bear/baker -vet -strict-style
odin test src/bear/beast -vet -strict-style
```

Bake the built-in synthetic Cornell box demo:

```powershell
.\bin\bear.exe --demo .\demo-out
```

Assemble a drop-in `BEAST_ROOT` directory (`thebeast-64.exe`, `thebeast.exe`, `.bat` launchers,
`etc\template.xml`, `etc\shlighting.lua`):

```powershell
.\scripts\package-beast-root.ps1 -Dest .\dist-root
```

## Licence

Licensed under either of:

- Apache License, Version 2.0 ([LICENSE-APACHE](LICENSE-APACHE))
- MIT license ([LICENSE-MIT](LICENSE-MIT))

at your option.

Unless you explicitly state otherwise, any contribution intentionally submitted for inclusion in
this work by you, as defined in the Apache-2.0 licence, shall be dual licensed as above, without
any additional terms or conditions.

## Trademarks

*Beast*, *Autodesk*, *FBX* and *Unreal* are trademarks of their respective owners. Bear is not
affiliated with or endorsed by them. Their names are used only to describe compatibility.

---

**En español:** Bear es un reemplazo libre del horneador de iluminación Beast, para las
integraciones con editores de Unreal Engine 3 que dependían de él. Por ahora el repositorio sólo
tiene la especificación del formato de trabajos y un esqueleto en Odin.
