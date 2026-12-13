import SwiftUI
import Foundation

struct NativeChannel: Identifiable, Codable {
    var name: String
    var url: URL
    var id: String { url.absoluteString }
}

enum NativeM3U {
    static func parse(_ text: String) -> [NativeChannel] {
        var title: String?
        var seen = Set<String>()
        var output: [NativeChannel] = []
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("#EXTINF:") {
                title = line.split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false).last.map(String.init)
                continue
            }
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            defer { title = nil }
            guard let url = URL(string: line), url.scheme?.lowercased() == "https", url.host != nil, seen.insert(line).inserted else { continue }
            output.append(NativeChannel(name: title?.isEmpty == false ? title! : (url.host ?? "Channel"), url: url))
        }
        return output
    }
}

struct NativeLiveTVScreen: View {
    @State private var channels: [NativeChannel] = []
    @State private var input = ""
    @State private var query = ""
    @State private var error: String?
    @State private var loading = false
    @State private var selected: NativePlayback?
    private var filtered: [NativeChannel] {
        query.isEmpty ? channels : channels.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }
    var body: some View {
        List {
            Section("Your authorized playlist") {
                SecureField("HTTPS M3U URL", text: $input).textContentType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button(loading ? "Loading…" : "Load playlist") { Task { await load() } }.disabled(loading || input.isEmpty)
                if let error { Text(error).font(.caption).foregroundStyle(.red) }
                if !channels.isEmpty {
                    Button("Remove playlist", role: .destructive) { channels = []; UserDefaults.standard.removeObject(forKey: "native.channels") }
                }
            }
            Section("Channels") {
                ForEach(filtered) { channel in
                    Button(channel.name) { selected = NativePlayback(url: channel.url, title: channel.name, subtitle: "Live TV", isLive: true) }
                }
            }
        }.navigationTitle("Live TV").searchable(text: $query)
        .task {
            if channels.isEmpty, let data = UserDefaults.standard.data(forKey: "native.channels") {
                channels = (try? JSONDecoder().decode([NativeChannel].self, from: data)) ?? []
            }
        }
        .fullScreenCover(item: $selected) { NativePlayerScreen(playback: $0) }
    }
    private func load() async {
        guard let url = URL(string: input.trimmingCharacters(in: .whitespacesAndNewlines)), url.scheme?.lowercased() == "https" else {
            error = "Enter a valid HTTPS playlist URL."; return
        }
        loading = true; error = nil
        defer { loading = false }
        do {
            let (data, response) = try await BitChordHTTP.session.data(from: url)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  data.count <= 8_388_608, let text = String(data: data, encoding: .utf8) else { throw URLError(.badServerResponse) }
            let result = NativeM3U.parse(text)
            guard !result.isEmpty else { error = "No compatible HTTPS channels found."; return }
            channels = result
            if let encoded = try? JSONEncoder().encode(channels) { UserDefaults.standard.set(encoded, forKey: "native.channels") }
            input = ""
        } catch { self.error = "Could not load the playlist." }
    }
}
