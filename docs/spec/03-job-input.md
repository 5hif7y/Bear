# 3. Job input

## 3.1 Directories

- **[O]** A cache root with `cache\`. Under it, a per-session directory named by a GUID,
  containing `materials\` and `geometry\`. These are caches the host reuses between jobs; the
  user can clear them.
- **[O]** A job directory with `data\`, `result\` and `temp\`. For local jobs it was
  `BEAST_ROOT\jobs\temp\`, with the renderer's results in `jobs\temp\result\`. This is observed in
  baked levels, see [04](04-job-output.md) §4.1. `temp\beastbake.ser` is the
  host's own serialized job state; **[I]** the host uses it to import distributed jobs later.
  Bear must not touch it.

## 3.2 `files.xml`

**[O]** Lists the scene files:

```xml
<inputspecification version="1">
  <filelist>
    <file>lights.fbx</file>
    <file>uedit.fbx</file>
  </filelist>
</inputspecification>
```

**[I]** The `version` attribute sits on the root element, and the order of the `<file>` entries
is as shown.

## 3.3 Scene: `uedit.fbx` and `lights.fbx`

- **[O]** Written with Autodesk's FBX SDK, version 2006.11. Older FBX readers, or `ufbx`, should
  read them.
- **[O]** The writer can produce ASCII or binary FBX; the host has a setting for it. **[I]** The
  default is ASCII.
- **[O]** Export options enabled: materials, textures (**[I]** embedded), links, shapes, gobos,
  animation, global settings.
- **[I]** `uedit.fbx` holds the geometry, and `lights.fbx` the lights.

### Meshes

- **[O]** Layers: `Normal`, `Tangent`, `Bitangent`, and two UV sets named **`LightmapUV`**
  (the unique, non-overlapping lightmap parameterisation) and **`TextureUV`**.
- **[O]** Instancing is expressed with `instanceGeometry` and `instanceTransform`.
- **[O]** Material channels: `diffuse`, `emissive`, `opacity`, `specular`.

### Per-object render flags

**[O]** A comma-separated list built from these names:

- `disablePrimaryVisibility`, `disableCastShadows`, `disableReceiveShadows`;
- `disableVisibleInReflections`, `disableVisibleInRefractions`, `disableVisibleInFG`;
- `disableCastGI`, `disableReceiveGI`;
- `disableDoubleSided`, `backFacing`, `disableSelfOcclusion`.

**[O]** Also written per object: `isTemplate`, `renderStats`, `lightLinks`,
`lightLinkModeInclusive`, `vertexSamplingType`, `minSamples`, `maxSamples`, `footPrintScale`.

**[I]** These are FBX user properties on each node.

### Lights

**[O]** Common properties:

- `directLightScale`, `indirectLightScale`;
- `shadowSamples`, `minShadowSamples`;
- `specularPhotons`, `photonIntensity`;
- `unrealAttenuation`, `cutoff`, `customFalloffExponent`.

The name `unrealAttenuation` says the renderer had a falloff mode matching UE3's.

**[O]** Extra properties by light type:

| type | properties |
| --- | --- |
| spot | `spotLightShadowRadius`, `spotLightPenumbraAngle`, `spotLightPenumbraExponent` |
| point | `pointLightShadowRadius` |
| directional | `directionalLightShadowAngle` |
| area | `isAreaLight` |
| environment | `isEnvironmentLight`, `environmentLightLowerColor`, `environmentLightLowerBrightness` |

**[O]** Lights are identified by **GUID**, and results are matched back to lights by that GUID.
**[I]** The GUID is the node name or a property of it.

## 3.4 Materials

**[O]** Every material is sampled into images, named `<material>_diffuse.png`,
`<material>_emissive.png`, `<material>_specular.png` and `<material>_transparency.png`. Scalars
accompany them:

- `diffuseGIBoost`, `emissiveGIScale`, `specularGIScale`;
- `twoSided`, `ReflectionFactor`.

**[O]** A material that cannot be sampled is replaced with a fallback named
`___ilrBoringGray___`, which has its own `_diffuse.png` and `_emissive.png`.

**[O]** Environment and IBL images are written as Radiance `.hdr` (`32-bit_rle_rgbe`) or `.png`.

## 3.5 Configuration files

**[O]** Every configuration starts from `BEAST_ROOT\etc\template.xml`. The host then writes or
overwrites these sections:

| section | fields (observed names) |
| --- | --- |
| `GISettings` | `enableGI`, `primaryIntegrator` (`FinalGather`, `PathTracer`, `MonteCarlo`, `RadianceSH`), `secondaryIntegrator` (`PathTracer`, `MonteCarlo`), `diffuseBoost`, `primaryIntensity`, `secondaryIntensity`, `primarySaturation`, `secondarySaturation`; final gather `fgRays`, `fgDepth`, `fgInterpolationPoints`, `fgEstimatePoints`, `fgContrastThreshold`, `fgNormalThreshold`, `fgGradientThreshold`, `fgMaxRayLength`, `fgPreview`, `fgCacheDirectLight`, `fgCheckVisibility`, `fgLightLeakReduction`, `fgUseLegacy`, `fgAccuracy`, `fgSmooth`, `fgDisableMinRadius`, `fgUseCache` (`Irradiance`…); path tracer `ptNumPaths`, `ptPointSize`, `ptCacheDirectLight`, `ptCheckVisibility`, `ptPreview`, `ptFilterSize`, `ptFilterType`; Monte Carlo `mcRays`, `mcDepth`, `mcMaxRayLength`; `prepassMinSampleRate`, `prepassMaxSampleRate` |
| `EnvironmentSettings` | `giEnvironment` and `rtEnvironment` (`None`, `SkyLight`, `IBL`), `giEnvironmentIntensity`, `rtEnvironmentIntensity`, `skyLightColor` (`r`, `g`, `b`, `a`), `iblImageFile`, `iblTurnDome`, `iblGIEnvBlur` |
| `RenderSettings` | `bias`, `maxRayDepth`, `shadowDepth`, `maxShadowRays`, `minShadowRays` |
| `VertexBakeSettings` / `VertexBakeSamplingOptions` | `type` (`PerVertex`, `TriangleSubdiv`), `minSamples`, `maxSamples`, `footPrintScale`, `vertexBias`, `filter`, `filterSize`, `filterShape`, `filterNormalDev` |
| `TextureBakeSettings` / `AASettings` | `samplingMode` (`Adaptive`, `SuperSampling`), `contrast`, `minSampleRate`, `maxSampleRate`, `filter` (`Box`, `Triangle`, `Gauss`), `filterSize` (`x`, `y`), `edgeTracing`, `conservativeRasterization` |
| `ADSSettings` | `useSSE` (`AutoDetect`…), `useInstancing` (`Never`…) |
| `RNMSettings` | `components`: `DirectLight`, `FinalGather` |
| `FrameSettings` | `renderType` |
| `SurfaceTransferSettings` | `targets` (XInclude to `../texture_alltextures.xml`, or inline `SurfaceTransferTexture` entries) |
| `RenderComponents` | child of `TextureBakeSettings`; populated with `lightPass` for texture shadow-map jobs |
| `VertexBakeComponents` | child of `VertexBakeSettings`; populated with `lightPass` for vertex shadow-map jobs |

**[O]** The host does not validate the root element's tag name in `etc\template.xml`; it fetches
the document root and looks up each section by child element name (creating missing sections when
writing, or skipping optional sections when querying with find-only). Providing all sections above
under a single root (e.g. `<ILConfig xmlns:xi="http://www.w3.org/2001/XInclude">`) satisfies every
host lookup.

### Which configuration files are written, and when

| file | written when | key content |
| --- | --- | --- |
| `config-render.xml` | **[O]** "render from camera" mode | camera render; final gather forced to the irradiance cache |
| `config-texture.xml` | **[O]** there are texture-mapped surfaces | `SurfaceTransfer` with `SurfaceTransferSettings` and `targets` |
| `config-vertex.xml` | **[O]** there are vertex-mapped surfaces | `VertexTransfer` with `VertexBakeSettings` and `targets` |
| `config-shadowmaps.xml` | **[O]** there are texture shadow maps | `lightPass` → `LightPassEntry` (`lights`, `affectedTargets`, `bakeType = ShadowMap`); `enableGI = false` |
| `config-shadowmapsvertex.xml` | **[O]** there are vertex shadow maps | the same, on `VertexBakeComponents` |
| `config-lightprobe.xml` | **[O]** there are probe volumes | `PointCloudBake` → `PointCloudBakeSettings` and `targets` → `PCBakeTarget` (`sourceType = PointCloudFile`, `input`, `outputFile`) |

### Texture targets

**[O]** These are split across files and joined with **XInclude**
(`http://www.w3.org/2001/XInclude`, `<include href="…">`):

- `texture_alltextures.xml` lists the textures;
- each `texture_<n>.xml` holds the `split`s of one texture;
- the `.splits.xml` suffix appears too.

**[O]** Observed names:

- `SurfaceTransferTarget` with `sourceSurfaces` / `element`, `target`, `UVBias`, `UVScale`;
- `SurfaceTransferTexture` with `textureName`, `targetSurfaces`, `hasResolutionOverride`,
  `resolutionOverride` (`x`, `y`), `hasUVSetOverride`, `UVSetOverride = LightmapUV`;
- `texture` with `name`, `targetfile`, `textureresolution` (`width`, `height`), `split`,
  `textureregion` (`x0`, `y0`, `x1`, `y1`), `id`.

### Vertex targets

**[O]** `vertex_alltargets.xml` and `vertex.<n>.xml`, joined with the same XInclude mechanism.

### Probe point clouds

**[O]** For each probe volume, the host writes `<actor>_dough.xml`, an XML point cloud:

```xml
<pointCloud>
  <header>
    <version>1.0</version>
    <description>IL Point Cloud</description>
    <compression>…</compression>
    <objectToWorldMatrix>…</objectToWorldMatrix>
    <numPoints>…</numPoints>
    <boundingBoxMinCorner>…</boundingBoxMinCorner>
    <boundingBoxMaxCorner>…</boundingBoxMaxCorner>
    <pointSize>…</pointSize>
    <numVariables>…</numVariables>
    <variableDefinition>
      <variableName/><dataTypeSize/><dataTypeCount/><type/><typeId/>
    </variableDefinition>
  </header>
  <body>
    <doughPoint><position/><normal/><index/></doughPoint>
    …
  </body>
</pointCloud>
```

**[O]** The element names. **[I]** The nesting shown: whether fields are elements or attributes
is not confirmed.

**[O]** `etc\shlighting.lua` is copied into the job directory next to the point clouds.
