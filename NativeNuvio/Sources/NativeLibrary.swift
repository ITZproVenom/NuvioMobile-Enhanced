import Foundation
import SwiftUI

struct NativeMedia: Codable, Hashable, Identifiable {
    var mediaID: String
    var type: String
    var name: String
    var poster: String?
    var description: String?
    var id: String { type + ":" + mediaID }
    enum CodingKeys: String, CodingKey {
        case mediaID = "id"
        case type, name, poster, description
    }
}
struct NativeVideo: Codable, Identifiable {
    var id: String
    var title: String?
    var name: String?
}
struct NativeMeta: Codable {
    var description: String?
    var videos: [NativeVideo]?
}
struct NativeStream: Codable {
    var name: String?
    var title: String?
    var url: String?
    var description: String?
    var subtitles: [NativeExternalSubtitle]?
    var infoHash: String?
    var externalUrl: String?
    var behaviorHints: NativeStreamHints?
    var provider: String? = nil
    var playableURL: URL? {
        guard let url, let parsed = URL(string: url), parsed.scheme?.lowercased() == "https", parsed.host != nil else { return nil }
        // Do not silently play a stream which explicitly requires an unsupported header proxy.
        guard behaviorHints?.proxyHeaders?.request?.isEmpty != false else { return nil }
        return parsed
    }
}
struct NativeStreamHints: Codable {
    struct ProxyHeaders: Codable { var request: [String: String]? }
    var proxyHeaders: ProxyHeaders?
    var notWebReady: Bool?
}
struct NativeExternalSubtitle: Codable, Hashable, Identifiable {
    var id: String
    var url: String
    var lang: String?
    var label: String { lang.flatMap { Locale.current.localizedString(forLanguageCode: $0) } ?? lang ?? "External subtitle" }
}
struct NativeCatalog: Codable, Hashable {
    struct Extra: Codable, Hashable { var name: String; var isRequired: Bool? }
    var type: String
    var id: String
    var name: String?
    var extra: [Extra]?
}
struct NativeAddonResource: Codable, Hashable {
    let name: String
    let types: [String]?
    let idPrefixes: [String]?

    init(from decoder: Decoder) throws {
        if let scalar = try? decoder.singleValueContainer().decode(String.self) {
            name = scalar; types = nil; idPrefixes = nil
            return
        }
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        name = try fields.decode(String.self, forKey: .name)
        types = try fields.decodeIfPresent([String].self, forKey: .types)
        idPrefixes = try fields.decodeIfPresent([String].self, forKey: .idPrefixes)
    }
    private enum CodingKeys: String, CodingKey { case name, types, idPrefixes }

    func accepts(_ type: String, id: String, fallbackTypes: [String]?, fallbackPrefixes: [String]?) -> Bool {
        let allowedTypes = types ?? fallbackTypes
        let allowedPrefixes = idPrefixes ?? fallbackPrefixes
        return (allowedTypes?.contains(type) ?? true) &&
            (allowedPrefixes?.contains(where: { id.hasPrefix($0) }) ?? true)
    }
}

struct NativeAddon: Codable, Hashable, Identifiable {
    var url: String
    var name: String
    var catalogs: [NativeCatalog]
    var resources: [NativeAddonResource]? = nil
    var types: [String]? = nil
    var idPrefixes: [String]? = nil
    var version: String? = nil
    var description: String? = nil
    var id: String { url }

    func supports(_ resource: String, type: String, id: String) -> Bool {
        // Older saved manifests did not retain resource capabilities.
        // A refresh will replace that legacy unknown state.
        guard let resources else { return true }
        return resources.contains {
            $0.name == resource && $0.accepts(type, id: id, fallbackTypes: types, fallbackPrefixes: idPrefixes)
        }
    }
}
struct NativeRail: Identifiable {
    var id: String
    var title: String
    var items: [NativeMedia]
    var addon: NativeAddon? = nil
    var catalog: NativeCatalog? = nil
    var canPaginate: Bool { catalog?.extra?.contains(where: { $0.name == "skip" }) == true }
}
private struct Manifest: Decodable {
    var name: String
    var catalogs: [NativeCatalog]?
    var resources: [NativeAddonResource]?
    var types: [String]?
    var idPrefixes: [String]?
    var version: String?
    var description: String?
}
private struct CatalogResponse: Decodable { var metas: [NativeMedia] }
private struct MetaResponse: Decodable { var meta: NativeMeta }
private struct StreamResponse: Decodable { var streams: [NativeStream] }
private struct SubtitleResponse: Decodable { var subtitles: [NativeExternalSubtitle] }

private enum NativeSourceError: LocalizedError {
    case invalidURL, invalidResponse
    var errorDescription: String? {
        switch self {
        case .invalidURL: return "Use an HTTPS manifest URL ending in manifest.json."
        case .invalidResponse: return "The source returned an invalid response."
        }
    }
}

@MainActor
final class NativeLibrary: ObservableObject {
    @Published private(set) var addons: [NativeAddon] = []
    @Published private(set) var saved: [NativeMedia] = []

    private var profileID = NativeProfileStorage.activeID
    init() { activateProfile(profileID) }

    func activateProfile(_ id: String) {
        profileID = id
        let defaults = UserDefaults.standard
        addons = defaults.data(forKey: NativeProfileStorage.key("native.addons", id: id))
            .flatMap { try? JSONDecoder().decode([NativeAddon].self, from: $0) } ?? []
        saved = defaults.data(forKey: NativeProfileStorage.key("native.saved", id: id))
            .flatMap { try? JSONDecoder().decode([NativeMedia].self, from: $0) } ?? []
    }

    private func fetch<T: Decodable>(_ url: URL, as type: T.Type) async throws -> T {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        let (bytes, response) = try await BitChordHTTP.session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              response.url?.scheme?.lowercased() == "https",
              response.expectedContentLength <= 16_777_216 else {
            throw NativeSourceError.invalidResponse
        }
        var data = Data()
        for try await byte in bytes {
            try Task.checkCancellation()
            guard data.count < 16_777_216 else { throw NativeSourceError.invalidResponse }
            data.append(byte)
        }
        return try JSONDecoder().decode(type, from: data)
    }

    func add(_ input: String) async throws {
        var raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.lowercased().hasPrefix("stremio://") { raw = "https://" + raw.dropFirst("stremio://".count) }
        guard let url = URL(string: raw), url.scheme?.lowercased() == "https",
              url.host != nil, url.user == nil, url.password == nil, url.fragment == nil,
              url.lastPathComponent == "manifest.json" else { throw NativeSourceError.invalidURL }
        let owner = profileID
        let manifest = try await fetch(url, as: Manifest.self)
        guard owner == profileID, !Task.isCancelled else { throw CancellationError() }
        let addon = NativeAddon(url: url.absoluteString, name: manifest.name, catalogs: manifest.catalogs ?? [],
                                resources: manifest.resources, types: manifest.types, idPrefixes: manifest.idPrefixes,
                                version: manifest.version, description: manifest.description)
        if let index = addons.firstIndex(where: { $0.id == addon.id }) { addons[index] = addon }
        else { addons.append(addon) }
        persistAddons()
    }
    func refreshAddon(_ addon: NativeAddon) async throws {
        let owner = profileID
        guard addons.contains(where: { $0.id == addon.id }), let url = URL(string: addon.url) else { return }
        let manifest = try await fetch(url, as: Manifest.self)
        guard owner == profileID, !Task.isCancelled, let index = addons.firstIndex(where: { $0.id == addon.id }) else { return }
        addons[index] = NativeAddon(url: addon.url, name: manifest.name, catalogs: manifest.catalogs ?? [],
                                   resources: manifest.resources, types: manifest.types, idPrefixes: manifest.idPrefixes,
                                   version: manifest.version, description: manifest.description)
        persistAddons()
    }
    func moveAddons(from indices: IndexSet, to destination: Int) {
        addons.move(fromOffsets: indices, toOffset: destination)
        persistAddons()
    }
    func removeAddons(at indices: IndexSet) {
        addons.remove(atOffsets: indices); persistAddons()
    }
    private func persistAddons() {
        if let data = try? JSONEncoder().encode(addons) { UserDefaults.standard.set(data, forKey: NativeProfileStorage.key("native.addons", id: profileID)) }
    }
    func toggleSaved(_ item: NativeMedia) {
        if saved.contains(where: { $0.id == item.id }) { saved.removeAll { $0.id == item.id } }
        else { saved.append(item) }
        persistSaved()
    }
    func removeSaved(at indices: IndexSet) { saved.remove(atOffsets: indices); persistSaved() }
    private func persistSaved() {
        if let data = try? JSONEncoder().encode(saved) { UserDefaults.standard.set(data, forKey: NativeProfileStorage.key("native.saved", id: profileID)) }
    }

    nonisolated static func endpoint(_ addon: NativeAddon, resource: String, type: String, id: String, search: String? = nil, skip: Int? = nil) -> URL? {
        guard let manifest = URL(string: addon.url), var components = URLComponents(url: manifest, resolvingAgainstBaseURL: false) else { return nil }
        let path = components.percentEncodedPath
        guard path.hasSuffix("/manifest.json") else { return nil }
        let base = String(path.dropLast("manifest.json".count))
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~:"))
        guard let encodedType = type.addingPercentEncoding(withAllowedCharacters: allowed),
              let encodedID = id.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        var tail = resource + "/" + encodedType + "/" + encodedID
        var extras: [String] = []
        if let search {
            guard let encoded = search.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
            extras.append("search=" + encoded)
        }
        if let skip, skip > 0 { extras.append("skip=" + String(skip)) }
        if !extras.isEmpty { tail += "/" + extras.joined(separator: "&") }
        components.percentEncodedPath = base + tail + ".json"
        components.fragment = nil
        return components.url
    }

    func catalogs() async -> [NativeRail] {
        let owner = profileID
        var rails: [NativeRail] = []
        for addon in addons {
            for catalog in addon.catalogs where !(catalog.extra ?? []).contains(where: { $0.isRequired == true }) {
                guard !Task.isCancelled else { return [] }
                guard let url = Self.endpoint(addon, resource: "catalog", type: catalog.type, id: catalog.id),
                      let response = try? await fetch(url, as: CatalogResponse.self), !response.metas.isEmpty else { continue }
                var seen = Set<String>()
                rails.append(NativeRail(id: addon.id + ":" + catalog.type + ":" + catalog.id,
                                        title: catalog.name ?? addon.name, items: response.metas.filter { seen.insert($0.id).inserted }, addon: addon, catalog: catalog))
            }
        }
        return owner == profileID && !Task.isCancelled ? rails : []
    }

    func catalogPage(_ rail: NativeRail, skip: Int) async throws -> [NativeMedia] {
        guard let addon = rail.addon, let catalog = rail.catalog, rail.canPaginate,
              addons.contains(where: { $0.id == addon.id }),
              let url = Self.endpoint(addon, resource: "catalog", type: catalog.type, id: catalog.id, skip: skip) else { return [] }
        let owner = profileID
        let response = try await fetch(url, as: CatalogResponse.self)
        guard owner == profileID, !Task.isCancelled else { throw CancellationError() }
        return response.metas
    }

    func search(_ term: String) async -> [NativeMedia] {
        let owner = profileID
        var result: [NativeMedia] = []; var seen = Set<String>()
        for addon in addons {
            for catalog in addon.catalogs where (catalog.extra ?? []).contains(where: { $0.name == "search" }) &&
                !(catalog.extra ?? []).contains(where: { $0.isRequired == true && $0.name != "search" }) {
                guard !Task.isCancelled else { return [] }
                guard let url = Self.endpoint(addon, resource: "catalog", type: catalog.type, id: catalog.id, search: term),
                      let response = try? await fetch(url, as: CatalogResponse.self) else { continue }
                result += response.metas.filter { seen.insert($0.id).inserted }
            }
        }
        return owner == profileID && !Task.isCancelled ? result : []
    }

    func metadata(_ item: NativeMedia) async -> NativeMeta? {
        let owner = profileID
        for addon in addons where addon.supports("meta", type: item.type, id: item.mediaID) {
            guard owner == profileID, !Task.isCancelled else { return nil }
            guard let url = Self.endpoint(addon, resource: "meta", type: item.type, id: item.mediaID) else { continue }
            if let response = try? await fetch(url, as: MetaResponse.self), owner == profileID, !Task.isCancelled { return response.meta }
        }
        return nil
    }

    func streams(type: String, id: String) async -> [NativeStream] {
        let owner = profileID
        var result: [NativeStream] = []; var seen = Set<String>()
        for addon in addons where addon.supports("stream", type: type, id: id) {
            guard owner == profileID, !Task.isCancelled else { return [] }
            guard let url = Self.endpoint(addon, resource: "stream", type: type, id: id),
                  let response = try? await fetch(url, as: StreamResponse.self) else { continue }
            result += response.streams.compactMap { stream in
                let identity = stream.url ?? stream.infoHash ?? stream.externalUrl
                guard let identity, seen.insert(identity).inserted else { return nil }
                var entry = stream
                entry.provider = addon.name
                return entry
            }
        }
        return owner == profileID && !Task.isCancelled ? result : []
    }

    func subtitles(type: String, id: String) async -> [NativeExternalSubtitle] {
        let owner = profileID
        var output: [NativeExternalSubtitle] = []
        var seen = Set<String>()
        for addon in addons where addon.supports("subtitles", type: type, id: id) {
            guard owner == profileID, !Task.isCancelled else { return [] }
            guard let url = Self.endpoint(addon, resource: "subtitles", type: type, id: id),
                  let response = try? await fetch(url, as: SubtitleResponse.self) else { continue }
            output += response.subtitles.filter { sub in
                guard let url = URL(string: sub.url), url.scheme?.lowercased() == "https", url.host != nil else { return false }
                return seen.insert(sub.url).inserted
            }
        }
        return owner == profileID && !Task.isCancelled ? output : []
    }
}
