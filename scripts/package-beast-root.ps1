# Builds Bear and assembles a drop-in BEAST_ROOT directory (docs/spec/01-installation.md).
# Usage: .\scripts\package-beast-root.ps1 [-Dest .\dist-root] [-OdinExe odin]
param(
    [string]$Dest = "dist-root",
    [string]$OdinExe = ""
)

$ErrorActionPreference = "Stop"
$RepoRoot = Split-Path -Parent $PSScriptRoot
Push-Location $RepoRoot
try {
    if ([string]::IsNullOrWhiteSpace($OdinExe)) {
        $cmd = Get-Command odin -ErrorAction SilentlyContinue
        if ($cmd) {
            $OdinExe = $cmd.Source
        } elseif (Test-Path "C:\Software\Odin-dec-2026\odin.exe") {
            $OdinExe = "C:\Software\Odin-dec-2026\odin.exe"
        } else {
            throw "odin compiler not found on PATH; pass -OdinExe <path>"
        }
    }

    New-Item -ItemType Directory -Force -Path "$Dest\bin", "$Dest\etc", "$Dest\jobs\temp\result" | Out-Null

    if (-not (Test-Path "third_party\ufbx\bear_ufbx.lib") -or -not (Test-Path "third_party\ufbx\bear_ufbx_x86.lib")) {
        & "$PSScriptRoot\build-ufbx.ps1" -Arch all
    }

    & $OdinExe build src/bear -target:windows_amd64 -out:"$Dest\bin\bear.exe" -o:speed -vet -strict-style
    if ($LASTEXITCODE -ne 0) { throw "odin x64 build failed" }
    Copy-Item "$Dest\bin\bear.exe" "$Dest\bin\thebeast-64.exe" -Force

    & $OdinExe build src/bear -target:windows_i386 -out:"$Dest\bin\thebeast.exe" -o:speed -vet -strict-style
    if ($LASTEXITCODE -ne 0) { throw "odin x86 build failed" }

    Copy-Item "dist\bin\renderlocal.bat" "$Dest\bin\renderlocal.bat" -Force
    Copy-Item "dist\bin\renderdist.bat" "$Dest\bin\renderdist.bat" -Force
    Copy-Item "dist\etc\template.xml" "$Dest\etc\template.xml" -Force
    Copy-Item "dist\etc\shlighting.lua" "$Dest\etc\shlighting.lua" -Force

    $required = @(
        "$Dest\bin\thebeast-64.exe",
        "$Dest\bin\thebeast.exe",
        "$Dest\bin\renderlocal.bat",
        "$Dest\bin\renderdist.bat",
        "$Dest\etc\template.xml",
        "$Dest\etc\shlighting.lua"
    )
    foreach ($f in $required) {
        if (-not (Test-Path $f)) { throw "Missing required BEAST_ROOT file: $f" }
    }

    $ver64 = & "$Dest\bin\thebeast-64.exe" --version
    if ($LASTEXITCODE -ne 0) { throw "thebeast-64.exe --version failed" }
    $ver32 = & "$Dest\bin\thebeast.exe" --version
    if ($LASTEXITCODE -ne 0) { throw "thebeast.exe --version failed" }

    $absDest = (Resolve-Path $Dest).Path
    Write-Host "BEAST_ROOT assembled (x64: $ver64 | x86: $ver32) at: $absDest"
    Write-Host "Set environment variable: `$env:BEAST_ROOT = '$absDest'"
    Write-Host "For UE3 editors that load ILPointCloudLib.dll, copy ILPointCloudLib/build/x86/ILPointCloudLib.dll (or x64) into <Game>\Binaries\."
} finally {
    Pop-Location
}
