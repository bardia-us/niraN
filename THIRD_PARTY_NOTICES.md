# Third-party notices

## Xray-core

- Project: <https://github.com/XTLS/Xray-core>
- Bundled version: `v26.11.9`
- License: Mozilla Public License 2.0 (MPL-2.0)
- Provisioning: `tool/download_xray.ps1` downloads the official Windows x64
  archive and verifies its pinned SHA-256 before use.

The complete Xray license is distributed as `xray/LICENSE` in the Windows
bundle.

## sing-box

- Project: <https://github.com/SagerNet/sing-box>
- Bundled version: `v1.14.6` (official Windows amd64 release)
- License: GNU General Public License v3.0 or later (GPL-3.0-or-later)
- Use: TUN frontend only; traffic is forwarded to the existing local Xray
  SOCKS inbound.
- Provisioning: `tool/download_sing_box.ps1` downloads the official archive
  and verifies its pinned SHA-256 before use.

The complete sing-box license is distributed as `sing-box/LICENSE` in the
Windows bundle.

## Twemoji country flags

- Project: <https://github.com/jdecked/twemoji>
- Asset version: `17.0.3`
- Graphics license: Creative Commons Attribution 4.0 (CC BY 4.0)

Only Unicode country-flag PNG assets are bundled. The graphics license is
distributed as `assets/flags/twemoji/LICENSE-GRAPHICS` in the Flutter asset
bundle. No platform-vendor emoji artwork is included.

## Wintun

- Project: <https://www.wintun.net/>
- Bundled version: `0.14.1` (amd64)
- Distribution terms: Wintun Prebuilt Binaries License
- Provisioning: `tool/download_wintun.ps1` downloads the official archive and
  verifies its pinned SHA-256 before use.

The complete prebuilt-binary license is distributed as
`xray/WINTUN_LICENSE.txt` in the Windows bundle.

## Flutter and Dart packages

Flutter and Dart dependencies retain their respective licenses. Flutter emits
their generated notices in `data/flutter_assets/NOTICES.Z` in every release
bundle.


## Aether and Psiphon (Windows 0.4.1)
Aether 2.4.0 source: https://github.com/patterniha/Aether/tree/d58f9d568083129ce2c767c85054021eb3ee6a38 (AGPL-3.0).
Psiphon tunnel core and bundled dependencies retain the GPL-3.0 and third-party notices in `aether/LICENSES` and `aether/NOTICE.txt`.
Our single-file `aether/src/https.rs` patch enables peer/hostname checks for HTTPS API/DoH and loads Windows ROOT certificates. Source patch and build recipe are included under `aether/source-patches`; exact native and helper hashes are in `aether/runtime-manifest.json` and `aether/helpers-manifest.json`. The underlying protocol release remains 2.4.0. Native tests reject untrusted API certificates and wrong hostnames. Upstream CLI help text about unchecked API certificates is stale for this patched build.
Microsoft VC runtime redistribution DLLs are provided app-locally next to Aether; their hashes are recorded with helper inputs. Xray and sing-box versions are unchanged.
