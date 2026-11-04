# build_native.ps1 — build the mediacodecs_ffi shared library (Windows).
#
# Pass a vcpkg toolchain to link the codec libraries, e.g.:
#   vcpkg install opus libvpx openh264
#   ./native/scripts/build_native.ps1 -Vcpkg C:\vcpkg
#
# Without -Vcpkg the library still builds, with each missing codec compiled as
# a no-op stub.

[CmdletBinding()]
param(
  [string] $Vcpkg,
  [ValidateSet('Release', 'Debug')] [string] $Config = 'Release'
)

$ErrorActionPreference = 'Stop'
$root = Split-Path (Split-Path $PSScriptRoot)   # repo root
$shim = Join-Path $root 'native\mediacodecs_ffi'

$vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
$vs = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
if (-not $vs) { throw 'Visual Studio with VC Tools not found' }
$vcvars = Join-Path $vs 'VC\Auxiliary\Build\vcvars64.bat'

$cmake = (Get-Command cmake -ErrorAction SilentlyContinue).Source
if (-not $cmake) { throw 'cmake not found on PATH' }

$toolchainArg = ''
if ($Vcpkg) {
  $tc = Join-Path $Vcpkg 'scripts\buildsystems\vcpkg.cmake'
  if (-not (Test-Path $tc)) { throw "vcpkg toolchain not found at $tc" }
  $toolchainArg = "-DCMAKE_TOOLCHAIN_FILE=$tc"
}

Push-Location $shim
try {
  cmd /c "`"$vcvars`" >nul && `"$cmake`" -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=$Config $toolchainArg && `"$cmake`" --build build"
  if ($LASTEXITCODE -ne 0) { throw "build failed ($LASTEXITCODE)" }
} finally {
  Pop-Location
}

$dll = Join-Path $shim 'build\mediacodecs_ffi.dll'
Write-Host "`nBuilt: $dll (exists: $(Test-Path $dll))" -ForegroundColor Green
