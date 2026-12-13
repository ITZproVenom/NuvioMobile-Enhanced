import Foundation
import Security
import SwiftUI

struct NativeDAVConnection: Codable {
    let root: URL
    let username: String
    let password: String
}

enum NativeDAVVault {
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.nuvio.native.webdav",
         kSecAttrAccount as String: NativeProfileStorage.activeID]
    }
    static func load() throws -> NativeDAVConnection? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        return try JSONDecoder().decode(NativeDAVConnection.self, from: data)
    }
    static func save(_ value: NativeDAVConnection) throws {
        let data = try JSONEncoder().encode(value)
        let attributes = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let inserted = SecItemAdd(item as CFDictionary, nil)
        guard inserted == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(inserted)) }
    }
    static func forget(profile: String = NativeProfileStorage.activeID) throws {
        var item = query
        item[kSecAttrAccount as String] = profile
        let status = SecItemDelete(item as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }
}

struct NativeDAVEntry: Identifiable {
    let url: URL
    let name: String
    let folder: Bool
    let size: Int64?
    var id: URL { url }
}

enum NativeDAVURL {
    static func root(_ text: String) -> URL? {
        guard var components = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              components.scheme?.lowercased() == "https", components.host != nil,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil else { return nil }
        if !components.percentEncodedPath.hasSuffix("/") { components.percentEncodedPath += "/" }
        return components.url
    }
    static func isInside(_ candidate: URL, root: URL) -> Bool {
        guard candidate.scheme?.lowercased() == "https",
              candidate.host?.lowercased() == root.host?.lowercased(),
              (candidate.port ?? 443) == (root.port ?? 443),
              candidate.user == nil, candidate.password == nil,
              candidate.query == nil, candidate.fragment == nil,
              let candidatePath = URLComponents(url: candidate, resolvingAgainstBaseURL: true)?.percentEncodedPath.removingPercentEncoding,
              let rootPath = URLComponents(url: root, resolvingAgainstBaseURL: true)?.percentEncodedPath.removingPercentEncoding,
              !candidatePath.contains("\\"), !candidatePath.contains("%") else { return false }
        let path = candidatePath.split(separator: "/")
        guard !path.contains(".."), !path.contains(".") else { return false }
        let base = rootPath.split(separator: "/")
        return path.starts(with: base)
    }
    static func resolve(_ href: String, folder: URL, root: URL) -> URL? {
        guard let url = URL(string: href.trimmingCharacters(in: .whitespacesAndNewlines), relativeTo: folder)?.absoluteURL,
              isInside(url, root: root) else { return nil }
        return url
    }
}

private final class NativeDAVXML: NSObject, XMLParserDelegate {
    struct Record {
        var href = ""
        var name = ""
        var folder = false
        var size: Int64?
    }
    var records: [Record] = []
    private var current: Record?
    private var element = ""
    private var value = ""
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        let local = elementName.split(separator: ":").last.map(String.init) ?? elementName
        if local == "response" { current = Record() }
        if local == "collection" { current?.folder = true }
        element = local
        value = ""
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if value.count < 32_768 { value += string }
    }
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let local = elementName.split(separator: ":").last.map(String.init) ?? elementName
        if local == element {
            switch local {
            case "href": current?.href = value
            case "displayname": current?.name = value
            case "getcontentlength": current?.size = Int64(value.trimmingCharacters(in: .whitespacesAndNewlines))
            default: break
            }
        }
        if local == "response", let current {
            records.append(current); self.current = nil
            if records.count > 30_000 { parser.abortParsing() }
        }
        element = ""; value = ""
    }
    func parser(_ parser: XMLParser, resolveExternalEntityName name: String, systemID: String?) -> Data? { nil }
}

enum NativeDAVParser {
    static func parse(_ data: Data, folder: URL, root: URL) throws -> [NativeDAVEntry] {
        // DAV listings do not need DTDs, external entities or entity expansion.
        guard data.count <= 8_388_608,
              let xml = String(data: data, encoding: .utf8),
              !xml.uppercased().contains("<!DOCTYPE"),
              !xml.uppercased().contains("<!ENTITY") else { throw URLError(.cannotDecodeContentData) }
        let delegate = NativeDAVXML()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        guard parser.parse() else { throw URLError(.cannotDecodeContentData) }
        var seen = Set<URL>()
        return delegate.records.compactMap { entry -> NativeDAVEntry? in
            guard !entry.href.isEmpty, let url = NativeDAVURL.resolve(entry.href, folder: folder, root: root),
                  url.path != folder.path, seen.insert(url).inserted else { return nil }
            let label = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
            return NativeDAVEntry(url: url, name: label.isEmpty ? url.lastPathComponent : label, folder: entry.folder, size: entry.size)
        }.sorted {
            if $0.folder != $1.folder { return $0.folder }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }
}

// Never follow redirects carrying authentication to another URL.
private final class NativeDAVNoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum NativeDAVClient {
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 30
        return URLSession(configuration: configuration, delegate: NativeDAVNoRedirect(), delegateQueue: nil)
    }()
    private static func request(_ url: URL, connection: NativeDAVConnection) throws -> URLRequest {
        guard NativeDAVURL.isInside(url, root: connection.root) else { throw URLError(.unsupportedURL) }
        var request = URLRequest(url: url)
        if !connection.username.isEmpty || !connection.password.isEmpty {
            let auth = Data((connection.username + ":" + connection.password).utf8).base64EncodedString()
            request.setValue("Basic " + auth, forHTTPHeaderField: "Authorization")
        }
        return request
    }
    static func list(_ folder: URL, connection: NativeDAVConnection) async throws -> [NativeDAVEntry] {
        var req = try request(folder, connection: connection)
        req.httpMethod = "PROPFIND"
        req.setValue("1", forHTTPHeaderField: "Depth")
        req.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data(#"<?xml version="1.0" encoding="utf-8"?><d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype/><d:getcontentlength/><d:displayname/></d:prop></d:propfind>"#.utf8)
        let (bytes, response) = try await session.bytes(for: req)
        guard let http = response as? HTTPURLResponse, http.statusCode == 207 else { throw URLError(.badServerResponse) }
        var data = Data()
        for try await byte in bytes {
            try Task.checkCancellation()
            guard data.count < 8_388_608 else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        return try NativeDAVParser.parse(data, folder: folder, root: connection.root)
    }
    static func download(_ entry: NativeDAVEntry, connection: NativeDAVConnection) async throws -> URL {
        let req = try request(entry.url, connection: connection)
        let (file, response) = try await session.download(for: req)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            try? FileManager.default.removeItem(at: file)
            throw URLError(.badServerResponse)
        }
        return file
    }
}

struct NativeWebDAVScreen: View {
    @EnvironmentObject private var downloads: NativeDownloads
    @State private var root = ""
    @State private var username = ""
    @State private var password = ""
    @State private var connection: NativeDAVConnection?
    @State private var folders: [URL] = []
    @State private var entries: [NativeDAVEntry] = []
    @State private var busy = false
    @State private var error: String?
    private let owner = NativeProfileStorage.activeID

    var body: some View {
        List {
            Section("Your HTTPS server") {
                if let connection {
                    Text(connection.root.host ?? "Connected server")
                    Button("Disconnect and forget", role: .destructive) {
                        do { try NativeDAVVault.forget(); self.connection = nil; folders = []; entries = []; password = "" }
                        catch { self.error = "Could not remove saved credentials." }
                    }.disabled(busy)
                } else {
                    SecureField("https://server.example/dav/", text: $root).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("Username", text: $username).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("Password", text: $password)
                    Button("Connect") { Task { await connect() } }.disabled(busy || root.isEmpty)
                }
                if busy { ProgressView() }
                if let error { Text(error).foregroundStyle(.red).font(.caption) }
            }
            if connection != nil {
                Section("Files") {
                    if folders.count > 1 {
                        Button("Parent folder", systemImage: "arrow.up") {
                            Task { await browse(Array(folders.dropLast())) }
                        }.disabled(busy)
                    }
                    if entries.isEmpty && !busy { Text("No files in this folder").foregroundStyle(.secondary) }
                    ForEach(entries) { entry in
                        if entry.folder {
                            Button(entry.name, systemImage: "folder") { Task { await browse(folders + [entry.url]) } }.disabled(busy)
                        } else {
                            VStack(alignment: .leading) {
                                Text(entry.name)
                                if let size = entry.size { Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file)).font(.caption).foregroundStyle(.secondary) }
                                if NativeDownloads.supports(entry.url) {
                                    Button("Save offline", systemImage: "arrow.down.circle") { Task { await save(entry) } }
                                        .buttonStyle(.borderless).disabled(busy)
                                }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("WebDAV")
        .task {
            guard connection == nil else { return }
            do {
                if let saved = try NativeDAVVault.load() {
                    connection = saved
                    await browse([saved.root])
                }
            } catch { self.error = "Saved credentials unavailable." }
        }
        .refreshable { if !folders.isEmpty { await browse(folders) } }
    }

    private func connect() async {
        guard let url = NativeDAVURL.root(root), !busy else { error = "Use a valid HTTPS WebDAV root."; return }
        busy = true; error = nil
        defer { busy = false; password = "" }
        let candidate = NativeDAVConnection(root: url, username: username, password: password)
        do {
            let found = try await NativeDAVClient.list(url, connection: candidate)
            guard owner == NativeProfileStorage.activeID, !Task.isCancelled else { return }
            try NativeDAVVault.save(candidate)
            connection = candidate; folders = [url]; entries = found; root = ""; username = ""
        } catch { self.error = "Connection failed. Check the server URL, certificate and credentials." }
    }

    private func browse(_ path: [URL]) async {
        guard let connection, let url = path.last, !busy else { return }
        busy = true; error = nil
        defer { busy = false }
        do {
            let found = try await NativeDAVClient.list(url, connection: connection)
            guard owner == NativeProfileStorage.activeID, !Task.isCancelled else { return }
            folders = path; entries = found
        } catch { self.error = "Could not list the folder." }
    }

    private func save(_ entry: NativeDAVEntry) async {
        guard let connection, !busy, NativeDownloads.supports(entry.url) else { return }
        busy = true; error = nil
        defer { busy = false }
        do {
            let file = try await NativeDAVClient.download(entry, connection: connection)
            defer { try? FileManager.default.removeItem(at: file) }
            guard owner == NativeProfileStorage.activeID, !Task.isCancelled else { return }
            try downloads.adoptServerVideo(file, title: entry.name, fileExtension: entry.url.pathExtension.lowercased())
        } catch { self.error = "Could not save the video." }
    }
}
