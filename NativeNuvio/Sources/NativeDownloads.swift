import Foundation
import SwiftUI
import UniformTypeIdentifiers

struct NativeDownload: Codable, Identifiable {
    var id: UUID
    var media: NativeMedia
    var videoID: String
    var subtitle: String?
    var filename: String?
    var bytes: Int64 = 0
    var status: String
}

@MainActor
final class NativeDownloads: ObservableObject {
    static let shared = NativeDownloads()
    @Published private(set) var items: [NativeDownload] = []
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private let key = "native.downloads.v1"
    private var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("NativeDownloads", isDirectory: true)
    }
    private init() {
        if let data = UserDefaults.standard.data(forKey: key) {
            items = (try? JSONDecoder().decode([NativeDownload].self, from: data)) ?? []
        }
        for index in items.indices {
            if items[index].status == "Downloading" { items[index].status = "Interrupted" }
            if let file = items[index].filename, !FileManager.default.fileExists(atPath: directory.appendingPathComponent(file).path) {
                items[index].filename = nil; items[index].status = "File missing"
            }
        }
        persist()
    }
    static func supports(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && ["mp4", "m4v", "mov"].contains(url.pathExtension.lowercased())
    }
    func localURL(_ item: NativeDownload) -> URL? {
        guard let name = item.filename, !name.contains("/"), item.status == "Ready" else { return nil }
        let url = directory.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
    func enqueue(url: URL, media: NativeMedia, videoID: String, subtitle: String?) {
        guard Self.supports(url), !items.contains(where: { $0.media.id == media.id && $0.videoID == videoID && ["Ready", "Downloading"].contains($0.status) }) else { return }
        let id = UUID()
        items.insert(NativeDownload(id: id, media: media, videoID: videoID, subtitle: subtitle, status: "Downloading"), at: 0)
        persist()
        tasks[id] = Task {
            defer { tasks[id] = nil }
            do {
                let (temporary, response) = try await URLSession.shared.download(from: url)
                guard !Task.isCancelled else { return }
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { throw URLError(.badServerResponse) }
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let name = id.uuidString + "." + url.pathExtension.lowercased()
                let destination = directory.appendingPathComponent(name)
                try FileManager.default.moveItem(at: temporary, to: destination)
                let size = (try? destination.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                if let index = items.firstIndex(where: { $0.id == id }) {
                    items[index].filename = name; items[index].bytes = Int64(size); items[index].status = "Ready"
                } else { try? FileManager.default.removeItem(at: destination) }
                persist()
            } catch {
                guard !Task.isCancelled else { return }
                if let index = items.firstIndex(where: { $0.id == id }) { items[index].status = "Failed"; persist() }
            }
        }
    }
    func importVideo(_ source: URL) async throws {
        let ext = source.pathExtension.lowercased()
        guard ["mp4", "m4v", "mov"].contains(ext) else { throw URLError(.unsupportedURL) }
        let id = UUID()
        let name = id.uuidString + "." + ext
        let destination = directory.appendingPathComponent(name)
        let folder = directory
        let title = source.deletingPathExtension().lastPathComponent
        // Copy while the Files security scope is active, off the UI thread.
        let size = try await Task.detached(priority: .userInitiated) {
            let access = source.startAccessingSecurityScopedResource()
            defer { if access { source.stopAccessingSecurityScopedResource() } }
            let fm = FileManager.default
            let values = try source.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true else { throw URLError(.cannotOpenFile) }
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            do {
                try fm.copyItem(at: source, to: destination)
                return Int64((try destination.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0)
            } catch {
                try? fm.removeItem(at: destination)
                throw error
            }
        }.value
        let media = NativeMedia(mediaID: id.uuidString, type: "movie", name: title, poster: nil, description: nil)
        items.insert(NativeDownload(id: id, media: media, videoID: id.uuidString, filename: name, bytes: size, status: "Ready"), at: 0)
        persist()
    }

    func remove(_ item: NativeDownload) {
        tasks[item.id]?.cancel()
        if let url = localURL(item) { try? FileManager.default.removeItem(at: url) }
        items.removeAll { $0.id == item.id }; persist()
    }
    private func persist() {
        if let data = try? JSONEncoder().encode(items) { UserDefaults.standard.set(data, forKey: key) }
    }
}

struct NativeDownloadsScreen: View {
    @EnvironmentObject private var downloads: NativeDownloads
    @State private var selected: NativePlayback?
    @State private var importing = false
    @State private var importBusy = false
    @State private var importError: String?
    var body: some View {
        List {
            if importBusy { ProgressView("Importing video…") }
            if let importError { Text(importError).font(.caption).foregroundStyle(.red) }
            if downloads.items.isEmpty { ContentUnavailableView("No offline videos", systemImage: "arrow.down.circle", description: Text("Download a compatible stream or import a video from Files.")) }
            ForEach(downloads.items) { item in
                VStack(alignment: .leading, spacing: 8) {
                    Text(item.media.name).font(.headline)
                    if let subtitle = item.subtitle { Text(subtitle).font(.caption) }
                    if item.status == "Downloading" { ProgressView() }
                    Text(item.status + (item.bytes > 0 ? " · " + ByteCountFormatter.string(fromByteCount: item.bytes, countStyle: .file) : ""))
                        .font(.caption).foregroundStyle(.secondary)
                    HStack {
                        if let url = downloads.localURL(item) {
                            Button("Play offline") { selected = NativePlayback(url: url, title: item.media.name, subtitle: item.subtitle, media: item.media, videoID: item.videoID) }
                                .buttonStyle(.borderless)
                        }
                        Spacer()
                        Button(item.status == "Downloading" ? "Cancel" : "Remove", role: .destructive) { downloads.remove(item) }
                            .buttonStyle(.borderless)
                    }
                }
            }
        }.navigationTitle("Downloads")
        .toolbar {
            Button("Import video", systemImage: "folder") { importing = true }.disabled(importBusy)
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.movie], allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                importBusy = true
                importError = nil
                Task {
                    defer { importBusy = false }
                    do { try await downloads.importVideo(url) }
                    catch { importError = "Import failed. Use an accessible MP4, M4V or MOV file." }
                }
            case .failure: importError = "Could not open the selected file."
            }
        }
        .fullScreenCover(item: $selected) { NativePlayerScreen(playback: $0) }
    }
}
