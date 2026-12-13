import Foundation
import Security
import CryptoKit
import SwiftUI

enum NativeMediaServerKind: String, Codable, CaseIterable, Identifiable {
    case jellyfin, emby
    var id: String { rawValue }
    var title: String { self == .jellyfin ? "Jellyfin" : "Emby" }
    var authHeader: String { self == .jellyfin ? "Authorization" : "X-Emby-Authorization" }
}

struct NativeServerSession: Codable {
    let kind: NativeMediaServerKind
    let root: URL
    let userID: String
    let userName: String
    let token: String
    let deviceID: String
    var libraryNamespace: String {
        let identity = "\(kind.rawValue)|\(root.absoluteString)|\(userID)"
        return SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

struct NativeServerPlaybackContext {
    let session: NativeServerSession
    let itemID: String
    let mediaSourceID: String
    let playSessionID: String?
    let playMethod: String

    static func ticks(_ seconds: Double) -> Int64 {
        guard seconds.isFinite, seconds >= 0, seconds < 31_536_000 else { return 0 }
        return Int64(seconds * 10_000_000)
    }
}

enum NativeServerSyncPreferences {
    static func key(_ owner: String) -> String {
        NativeProfileStorage.key("native.server.progressSync", id: owner)
    }
    static func enabled(_ owner: String) -> Bool {
        UserDefaults.standard.bool(forKey: key(owner))
    }
}

enum NativeServerVault {
    private static func query(_ owner: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.nuvio.native.mediaserver.v1",
         kSecAttrAccount as String: owner]
    }
    static func load(owner: String) throws -> NativeServerSession? {
        var item = query(owner)
        item[kSecReturnData as String] = true
        item[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let status = SecItemCopyMatching(item as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = value as? Data else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        return try JSONDecoder().decode(NativeServerSession.self, from: data)
    }
    static func save(_ session: NativeServerSession, owner: String) throws {
        let data = try JSONEncoder().encode(session)
        let attributes = [kSecValueData as String: data]
        let result = SecItemUpdate(query(owner) as CFDictionary, attributes as CFDictionary)
        if result == errSecSuccess { return }
        guard result == errSecItemNotFound else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(result)) }
        var item = query(owner)
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let inserted = SecItemAdd(item as CFDictionary, nil)
        guard inserted == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(inserted)) }
    }
    static func forget(owner: String) throws {
        let result = SecItemDelete(query(owner) as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(result)) }
    }
}

enum NativeServerURL {
    static func root(_ input: String, kind: NativeMediaServerKind) -> URL? {
        guard var c = URLComponents(string: input.trimmingCharacters(in: .whitespacesAndNewlines)),
              c.scheme?.lowercased() == "https", c.host != nil,
              c.user == nil, c.password == nil, c.query == nil, c.fragment == nil,
              let decoded = c.percentEncodedPath.removingPercentEncoding,
              !decoded.contains("%"), !decoded.contains("\\"),
              !decoded.split(separator: "/").contains(".."), !decoded.split(separator: "/").contains(".")
        else { return nil }
        var path = c.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        for suffix in ["/web/index.html", "/web"] where path.lowercased().hasSuffix(suffix) {
            path = String(path.dropLast(suffix.count))
            break
        }
        if kind == .emby && !path.lowercased().hasSuffix("/emby") { path += "/emby" }
        c.percentEncodedPath = path + "/"
        return c.url
    }

    static func validID(_ value: String) -> Bool {
        !value.isEmpty && value.count <= 128 && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }

    static func endpoint(_ root: URL, _ segments: [String], query: [URLQueryItem] = []) -> URL? {
        guard segments.allSatisfy(validID) else { return nil }
        let url = segments.reduce(root) { $0.appendingPathComponent($1) }
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        components.queryItems = query.isEmpty ? nil : query
        return components.url
    }

    static func scopedPlaybackURL(_ raw: String, root: URL, token: String) -> URL? {
        guard let parsed = URL(string: raw, relativeTo: root)?.absoluteURL,
              var c = URLComponents(url: parsed, resolvingAgainstBaseURL: false),
              c.fragment == nil, c.user == nil, c.password == nil else { return nil }
        var scope = c; scope.query = nil
        guard let scopedURL = scope.url, NativeDAVURL.isInside(scopedURL, root: root) else { return nil }
        var query = c.queryItems ?? []
        query.removeAll { ["api_key", "apikey", "access_token"].contains($0.name.lowercased()) }
        query.append(URLQueryItem(name: "api_key", value: token))
        c.queryItems = query
        return c.url
    }
}

struct NativeServerItem: Decodable, Identifiable {
    let id: String
    let name: String?
    let type: String?
    let isFolder: Bool?
    let overview: String?
    let seriesName: String?
    let productionYear: Int?
    let locationType: String?
    struct UserData: Decodable {
        let playbackPositionTicks: Int64?
        let played: Bool?
        enum CodingKeys: String, CodingKey {
            case playbackPositionTicks = "PlaybackPositionTicks", played = "Played"
        }
    }
    let userData: UserData?
    var serverResume: Double? {
        guard userData?.played != true, let ticks = userData?.playbackPositionTicks, ticks > 0 else { return nil }
        return NativePlayerPreferences.safeTime(Double(ticks) / 10_000_000)
    }
    enum CodingKeys: String, CodingKey {
        case id = "Id", name = "Name", type = "Type", isFolder = "IsFolder", overview = "Overview"
        case seriesName = "SeriesName", productionYear = "ProductionYear", locationType = "LocationType", userData = "UserData"
    }
    var folder: Bool { isFolder == true || ["CollectionFolder", "Series", "Season", "Folder", "BoxSet"].contains(type ?? "") }
    var playable: Bool { ["Movie", "Episode", "Video", "MusicVideo"].contains(type ?? "") && locationType != "Virtual" }
    var title: String { name ?? "Untitled" }
}

struct NativeServerPage: Decodable {
    let items: [NativeServerItem]
    let total: Int?
    enum CodingKeys: String, CodingKey { case items = "Items", total = "TotalRecordCount" }
}

private final class NativeServerNoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum NativeMediaServerClient {
    private struct AuthResult: Decodable {
        struct User: Decodable {
            let id: String
            let name: String?
            enum CodingKeys: String, CodingKey { case id = "Id", name = "Name" }
        }
        let user: User
        let token: String
        enum CodingKeys: String, CodingKey { case user = "User", token = "AccessToken" }
    }
    private struct PlaybackInfo: Decodable {
        struct Source: Decodable {
            let id: String
            let direct: Bool?
            let directStream: Bool?
            let transcode: String?
            let tag: String?
            enum CodingKeys: String, CodingKey {
                case id = "Id", direct = "SupportsDirectPlay", directStream = "SupportsDirectStream", transcode = "TranscodingUrl", tag = "ETag"
            }
        }
        let sources: [Source]?
        let sessionID: String?
        let errorCode: String?
        enum CodingKeys: String, CodingKey { case sources = "MediaSources", sessionID = "PlaySessionId", errorCode = "ErrorCode" }
    }
    private static let http: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 30
        return URLSession(configuration: config, delegate: NativeServerNoRedirect(), delegateQueue: nil)
    }()
    private static func headerValue(_ raw: String) -> String {
        raw.filter { $0 != "\"" && $0 != "\r" && $0 != "\n" && $0 != "\\" }
    }
    private static func request(root: URL, kind: NativeMediaServerKind, device: String, token: String?, path: [String],
                                query: [URLQueryItem] = [], method: String = "GET", body: Data? = nil) throws -> URLRequest {
        guard let url = NativeServerURL.endpoint(root, path, query: query) else { throw URLError(.badURL) }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        var auth = "MediaBrowser Client=\"Nuvio\", Device=\"iOS\", DeviceId=\"\(headerValue(device))\", Version=\"0.1.0\""
        if let token { auth += ", Token=\"\(headerValue(token))\"" }
        req.setValue(auth, forHTTPHeaderField: kind.authHeader)
        if let body { req.httpBody = body; req.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        return req
    }
    private static func perform(_ request: URLRequest) async throws -> Data {
        let (bytes, response) = try await http.bytes(for: request)
        guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode),
              response.expectedContentLength <= 8_388_608 else { throw URLError(.badServerResponse) }
        var result = Data()
        for try await byte in bytes {
            try Task.checkCancellation()
            guard result.count < 8_388_608 else { throw URLError(.dataLengthExceedsMaximum) }
            result.append(byte)
        }
        return result
    }
    private static func call(_ s: NativeServerSession, path: [String], query: [URLQueryItem] = [], method: String = "GET", body: Data? = nil) async throws -> Data {
        try await perform(request(root: s.root, kind: s.kind, device: s.deviceID, token: s.token, path: path, query: query, method: method, body: body))
    }

    static func connect(kind: NativeMediaServerKind, root: URL, username: String, password: String) async throws -> NativeServerSession {
        let deviceKey = NativeProfileStorage.key("native.server.deviceID", id: NativeProfileStorage.activeID)
        let device = UserDefaults.standard.string(forKey: deviceKey) ?? UUID().uuidString
        UserDefaults.standard.set(device, forKey: deviceKey)
        let body = try JSONSerialization.data(withJSONObject: ["Username": username, "Pw": password])
        let data = try await perform(request(root: root, kind: kind, device: device, token: nil,
                                             path: ["Users","AuthenticateByName"], method: "POST", body: body))
        let result = try JSONDecoder().decode(AuthResult.self, from: data)
        guard NativeServerURL.validID(result.user.id), !result.token.isEmpty,
              headerValue(result.token) == result.token else { throw URLError(.userAuthenticationRequired) }
        return NativeServerSession(kind: kind, root: root, userID: result.user.id,
                                   userName: result.user.name ?? username, token: result.token, deviceID: device)
    }

    static func libraries(_ s: NativeServerSession) async throws -> NativeServerPage {
        let path = s.kind == .jellyfin ? ["UserViews"] : ["Users",s.userID,"Views"]
        let data = try await call(s, path: path, query: s.kind == .jellyfin ? [URLQueryItem(name: "userId", value: s.userID)] : [])
        return try JSONDecoder().decode(NativeServerPage.self, from: data)
    }

    static func items(_ s: NativeServerSession, parent: String?, search: String?, start: Int) async throws -> NativeServerPage {
        let path = s.kind == .jellyfin ? ["Items"] : ["Users",s.userID,"Items"]
        var query = [URLQueryItem(name: "startIndex", value: String(max(0,start))),
                     URLQueryItem(name: "limit", value: "60"),
                     URLQueryItem(name: "sortBy", value: "SortName"),
                     URLQueryItem(name: "enableTotalRecordCount", value: "true")]
        if s.kind == .jellyfin { query.append(URLQueryItem(name: "userId", value: s.userID)) }
        if let parent {
            guard NativeServerURL.validID(parent) else { throw URLError(.badURL) }
            query.append(URLQueryItem(name: "parentId", value: parent))
        }
        if let search, !search.isEmpty {
            query += [URLQueryItem(name: "searchTerm", value: String(search.prefix(160))),
                      URLQueryItem(name: "recursive", value: "true"),
                      URLQueryItem(name: "includeItemTypes", value: "Movie,Series,Episode,Video")]
        }
        let data = try await call(s, path: path, query: query)
        return try JSONDecoder().decode(NativeServerPage.self, from: data)
    }

    static func playback(_ s: NativeServerSession, item: NativeServerItem) async throws -> NativePlayback {
        guard item.playable, NativeServerURL.validID(item.id) else { throw URLError(.unsupportedURL) }
        let rate = 20_000_000
        let profile: [String: Any] = [
            "Name": "Nuvio iOS AVPlayer",
            "MaxStreamingBitrate": rate,
            "DirectPlayProfiles": [["Type":"Video","Container":"mp4,m4v,mov","VideoCodec":"h264,hevc","AudioCodec":"aac,ac3,eac3,mp3"]],
            "TranscodingProfiles": [["Type":"Video","Container":"ts","Protocol":"hls","VideoCodec":"h264","AudioCodec":"aac","Context":"Streaming","MaxAudioChannels":"2"]],
            "SubtitleProfiles": []
        ]
        let body = try JSONSerialization.data(withJSONObject: [
            "UserId": s.userID, "MaxStreamingBitrate": rate, "EnableDirectPlay": true,
            "EnableDirectStream": true, "EnableTranscoding": true,
            "AllowVideoStreamCopy": true, "AllowAudioStreamCopy": true, "IsPlayback": true, "DeviceProfile": profile
        ])
        let data = try await call(s, path: ["Items",item.id,"PlaybackInfo"],
                                  query: [URLQueryItem(name:"userId",value:s.userID)], method: "POST", body: body)
        let info = try JSONDecoder().decode(PlaybackInfo.self, from: data)
        guard info.errorCode == nil, let source = info.sources?.first(where: { $0.direct == true || $0.transcode != nil }) else { throw URLError(.unsupportedURL) }
        let url: URL?
        if source.direct == true {
            var q = [URLQueryItem(name:"static",value:"true"), URLQueryItem(name:"mediaSourceId",value:source.id),
                     URLQueryItem(name:"deviceId",value:s.deviceID)]
            if let session = info.sessionID { q.append(URLQueryItem(name:"playSessionId",value:session)) }
            if let tag = source.tag { q.append(URLQueryItem(name:"tag",value:tag)) }
            url = NativeServerURL.endpoint(s.root, ["Videos",item.id,"stream"], query:q)
                .flatMap { NativeServerURL.scopedPlaybackURL($0.absoluteString,root:s.root,token:s.token) }
        } else if let raw = source.transcode {
            url = NativeServerURL.scopedPlaybackURL(raw,root:s.root,token:s.token)
        } else { url = nil }
        guard let url else { throw URLError(.unsupportedURL) }
        // Only an in-memory URL goes to AVPlayer; server access tokens are not persisted in watch history.
        let media = NativeMedia(mediaID: s.kind.rawValue + ":" + s.libraryNamespace + ":" + item.id,
                                type: item.type == "Episode" ? "series" : "movie", name: item.seriesName ?? item.title,
                                poster: nil, description: item.overview)
        let context = NativeServerPlaybackContext(session: s, itemID: item.id, mediaSourceID: source.id,
                                                  playSessionID: info.sessionID,
                                                  playMethod: source.direct == true ? "DirectPlay" : (source.directStream == true ? "DirectStream" : "Transcode"))
        return NativePlayback(url: url, title: media.name, subtitle: item.type == "Episode" ? item.title : nil,
                              media: media, videoID: item.id, serverContext: context, serverResume: item.serverResume)
    }
    static func report(_ context: NativeServerPlaybackContext, event: String, position: Double, paused: Bool) async throws {
        let path: [String]
        switch event {
        case "start": path = ["Sessions","Playing"]
        case "stop": path = ["Sessions","Playing","Stopped"]
        default: path = ["Sessions","Playing","Progress"]
        }
        var body: [String: Any] = [
            "ItemId": context.itemID, "MediaSourceId": context.mediaSourceID,
            "PositionTicks": NativeServerPlaybackContext.ticks(position),
            "IsPaused": paused, "PlayMethod": context.playMethod, "CanSeek": true
        ]
        if let id = context.playSessionID { body["PlaySessionId"] = id }
        if event == "pause" { body["EventName"] = "Pause" }
        if event == "resume" { body["EventName"] = "Unpause" }
        if event == "progress" { body["EventName"] = "TimeUpdate" }
        _ = try await call(context.session, path: path, method: "POST", body: JSONSerialization.data(withJSONObject: body))
    }
    static func logout(_ session: NativeServerSession) async throws {
        _ = try await call(session, path:["Sessions","Logout"], method:"POST")
    }
}

struct NativeMediaServerScreen: View {
    @State private var kind = NativeMediaServerKind.jellyfin
    @State private var address = ""
    @State private var username = ""
    @State private var password = ""
    @State private var session: NativeServerSession?
    @State private var roots: [NativeServerItem] = []
    @State private var busy = false
    @State private var error: String?
    @State private var query = ""
    @State private var confirmForget = false
    @State private var syncProgress = false
    private let owner = NativeProfileStorage.activeID

    var body: some View {
        List {
            Section("Personal media server") {
                if let session {
                    LabeledContent(session.kind.title, value: session.root.host ?? "Server")
                    LabeledContent("User", value: session.userName)
                    Toggle("Sync playback progress", isOn: $syncProgress)
                    Text("Shares playback events with your own server. Private viewing disables reporting, but the server may still log stream requests.").font(.caption).foregroundStyle(.secondary)
                    Button("Sign out", role: .destructive) { Task { await logout() } }.disabled(busy)
                    Button("Forget locally", role: .destructive) { confirmForget = true }.disabled(busy)
                } else {
                    Picker("Provider", selection: $kind) {
                        ForEach(NativeMediaServerKind.allCases) { provider in Text(provider.title).tag(provider) }
                    }
                    TextField("HTTPS server URL", text: $address).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("Username", text: $username).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("Password", text: $password)
                    Button("Connect") { Task { await connect() } }.disabled(busy || username.isEmpty || address.isEmpty)
                }
                if busy { ProgressView() }
                if let error { Text(error).foregroundStyle(.red).font(.caption) }
            }
            if let session {
                Section("Search server") {
                    TextField("Search titles", text: $query)
                    if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        NavigationLink("Search") {
                            NativeServerItemsScreen(session: session, parent: nil, term: query, title: "Results")
                        }
                    }
                }
                Section("Libraries") {
                    ForEach(roots) { item in
                        NavigationLink {
                            NativeServerItemsScreen(session: session, parent: item.id, term: nil, title: item.title)
                        } label: { Label(item.title, systemImage: "folder") }
                    }
                }
            }
        }.navigationTitle("Media servers")
        .onChange(of: syncProgress) { _, value in
            guard owner == NativeProfileStorage.activeID else { return }
            UserDefaults.standard.set(value, forKey: NativeServerSyncPreferences.key(owner))
        }
        .task {
            syncProgress = NativeServerSyncPreferences.enabled(owner)
            guard session == nil else { return }
            do {
                session = try NativeServerVault.load(owner: owner)
                if let session { await load(session) }
            } catch { self.error = "Saved server credentials are unavailable." }
        }
        .refreshable { if let session { await load(session) } }
        .confirmationDialog("Forget this server on this device?", isPresented: $confirmForget) {
            Button("Forget locally", role: .destructive) { forget() }
        } message: { Text("This removes the saved session but does not revoke the server token.") }
    }

    private func load(_ session: NativeServerSession) async {
        guard !busy else { return }
        busy = true; error = nil
        defer { busy = false }
        do {
            let result = try await NativeMediaServerClient.libraries(session)
            guard owner == NativeProfileStorage.activeID, !Task.isCancelled else { return }
            roots = result.items.filter { NativeServerURL.validID($0.id) }
        } catch { self.error = "Unable to load libraries. Check your server or sign in again." }
    }
    private func connect() async {
        guard let root = NativeServerURL.root(address, kind: kind), !busy else { error = "Use a valid HTTPS server address."; return }
        busy = true; error = nil
        defer { busy = false; password = "" }
        do {
            let candidate = try await NativeMediaServerClient.connect(kind:kind,root:root,username:username,password:password)
            let result = try await NativeMediaServerClient.libraries(candidate)
            guard owner == NativeProfileStorage.activeID, !Task.isCancelled else { return }
            try NativeServerVault.save(candidate,owner:owner)
            session = candidate; roots = result.items.filter { NativeServerURL.validID($0.id) }
            address = ""; username = ""
        } catch { self.error = "Could not connect. Check provider, HTTPS certificate and credentials." }
    }
    private func forget() {
        do {
            try NativeServerVault.forget(owner:owner)
            session = nil; roots = []; query = ""; error = nil
        } catch { self.error = "Could not delete the saved session." }
    }
    private func logout() async {
        guard let session, !busy else { return }
        busy = true; error = nil
        defer { busy = false }
        do { try await NativeMediaServerClient.logout(session); forget() }
        catch { self.error = "Server logout failed. You may choose Forget locally." }
    }
}

struct NativeServerItemsScreen: View {
    let session: NativeServerSession
    let parent: String?
    let term: String?
    let title: String
    @State private var items: [NativeServerItem] = []
    @State private var offset = 0
    @State private var exhausted = false
    @State private var loading = false
    @State private var error: String?
    @State private var selected: NativePlayback?
    private let owner = NativeProfileStorage.activeID

    var body: some View {
        List {
            ForEach(items) { item in
                if item.folder {
                    NavigationLink {
                        NativeServerItemsScreen(session: session,parent:item.id,term:nil,title:item.title)
                    } label: { Label(item.title,systemImage:"folder") }
                } else {
                    VStack(alignment:.leading) {
                        Text(item.title)
                        if let year = item.productionYear { Text(String(year)).font(.caption).foregroundStyle(.secondary) }
                        if item.playable {
                            Button("Play",systemImage:"play.circle") { Task { await play(item) } }
                                .buttonStyle(.borderless).disabled(loading)
                        }
                    }
                }
            }
            if let error { Text(error).foregroundStyle(.red).font(.caption) }
            if loading { ProgressView() }
            if !exhausted && !loading {
                Button(items.isEmpty ? "Load titles" : "Load more") { Task { await load() } }
            }
            if exhausted && items.isEmpty { ContentUnavailableView("No titles",systemImage:"film") }
        }.navigationTitle(title)
        .task { if items.isEmpty { await load() } }
        .fullScreenCover(item:$selected) { NativePlayerScreen(playback:$0) }
    }
    private func load() async {
        guard !loading, !exhausted else { return }
        loading = true; error = nil
        defer { loading = false }
        do {
            let page = try await NativeMediaServerClient.items(session,parent:parent,search:term,start:offset)
            guard owner == NativeProfileStorage.activeID, !Task.isCancelled else { return }
            offset += page.items.count
            var seen = Set(items.map(\.id))
            let added = page.items.filter { NativeServerURL.validID($0.id) && seen.insert($0.id).inserted }
            items.append(contentsOf:added)
            exhausted = page.items.isEmpty || added.isEmpty || page.total.map { offset >= $0 } == true || (page.total == nil && page.items.count < 60)
        } catch { self.error = "Could not load server titles." }
    }
    private func play(_ item: NativeServerItem) async {
        guard !loading else { return }
        loading = true; error = nil
        defer { loading = false }
        do {
            let playback = try await NativeMediaServerClient.playback(session,item:item)
            guard owner == NativeProfileStorage.activeID, !Task.isCancelled else { return }
            selected = playback
        } catch { self.error = "No compatible direct or HLS stream available." }
    }
}
