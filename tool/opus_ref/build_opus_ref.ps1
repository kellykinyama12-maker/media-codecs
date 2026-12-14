# build_opus_ref.ps1 - build the libopus *reference* DLL used by the pure-Dart
# Opus port's cross-check tests (test/opus/). Test-only: never shipped.
#
# Builds pinned libopus as FIXED_POINT, no SIMD, DISABLE_FLOAT_API, with every
# internal (non-static) symbol exported, so Dart tests can call individual C
# functions (ec_enc_*, silk_NLSF2A, quant_all_bands, ...) through FFI and
# compare them bit-for-bit with their Dart ports.
#
# Requires gcc (MinGW-w64) on PATH. Output: .opus-ref/opus_ref.dll

[CmdletBinding()]
param([string] $Version = '1.5.2')

$ErrorActionPreference = 'Stop'
$root = Split-Path (Split-Path $PSScriptRoot)          # package root
$refDir = Join-Path $root '.opus-ref'
$src = Join-Path $refDir "opus-$Version"
New-Item -ItemType Directory -Force $refDir | Out-Null

if (-not (Test-Path $src)) {
  $tgz = Join-Path $refDir "opus-$Version.tar.gz"
  curl.exe -sSL -o $tgz "https://downloads.xiph.org/releases/opus/opus-$Version.tar.gz"
  if ($LASTEXITCODE -ne 0) { throw 'download failed' }
  tar -xzf $tgz -C $refDir
  if ($LASTEXITCODE -ne 0) { throw 'extract failed' }
}

function Get-MkList([string] $file, [string] $var) {
  $text = Get-Content (Join-Path $src $file) -Raw
  $m = [regex]::Match($text, "(?m)^$var\s*=((?:.*\\\r?\n)*.*)$")
  if (-not $m.Success) { throw "$var not found in $file" }
  return $m.Groups[1].Value -split '[\\\s]+' | Where-Object { $_ }
}

$sources = @()
$sources += Get-MkList 'celt_sources.mk' 'CELT_SOURCES'
$sources += Get-MkList 'silk_sources.mk' 'SILK_SOURCES'
$sources += Get-MkList 'silk_sources.mk' 'SILK_SOURCES_FIXED'
$sources += Get-MkList 'opus_sources.mk' 'OPUS_SOURCES'
$sources = $sources | ForEach-Object { Join-Path $src $_ }
$sources += Join-Path $PSScriptRoot 'opus_ref_shim.c'

$out = Join-Path $refDir 'opus_ref.dll'
$gccArgs = @(
  '-O2', '-shared', '-o', $out,
  '-DOPUS_BUILD', '-DFIXED_POINT=1', '-DDISABLE_FLOAT_API', '-DVAR_ARRAYS',
  '-DHAVE_LRINT', '-DHAVE_LRINTF',
  "-I$src\include", "-I$src\celt", "-I$src\silk", "-I$src\silk\fixed",
  "-I$src\src", "-I$src",
  '-Wl,--export-all-symbols', '-static-libgcc'
) + $sources

& gcc @gccArgs
if ($LASTEXITCODE -ne 0) { throw "gcc failed ($LASTEXITCODE)" }
Write-Host "Built: $out" -ForegroundColor Green
