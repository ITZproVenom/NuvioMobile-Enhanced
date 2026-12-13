# Native migration ledger

This is a staged, separate iOS target, not the existing Nuvio binary.
No Kotlin/Compose framework or bridge may enter the new target.

| Area | Implemented in source | Remaining / verification |
| --- | --- | --- |
| Native UI | Home, search, details, library, settings, live TV | original UI parity, accessibility and iPad checks |
| Add-ons | HTTPS manifest, catalog and pagination, metadata, streams, search, external subtitles | manifest capability negotiation, refresh and reorder implemented; configuration and sync remain |
| Playback | AVPlayer, guarded resume/retry, speed/seek preferences, bitrate preference, embedded tracks, SRT/VTT overlay, AirPlay picker | MPV format parity, custom headers, ASS, advanced rendering, device-tested AirPlay |
| Library | saved items, collections, local profiles, history, watched/unwatched | cross-device account and watch tracking |
| Offline | iOS background direct-file transfers, progress, task pause/resume, secure restart, storage total, reattach, cancel, delete, Files import, per-profile ownership | device validation, byte-resume after interruption, HLS, batch |
| Live TV | HTTPS/local M3U playlist, groups, favorites, search, profile isolation, XMLTV now/next guide | persistent/compressed EPG, provider authentication, catch-up |
| RPC | original STRATA-pinned Swift gateway, Keychain, test and playback presence | real device/account validation, server-side visibility |
| Media sources | standard HTTPS streams; authenticated WebDAV offline browsing; Jellyfin/Emby sign-in, libraries, search and direct/HLS negotiation | opt-in Jellyfin/Emby session reporting and server resume implemented; server device validation, full bidirectional library sync, WebDAV streaming, Plex/Silo, other cloud/debrid providers, torrent, Usenet, plugins |
| Testing | model/parser tests and IPA packaging workflow | Xcode compile, simulator tests, device testing |

Do not report feature parity or publish a stable replacement until the remaining areas
have real implementations and verified tests. The original repository's legacy files
are retained for reference only and excluded from the Swift target.
