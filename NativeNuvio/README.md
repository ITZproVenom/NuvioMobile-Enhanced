# Nuvio Native (Swift rewrite preview)

A standalone SwiftUI iOS target, not a Kotlin/Compose wrapper. The original project remains in the repository for reference and is not compiled or linked by this target.

The RPC transport is the original BitChord-iOS Swift source at 390b05884987c018b2efffaef535a92d9f3d9999 (GPL-3.0), the same revision used by STRATA. The native host stores a manually supplied account credential in Keychain, validates before replacing it, retains it when the gateway refuses authentication, and clears it only on explicit disconnect. This is an unofficial account-token client; Discord may restrict its use. A READY session does not prove that other clients can see an activity.

Preview features: HTTPS add-on manifests, catalog browsing, add-on search, basic metadata, episodes, local saved titles, AVPlayer-compatible HTTPS video streams, Swift RPC settings, and a playback-driven presence/test card.

Not migrated: existing accounts/sync, torrent/usenet, plugins, downloads, libmpv formats/advanced controls, subtitles/customization, debrid, integrations, and complete feature parity. No old RPC code is linked. Separate bundle ID com.nuvio.media.native prevents overwriting the existing app while testing.

Build: run xcodegen generate inside NativeNuvio, then build the NativeNuvio scheme with Xcode. The branch-specific GitHub workflow produces an unsigned IPA.

Upstream attribution: https://github.com/maanya145/BitChord-iOS and Kizzy (yzziK). See repository GPL-3.0 LICENSE.

Stage 2: native continue-watching and local progress, resume, playback speed/seek, offline direct-file downloads with cancellation and local playback, and authorized HTTPS M3U live TV. Downloads are foreground only; HLS offline, torrent/usenet, EPG, and cloud sync are not implemented. No credentials are needed for these local features. Still awaiting compilation/device validation.

Stage 3: local profiles isolate add-ons, saved items and watch history. Default profile retains previous keys. Downloads and live TV remain device-shared; profile switching disables RPC. Embedded AVPlayer audio and subtitle track selection added; external subtitles and non-AVPlayer codecs are still pending. Native unit-test target and CI test step added; test execution pending.

Stage 4: stream provider labels, source filtering, explicit unsupported transports, add-on subtitle discovery, bounded HTTPS external subtitle download and native SRT/WebVTT rendering. Embedded tracks remain supported. Headers requiring a proxy, torrent and advanced subtitle formats are not yet supported. Added parser and stream compatibility tests; CI/device validation pending.

Stage 5: native Files video import, manual watched/unwatched state, profile guard on progress writes, and a migration ledger. CI uses macos-latest (the runner family used by STRATA) instead of the previous queued xcode-27 label. Actual runner availability and compile results remain unverified.
