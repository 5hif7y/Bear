# 4. Job output

The host reads results in this order **[O]**:

1. vertex colours and vertex shadow maps;
2. lightmap textures;
3. shadow-map textures;
4. probe volumes;
5. finally, it updates the scene components.

Every output file name begins with `out_` **[O]**.

## 4.1 Texture lightmaps: one image per RNM coefficient

- **[O]** For each lightmap **atlas texture** and each lightmap coefficient *i*, the host reads
  `out_<mapping>_tpRnm <i>.tga`, falling back to `.dds`. There is a **space** before the index.
- **[O]** Baked levels keep the source path of every imported lightmap texture. One game's
  corpus has 1,676 such textures in 121 levels. They show three things:
  - `<mapping>` is the atlas texture's object path inside the level package, for example
    `out_arena01.LightMapTexture2D_0_tpRnm 0.dds`;
  - the format actually returned was **DDS**;
  - *i* runs from **0 to 3**, and it matches the coefficient slot the texture ended up in, in
    every case.
- **[O]** There are **four coefficients**:
  - **0–2 are directional**, in the radiosity-normal-mapping basis. In tangent space (Z = surface
    normal) the basis vectors are b₀ = (0, √(2/3), 1/√3), b₁ = (−1/√2, −1/√6, 1/√3) and
    b₂ = (1/√2, −1/√6, 1/√3).
  - **3 is "simple"**, the non-directional one. In the baked data it equals
    **(L₀ + L₁ + L₂) / √3**: the cosine projection of the directional coefficients onto the
    normal, since each n·bᵢ = 1/√3. The ratio is constant at 1.73 over 256 atlas regions in two
    levels.
- **[O]** The engine decodes a texel as `sRGB→linear(texel) × scale[i]`, with one RGB scale
  per coefficient.
- **[O]** The images are low dynamic range. So, for each mapping, the host also reads
  `out_<mapping>_tpRnm.xml`, which holds **normalisation scales**. The host fetches the document
  root (any root tag name is accepted) and reads two direct child elements:
  - `<imgMinMaxVec>`: atlas-wide fallback maxima, stored internally under the key `"___image___"`.
    Contains 12 child elements (one per RGB channel across the 4 RNM coefficients:
    `c0.r, c0.g, c0.b, c1.r, ..., c3.b`), each containing `<maxVal>FLOAT</maxVal>` parsed as a
    decimal floating-point number.
  - `<minMaxVec>`: per-component maxima. Contains one `<ShapeMinMax>` child per mesh component in
    the atlas, each with:
    - `<shape>COMPONENT_NAME</shape>` (non-empty component/shape identifier);
    - `<ComponentMinMaxVec>` containing 12 `<ComponentMinMax>` children, each with
      `<maxVal>FLOAT</maxVal>` for the 4 RNM RGB scale vectors (`ScaleVectors[0..3]`).
- **[O]** In the baked data the scales are **per component** (per mesh region of the atlas), not
  per texture: components that share an atlas texture have different scales. A renderer therefore
  normalises each component's region of the atlas independently and records both the per-component
  scales in `<minMaxVec>` and the atlas-wide maxima in `<imgMinMaxVec>`.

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
- **[O]** Binary `.pc` wire layout (all integers and IEEE-754 floats are little-endian), verified
  by feeding synthetic files to the redistributed point-cloud reader and querying them back:
  1. **Fixed header (176 bytes, offsets `0..175`):**
     - `0..3` (`u32`): format version, `1` (`0` triggers a version-mismatch warning; `>= 2` is
       rejected as invalid).
     - `4..67` (`char[64]`): NUL-terminated ASCII signature `"IL Point Cloud\0"`, zero-padded to
       64 bytes.
     - `68..71` (`u32`): point sample type, `7` (`floatArrayPoint`, the only type accepted by the
       reader).
     - `72..163` (`92` bytes): reserved / description bytes (zero-filled).
     - `164..167` (`u32`): `numPoints` — number of point records following the attribute table.
     - `168..171` (`u32`): `pointSize` — exact byte size of each point record (`32 + 4 * valueCount`).
     - `172..175` (`u32`): `attributeCount` — number of 40-byte attribute entries immediately
       following the fixed header (`1` for float-array clouds).
  2. **Attribute table (`attributeCount × 40` bytes, starting at offset `176`):**
     - `+0..+35` (`char[36]`): NUL-terminated ASCII attribute name (zero-padded); float-array
       clouds declare `"values"`.
     - `+36..+39` (`u32`): `valueCount` — number of `f32` values per point (e.g. `12` for 4 RGB
       RNM coefficients, `27` for 9 RGB 3-band SH coefficients, `1` for vertex shadow maps).
  3. **Point records (`numPoints × pointSize` bytes, starting at offset `176 + attributeCount * 40`):**
     - `+0..+11` (`f32[3]`): `position` `(x, y, z)`.
     - `+12..+15` (`u32`): `index` (mesh vertex index or probe index).
     - `+16..+27` (`f32[3]`): `normal` `(nx, ny, nz)`.
     - `+28..+31` (`u32`): `size` — number of floats in this point's payload (must equal
       `valueCount` so the bytes read match `pointSize`).
     - `+32..+32+4*size-1` (`f32[size]`): float payload (`values`).

## 4.4 Probe volumes

- **[O]** For each probe volume, the host reads `<actor>_result.pc` and fills a grid of
  spherical-harmonics samples. In the engine these are an array of RGB SH vectors over an
  X×Y×Z lattice with a fixed spacing.
- **[I]** The values are produced by `shlighting.lua`, from irradiance gathered at the points of
  `<actor>_dough.xml`.
- **[O]** The probe grid stores UE3 `SHVectorRGB` entries: **3-band real spherical harmonics**
  (order 3, `l = 0, 1, 2` → **9 coefficients per RGB channel = 27 `f32` values per point**).
  Each channel's 9 basis values follow UE3's standard real SH ordering (`V[0..8]` for R, G, B).

## 4.5 What the host does with the results

**[I]** Texture and vertex lightmaps, and shadow maps, are converted into the engine's
**standard** structures. Only the probes use structures of their own. This is why levels baked
with Beast still load in engine builds that have no Beast code at all.

**[I]** Consequently, a baker that produces correct engine lightmaps directly does not need
this file interface. The interface matters only to run **unmodified** host editors.
