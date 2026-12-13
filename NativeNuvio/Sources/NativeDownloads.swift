import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct NativeDownload: Codable, Identifiable {
    var id: UUID
    var media: NativeMedia
    var videoID: String
    var subtitle: String?
    var filename: String?
    var bytes: Int64 = 0
    var status: String
    var expectedBytes: Int64? = nil
    var profileID: String? = nil
    var ownerID: String { profileID ?? NativeProfileStorage.defaultID }
    var fraction: Double? {
        guard let expectedBytes, expectedBytes > 0 else { return nil }
        return min(1, max(0, Double(bytes) / Double(expectedBytes)))
    }
}

enum NativeDownloadDisk {
    static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("NativeDownloads", isDirectory: true)
    }
    static func safeName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\\")
    }
    static func file(_ name: String) -> URL? {
        guard safeName(name) else { return nil }
        return directory.appendingPathComponent(name)
    }
    // URLSession's temporary download disappears when its delegate returns.
    // Move synchronously on the serial delegate queue, then deliver metadata to the actor.
    static func move(_ source: URL, id: UUID, ext: String) throws -> (String, Int64) {
        guard ["mp4", "m4v", "mov"].contains(ext) else { throw URLError(.unsupportedURL) }
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let name = id.uuidString + "." + ext
        let destination = directory.appendingPathComponent(name)
        do {
            try fm.moveItem(at: source, to: destination)
            let size = Int64((try destination.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0)
            guard size > 0 else {
                try? fm.removeItem(at: destination)
                throw URLError(.zeroByteResource)
            }
            return (name, size)
        } catch { throw error }
    }
}

private enum DownloadEvent: Sendable {
    case progress(UUID, Int64, Int64)
    case finished(UUID, String, Int64)
    case failed(UUID)
    case deliveredEvents
}

// Ordered events are drained by one MainActor task; no independently scheduled
// progress/finish/error callbacks can overwrite a later terminal state.
private final class NativeTransferDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let events: AsyncStream<DownloadEvent>
    private let continuation: AsyncStream<DownloadEvent>.Continuation
    override init() {
        let pair = AsyncStream<DownloadEvent>.makeStream()
        events = pair.stream
        continuation = pair.continuation
        super.init()
    }
    private func identifier(_ task: URLSessionTask) -> UUID? {
        task.taskDescription.flatMap { UUID(uuidString: $0) }
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let id = identifier(downloadTask) else { return }
        continuation.yield(.progress(id, totalBytesWritten, totalBytesExpectedToWrite))
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let id = identifier(downloadTask) else { return }
        guard let response = downloadTask.response as? HTTPURLResponse,
              (200..<300).contains(response.statusCode),
              response.url?.scheme?.lowercased() == "https" else {
            continuation.yield(.failed(id)); return
        }
        let ext = downloadTask.originalRequest?.url?.pathExtension.lowercased() ?? ""
        do {
            let (name, size) = try NativeDownloadDisk.move(location, id: id, ext: ext)
            continuation.yield(.finished(id, name, size))
        } catch { continuation.yield(.failed(id)) }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard error != nil, let id = identifier(task) else { return }
        continuation.yield(.failed(id))
    }
    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        continuation.yield(.deliveredEvents)
    }
}

@MainActor
final class NativeDownloads: ObservableObject {
    static let shared = NativeDownloads()
    static let sessionID = "com.nuvio.media.native.downloads.v1"
    @Published private(set) var items: [NativeDownload] = []
    @Published private(set) var activeProfileID = NativeProfileStorage.activeID
    var visibleItems: [NativeDownload] { items.filter { $0.ownerID == activeProfileID } }
    func activateProfile(_ id: String) { activeProfileID = id }
    private let key = "native.downloads.v1"
    private let delegate = NativeTransferDelegate()
    private var session: URLSession!
    private var transferEvents: Task<Void, Never>?
    private var backgroundCompletion: (() -> Void)?
    private var lastPersist = Date.distantPast

    private init() {
        if let data = UserDefaults.standard.data(forKey: key) {
            items = (try? JSONDecoder().decode([NativeDownload].self, from: data)) ?? []
        }
        // Keep active records until the background session has been reattached.
        for index in items.indices where items[index].status == "Ready" {
            if let file = items[index].filename,
               let url = NativeDownloadDisk.file(file), FileManager.default.fileExists(atPath: url.path) { continue }
            items[index].filename = nil; items[index].status = "File missing"
        }
        let configuration = URLSessionConfiguration.background(withIdentifier: Self.sessionID)
        configuration.sessionSendsLaunchEvents = true
        configuration.isDiscretionary = false
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.httpMaximumConnectionsPerHost = 2
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: queue)
        transferEvents = Task { [weak self, stream = delegate.events] in
            for await event in stream {
                guard let self else { return }
                self.handle(event)
            }
        }
        Task { await reconcile() }
    }

    static func supports(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host != nil && ["mp4", "m4v", "mov"].contains(url.pathExtension.lowercased())
    }

    func localURL(_ item: NativeDownload) -> URL? {
        guard item.ownerID == activeProfileID, items.contains(where: { $0.id == item.id }),
              let name = item.filename, item.status == "Ready", let url = NativeDownloadDisk.file(name) else { return nil }
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    private func allTasks() async -> [URLSessionTask] {
        await withCheckedContinuation { continuation in
            session.getAllTasks { continuation.resume(returning: $0) }
        }
    }

    private func reconcile() async {
        let tasks = await allTasks()
        let live = Set(tasks.compactMap { $0.taskDescription.flatMap { UUID(uuidString: $0) } })
        let fm = FileManager.default
        for index in items.indices where items[index].status == "Downloading" && !live.contains(items[index].id) {
            // The process can die after moving a file but before persisting the callback.
            let id = items[index].id.uuidString
            let file = ["mp4", "m4v", "mov"].map { id + "." + $0 }.first { name in
                guard let path = NativeDownloadDisk.file(name) else { return false }
                return fm.fileExists(atPath: path.path)
            }
            if let file, let path = NativeDownloadDisk.file(file) {
                items[index].filename = file
                items[index].bytes = Int64((try? path.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                items[index].status = "Ready"
            } else { items[index].status = "Interrupted" }
        }
        for task in tasks {
            guard let id = task.taskDescription.flatMap({ UUID(uuidString: $0) }),
                  items.contains(where: { $0.id == id && $0.status == "Downloading" }) else { task.cancel(); continue }
        }
        persist()
    }

    func acceptBackgroundCompletion(_ completion: @escaping () -> Void) {
        backgroundCompletion = completion
    }

    func enqueue(url: URL, media: NativeMedia, videoID: String, subtitle: String?) {
        guard Self.supports(url), !items.contains(where: { $0.ownerID == activeProfileID && $0.media.id == media.id && $0.videoID == videoID && ["Ready", "Downloading"].contains($0.status) }) else { return }
        let id = UUID()
        let task = session.downloadTask(with: url)
        task.taskDescription = id.uuidString
        items.insert(NativeDownload(id: id, media: media, videoID: videoID, subtitle: subtitle, status: "Downloading", profileID: activeProfileID), at: 0)
        persist()
        task.resume()
    }

    private func handle(_ event: DownloadEvent) {
        switch event {
        case .progress(let id, let bytes, let total):
            guard let index = items.firstIndex(where: { $0.id == id && $0.status == "Downloading" }) else { return }
            items[index].bytes = bytes
            items[index].expectedBytes = total > 0 ? total : nil
            if Date().timeIntervalSince(lastPersist) > 2 { persist() }
        case .finished(let id, let name, let bytes):
            guard let index = items.firstIndex(where: { $0.id == id }) else {
                if let url = NativeDownloadDisk.file(name) { try? FileManager.default.removeItem(at: url) }
                return
            }
            items[index].filename = name
            items[index].bytes = bytes
            items[index].expectedBytes = bytes
            items[index].status = "Ready"
            persist()
        case .failed(let id):
            guard let index = items.firstIndex(where: { $0.id == id && $0.status == "Downloading" }) else { return }
            items[index].status = "Failed"
            persist()
        case .deliveredEvents:
            persist()
            let completion = backgroundCompletion
            backgroundCompletion = nil
            completion?()
        }
    }

    func adoptServerVideo(_ temporary: URL, title: String, fileExtension: String) throws {
        let id = UUID()
        let (name, size) = try NativeDownloadDisk.move(temporary, id: id, ext: fileExtension)
        let media = NativeMedia(mediaID: id.uuidString, type: "movie", name: title, poster: nil, description: nil)
        items.insert(NativeDownload(id: id, media: media, videoID: id.uuidString, filename: name, bytes: size, status: "Ready", expectedBytes: size, profileID: activeProfileID), at: 0)
        persist()
    }

    func importVideo(_ source: URL) async throws {
        let owner = activeProfileID
        let ext = source.pathExtension.lowercased()
        guard ["mp4", "m4v", "mov"].contains(ext) else { throw URLError(.unsupportedURL) }
        let id = UUID()
        let name = id.uuidString + "." + ext
        let destination = NativeDownloadDisk.directory.appendingPathComponent(name)
        let folder = NativeDownloadDisk.directory
        let title = source.deletingPathExtension().lastPathComponent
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
        guard owner == activeProfileID, !Task.isCancelled else {
            try? FileManager.default.removeItem(at: destination)
            throw CancellationError()
        }
        let media = NativeMedia(mediaID: id.uuidString, type: "movie", name: title, poster: nil, description: nil)
        items.insert(NativeDownload(id: id, media: media, videoID: id.uuidString, filename: name, bytes: size, status: "Ready", expectedBytes: size, profileID: owner), at: 0)
        persist()
    }

    func remove(_ item: NativeDownload) {
        guard item.ownerID == activeProfileID else { return }
        removeItems([item.id])
    }

    func removeProfile(_ profile: String) {
        guard profile != activeProfileID else { return }
        removeItems(Set(items.filter { $0.ownerID == profile }.map(\.id)))
    }

    private func removeItems(_ ids: Set<UUID>) {
        for item in items where ids.contains(item.id) {
            if let file = item.filename, let url = NativeDownloadDisk.file(file) { try? FileManager.default.removeItem(at: url) }
        }
        items.removeAll { ids.contains($0.id) }
        persist()
        Task {
            for task in await allTasks() {
                if let id = task.taskDescription.flatMap({ UUID(uuidString: $0) }), ids.contains(id) { task.cancel() }
            }
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(items) { UserDefaults.standard.set(data, forKey: key) }
        lastPersist = Date()
    }
}

@MainActor
final class NativeAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String, completionHandler: @escaping () -> Void) {
        guard identifier == NativeDownloads.sessionID else { completionHandler(); return }
        NativeDownloads.shared.acceptBackgroundCompletion(completionHandler)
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
            if downloads.visibleItems.isEmpty { ContentUnavailableView("No offline videos", systemImage: "arrow.down.circle", description: Text("Download a compatible stream or import a video from Files.")) }
            ForEach(downloads.visibleItems) { item in
                VStack(alignment: .leading, spacing: 8) {
                    Text(item.media.name).font(.headline)
                    if let subtitle = item.subtitle { Text(subtitle).font(.caption) }
                    if item.status == "Downloading" {
                        if let fraction = item.fraction { ProgressView(value: fraction) }
                        else { ProgressView() }
                    }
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
