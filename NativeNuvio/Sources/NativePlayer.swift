import AVKit
import SwiftUI

struct NativePlayback: Identifiable {
    let id = UUID()
    let url: URL
    let title: String
    let subtitle: String?
}

@MainActor
final class NativePlayer: ObservableObject {
    let player: AVPlayer
    let playback: NativePlayback
    private var started = false
    private var priorPlaying: Bool?
    private var priorStart: Int64?
    private var priorEnd: Int64?
    @Published var error: String?

    init(_ playback: NativePlayback) {
        self.playback = playback
        player = AVPlayer(url: playback.url)
    }

    func start() {
        guard !started else { return }
        started = true
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        player.play()
    }

    func sample() {
        guard started else { return }
        if player.currentItem?.status == .failed {
            error = "This stream could not be played."
            NativeRPC.shared.clear()
            return
        }
        guard player.currentItem?.status == .readyToPlay else { return }
        let playing = player.timeControlStatus == .playing
        let seconds = player.currentTime().seconds
        guard seconds.isFinite else { return }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let start = now - Int64(max(0, seconds) * 1000)
        let duration = player.currentItem?.duration.seconds ?? 0
        let end = duration.isFinite && duration > 0 ? start + Int64(duration * 1000) : nil
        if duration.isFinite && duration > 0 && seconds >= duration - 0.2 && !playing {
            NativeRPC.shared.clear()
            priorPlaying = nil
            return
        }
        let startChanged = priorStart.map { abs($0 - start) > 3000 } ?? true
        let endChanged: Bool
        if let end, let old = priorEnd { endChanged = abs(end - old) > 3000 }
        else { endChanged = (end == nil) != (priorEnd == nil) }
        guard priorPlaying != playing || (playing && (startChanged || endChanged)) else { return }
        priorPlaying = playing
        priorStart = start
        priorEnd = end
        NativeRPC.shared.update(title: playback.title, subtitle: playback.subtitle, start: start, end: end, playing: playing)
    }

    func stop() {
        started = false
        player.pause()
        NativeRPC.shared.clear()
    }
}

struct NativePlayerScreen: View {
    @StateObject private var model: NativePlayer
    @Environment(\.dismiss) private var dismiss
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    init(playback: NativePlayback) { _model = StateObject(wrappedValue: NativePlayer(playback)) }
    var body: some View {
        NavigationStack {
            VStack {
                VideoPlayer(player: model.player)
                if let error = model.error { Text(error).foregroundStyle(.red) }
                Text(model.playback.title).font(.headline).padding()
            }
            .navigationTitle(model.playback.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .onAppear { model.start() }
        .onReceive(timer) { _ in model.sample() }
        .onDisappear { model.stop() }
    }
}
