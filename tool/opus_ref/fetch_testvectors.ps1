# fetch_testvectors.ps1 - download the official Opus conformance test vectors
# (RFC 6716 / RFC 8251) and build libopus's opus_compare tool, for
# test/opus/conformance_test.dart. Test-only; output goes to .opus-ref/.
#
# Requires gcc on PATH and the libopus source fetched by build_opus_ref.ps1.

$ErrorActionPreference = 'Stop'
$root = Split-Path (Split-Path $PSScriptRoot)
$refDir = Join-Path $root '.opus-ref'
$vectors = Join-Path $refDir 'testvectors'
New-Item -ItemType Directory -Force $vectors | Out-Null

$tgz = Join-Path $refDir 'opus_testvectors-rfc8251.tar.gz'
if (-not (Test-Path (Join-Path $vectors 'opus_newvectors\testvector01.bit'))) {
  curl.exe -sSL -o $tgz 'https://opus-codec.org/static/testvectors/opus_testvectors-rfc8251.tar.gz'
  if ($LASTEXITCODE -ne 0) { throw 'download failed' }
  tar -xzf $tgz -C $vectors
  if ($LASTEXITCODE -ne 0) { throw 'extract failed' }
}

$src = Get-ChildItem $refDir -Directory -Filter 'opus-*' | Select-Object -First 1
if (-not $src) { throw 'run build_opus_ref.ps1 first (libopus source missing)' }
$exe = Join-Path $refDir 'opus_compare.exe'
& gcc -O2 -o $exe (Join-Path $src.FullName 'src\opus_compare.c') -lm
if ($LASTEXITCODE -ne 0) { throw 'building opus_compare failed' }
Write-Host "Test vectors in $vectors; built $exe" -ForegroundColor Green
