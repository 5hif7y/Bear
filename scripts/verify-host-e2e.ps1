# End-to-end UE3 host emulator verifying BEAST_ROOT (x64 + x86), renderlocal.bat,
# renderdist.bat + --worker queue, direct Beast CLI flags, and optional ILPointCloudLib.dll.
param(
    [string]$BeastRoot = "dist-root"
)

$ErrorActionPreference = "Stop"
$RepoRoot = Split-Path -Parent $PSScriptRoot
Push-Location $RepoRoot
try {
    $absRoot = (Resolve-Path $BeastRoot).Path
    $env:BEAST_ROOT = $absRoot

    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) "bear_host_e2e"
    if (Test-Path $tmp) { Remove-Item $tmp -Recurse -Force }
    $jobDir = Join-Path $tmp "job_001"
    $dataDir = Join-Path $jobDir "data"
    $resDir = Join-Path $jobDir "result"
    New-Item -ItemType Directory -Force -Path $dataDir, $resDir | Out-Null

    # Minimal ASCII FBX scene (1 lit quad + 1 point light)
    $ueditFbx = @"
; FBX 6.1.0 project file
Objects: {
    Model: "Model::FloorMesh", "Mesh" {
        Properties60: {
            Property: "RenderStats", "KString", "", "PrimaryVisibility=true"
        }
        Vertices: -2,-2,0, 2,-2,0, 2,2,0, -2,2,0
        PolygonVertexIndex: 0,1,2,-4
        LayerElementNormal: 0 {
            MappingInformationType: "ByVertice"
            ReferenceInformationType: "Direct"
            Normals: 0,0,1, 0,0,1, 0,0,1, 0,0,1
        }
        LayerElementUV: 0 {
            Name: "LightmapUV"
            MappingInformationType: "ByVertice"
            ReferenceInformationType: "Direct"
            UV: 0.1,0.1, 0.9,0.1, 0.9,0.9, 0.1,0.9
        }
    }
    Material: "Material::MatFloor", "" {
        Properties60: {
            Property: "DiffuseColor", "ColorRGB", "", 0.8, 0.8, 0.8
        }
    }
}
Connections: {
    Connect: "OO", "Material::MatFloor", "Model::FloorMesh"
}
"@
    $lightsFbx = @"
; FBX 6.1.0 project file
Objects: {
    Model: "Model::PointLight_0", "Light" {
        Properties60: {
            Property: "Lcl Translation", "Lcl Translation", "A+", 0, 0, 3
            Property: "Color", "ColorRGB", "", 1, 0.95, 0.9
            Property: "Intensity", "Number", "A+", 100
            Property: "LightType", "enum", "", 0
        }
    }
}
"@
    Set-Content -Path (Join-Path $dataDir "uedit.fbx") -Value $ueditFbx -Encoding ASCII
    Set-Content -Path (Join-Path $dataDir "lights.fbx") -Value $lightsFbx -Encoding ASCII
    Set-Content -Path (Join-Path $dataDir "files.xml") -Value '<inputspecification version="1"><filelist><file>lights.fbx</file><file>uedit.fbx</file></filelist></inputspecification>' -Encoding UTF8

    $probesXml = @"
<pointCloud>
  <header><version>1.0</version><description>IL Point Cloud</description><numPoints>1</numPoints></header>
  <body><doughPoint><position>0 0 1</position><normal>0 0 1</normal><index>0</index></doughPoint></body>
</pointCloud>
"@
    Set-Content -Path (Join-Path $dataDir "probes.xml") -Value $probesXml -Encoding UTF8

    Set-Content -Path (Join-Path $jobDir "config-texture.xml") -Value '<ILConfig><GISettings><enableGI>true</enableGI><fgRays>16</fgRays><fgDepth>1</fgDepth></GISettings><TextureBakeSettings><texture><name>e2e.LightMapTexture2D_0</name><textureresolution><width>32</width><height>32</height></textureresolution></texture></TextureBakeSettings></ILConfig>' -Encoding UTF8
    Set-Content -Path (Join-Path $jobDir "config-vertex.xml") -Value '<ILConfig><GISettings><enableGI>false</enableGI></GISettings></ILConfig>' -Encoding UTF8
    Set-Content -Path (Join-Path $jobDir "config-lightprobe.xml") -Value '<ILConfig><GISettings><enableGI>false</enableGI></GISettings><PointCloudBake><input>probes.xml</input><outputFile>out_probes.pc</outputFile></PointCloudBake></ILConfig>' -Encoding UTF8
    Set-Content -Path (Join-Path $jobDir "config-render.xml") -Value '<ILConfig><GISettings><enableGI>false</enableGI></GISettings><FrameSettings><width>32</width><height>32</height><outputFile>out_cam.tga</outputFile></FrameSettings></ILConfig>' -Encoding UTF8

    Write-Host "=== 1. UE3 host invocation via renderlocal.bat (x64, DDS=true) ==="
    $bat = Join-Path $absRoot "bin\renderlocal.bat"
    $binDir = Join-Path $absRoot "bin"
    $filesXml = Join-Path $dataDir "files.xml"
    & cmd /c "`"$bat`" `"$jobDir`" `"$binDir`" thebeast-64.exe n `"$filesXml`" true"
    if ($LASTEXITCODE -ne 0) { throw "renderlocal.bat failed with exit code $LASTEXITCODE" }

    foreach ($expected in @(
        "out_e2e.LightMapTexture2D_0_tpRnm.xml",
        "out_e2e.LightMapTexture2D_0_tpRnm 0.dds",
        "out_e2e.LightMapTexture2D_0_tpRnm 1.dds",
        "out_e2e.LightMapTexture2D_0_tpRnm 2.dds",
        "out_e2e.LightMapTexture2D_0_tpRnm 3.dds",
        "out_FloorMesh_tpRnm.pc",
        "out_probes.pc",
        "out_cam.tga"
    )) {
        $p = Join-Path $resDir $expected
        if (-not (Test-Path $p)) { throw "Missing expected UE3 host output: $p" }
    }
    Write-Host "PASS: renderlocal.bat produced all 5 expected outputs"

    Write-Host "=== 2. Direct Beast CLI flags via x86 thebeast.exe (PE32) ==="
    $exe32 = Join-Path $absRoot "bin\thebeast.exe"
    $out32 = Join-Path $tmp "out_x86"
    New-Item -ItemType Directory -Force -Path $out32 | Out-Null
    & $exe32 -cfg (Join-Path $jobDir "config-render.xml") -job $jobDir -files $filesXml -out $out32 -tga -priority l -lic ignored
    if ($LASTEXITCODE -ne 0) { throw "x86 thebeast.exe CLI failed with exit code $LASTEXITCODE" }
    if (-not (Test-Path (Join-Path $out32 "out_cam.tga"))) { throw "x86 thebeast.exe did not produce out_cam.tga" }
    Write-Host "PASS: x86 thebeast.exe direct CLI succeeded"

    Write-Host "=== 3. Distributed queue (renderdist.bat + --worker --once) ==="
    $queueDir = Join-Path $tmp "queue"
    $qJobDir = Join-Path $queueDir "dist_job_1"
    Copy-Item $jobDir $qJobDir -Recurse -Force
    Remove-Item (Join-Path $qJobDir "result\*") -Force -ErrorAction SilentlyContinue
    $distBat = Join-Path $absRoot "bin\renderdist.bat"
    $env:BEAR_DIST_QUEUE_ONLY = "1"
    & cmd /c "`"$distBat`" `"$qJobDir`" `"$binDir`" thebeast-64.exe n `"$qJobDir\data\files.xml`" false"
    Remove-Item Env:BEAR_DIST_QUEUE_ONLY
    if ($LASTEXITCODE -ne 0) { throw "renderdist.bat queue submit failed ($LASTEXITCODE)" }

    & (Join-Path $absRoot "bin\thebeast-64.exe") --worker $queueDir --once
    if ($LASTEXITCODE -ne 0) { throw "worker execution failed ($LASTEXITCODE)" }
    $jobXml = Get-Content (Join-Path $qJobDir "job.xml") -Raw
    if ($jobXml -notmatch "<status>Done</status>") { throw "Expected Done in job.xml, got: $jobXml" }
    Write-Host "PASS: distributed queue submit -> worker -> Done succeeded"

    Remove-Item $tmp -Recurse -Force
    Write-Host "ALL HOST E2E CHECKS PASSED!"
} finally {
    Pop-Location
}
