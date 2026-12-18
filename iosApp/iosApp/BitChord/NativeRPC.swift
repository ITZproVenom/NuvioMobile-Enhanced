import Foundation
import ComposeApp
import Security
import SwiftUI
import UIKit

private final class ArtworkNoRedirect: NSObject, URLSessionTaskDelegate {
    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private struct RPCAccount: Codable {
    let credential: String
    let username: String
    let profile: Int32
}

private enum RPCVault {
    static let service = "com.nuvio.media.bit-chord-rpc.v1"
    static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: "account"]
    }
    static func read() throws -> RPCAccount? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        return try JSONDecoder().decode(RPCAccount.self, from: data)
    }
    static func save(_ account: RPCAccount) throws {
        let data = try JSONEncoder().encode(account)
        let attrs = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        var q = query
        q[kSecValueData as String] = data
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let added = SecItemAdd(q as CFDictionary, nil)
        guard added == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(added))
        }
    }
    static func delete() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }
}

/// STRATA-style host: one native gateway actor, a persistent Keychain account,
/// and cached presence. No Kotlin, Ktor, WebView token capture, or legacy RPC fallback.
@MainActor
final class NativeRPC: ObservableObject {
    static let shared = NativeRPC()
    // Same application as DiscordRpcConfig.APPLICATION_ID.
    static let artworkAppID = "962990036020756480"
    static func mediaKey(_ data: Data) -> String? {
        guard let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              let path = list.first?["external_asset_path"] as? String,
              path.hasPrefix("external/"), path.utf8.count <= 253,
              !path.contains(".."), !path.contains("?"), !path.contains("#"),
              path.unicodeScalars.allSatisfy({ $0.value > 32 && $0.value < 127 }) else { return nil }
        return "mp:" + path
    }
    private static let brandAssets = DiscordAssets(
        largeImage: "https://raw.githubusercontent.com/ITZproVenom/NuvioMobile-Enhanced/e9e7333540665154cc41087df1ae25e8e8f4b744/iosApp/iosApp/Assets.xcassets/AppIcon.appiconset/app-icon-1024.png",
        largeText: "Nuvio"
    )
    // Only known public image CDN routes: no addon URLs, user info, query strings, or stream URLs.
    private static let publicArtworkPatterns = [
        #"^(?i:https://image\.tmdb\.org)/t/p/(original|[wh][1-9][0-9]{1,3})/[A-Za-z0-9_-]{12,80}\.(jpg|jpeg|png|webp)$"#,
        #"^(?i:https://images\.metahub\.space)/poster/(small|medium|large)/tt[0-9]{7,12}/img$"#,
    ]

    private static func activityArtwork(for title: String, candidates: [String]) -> DiscordAssets {
        guard let image = candidates.first(where: { candidate in
            candidate.utf8.count <= 200 && publicArtworkPatterns.contains { pattern in
                candidate.range(of: pattern, options: .regularExpression) == candidate.startIndex..<candidate.endIndex
            }
        }) else { return brandAssets }
        return DiscordAssets(largeImage: image, largeText: String(title.prefix(128)))
    }
    @Published private(set) var artworkStatus = "No artwork selected"
    private var requestedImage: String?
    private var proxyKey: String?
    private var imageTask: Task<Void, Never>?
    private var retryAfter = Date.distantPast

    private func resolveImage(_ source: String, account: RPCAccount) {
        if source == requestedImage && (proxyKey != nil || imageTask != nil || Date() < retryAfter) { return }
        imageTask?.cancel()
        requestedImage = source
        proxyKey = nil
        let expected = revision
        artworkStatus = "Requesting artwork from Discord"
        imageTask = Task { [weak self] in
            guard let self, !Task.isCancelled, expected == revision, enabled, !privateViewing,
                  !BitChordMenuEntryKt.isBitChordHostPrivateViewing(),
                  account.profile == ProfileRepository.shared.activeProfileId,
                  let endpoint = URL(string: "https://discord.com/api/v10/applications/\(Self.artworkAppID)/external-assets") else { return }
            var request = URLRequest(url: endpoint, timeoutInterval: 12)
            request.httpMethod = "POST"
            request.setValue(account.credential, forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONEncoder().encode(["urls": [source]])
            let session = URLSession(configuration: .ephemeral, delegate: ArtworkNoRedirect(), delegateQueue: nil)
            defer { session.invalidateAndCancel() }
            let response = try? await session.data(for: request)
            guard !Task.isCancelled, revision == expected, requestedImage == source else { return }
            imageTask = nil
            guard enabled, !privateViewing, !BitChordMenuEntryKt.isBitChordHostPrivateViewing(),
                  account.profile == ProfileRepository.shared.activeProfileId else { return }
            let code = (response?.1 as? HTTPURLResponse)?.statusCode ?? 0
            guard (200...299).contains(code), let data = response?.0,
                  let key = Self.mediaKey(data) else {
                retryAfter = Date().addingTimeInterval(code == 429 ? 300 : 90)
                artworkStatus = code == 0 ? "Artwork request unavailable" : "No Discord image reference (HTTP \(code))"
                return
            }
            proxyKey = key
            artworkStatus = "Discord image reference received"
            guard var current = self.presence, current.activities?[0]?.assets?.largeImage == source else { return }
            current.activities?[0]?.assets?.largeImage = key
            self.presence = current
            publish(allowBackgroundPlaybackUpdate: true)
        }
    }

    @Published private(set) var username: String?
    @Published private(set) var status = "Disconnected"
    @Published private(set) var enabled = false
    @Published private(set) var validating = false
    @Published private(set) var rejected = false
    @Published private(set) var privateViewing = false

    private var account: RPCAccount?
    private var socket: DiscordGatewaySocket?
    private var presence: DiscordPresence?
    private var sendTask: Task<Void, Never>?
    private var pollTask: Task<Void, Never>?
    private var closeTask: Task<Void, Never>?
    private var validation: Task<Void, Never>?
    private var validationGeneration = 0
    private var testTask: Task<Void, Never>?
    private var testActive = false
    private var revision = 0
    private var lastSent: DiscordPresence?
    private var foreground = true
    private struct Browsing: Equatable {
        let label: String
        let title: String?
        let poster: String?
        let profile: Int32
    }
    private var page: Browsing?
    private var showingPage = false
    private var pageStart: Int64?

    func browse(_ label: String?, title: String? = nil, poster: String? = nil) {
        let next = label.map { Browsing(label: $0, title: title, poster: poster,
                                       profile: ProfileRepository.shared.activeProfileId) }
        if page?.label != next?.label || page?.title != next?.title { pageStart = nil }
        page = next
        refreshPage()
    }

    private func refreshPage() {
        guard !testActive, showingPage || presence == nil else { return }
        guard let page, foreground, enabled, !privateViewing, !rejected,
              !BitChordMenuEntryKt.isBitChordHostPrivateViewing(),
              page.profile == ProfileRepository.shared.activeProfileId,
              account?.profile == page.profile else {
            if showingPage {
                showingPage = false
                presence = nil
                pageStart = nil
                stopSocket()
            }
            return
        }
        if pageStart == nil { pageStart = Int64(Date().timeIntervalSince1970 * 1000) }
        let allowArt = NativeTitleArtworkPreferenceKt.bitChordTitleArtworkState().enabled
        var art = Self.activityArtwork(for: page.title ?? "Nuvio", candidates: allowArt ? [page.poster].compactMap { $0 } : [])
        if art.largeImage == requestedImage, let proxyKey { art.largeImage = proxyKey }
        let activity = DiscordActivity(name: "Nuvio", state: page.title == nil ? nil : page.label,
            details: String((page.title ?? page.label).prefix(128)),
            type: DiscordActivityType.playing.rawValue,
            statusDisplayType: DiscordStatusDisplayType.name.rawValue,
            timestamps: DiscordTimestamps(start: pageStart, end: nil),
            assets: art, applicationId: Self.artworkAppID)
        showingPage = true
        presence = DiscordPresence(activities: [activity], afk: false, since: 0, status: "online")
        publish()
    }
    private var playbackLease: UIBackgroundTaskIdentifier = .invalid
    private var playbackLeaseRevision = 0

    private init() {
        privateViewing = UserDefaults.standard.bool(forKey: "nuvio.bit-chord-rpc.privateViewing")
        restore()
    }

    private func restore() {
        do {
            if let saved = try RPCVault.read(), saved.profile == ProfileRepository.shared.activeProfileId {
                account = saved
                username = saved.username
                enabled = UserDefaults.standard.bool(forKey: "nuvio.bit-chord-rpc.enabled")
                status = "Account saved; waiting for playback"
            }
        } catch {
            // A transient Keychain error must never erase the stored account.
            status = "Keychain unavailable; retry when unlocked"
        }
    }

    func connect(_ raw: String) {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !value.contains(where: { $0.isWhitespace || $0.isNewline }), !validating else { return }
        validating = true
        status = "Validating account"
        validation?.cancel()
        validationGeneration += 1
        let generation = validationGeneration
        let owner = ProfileRepository.shared.activeProfileId
        validation = Task {
            let result = await DiscordAccountService.fetchUserInfo(token: value)
            guard !Task.isCancelled, validationGeneration == generation else { return }
            validating = false
            validation = nil
            guard owner == ProfileRepository.shared.activeProfileId else {
                status = "Sharing disabled after profile switch"
                return
            }
            guard let user = result else {
                status = account == nil ? "Validation failed" : "Validation failed; saved account retained"
                return
            }
            let next = RPCAccount(credential: value, username: user.username, profile: owner)
            do { try RPCVault.save(next) }
            catch { status = "Keychain save failed; previous account retained"; return }
            stopSocket()
            account = next
            username = next.username
            rejected = false
            enabled = false
            UserDefaults.standard.set(false, forKey: "nuvio.bit-chord-rpc.enabled")
            status = "Account saved; enable sharing to start"
        }
    }

    private func cancelValidation() {
        validationGeneration += 1
        validation?.cancel()
        validation = nil
        validating = false
    }

    func setEnabled(_ value: Bool) {
        guard !value || account != nil else { return }
        if !value {
            cancelValidation()
            if testActive {
                testTask?.cancel()
                testTask = nil
                testActive = false
                presence = nil
            }
        }
        enabled = value
        UserDefaults.standard.set(value, forKey: "nuvio.bit-chord-rpc.enabled")
        refreshPage()
        if value { publish() }
        else { stopSocket(); status = "Sharing disabled" }
    }

    func setPrivateViewing(_ value: Bool) {
        privateViewing = value
        UserDefaults.standard.set(value, forKey: "nuvio.bit-chord-rpc.privateViewing")
        refreshPage()
        if value { stopSocket(); status = "Private viewing" }
        else { publish() }
    }

    func forget() {
        cancelValidation()
        do { try RPCVault.delete() }
        catch { status = "Keychain delete failed; account retained"; return }
        testTask?.cancel()
        testActive = false
        stopSocket()
        presence = nil
        showingPage = false
        account = nil
        username = nil
        enabled = false
        rejected = false
        UserDefaults.standard.set(false, forKey: "nuvio.bit-chord-rpc.enabled")
        status = "Disconnected"
    }

    func sceneChanged(active: Bool) {
        foreground = active
        if !active { refreshPage() }
        if active {
            if account == nil { restore() }
            if presence == nil || showingPage { refreshPage(); return }
            if let socket, let presence, enabled, account?.profile == ProfileRepository.shared.activeProfileId, !privateViewing, !BitChordMenuEntryKt.isBitChordHostPrivateViewing(), !rejected {
                let expected = revision
                let previous = sendTask
                previous?.cancel()
                sendTask = Task {
                    await previous?.value
                    guard !Task.isCancelled, revision == expected, self.socket === socket else { return }
                    await socket.retryNow()
                    guard !Task.isCancelled, revision == expected, self.socket === socket else { return }
                    await socket.sendActivity(presence)
                }
            } else { publish() }
        }
        // iOS may suspend a socket. The original gateway replays presence on resume.
        // No audio trick, fake background execution, or perpetual task.
    }

    func update(title: String, subtitle: String?, start: Int64?, end: Int64?, playing: Bool, artworkCandidates: [String]) {
        testTask?.cancel()
        testActive = false
        showingPage = false
        pageStart = nil
        let detail = subtitle?.isEmpty == false ? subtitle : nil
        let state = playing ? detail : ([detail, "Paused"].compactMap { $0 }.joined(separator: " · "))
        var selected = Self.activityArtwork(for: title, candidates: artworkCandidates)
        if selected.largeImage == requestedImage, let proxyKey { selected.largeImage = proxyKey }
        let activity = DiscordActivity(
            name: "Nuvio", state: state, details: String(title.prefix(128)),
            type: DiscordActivityType.playing.rawValue,
            statusDisplayType: DiscordStatusDisplayType.name.rawValue,
            timestamps: playing ? DiscordTimestamps(start: start, end: end) : nil,
            assets: selected, applicationId: Self.artworkAppID
        )
        let next = DiscordPresence(activities: [activity], afk: false, since: 0, status: "online")
        presence = next
        publish(allowBackgroundPlaybackUpdate: true)
    }

    func clear() {
        if showingPage { refreshPage(); return }
        artworkStatus = "No artwork selected"
        testTask?.cancel()
        testActive = false
        presence = nil
        refreshPage()
        if showingPage { return }
        stopSocket()
        if enabled && !rejected { status = "Account saved; waiting for playback" }
    }

    func test() {
        guard enabled, !privateViewing, !BitChordMenuEntryKt.isBitChordHostPrivateViewing(), !rejected, !testActive, (presence == nil || showingPage) else { return }
        showingPage = false
        artworkStatus = "App icon selected for test"
        testActive = true
        presence = DiscordPresence(activities: [
            DiscordActivity(name: "Nuvio", details: "Native Nuvio RPC test",
                            type: DiscordActivityType.playing.rawValue,
                            statusDisplayType: DiscordStatusDisplayType.name.rawValue,
                            timestamps: DiscordTimestamps(start: Int64(Date().timeIntervalSince1970 * 1000)),
                            assets: Self.brandAssets, applicationId: Self.artworkAppID)
        ], afk: false, since: 0, status: "online")
        publish()
        testTask = Task {
            try? await Task.sleep(nanoseconds: 60_000_000_000)
            guard !Task.isCancelled, testActive else { return }
            clear()
        }
    }

    private func publish(allowBackgroundPlaybackUpdate: Bool = false) {
        guard enabled, !privateViewing, !BitChordMenuEntryKt.isBitChordHostPrivateViewing(), !rejected, let account,
              account.profile == ProfileRepository.shared.activeProfileId, let presence else { stopSocket(); return }
        let backgroundUpdate = !foreground
        // Only real playback callbacks may update an existing session while away.
        guard !backgroundUpdate || (allowBackgroundPlaybackUpdate && socket != nil) else { return }
        if let image = presence.activities?.first.flatMap({ $0 })?.assets?.largeImage,
           image.hasPrefix("https://") {
            resolveImage(image, account: account)
        }
        guard presence != lastSent || socket == nil else { return }
        if socket == nil {
            let next = DiscordGatewaySocket(token: account.credential)
            socket = next
            status = "Connecting / resuming"
            let expected = revision
            pollTask = Task {
                while !Task.isCancelled, revision == expected, socket === next {
                    guard account.profile == ProfileRepository.shared.activeProfileId,
                          !BitChordMenuEntryKt.isBitChordHostPrivateViewing() else { clear(); return }
                    let refused = await next.isAuthenticationRejected()
                    let ready = await next.isConnected()
                    let sent = if let presence = self.presence {
                        await next.hasWrittenActivity(presence)
                    } else { false }
                    guard !Task.isCancelled, revision == expected, socket === next else { return }
                    if refused {
                        rejected = true
                        stopSocket()
                        status = "Discord rejected authentication (4004); account retained. Reconnect explicitly."
                        return
                    }
                    if sent && ready {
                        status = "Activity sent; Discord visibility unverified"
                    } else {
                        status = ready ? "Gateway ready; sending activity" : "Connecting / resuming"
                    }
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                }
            }
        }
        guard let socket else { return }
        let previous = sendTask
        previous?.cancel()
        let priorClose = closeTask
        let expected = revision
        lastSent = presence
        sendTask = Task {
            await priorClose?.value
            await previous?.value
            guard !Task.isCancelled, revision == expected, self.socket === socket else { return }
            if backgroundUpdate && !foreground {
                let leaseRevision = beginPlaybackLease()
                defer { endPlaybackLease(leaseRevision) }
                await socket.updateActivityOnExistingSession(presence)
            } else {
                await socket.connect()
                await socket.sendActivity(presence)
            }
        }
    }

    // Give a real playback transition time to write its frame; never keep Nuvio alive indefinitely.
    private func beginPlaybackLease() -> Int {
        endPlaybackLease(playbackLeaseRevision)
        playbackLeaseRevision += 1
        let leaseRevision = playbackLeaseRevision
        playbackLease = UIApplication.shared.beginBackgroundTask(withName: "Nuvio playback presence update") { [weak self] in
            Task { @MainActor in
                guard let self, self.playbackLeaseRevision == leaseRevision,
                      self.playbackLease != .invalid else { return }
                self.sendTask?.cancel()
                self.endPlaybackLease(leaseRevision)
            }
        }
        return leaseRevision
    }

    private func endPlaybackLease(_ leaseRevision: Int) {
        guard playbackLeaseRevision == leaseRevision, playbackLease != .invalid else { return }
        let lease = playbackLease
        playbackLease = .invalid
        UIApplication.shared.endBackgroundTask(lease)
    }

    private func stopSocket() {
        imageTask?.cancel()
        imageTask = nil
        requestedImage = nil
        proxyKey = nil
        retryAfter = .distantPast
        revision += 1
        let previous = sendTask
        previous?.cancel()
        endPlaybackLease(playbackLeaseRevision)
        sendTask = nil
        pollTask?.cancel()
        pollTask = nil
        lastSent = nil
        guard let old = socket else { return }
        socket = nil
        let prior = closeTask
        closeTask = Task {
            await prior?.value
            await previous?.value
            await old.clearActivity()
            await old.close()
        }
    }
}

struct NativeRPCSettings: View {
    @ObservedObject var rpc = NativeRPC.shared
    @State private var credential = ""
    @State private var consent = false
    @State private var titleArtwork: BitChordTitleArtworkState?

    var body: some View {
        Form {
            Section("Connection") {
                Text(rpc.status)
                Text(rpc.artworkStatus).font(.footnote)
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
                if let username = rpc.username {
                    LabeledContent("Account", value: username)
                    Toggle("Share browsing and playback", isOn: Binding(get: { rpc.enabled }, set: rpc.setEnabled))
                    Button("Send test presence") { rpc.test() }.disabled(!rpc.enabled || rpc.rejected || rpc.privateViewing)
                    Button("Disconnect and forget", role: .destructive) { rpc.forget() }
                }
                Toggle("I understand the account risk", isOn: $consent)
                SecureField("Account credential", text: $credential)
                    .textContentType(.password).autocorrectionDisabled().textInputAutocapitalization(.never)
                Button(rpc.validating ? "Validating…" : "Validate and connect") {
                    let submitted = credential
                    credential = ""
                    rpc.connect(submitted)
                }.disabled(!consent || credential.isEmpty || rpc.validating)
            }
            Section {
                Toggle("Show title artwork", isOn: Binding(
                    get: { titleArtwork?.enabled == true },
                    set: { titleArtwork = NativeTitleArtworkPreferenceKt.setBitChordTitleArtworkEnabled(enabled: $0) }
                ))
                .disabled(titleArtwork?.canChange != true)
            } header: {
                Text("Artwork")
            } footer: {
                if titleArtwork?.canChange == false {
                    Text("Title artwork settings are unavailable.")
                } else {
                    Text("Include movie or episode artwork when sharing. Turn this off to use the Nuvio logo instead. Applies on the next playback update.")
                }
            }
            Section("Privacy") {
                Toggle("Private viewing", isOn: Binding(get: { rpc.privateViewing }, set: rpc.setPrivateViewing))
                Text("Unofficial BitChord gateway, using the same Swift transport revision as STRATA. Discord may restrict account-token clients. Browsing, opened titles and playback are shared. Search text stays private; iOS may suspend connections in the background.")
                    .font(.footnote)
            }
        }.navigationTitle("Configure RPC")
        .onAppear { titleArtwork = NativeTitleArtworkPreferenceKt.bitChordTitleArtworkState() }
        .onDisappear { credential = "" }
    }
}
