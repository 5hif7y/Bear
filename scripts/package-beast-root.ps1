# Builds Bear and assembles a drop-in BEAST_ROOT directory (docs/spec/01-installation.md).
# Usage: .\scripts\package-beast-root.ps1 [-Dest .\dist-root]
param(
    [string]$Dest = "dist-root"
)

$ErrorActionPreference = "Stop"
$RepoRoot = Split-Path -Parent $PSScriptRoot
Push-Location $RepoRoot
try {
    New-Item -ItemType Directory -Force -Path "$Dest\bin", "$Dest\etc", "$Dest\jobs\temp\result" | Out-Null

    if (-not (Test-Path "third_party\ufbx\bear_ufbx.lib")) {
        & "$PSScriptRoot\build-ufbx.ps1"
    }

    odin build src/bear -out:"$Dest\bin\bear.exe" -o:speed -vet -strict-style
    if ($LASTEXITCODE -ne 0) { throw "odin build failed" }

    Copy-Item "$Dest\bin\bear.exe" "$Dest\bin\thebeast-64.exe" -Force
    Copy-Item "$Dest\bin\bear.exe" "$Dest\bin\thebeast.exe" -Force
    Copy-Item "dist\bin\renderlocal.bat" "$Dest\bin\renderlocal.bat" -Force
    Copy-Item "dist\bin\renderdist.bat" "$Dest\bin\renderdist.bat" -Force
    Copy-Item "dist\etc\template.xml" "$Dest\etc\template.xml" -Force
    Copy-Item "dist\etc\shlighting.lua" "$Dest\etc\shlighting.lua" -Force

    $absDest = (Resolve-Path $Dest).Path
    Write-Host "BEAST_ROOT assembled at: $absDest"
    Write-Host "Set environment variable: `$env:BEAST_ROOT = '$absDest'"
} finally {
    Pop-Location
}
