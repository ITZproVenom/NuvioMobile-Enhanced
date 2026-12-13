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
    var serverContext: NativeServerPlaybackContext? = nil
    var serverResume: Double? = nil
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
    @Published var speed: Float = NativePlayerPreferences.defaultSpeed
    @Published private(set) var buffering = true
    @Published private(set) var retrying = false
    let seekInterval = NativePlayerPreferences.seekSeconds
    private var initialPosition: Double?
    private var isRestoring = false
    private var startedAt = Date()
    private var failureCleared = false
    private var playedAtLeastOnce = false
    private var seekRevision = 0
    private var reportTask: Task<Void, Never>?
    private var reportedStart = false
    private var reportedPlaying: Bool?
    private var lastServerReport = Date.distantPast
    private var serverReportingStopped = false
    private var ended = false
    private var lastPosition: Double = 0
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
        player = AVPlayer(playerItem: Self.makeItem(playback.url))
        player.allowsExternalPlayback = true
        player.automaticallyWaitsToMinimizeStalling = true
        player.defaultRate = playback.isLive ? 1 : speed
    }

    private static func makeItem(_ url: URL) -> AVPlayerItem {
        let item = AVPlayerItem(url: url)
        item.preferredPeakBitRate = NativePlayerPreferences.maxBitRate
        return item
    }

    func start() {
        guard !started else { return }
        started = true
        startedAt = Date()
        failureCleared = false
        if !playback.isLive, NativePlayerPreferences.resume, !NativeRPC.shared.privateViewing,
           let media = playback.media, let videoID = playback.videoID,
           let entry = NativeHistory.shared.entry(media: media, videoID: videoID),
           !entry.completed, entry.position > 5 {
            initialPosition = NativePlayerPreferences.safeTime(entry.position)
        }
        if initialPosition == nil, NativePlayerPreferences.resume, !NativeRPC.shared.privateViewing,
           NativeServerSyncPreferences.enabled(ownerProfileID), let resume = playback.serverResume, resume > 5 {
            initialPosition = NativePlayerPreferences.safeTime(resume)
        }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        // Wait for readiness and any initial seek before playback or progress writes.
        buffering = true
    }

    private func fail(_ message: String) {
        if playedAtLeastOnce { saveProgress() }
        finishServerReport()
        error = message
        buffering = false
        retrying = false
        player.pause()
        if !failureCleared {
            NativeRPC.shared.clear()
            failureCleared = true
        }
    }

    func retry() {
        guard started, !retrying else { return }
        ended = false
        serverReportingStopped = false
        reportedStart = false
        reportedPlaying = nil
        lastServerReport = .distantPast
        if restored, !isRestoring, playedAtLeastOnce, !playback.isLive,
           let current = NativePlayerPreferences.safeTime(player.currentTime().seconds), current > 0 {
            initialPosition = current
        }
        seekRevision += 1
        isRestoring = false
        restored = false
        failureCleared = false
        tracksTask?.cancel()
        tracksTask = nil
        tracksRequested = false
        audioGroup = nil; subtitleGroup = nil
        audioTracks = []; subtitleTracks = []
        selectedAudio = nil; selectedSubtitle = nil
        priorPlaying = nil; priorStart = nil; priorEnd = nil
        error = nil; buffering = true; retrying = true
        startedAt = Date()
        player.replaceCurrentItem(with: Self.makeItem(playback.url))
    }

    func sample() {
        guard started else { return }
        guard error == nil else { return }
        if ownerProfileID != NativeProfileStorage.activeID {
            player.pause()
            return
        }
        if player.currentItem?.status == .failed {
            fail("This stream could not be played. Retry or choose another source.")
            return
        }
        guard player.currentItem?.status == .readyToPlay else {
            if Date().timeIntervalSince(startedAt) > 45 { fail("The stream did not become ready. Check your connection or source.") }
            return
        }
        retrying = false
        if !tracksRequested {
            tracksRequested = true
            loadTracks()
        }
        if !restored {
            guard !isRestoring else {
                if Date().timeIntervalSince(startedAt) > 60 {
                    seekRevision += 1
                    isRestoring = false
                    fail("Restoring playback timed out. Retry the stream.")
                }
                return
            }
            if let position = initialPosition, !playback.isLive {
                isRestoring = true
                let revision = seekRevision
                let duration = NativePlayerPreferences.safeTime(player.currentItem?.duration.seconds ?? .nan)
                let target = duration.map { min(position, max(0, $0 - 1)) } ?? position
                player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
                    Task { @MainActor in
                        guard let self, self.started, revision == self.seekRevision else { return }
                        self.isRestoring = false
                        guard finished else { self.fail("Could not restore playback position. Retry the stream."); return }
                        self.initialPosition = nil
                        self.restored = true
                        self.player.playImmediately(atRate: self.playback.isLive ? 1 : self.speed)
                    }
                }
                return
            }
            restored = true
            player.playImmediately(atRate: playback.isLive ? 1 : speed)
        }
        buffering = player.timeControlStatus == .waitingToPlayAtSpecifiedRate
        let playing = player.timeControlStatus == .playing
        if playing { playedAtLeastOnce = true }
        guard let seconds = NativePlayerPreferences.safeTime(player.currentTime().seconds) else { return }
        lastPosition = seconds
        let caption = NativeSubtitleParser.caption(at: seconds, cues: externalCues)
        if caption != externalCaption { externalCaption = caption }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let rate = playback.isLive ? 1 : Double(NativePlayerPreferences.validSpeed(speed))
        let start = now - Int64(seconds / rate * 1000)
        let duration = NativePlayerPreferences.safeTime(player.currentItem?.duration.seconds ?? .nan) ?? 0
        let end = !playback.isLive && duration > 0 ? start + Int64(duration / rate * 1000) : nil
        if Date().timeIntervalSince(lastSave) >= 5 {
            saveProgress()
            lastSave = Date()
        }
        if duration.isFinite && duration > 0 && seconds >= duration - 0.2 && !playing {
            if !ended {
                ended = true
                saveProgress()
                finishServerReport()
                NativeRPC.shared.clear()
                priorPlaying = nil
            }
            return
        }
        if ended && playing {
            ended = false
            reportedStart = false
            reportedPlaying = nil
            serverReportingStopped = false
        }
        if !buffering && playedAtLeastOnce { updateServerReport(playing: playing) }
        let startChanged = priorStart.map { abs($0 - start) > 3000 } ?? true
        let endChanged: Bool
        if let end, let old = priorEnd { endChanged = abs(end - old) > 3000 }
        else { endChanged = (end == nil) != (priorEnd == nil) }
        // Buffering is not a user pause, and playback must actually begin before presence is sent.
        guard playedAtLeastOnce, !buffering else { return }
        guard priorPlaying != playing || (playing && (startChanged || endChanged)) else { return }
        priorPlaying = playing
        priorStart = start
        priorEnd = end
        NativeRPC.shared.update(title: playback.title, subtitle: playback.subtitle, start: start, end: end, playing: playing)
    }

    private var mayReportToServer: Bool {
        ownerProfileID == NativeProfileStorage.activeID &&
        !NativeRPC.shared.privateViewing &&
        NativeServerSyncPreferences.enabled(ownerProfileID)
    }

    private func enqueueServerReport(_ event: String, paused: Bool) {
        guard let context = playback.serverContext, mayReportToServer else { return }
        let prior = reportTask
        let position = lastPosition
        let owner = ownerProfileID
        reportTask = Task { @MainActor in
            await prior?.value
            guard !Task.isCancelled, owner == NativeProfileStorage.activeID,
                  !NativeRPC.shared.privateViewing, NativeServerSyncPreferences.enabled(owner) else { return }
            // Errors never interrupt playback or discard the local history.
            try? await NativeMediaServerClient.report(context, event: event, position: position, paused: paused)
        }
    }

    private func updateServerReport(playing: Bool) {
        guard playback.serverContext != nil, mayReportToServer, !serverReportingStopped else { return }
        if !reportedStart {
            guard playing else { return }
            reportedStart = true
            reportedPlaying = true
            lastServerReport = Date()
            enqueueServerReport("start", paused: false)
        } else if reportedPlaying != playing {
            reportedPlaying = playing
            lastServerReport = Date()
            enqueueServerReport(playing ? "resume" : "pause", paused: !playing)
        } else if playing && Date().timeIntervalSince(lastServerReport) >= 15 {
            lastServerReport = Date()
            enqueueServerReport("progress", paused: false)
        }
    }

    private func finishServerReport() {
        guard reportedStart, !serverReportingStopped else { return }
        serverReportingStopped = true
        enqueueServerReport("stop", paused: true)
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
        guard !playback.isLive else { return }
        let rate = NativePlayerPreferences.validSpeed(value)
        speed = rate
        player.defaultRate = rate
        if player.timeControlStatus == .playing { player.rate = rate }
    }

    private func saveProgress() {
        guard restored, !isRestoring, playedAtLeastOnce, error == nil,
              ownerProfileID == NativeProfileStorage.activeID, !NativeRPC.shared.privateViewing, !playback.isLive,
              let media = playback.media, let videoID = playback.videoID else { return }
        let position = player.currentTime().seconds
        let duration = player.currentItem?.duration.seconds ?? 0
        guard position.isFinite, duration.isFinite, duration > 0, position >= 0 else { return }
        NativeHistory.shared.record(media: media, videoID: videoID, subtitle: playback.subtitle, position: position, duration: duration)
    }

    func stop() {
        if started { saveProgress(); finishServerReport() }
        started = false
        seekRevision += 1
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
    @AppStorage("native.player.subtitleSize") private var subtitleSize = 22.0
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
                                .font(.system(size: min(36, max(16, subtitleSize)), weight: .semibold))
                                .multilineTextAlignment(.center)
                                .foregroundStyle(.white)
                                .padding(8)
                                .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 6))
                                .padding(.bottom, 48)
                        }
                    }.frame(maxWidth: .infinity).allowsHitTesting(false)
                })
                if let subtitleError = model.subtitleError { Text(subtitleError).font(.caption).foregroundStyle(.orange) }
                if model.buffering { ProgressView("Loading stream…").font(.caption) }
                if let error = model.error {
                    Text(error).foregroundStyle(.red).font(.caption)
                    Button("Retry stream", systemImage: "arrow.clockwise") { model.retry() }.disabled(model.retrying)
                }
                Text(model.playback.title).font(.headline).padding()
                HStack {
                    NativeAirPlayPicker().frame(width: 32, height: 32).accessibilityLabel("AirPlay")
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
                        Button { model.seek(by: -Double(model.seekInterval)) } label: {
                            Label("\(model.seekInterval)s", systemImage: "gobackward")
                        }
                        Menu {
                            ForEach([Float(0.5), 0.75, 1, 1.25, 1.5, 2], id: \.self) { rate in
                                Button(String(format: "%.2g×", rate)) { model.setSpeed(rate) }
                            }
                        } label: { Text(String(format: "%.2g×", model.speed)) }
                        Button { model.seek(by: Double(model.seekInterval)) } label: {
                            Label("\(model.seekInterval)s", systemImage: "goforward")
                        }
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
