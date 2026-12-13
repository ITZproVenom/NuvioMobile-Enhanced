import Foundation
import SwiftUI

struct NativeWatchEntry: Codable, Identifiable {
    var media: NativeMedia
    var videoID: String
    var subtitle: String?
    var position: Double
    var duration: Double
    var updated: Date
    var id: String { media.id + "|" + videoID }
    var fraction: Double { duration > 0 ? min(1, max(0, position / duration)) : 0 }
    var completed: Bool { fraction >= 0.95 }
}

@MainActor
final class NativeHistory: ObservableObject {
    static let shared = NativeHistory()
    @Published private(set) var entries: [NativeWatchEntry] = []
    private var profileID = NativeProfileStorage.activeID
    private var key: String { NativeProfileStorage.key("native.watchHistory.v1", id: profileID) }
    private init() { activateProfile(profileID) }
    func activateProfile(_ id: String) {
        profileID = id
        entries = UserDefaults.standard.data(forKey: key)
            .flatMap { try? JSONDecoder().decode([NativeWatchEntry].self, from: $0) } ?? []
    }
    func entry(media: NativeMedia, videoID: String) -> NativeWatchEntry? {
        entries.first { $0.media.id == media.id && $0.videoID == videoID }
    }
    func record(media: NativeMedia, videoID: String, subtitle: String?, position: Double, duration: Double) {
        guard position.isFinite, duration.isFinite, duration > 0, position >= 0 else { return }
        let entry = NativeWatchEntry(media: media, videoID: videoID, subtitle: subtitle, position: min(position, duration), duration: duration, updated: Date())
        entries.removeAll { $0.id == entry.id }
        entries.insert(entry, at: 0)
        if entries.count > 500 { entries = Array(entries.prefix(500)) }
        persist()
    }
    func isWatched(media: NativeMedia, videoID: String) -> Bool {
        entry(media: media, videoID: videoID)?.completed == true
    }
    func setWatched(_ watched: Bool, media: NativeMedia, videoID: String, subtitle: String?) {
        if watched {
            let duration = entry(media: media, videoID: videoID)?.duration ?? 1
            record(media: media, videoID: videoID, subtitle: subtitle, position: duration, duration: duration)
        } else {
            entries.removeAll { $0.media.id == media.id && $0.videoID == videoID }
            persist()
        }
    }
    func remove(at offsets: IndexSet) { entries.remove(atOffsets: offsets); persist() }
    func clear() { entries.removeAll(); persist() }
    private func persist() {
        if let data = try? JSONEncoder().encode(entries) { UserDefaults.standard.set(data, forKey: key) }
    }
}

struct NativeHistoryScreen: View {
    @EnvironmentObject private var history: NativeHistory
    @State private var confirmClear = false
    var body: some View {
        List {
            ForEach(history.entries) { entry in
                VStack(alignment: .leading, spacing: 5) {
                    Text(entry.media.name).font(.headline)
                    if let subtitle = entry.subtitle { Text(subtitle).font(.subheadline) }
                    ProgressView(value: entry.fraction)
                    Text(entry.completed ? "Watched" : "\(Int(entry.fraction * 100))% watched")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }.onDelete(perform: history.remove)
        }
        .navigationTitle("Watch history")
        .toolbar { Button("Clear", role: .destructive) { confirmClear = true }.disabled(history.entries.isEmpty) }
        .confirmationDialog("Clear watch history?", isPresented: $confirmClear) {
            Button("Clear history", role: .destructive) { history.clear() }
        }
    }
}
