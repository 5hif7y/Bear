# 4. Job output

The host reads results in this order **[O]**:

1. vertex colours and vertex shadow maps;
2. lightmap textures;
3. shadow-map textures;
4. probe volumes;
5. finally, it updates the scene components.

Every output file name begins with `out_` **[O]**.

## 4.1 Texture lightmaps: one image per RNM coefficient

- **[O]** For each texture-mapped surface and each lightmap coefficient *i*, the host reads
  `out_<mapping>_tpRnm <i>.tga`, falling back to `.dds`. There is a **space** before the index.
- **[O]** *i* ranges over the engine's gathered-coefficient count. **[I]** That count is 4 in
  UE3: three directional coefficients in the RNM basis, plus one "simple" (non-directional)
  coefficient. **[?]** Confirm the count and the order.
- **[O]** The images are low dynamic range. So, for each mapping, the host also reads
  `out_<mapping>_tpRnm.xml`, which holds **normalisation scales**. Elements:
  `imgMinMaxVec`, `minMaxVec`, `shape`, `ComponentMinMaxVec`, `maxVal`, plus a marker string
  `___image___`.
- **[I]** That file gives, per image and per colour component, the range used to quantise it. The
  host multiplies the range back in.
- **[?]** The exact structure and arithmetic of the normalisation file.

## 4.2 Shadow-map textures

**[O]** The host reads `out_<name>_LightPass 0.tga`.

**[I]** `<name>` identifies the light × surface pair, and the image holds a single channel of
shadow factor.

## 4.3 Vertex results: binary point clouds

- **[O]** Vertex lightmaps come in `out_<mapping>_tpRnm.pc`, and vertex shadow maps in
  `out_<…>_LightPass.pc`.
- **[O]** The host reads them with Illuminate Labs' point-cloud library, which ships as a DLL
  next to the editor. So the `.pc` format is that library's.
- **[O]** The host checks that the data per point matches the number of RNM coefficients it
  needs, and maps each point to a mesh vertex by its `index`, per LOD.
- **[O]** Vertex shadow results are matched to their light by GUID.
- **[?]** The binary layout of `.pc`; see [06](06-open-questions.md).

## 4.4 Probe volumes

- **[O]** For each probe volume, the host reads `<actor>_result.pc` and fills a grid of
  spherical-harmonics samples. In the engine these are an array of RGB SH vectors over an
  X×Y×Z lattice with a fixed spacing.
- **[I]** The values are produced by `shlighting.lua`, from irradiance gathered at the points of
  `<actor>_dough.xml`.
- **[?]** The SH order (**[I]** 2 bands / 4 coefficients, or 3 bands / 9 coefficients), and the
  basis and normalisation convention.

## 4.5 What the host does with the results

**[I]** Texture and vertex lightmaps, and shadow maps, are converted into the engine's
**standard** structures. Only the probes use structures of their own. This is why levels baked
with Beast still load in engine builds that have no Beast code at all.

**[I]** Consequently, a baker that produces correct engine lightmaps directly does not need
this file interface. The interface matters only to run **unmodified** host editors.
