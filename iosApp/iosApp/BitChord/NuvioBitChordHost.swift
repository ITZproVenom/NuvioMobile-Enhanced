import Foundation
import SwiftUI
import ComposeApp

@MainActor
final class NuvioBitChordHost: ObservableObject {
    @Published var showSettings = false
    private var registered = false
    private var mediaTitle: String?
    private var mediaSubtitle: String?
    private var estimatedStart: Int64?

    private struct Playback: Decodable {
        let title: String
        let subtitle: String?
        let artworkCandidates: [String]?
        let playing: Bool
        let live: Bool
        let position: Int64
        let duration: Int64
        let profile: Int32
    }

    func register() {
        guard !registered else { return }
        registered = true
        BitChordMenuEntryKt.registerBitChordPlaybackListener { [weak self] payload in
            DispatchQueue.main.async { self?.receive(payload) }
        }
        BitChordMenuEntryKt.registerBitChordMenuOpener { [weak self] in
            DispatchQueue.main.async { self?.showSettings = true }
        }
    }

    func sceneChanged(_ nowActive: Bool) {
        // Losing focus is not a playback stop. Keep the last activity while iOS allows it.
        NativeRPC.shared.sceneChanged(active: nowActive)
    }

    private func reset() {
        mediaTitle = nil
        mediaSubtitle = nil
        estimatedStart = nil
        NativeRPC.shared.clear()
    }

    private func receive(_ payload: String?) {
        guard !BitChordMenuEntryKt.isBitChordHostPrivateViewing() else { reset(); return }
        guard let payload, let data = payload.data(using: .utf8),
              let item = try? JSONDecoder().decode(Playback.self, from: data),
              item.profile == ProfileRepository.shared.activeProfileId,
              !item.title.isEmpty else { reset(); return }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let start = now - min(max(0, item.position), 30 * 24 * 60 * 60 * 1000)
        if mediaTitle != item.title || mediaSubtitle != item.subtitle ||
            estimatedStart.map({ abs($0 - start) > 2500 }) != false {
            estimatedStart = start
        }
        mediaTitle = item.title
        mediaSubtitle = item.subtitle
        let end = (!item.live && item.duration > 0 && item.duration <= 30 * 24 * 60 * 60 * 1000)
            ? estimatedStart.map { $0 + item.duration } : nil
        NativeRPC.shared.update(
            title: item.title, subtitle: item.subtitle, start: estimatedStart, end: end,
            playing: item.playing, artworkCandidates: item.artworkCandidates ?? []
        )
    }
}
