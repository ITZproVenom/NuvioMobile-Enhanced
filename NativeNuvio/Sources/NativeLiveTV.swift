import SwiftUI
import Foundation
import UniformTypeIdentifiers
import Combine

struct NativeChannel: Identifiable, Codable {
    var name: String
    var url: URL
    var group: String? = nil
    var logo: String? = nil
    var tvgID: String? = nil
    var id: String { url.absoluteString }
}

enum NativeM3U {
    static func parse(_ text: String, baseURL: URL? = nil) -> [NativeChannel] {
        var pending: (name: String, group: String?, logo: String?, tvgID: String?)?
        var seen = Set<String>()
        var output: [NativeChannel] = []
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("#EXTINF:") {
                // A comma within a quoted attribute is not the title separator.
                var quoted = false
                let separator = line.firstIndex { character in
                    if character == "\"" { quoted.toggle() }
                    return character == "," && !quoted
                }
                let fields = separator.map { String(line[..<$0]) } ?? line
                let title = separator.map { String(line[line.index(after: $0)...]) } ?? ""
                pending = (title.trimmingCharacters(in: .whitespaces), attr("group-title", fields), attr("tvg-logo", fields), attr("tvg-id", fields))
                continue
            }
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            defer { pending = nil }
            guard let url = URL(string: line, relativeTo: baseURL)?.absoluteURL,
                  url.scheme?.lowercased() == "https", url.host != nil,
                  seen.insert(url.absoluteString).inserted else { continue }
            let name = pending?.name ?? ""
            output.append(NativeChannel(name: name.isEmpty ? (url.host ?? "Channel") : name,
                                        url: url, group: pending?.group, logo: pending?.logo, tvgID: pending?.tvgID))
            if output.count >= 30_000 { break }
        }
        return output
    }
    private static func attr(_ name: String, _ fields: String) -> String? {
        let pattern = "(?:^|\\s)" + NSRegularExpression.escapedPattern(for: name) + "\\s*=\\s*\"([^\"]*)\""
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: fields, range: NSRange(fields.startIndex..., in: fields)),
              let range = Range(match.range(at: 1), in: fields) else { return nil }
        let value = String(fields[range]).trimmingCharacters(in: .whitespaces)
        return value.isEmpty ? nil : value
    }
}

struct NativeLiveTVScreen: View {
    @State private var channels: [NativeChannel] = []
    @State private var programmes: [NativeProgramme] = []
    @State private var guideTime = Date()
    private let guideTimer = Timer.publish(every: 60, on: .main, in: .common).autoconnect()
    private var guideByChannel: [String: [NativeProgramme]] { Dictionary(grouping: programmes, by: \.channel) }
    @State private var favorites: Set<String> = []
    @State private var input = ""
    @State private var query = ""
    @State private var group: String?
    @State private var onlyFavorites = false
    @State private var error: String?
    @State private var loading = false
    @State private var selected: NativePlayback?
    @State private var importing = false
    private let owner = NativeProfileStorage.activeID
    private var channelsKey: String { NativeProfileStorage.key("native.channels", id: owner) }
    private var favoritesKey: String { NativeProfileStorage.key("native.channelFavorites.v1", id: owner) }

    private var groups: [String] {
        Array(Set(channels.compactMap(\.group))).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
    private var filtered: [NativeChannel] {
        channels.filter { channel in
            (!onlyFavorites || favorites.contains(channel.id)) &&
            (group == nil || channel.group == group) &&
            (query.isEmpty || channel.name.localizedCaseInsensitiveContains(query))
        }
    }
    var body: some View {
        let guide = guideByChannel
        List {
            Section("Your authorized playlist") {
                SecureField("HTTPS M3U URL", text: $input).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button(loading ? "Loading…" : "Load playlist") { Task { await load() } }.disabled(loading || input.isEmpty)
                Button("Import M3U from Files", systemImage: "folder") { importing = true }.disabled(loading)
                if let error { Text(error).font(.caption).foregroundStyle(.red) }
                if !channels.isEmpty {
                    Button("Remove playlist", role: .destructive) {
                        channels = []; favorites = []
                        programmes = []; group = nil; onlyFavorites = false
                        UserDefaults.standard.removeObject(forKey: channelsKey)
                        UserDefaults.standard.removeObject(forKey: favoritesKey)
                    }.disabled(loading)
                }
            }
            if !channels.isEmpty {
                Section("Filter") {
                    NavigationLink {
                        NativeGuideScreen(channels: channels, programmes: $programmes)
                    } label: { Label("TV guide", systemImage: "calendar") }
                    Toggle("Favorites only", isOn: $onlyFavorites)
                    if !groups.isEmpty {
                        Picker("Group", selection: $group) {
                            Text("All groups").tag(String?.none)
                            ForEach(groups, id: \.self) { name in Text(name).tag(Optional(name)) }
                        }
                    }
                }
            }
            Section("Channels (\(filtered.count))") {
                ForEach(filtered) { channel in
                    Button {
                        selected = NativePlayback(url: channel.url, title: channel.name, subtitle: "Live TV", isLive: true)
                    } label: {
                        HStack {
                            Image(systemName: "tv").foregroundStyle(.secondary)
                            VStack(alignment: .leading) {
                                Text(channel.name)
                                if let group = channel.group { Text(group).font(.caption).foregroundStyle(.secondary) }
                                if let id = channel.tvgID, let shows = guide[id] {
                                    let pair = NativeXMLTV.currentAndNext(shows, at: guideTime)
                                    if let current = pair.0 { Text("Now: " + current.title).font(.caption).lineLimit(1) }
                                    if let next = pair.1 { Text("Next: " + next.title).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
                                }
                            }
                            Spacer()
                            if favorites.contains(channel.id) { Image(systemName: "star.fill").foregroundStyle(.yellow) }
                        }
                    }
                    .swipeActions {
                        Button(favorites.contains(channel.id) ? "Unfavorite" : "Favorite", systemImage: "star") {
                            toggleFavorite(channel)
                        }.tint(.orange)
                    }
                }
            }
        }.navigationTitle("Live TV").searchable(text: $query)
        .onReceive(guideTimer) { guideTime = $0 }
        .task {
            if let data = UserDefaults.standard.data(forKey: channelsKey) {
                channels = (try? JSONDecoder().decode([NativeChannel].self, from: data)) ?? []
            }
            favorites = Set(UserDefaults.standard.stringArray(forKey: favoritesKey) ?? [])
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.plainText, .data], allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                Task { await loadFile(url) }
            case .failure: error = "Could not open playlist file."
            }
        }
        .fullScreenCover(item: $selected) { NativePlayerScreen(playback: $0) }
    }
    private func toggleFavorite(_ channel: NativeChannel) {
        if !favorites.insert(channel.id).inserted { favorites.remove(channel.id) }
        UserDefaults.standard.set(Array(favorites), forKey: favoritesKey)
    }
    private func apply(_ text: String, baseURL: URL?) {
        guard owner == NativeProfileStorage.activeID else { return }
        let result = NativeM3U.parse(text, baseURL: baseURL)
        guard !result.isEmpty else { error = "No compatible HTTPS channels found."; return }
        channels = result
        programmes = []
        group = nil
        favorites = favorites.intersection(Set(result.map(\.id)))
        if let encoded = try? JSONEncoder().encode(channels) { UserDefaults.standard.set(encoded, forKey: channelsKey) }
        UserDefaults.standard.set(Array(favorites), forKey: favoritesKey)
    }
    private func loadFile(_ url: URL) async {
        guard !loading else { return }
        loading = true; error = nil
        defer { loading = false }
        do {
            let text = try await Task.detached(priority: .userInitiated) {
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size <= 8_388_608 else { throw URLError(.dataLengthExceedsMaximum) }
                let data = try Data(contentsOf: url)
                guard data.count <= 8_388_608, let text = String(data: data, encoding: .utf8) else { throw URLError(.cannotDecodeContentData) }
                return text
            }.value
            apply(text, baseURL: nil)
        } catch { self.error = "Could not read the playlist (UTF-8, up to 8 MB)." }
    }
    private func load() async {
        guard !loading, let url = URL(string: input.trimmingCharacters(in: .whitespacesAndNewlines)), url.scheme?.lowercased() == "https", url.host != nil else {
            error = "Enter a valid HTTPS playlist URL."; return
        }
        loading = true; error = nil
        defer { loading = false }
        do {
            let (bytes, response) = try await BitChordHTTP.session.bytes(from: url)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { throw URLError(.badServerResponse) }
            var data = Data()
            for try await byte in bytes {
                guard !Task.isCancelled, owner == NativeProfileStorage.activeID else { return }
                guard data.count < 8_388_608 else { throw URLError(.dataLengthExceedsMaximum) }
                data.append(byte)
            }
            guard let text = String(data: data, encoding: .utf8) else { throw URLError(.cannotDecodeContentData) }
            apply(text, baseURL: response.url ?? url)
            input = ""
        } catch { self.error = "Could not load the playlist." }
    }
}
