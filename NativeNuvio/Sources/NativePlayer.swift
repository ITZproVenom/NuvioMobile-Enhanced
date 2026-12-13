import AVKit
import SwiftUI
import Combine

struct NativePlayback: Identifiable {
    let id = UUID()
    let url: URL
    let title: String
    let subtitle: String?
    var media: NativeMedia? = nil
    var videoID: String? = nil
    var isLive: Bool = false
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
    @Published var speed: Float = 1
    private var restored = false
    private var lastSave: Date = .distantPast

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
        if !restored {
            restored = true
            if let media = playback.media, let videoID = playback.videoID,
               let entry = NativeHistory.shared.entry(media: media, videoID: videoID),
               !entry.completed, entry.position > 5, !NativeRPC.shared.privateViewing {
                player.seek(to: CMTime(seconds: entry.position, preferredTimescale: 600))
                return
            }
        }
        let playing = player.timeControlStatus == .playing
        let seconds = player.currentTime().seconds
        guard seconds.isFinite else { return }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let rate = Double(max(0.25, speed))
        let start = now - Int64(max(0, seconds) / rate * 1000)
        let duration = player.currentItem?.duration.seconds ?? 0
        let end = !playback.isLive && duration.isFinite && duration > 0 ? start + Int64(duration / rate * 1000) : nil
        if Date().timeIntervalSince(lastSave) >= 5 {
            saveProgress()
            lastSave = Date()
        }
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

    func seek(by seconds: Double) {
        guard !playback.isLive else { return }
        let current = player.currentTime().seconds
        guard current.isFinite else { return }
        let duration = player.currentItem?.duration.seconds ?? .infinity
        let target = max(0, min(current + seconds, duration.isFinite ? duration : .infinity))
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600))
    }

    func setSpeed(_ value: Float) {
        speed = value
        player.defaultRate = value
        if player.timeControlStatus == .playing { player.rate = value }
    }

    private func saveProgress() {
        guard !NativeRPC.shared.privateViewing, !playback.isLive,
              let media = playback.media, let videoID = playback.videoID else { return }
        let position = player.currentTime().seconds
        let duration = player.currentItem?.duration.seconds ?? 0
        guard position.isFinite, duration.isFinite, duration > 0, position >= 0 else { return }
        NativeHistory.shared.record(media: media, videoID: videoID, subtitle: playback.subtitle, position: position, duration: duration)
    }

    func stop() {
        if started { saveProgress() }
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
                if !model.playback.isLive {
                    HStack(spacing: 32) {
                        Button("Back 10s", systemImage: "gobackward.10") { model.seek(by: -10) }.labelStyle(.iconOnly)
                        Menu {
                            ForEach([Float(0.5), 0.75, 1, 1.25, 1.5, 2], id: \.self) { rate in
                                Button(String(format: "%.2g×", rate)) { model.setSpeed(rate) }
                            }
                        } label: { Text(String(format: "%.2g×", model.speed)) }
                        Button("Forward 10s", systemImage: "goforward.10") { model.seek(by: 10) }.labelStyle(.iconOnly)
                    }.font(.title2).padding()
                }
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
