import AVKit
import SwiftUI
import Combine

struct NativeTrack: Identifiable {
    let id: Int
    let name: String
}

struct NativePlayback: Identifiable {
    let id = UUID()
    let url: URL
    let title: String
    let subtitle: String?
    var media: NativeMedia? = nil
    var videoID: String? = nil
    var isLive: Bool = false
    var externalSubtitles: [NativeExternalSubtitle] = []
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
    @Published private(set) var audioTracks: [NativeTrack] = []
    @Published private(set) var subtitleTracks: [NativeTrack] = []
    @Published private(set) var selectedAudio: Int? = nil
    @Published private(set) var selectedSubtitle: Int? = nil
    @Published private(set) var externalCaption = ""
    @Published private(set) var externalSelection: String?
    @Published private(set) var subtitleError: String?
    private var externalCues: [NativeSubtitleCue] = []
    private var externalTask: Task<Void, Never>?
    private var externalRevision = 0
    private var audioGroup: AVMediaSelectionGroup?
    private var subtitleGroup: AVMediaSelectionGroup?
    private var tracksTask: Task<Void, Never>?
    private var tracksRequested = false
    private let ownerProfileID = NativeProfileStorage.activeID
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
        if !tracksRequested {
            tracksRequested = true
            loadTracks()
        }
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
        externalCaption = NativeSubtitleParser.caption(at: seconds, cues: externalCues)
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

    private func loadTracks() {
        guard let item = player.currentItem else { return }
        tracksTask = Task {
            let audio = try? await item.asset.loadMediaSelectionGroup(for: .audible)
            let subtitles = try? await item.asset.loadMediaSelectionGroup(for: .legible)
            guard !Task.isCancelled, started, player.currentItem === item else { return }
            audioGroup = audio
            subtitleGroup = subtitles
            audioTracks = audio?.options.enumerated().map { NativeTrack(id: $0.offset, name: $0.element.displayName) } ?? []
            subtitleTracks = subtitles?.options.enumerated().map { NativeTrack(id: $0.offset, name: $0.element.displayName) } ?? []
            if let audio, let selected = item.currentMediaSelection.selectedMediaOption(in: audio) {
                selectedAudio = audio.options.firstIndex(of: selected)
            }
            if let subtitles, let selected = item.currentMediaSelection.selectedMediaOption(in: subtitles) {
                selectedSubtitle = subtitles.options.firstIndex(of: selected)
            }
        }
    }
    func chooseAudio(_ index: Int) {
        guard let group = audioGroup, group.options.indices.contains(index) else { return }
        player.currentItem?.select(group.options[index], in: group)
        selectedAudio = index
    }
    func chooseSubtitle(_ index: Int?) {
        clearExternalSubtitle()
        guard let group = subtitleGroup else { return }
        if let index {
            guard group.options.indices.contains(index) else { return }
            player.currentItem?.select(group.options[index], in: group)
        } else {
            guard group.allowsEmptySelection else { return }
            player.currentItem?.select(nil, in: group)
        }
        selectedSubtitle = index
    }

    func clearExternalSubtitle() {
        externalRevision += 1
        externalTask?.cancel()
        externalTask = nil
        externalSelection = nil
        externalCues = []
        externalCaption = ""
        subtitleError = nil
    }

    func chooseExternalSubtitle(_ sub: NativeExternalSubtitle) {
        clearExternalSubtitle()
        guard let url = URL(string: sub.url), url.scheme?.lowercased() == "https", url.host != nil else {
            subtitleError = "Unsupported subtitle URL"; return
        }
        if let group = subtitleGroup, group.allowsEmptySelection {
            player.currentItem?.select(nil, in: group)
            selectedSubtitle = nil
        }
        externalSelection = sub.url
        let expected = externalRevision
        externalTask = Task {
            do {
                var request = URLRequest(url: url)
                request.timeoutInterval = 15
                let (bytes, response) = try await BitChordHTTP.session.bytes(for: request)
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { throw URLError(.badServerResponse) }
                var data = Data()
                for try await byte in bytes {
                    guard !Task.isCancelled, externalRevision == expected else { return }
                    guard data.count < 2_097_152 else { throw URLError(.dataLengthExceedsMaximum) }
                    data.append(byte)
                }
                guard !Task.isCancelled, externalRevision == expected else { return }
                let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) ?? ""
                let cues = NativeSubtitleParser.parse(text)
                guard !cues.isEmpty else { subtitleError = "Unsupported or empty subtitle file"; externalSelection = nil; return }
                externalCues = cues
            } catch {
                guard !Task.isCancelled, externalRevision == expected else { return }
                subtitleError = "Could not load external subtitle"
                externalSelection = nil
            }
        }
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
        guard ownerProfileID == NativeProfileStorage.activeID, !NativeRPC.shared.privateViewing, !playback.isLive,
              let media = playback.media, let videoID = playback.videoID else { return }
        let position = player.currentTime().seconds
        let duration = player.currentItem?.duration.seconds ?? 0
        guard position.isFinite, duration.isFinite, duration > 0, position >= 0 else { return }
        NativeHistory.shared.record(media: media, videoID: videoID, subtitle: playback.subtitle, position: position, duration: duration)
    }

    func stop() {
        if started { saveProgress() }
        started = false
        tracksTask?.cancel()
        tracksTask = nil
        clearExternalSubtitle()
        player.pause()
        NativeRPC.shared.clear()
    }
}

struct NativePlayerScreen: View {
    @StateObject private var model: NativePlayer
    @Environment(\.dismiss) private var dismiss
    private let timer = Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()
    init(playback: NativePlayback) { _model = StateObject(wrappedValue: NativePlayer(playback)) }
    var body: some View {
        NavigationStack {
            VStack {
                VideoPlayer(player: model.player, videoOverlay: {
                    VStack {
                        Spacer()
                        if !model.externalCaption.isEmpty {
                            Text(model.externalCaption)
                                .font(.system(size: 22, weight: .semibold))
                                .multilineTextAlignment(.center)
                                .foregroundStyle(.white)
                                .padding(8)
                                .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 6))
                                .padding(.bottom, 48)
                        }
                    }.frame(maxWidth: .infinity).allowsHitTesting(false)
                })
                if let subtitleError = model.subtitleError { Text(subtitleError).font(.caption).foregroundStyle(.orange) }
                if let error = model.error { Text(error).foregroundStyle(.red) }
                Text(model.playback.title).font(.headline).padding()
                HStack {
                    if !model.audioTracks.isEmpty {
                        Menu("Audio", systemImage: "speaker.wave.2") {
                            ForEach(model.audioTracks) { track in
                                Button {
                                    model.chooseAudio(track.id)
                                } label: {
                                    if model.selectedAudio == track.id { Label(track.name, systemImage: "checkmark") }
                                    else { Text(track.name) }
                                }
                            }
                        }
                    }
                    if !model.subtitleTracks.isEmpty || !model.playback.externalSubtitles.isEmpty {
                        Menu("Subtitles", systemImage: "captions.bubble") {
                            Button("Off") { model.chooseSubtitle(nil) }
                            ForEach(model.playback.externalSubtitles, id: \.url) { sub in
                                Button {
                                    model.chooseExternalSubtitle(sub)
                                } label: {
                                    if model.externalSelection == sub.url { Label(sub.label, systemImage: "checkmark") }
                                    else { Text(sub.label + " (external)") }
                                }
                            }
                            ForEach(model.subtitleTracks) { track in
                                Button {
                                    model.chooseSubtitle(track.id)
                                } label: {
                                    if model.selectedSubtitle == track.id { Label(track.name, systemImage: "checkmark") }
                                    else { Text(track.name) }
                                }
                            }
                        }
                    }
                }.padding(.horizontal)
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
