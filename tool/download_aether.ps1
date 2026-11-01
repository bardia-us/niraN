[CmdletBinding()]
param(
  [string]$VerifiedArchive,
  [string]$ServerEntries = (Join-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) 'niraNG/android/app/src/main/assets/aether-psiphon-server-entries.dat')
)
$ErrorActionPreference='Stop'
$project=Split-Path $PSScriptRoot -Parent
$destination=Join-Path $project 'windows/aether/bin'
$asset='aether-windows-x86_64.zip'
$expected='84abf564b5549d4fec2e6b8ecde17a8309ffd4a829b3f96a412322cfb0e5e3be'
$temporary=Join-Path ([IO.Path]::GetTempPath()) ('niran-aether-'+[guid]::NewGuid().ToString('N'))
try {
  New-Item -ItemType Directory -Path $temporary -Force | Out-Null
  if(!$VerifiedArchive) {
    $VerifiedArchive=Join-Path $temporary $asset
    Invoke-WebRequest -Uri "https://github.com/patterniha/Aether/releases/download/v2.4.0/$asset" -OutFile $VerifiedArchive
  }
  if((Get-FileHash -LiteralPath $VerifiedArchive).Hash.ToLowerInvariant() -ne $expected) {throw 'Aether helper archive SHA256 mismatch'}
  $extract=Join-Path $temporary 'extract'
  Expand-Archive -LiteralPath $VerifiedArchive -DestinationPath $extract
  $helpers=@(Get-ChildItem -LiteralPath $extract -Recurse -File -Filter 'psiphon-tunnel-core.exe')
  $licenses=@(Get-ChildItem -LiteralPath $extract -Recurse -Directory -Filter LICENSES)
  if($helpers.Count -ne 1 -or $licenses.Count -ne 1) {throw 'Aether archive has missing or duplicate helper/license paths'}
  if(!(Test-Path -LiteralPath (Join-Path $licenses[0].FullName 'aether-LICENSE.txt')) -or !(Test-Path -LiteralPath (Join-Path $licenses[0].FullName 'psiphon-tunnel-core-LICENSE.txt'))) {throw 'Native license texts missing'}
  New-Item -ItemType Directory -Path $destination -Force | Out-Null
  Copy-Item -LiteralPath $helpers[0].FullName -Destination (Join-Path $destination 'psiphon-tunnel-core.exe') -Force
  Copy-Item -LiteralPath $licenses[0].FullName -Destination $destination -Recurse -Force
  Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'aether-windows-https-peer.patch') -Destination (Join-Path $destination 'LICENSES/nira-windows-https-peer.patch') -Force
  @'
niraN Aether runtime
===================
Aether 2.4.0 (AGPL-3.0-only), compiled from:
https://github.com/patterniha/Aether/tree/d58f9d568083129ce2c767c85054021eb3ee6a38
Local HTTPS authentication patch: LICENSES/nira-windows-https-peer.patch
Reproducible build: tool/build_aether_windows.ps1 in niraN source.
Aether license: LICENSES/aether-LICENSE.txt
Psiphon helper source: https://github.com/Psiphon-Labs/psiphon-tunnel-core
Pinned release build recipe: https://github.com/patterniha/Aether/blob/v2.4.0/psiphon-build.sh
Psiphon license and third-party notices are in LICENSES/.
Helper archive: patterniha/Aether v2.4.0 aether-windows-x86_64.zip
SHA256: 84abf564b5549d4fec2e6b8ecde17a8309ffd4a829b3f96a412322cfb0e5e3be
The stock Aether executable is intentionally not installed: API TLS peer and
hostname verification must be present in the separately built patched binary.
'@ | Set-Content -LiteralPath (Join-Path $destination 'NOTICE.txt') -Encoding utf8NoBOM
  $helperHash=(Get-FileHash -LiteralPath (Join-Path $destination 'psiphon-tunnel-core.exe')).Hash.ToLowerInvariant()
  $entriesHash='7a33b4b814df670bec3765989010230a90fd0a37a1672f4138f26166f8420f1c'
  if((Get-FileHash -LiteralPath $ServerEntries).Hash.ToLowerInvariant() -ne $entriesHash -or @(Get-Content -LiteralPath $ServerEntries).Count -ne 429) {throw 'Signed Psiphon bootstrap entries do not match the verified source artifact'}
  Copy-Item -LiteralPath $ServerEntries -Destination (Join-Path $destination 'psiphon_servers.dat') -Force
  @{version='2.4.0';archiveSha256=$expected;psiphonSha256=$helperHash;serverEntriesSha256=$entriesHash;serverEntriesCount=429;signedPackageSha256='a806792f312e6e83b80bf1ddee4f1c23fcb107eb2fa4ff641c5b8fc987eeebf7'} | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $destination 'helpers-manifest.json') -Encoding utf8NoBOM
} finally {
  $resolved=[IO.Path]::GetFullPath($temporary)
  $tempRoot=[IO.Path]::GetFullPath([IO.Path]::GetTempPath())
  if($resolved.StartsWith($tempRoot,[StringComparison]::OrdinalIgnoreCase) -and (Split-Path -Leaf $resolved).StartsWith('niran-aether-',[StringComparison]::Ordinal)) {Remove-Item -LiteralPath $resolved -Recurse -Force}
}
