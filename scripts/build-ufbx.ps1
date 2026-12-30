# Builds third_party/ufbx/bear_ufbx.lib using MSVC x64 (required by Odin FFI on Windows).
$ErrorActionPreference = "Stop"
$RepoRoot = Split-Path -Parent $PSScriptRoot
$UfbxDir = Join-Path $RepoRoot "third_party\ufbx"

$vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
if (-not (Test-Path $vswhere)) {
    throw "vswhere.exe not found; install Visual Studio C++ Build Tools"
}
$vsPath = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
if (-not $vsPath) {
    throw "No Visual Studio installation with C++ x64 tools found"
}
$vcvars = Join-Path $vsPath "VC\Auxiliary\Build\vcvars64.bat"

$cmd = "`"$vcvars`" && cl /nologo /c /O2 /MT /DNDEBUG /W2 /Fo`"$UfbxDir\ufbx.obj`" `"$UfbxDir\ufbx.c`" && cl /nologo /c /O2 /MT /DNDEBUG /W3 /Fo`"$UfbxDir\bear_ufbx.obj`" `"$UfbxDir\bear_ufbx.c`" && lib /nologo /OUT:`"$UfbxDir\bear_ufbx.lib`" `"$UfbxDir\ufbx.obj`" `"$UfbxDir\bear_ufbx.obj`""
cmd /c $cmd
if ($LASTEXITCODE -ne 0) { throw "Failed to build bear_ufbx.lib" }

Remove-Item "$UfbxDir\ufbx.obj", "$UfbxDir\bear_ufbx.obj" -ErrorAction SilentlyContinue
Write-Host "Built: $UfbxDir\bear_ufbx.lib"
