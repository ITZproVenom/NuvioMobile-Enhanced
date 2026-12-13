import Foundation
import SwiftUI
import UniformTypeIdentifiers

struct NativeProgramme: Codable, Identifiable, Hashable, Sendable {
    let channel: String
    let start: Date
    let stop: Date
    let title: String
    var id: String { channel + "|" + String(start.timeIntervalSince1970) + "|" + title }
}

enum NativeXMLTV {
    static let maximumBytes = 16 * 1024 * 1024
    static func date(_ raw: String) -> Date? {
        let parts = raw.split(whereSeparator: \.isWhitespace)
        guard let digits = parts.first, digits.count == 14,
              digits.allSatisfy({ $0.isASCII && $0.isNumber }), parts.count <= 2 else { return nil }
        let timezone = parts.count == 2 ? String(parts[1]) : "+0000"
        guard timezone.count == 5, timezone.first == "+" || timezone.first == "-",
              timezone.dropFirst().allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyyMMddHHmmss Z"
        formatter.isLenient = false
        return formatter.date(from: String(digits) + " " + timezone)
    }
    static func parse(_ data: Data, channelIDs: Set<String>, now: Date = Date()) throws -> [NativeProgramme] {
        guard data.count <= maximumBytes,
              let xml = String(data: data, encoding: .utf8),
              !xml.uppercased().contains("<!DOCTYPE"), !xml.uppercased().contains("<!ENTITY")
        else { throw URLError(.cannotDecodeContentData) }
        let delegate = GuideParser(channelIDs: channelIDs, now: now)
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        guard parser.parse(), delegate.hasTVRoot else { throw URLError(.cannotDecodeContentData) }
        var seen = Set<String>()
        return delegate.programmes.filter { seen.insert($0.id).inserted }.sorted { $0.start < $1.start }
    }
    static func currentAndNext(_ programmes: [NativeProgramme], at now: Date) -> (NativeProgramme?, NativeProgramme?) {
        (programmes.first { $0.start <= now && now < $0.stop },
         programmes.first { $0.start > now })
    }
    private final class GuideParser: NSObject, XMLParserDelegate {
        let ids: Set<String>
        let now: Date
        var programmes: [NativeProgramme] = []
        var hasTVRoot = false
        private var candidate: (String, Date, Date)?
        private var capturingTitle = false
        private var title = ""
        init(channelIDs: Set<String>, now: Date) {
            ids = channelIDs; self.now = now
        }
        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            if elementName == "tv" { hasTVRoot = true }
            if elementName == "programme" {
                candidate = nil; title = ""; capturingTitle = false
                if let channel = attributeDict["channel"], ids.contains(channel),
                   let startText = attributeDict["start"], let stopText = attributeDict["stop"],
                   let start = NativeXMLTV.date(startText), let stop = NativeXMLTV.date(stopText),
                   stop > start, stop > now.addingTimeInterval(-3600),
                   start < now.addingTimeInterval(172800) {
                    candidate = (channel, start, stop)
                }
            } else if elementName == "title", candidate != nil, title.isEmpty {
                capturingTitle = true
            }
        }
        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if capturingTitle && title.count < 512 { title += String(string.prefix(512 - title.count)) }
        }
        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            if elementName == "title" { capturingTitle = false }
            if elementName == "programme" {
                if let (channel, start, stop) = candidate, programmes.count < 40_000 {
                    let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !name.isEmpty {
                        programmes.append(NativeProgramme(channel: channel, start: start, stop: stop, title: name))
                    }
                }
                candidate = nil; title = ""; capturingTitle = false
            }
        }
        func parser(_ parser: XMLParser, resolveExternalEntityName name: String, systemID: String?) -> Data? { nil }
    }
}

struct NativeGuideScreen: View {
    let channels: [NativeChannel]
    @Binding var programmes: [NativeProgramme]
    @State private var source = ""
    @State private var busy = false
    @State private var importing = false
    @State private var error: String?
    private let owner = NativeProfileStorage.activeID
    private var ids: Set<String> { Set(channels.compactMap(\.tvgID)) }

    var body: some View {
        Form {
            Section("Programme guide (XMLTV)") {
                SecureField("HTTPS XMLTV URL", text: $source)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Load guide") { Task { await loadRemote() } }.disabled(busy || source.isEmpty || ids.isEmpty)
                Button("Import XMLTV file", systemImage: "folder") { importing = true }.disabled(busy || ids.isEmpty)
                if busy { ProgressView() }
                if let error { Text(error).foregroundStyle(.red).font(.caption) }
                if !programmes.isEmpty {
                    Button("Clear guide", role: .destructive) { programmes = [] }.disabled(busy)
                }
                Text("Matches channels by tvg-id. Shows current and upcoming programmes for up to 48 hours. Plain UTF-8 XML only; guide data is kept in this live-TV session.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if ids.isEmpty {
                Text("Your playlist has no XMLTV channel IDs.").foregroundStyle(.secondary)
            } else {
                Section("Loaded") {
                    LabeledContent("Channels in playlist", value: String(ids.count))
                    LabeledContent("Programmes", value: String(programmes.count))
                }
            }
        }
        .navigationTitle("TV guide")
        .fileImporter(isPresented: $importing, allowedContentTypes: [.xml, .data], allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                Task { await loadFile(url) }
            case .failure: error = "Unable to open the guide."
            }
        }
    }
    private func apply(_ data: Data) async throws {
        let channelIDs = ids
        let result = try await Task.detached(priority: .userInitiated) {
            try NativeXMLTV.parse(data, channelIDs: channelIDs)
        }.value
        guard owner == NativeProfileStorage.activeID, !Task.isCancelled else { return }
        guard !result.isEmpty else { error = "No matching current or upcoming programmes."; return }
        programmes = result
    }
    private func loadFile(_ url: URL) async {
        guard !busy else { return }
        busy = true; error = nil
        defer { busy = false }
        do {
            let data = try await Task.detached(priority: .userInitiated) {
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size <= NativeXMLTV.maximumBytes else { throw URLError(.dataLengthExceedsMaximum) }
                return try Data(contentsOf: url, options: .mappedIfSafe)
            }.value
            try await apply(data)
        } catch { self.error = "Invalid or oversized XMLTV file." }
    }
    private func loadRemote() async {
        guard !busy, let url = URL(string: source.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.lowercased() == "https", url.host != nil, url.user == nil, url.password == nil
        else { error = "Use an HTTPS guide URL."; return }
        busy = true; error = nil
        defer { busy = false }
        do {
            var request = URLRequest(url: url)
            request.timeoutInterval = 45
            let (bytes, response) = try await BitChordHTTP.session.bytes(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  response.url?.scheme?.lowercased() == "https", response.expectedContentLength <= Int64(NativeXMLTV.maximumBytes)
            else { throw URLError(.badServerResponse) }
            var data = Data()
            for try await byte in bytes {
                try Task.checkCancellation()
                guard data.count < NativeXMLTV.maximumBytes else { throw URLError(.dataLengthExceedsMaximum) }
                data.append(byte)
            }
            try await apply(data)
            source = ""
        } catch { self.error = "Could not load the XMLTV guide." }
    }
}
