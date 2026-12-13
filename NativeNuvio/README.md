# Nuvio Native 0.2.0 — Swift rewrite candidate

A standalone iOS 17+ SwiftUI and AVPlayer target. The original project remains in the repository for reference; no Kotlin or Compose code is compiled into the native target. The separate bundle ID `com.nuvio.media.native` permits side-by-side testing.

## Implemented in source
- Home, catalog pagination, search, title details, episodes, stream selection, collections, profile-specific libraries and watch history.
- Stremio-compatible HTTPS add-ons, capability negotiation, manifest refresh/reordering, external SRT/WebVTT subtitles.
- Native playback, saved resume, retry, rate/seek/bitrate preferences, audio and subtitle selection, AirPlay picker.
- Native background direct-file downloads, pause/resume, progress, secure retry, Files import, profile isolation.
- HTTPS and local M3U live TV, groups/favorites, XMLTV now/next guide.
- WebDAV browsing and offline import; Jellyfin/Emby login, browsing, search, direct/HLS playback negotiation and opt-in progress reporting.
- Original STRATA-pinned Swift Discord gateway, Keychain storage, opt-in activity and private viewing.

## Release gates — not passed yet
See [MIGRATION.md](MIGRATION.md) for exact remaining features. This is a **candidate**, not a feature-complete migration. No native iOS compile or on-device test has been verified at the time of this commit. Torrent/Usenet, plugin runtime, original account/cloud sync, remaining providers, libmpv formats and several advanced playback features are missing. No stable replacement is authorized.

The branch workflow must parse Swift sources, compile a Release device build, pass simulator tests, confirm arm64 and absence of Kotlin/Compose linkage, and upload a standalone unsigned IPA before any test release is described as ready. Test the IPA on real iOS hardware, including RPC activity visibility, downloads, playback and profile switching. An unsigned IPA requires signing before installation.

Build locally on a Mac: run `xcodegen generate` in NativeNuvio and build the NativeNuvio scheme.

## RPC provenance
The original BitChord-iOS Swift sources are pinned to commit 390b05884987c018b2efffaef535a92d9f3d9999 (GPL-3.0), the same revision used by STRATA. Upstream: https://github.com/maanya145/BitChord-iOS and Kizzy (yzziK). Credentials are stored in Keychain. This unofficial account-token client may be restricted by Discord; a READY session is not proof of activity visibility. No old Kotlin RPC is linked.
