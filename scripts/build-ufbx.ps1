# Builds third_party/ufbx/bear_ufbx.lib (x64) and bear_ufbx_x86.lib (x86) using MSVC.
param(
    [ValidateSet("all", "x64", "x86")]
    [string]$Arch = "all"
)

$ErrorActionPreference = "Stop"
$RepoRoot = Split-Path -Parent $PSScriptRoot
$UfbxDir = Join-Path $RepoRoot "third_party\ufbx"

$vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
if (-not (Test-Path $vswhere)) {
    throw "vswhere.exe not found; install Visual Studio C++ Build Tools"
}
$vsPath = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
if (-not $vsPath) {
    throw "No Visual Studio installation with C++ x86/x64 tools found"
}

function Build-UfbxLib($vcvarsName, $outLibName, $tag) {
    $vcvars = Join-Path $vsPath "VC\Auxiliary\Build\$vcvarsName"
    $uObj = Join-Path $UfbxDir "ufbx_$tag.obj"
    $bObj = Join-Path $UfbxDir "bear_ufbx_$tag.obj"
    $outLib = Join-Path $UfbxDir $outLibName
    $cmd = "`"$vcvars`" >nul && cl /nologo /c /O2 /MT /DNDEBUG /W2 /Fo`"$uObj`" `"$UfbxDir\ufbx.c`" && cl /nologo /c /O2 /MT /DNDEBUG /W3 /Fo`"$bObj`" `"$UfbxDir\bear_ufbx.c`" && lib /nologo /OUT:`"$outLib`" `"$uObj`" `"$bObj`""
    cmd /c $cmd
    if ($LASTEXITCODE -ne 0) { throw "Failed to build $outLibName" }
    Remove-Item $uObj, $bObj -ErrorAction SilentlyContinue
    Write-Host "Built: $outLib"
}

if ($Arch -eq "all" -or $Arch -eq "x64") {
    Build-UfbxLib "vcvars64.bat" "bear_ufbx.lib" "x64"
}
if ($Arch -eq "all" -or $Arch -eq "x86") {
    Build-UfbxLib "vcvars32.bat" "bear_ufbx_x86.lib" "x86"
}
