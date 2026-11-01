[CmdletBinding()]
param(
  [string]$ToolchainRoot = (Join-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) 'niraNG/build/aether-toolchain'),
  [switch]$Stage
)
$ErrorActionPreference = 'Stop'
$project = Split-Path $PSScriptRoot -Parent
$source = Join-Path $project 'build/aether-native/Aether'
$pin = 'd58f9d568083129ce2c767c85054021eb3ee6a38'
$patch = Join-Path $PSScriptRoot 'aether-windows-https-peer.patch'
if ((& git -C $source rev-parse HEAD).Trim() -ne $pin) { throw 'Wrong Aether revision; clone patterniha/Aether v2.4.0 first' }
& git -C $source apply --reverse --check $patch 2>$null
if($LASTEXITCODE -ne 0) { & git -C $source apply --check $patch; if($LASTEXITCODE -ne 0){throw 'TLS patch does not apply'}; & git -C $source apply $patch }
$changed = @(& git -C $source diff --name-only)
if($changed.Count -ne 1 -or $changed[0] -ne 'aether/src/https.rs') { throw 'Unexpected native source modifications' }
$vcvars = 'C:/Program Files/Microsoft Visual Studio/2022/Community/VC/Auxiliary/Build/vcvars64.bat'
$lines = & cmd.exe /d /s /c "`"$vcvars`" && set"
if($LASTEXITCODE -ne 0) {throw 'Visual C++ x64 environment unavailable'}
foreach($line in $lines) { if($line -match '^([^=]+)=(.*)$') { [Environment]::SetEnvironmentVariable($matches[1],$matches[2],'Process') } }
$env:RUSTUP_HOME = Join-Path $ToolchainRoot 'rustup'
$env:CARGO_HOME = Join-Path $ToolchainRoot 'cargo'
$env:LIBCLANG_PATH = Join-Path $ToolchainRoot 'libclang/libclang-18.1.1.data/platlib/clang/native'
$env:CMAKE_GENERATOR = 'Ninja'
$env:PATH = "$env:CARGO_HOME/bin;D:/Android/Sdk/cmake/3.22.1/bin;$(Join-Path $ToolchainRoot 'nasm/nasm-2.16.03');$env:PATH;C:/Program Files/Git/usr/bin"
# Reuse the already compiled crypto source, whose only build adjustment quotes
# NASM's include path. It is not a change to cryptography or runtime behavior.
$boring = Get-ChildItem (Join-Path (Split-Path $ToolchainRoot -Parent) 'aether-upstream/Aether/aether/target/debug/build') -Filter 'boring-sys-*' -Directory |
  ForEach-Object { Join-Path $_.FullName 'out/boringssl' } | Where-Object { Test-Path "$_/CMakeLists.txt" } | Select-Object -First 1
if($boring) { $env:HOST_BORING_BSSL_SOURCE_PATH=$boring; $env:HOST_BORING_BSSL_ASSUME_PATCHED='1' }
$env:CARGO_TARGET_DIR = Join-Path $project 'build/aether-native/target'
$cargo = Join-Path $env:CARGO_HOME 'bin/cargo.exe'
& $cargo +1.99.1 test --locked --offline --manifest-path "$source/aether/Cargo.toml" --lib nira_https
if($LASTEXITCODE -ne 0) { throw 'Native TLS peer/hostname regression tests failed' }
& $cargo +1.99.1 build --locked --offline --release --manifest-path "$source/aether/Cargo.toml" --bin aether
if($LASTEXITCODE -ne 0) { throw 'Windows Aether release build failed' }
$binary = Join-Path $env:CARGO_TARGET_DIR 'release/aether.exe'
$manifest = [ordered]@{
  source='https://github.com/patterniha/Aether'; sourceTag='v2.4.0'; sourceCommit=$pin;
  rust='1.99.1'; tlsVerified=$true; securityPatch='nira-windows-https-peer-v1';
  securityPatchSha256=(Get-FileHash -LiteralPath $patch).Hash.ToLowerInvariant();
  aetherSha256=(Get-FileHash -LiteralPath $binary).Hash.ToLowerInvariant();
  nativeTlsTests='nira_https (peer rejection, untrusted API, wrong hostname)';
}
$manifest | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $env:CARGO_TARGET_DIR 'runtime-manifest.json') -Encoding utf8NoBOM
if($Stage) {
  $destination=Join-Path $project 'windows/aether/bin'
  New-Item -ItemType Directory -Path $destination -Force | Out-Null
  Copy-Item -LiteralPath $binary -Destination (Join-Path $destination 'aether.exe') -Force
  $redist='C:/Program Files/Microsoft Visual Studio/2022/Community/VC/Redist/MSVC/14.44.35112/x64/Microsoft.VC143.CRT'
  foreach($name in @('msvcp140.dll','vcruntime140.dll','vcruntime140_1.dll')) {
    Copy-Item -LiteralPath (Join-Path $redist $name) -Destination $destination -Force
  }
  $manifest.runtimeFiles=[ordered]@{}
  foreach($name in @('aether.exe','psiphon-tunnel-core.exe','psiphon_servers.dat','msvcp140.dll','vcruntime140.dll','vcruntime140_1.dll')) {
    $path=Join-Path $destination $name
    if(!(Test-Path -LiteralPath $path)) {throw "Missing runtime dependency $name; run download_aether.ps1 first"}
    $manifest.runtimeFiles[$name]=(Get-FileHash -LiteralPath $path).Hash.ToLowerInvariant()
  }
  $manifest | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $destination 'runtime-manifest.json') -Encoding utf8NoBOM
}
Write-Host "Verified patched Windows Aether: $binary"
