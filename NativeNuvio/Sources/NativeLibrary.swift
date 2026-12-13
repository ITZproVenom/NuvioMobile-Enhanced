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
}
struct NativeCatalog: Codable, Hashable {
    struct Extra: Codable, Hashable { var name: String; var isRequired: Bool? }
    var type: String
    var id: String
    var name: String?
    var extra: [Extra]?
}
struct NativeAddon: Codable, Hashable, Identifiable {
    var url: String
    var name: String
    var catalogs: [NativeCatalog]
    var id: String { url }
}
struct NativeRail: Identifiable {
    var id: String
    var title: String
    var items: [NativeMedia]
}
private struct Manifest: Decodable {
    var name: String
    var catalogs: [NativeCatalog]?
}
private struct CatalogResponse: Decodable { var metas: [NativeMedia] }
private struct MetaResponse: Decodable { var meta: NativeMeta }
private struct StreamResponse: Decodable { var streams: [NativeStream] }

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
        let (data, response) = try await BitChordHTTP.session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode), data.count <= 16_777_216 else {
            throw NativeSourceError.invalidResponse
        }
        return try JSONDecoder().decode(type, from: data)
    }

    func add(_ input: String) async throws {
        var raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.lowercased().hasPrefix("stremio://") { raw = "https://" + raw.dropFirst("stremio://".count) }
        guard let url = URL(string: raw), url.scheme?.lowercased() == "https",
              url.host != nil, url.lastPathComponent == "manifest.json" else { throw NativeSourceError.invalidURL }
        let owner = profileID
        let manifest = try await fetch(url, as: Manifest.self)
        guard owner == profileID, !Task.isCancelled else { throw CancellationError() }
        let addon = NativeAddon(url: url.absoluteString, name: manifest.name, catalogs: manifest.catalogs ?? [])
        addons.removeAll { $0.id == addon.id }
        addons.append(addon)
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

    nonisolated static func endpoint(_ addon: NativeAddon, resource: String, type: String, id: String, search: String? = nil) -> URL? {
        guard let manifest = URL(string: addon.url), var components = URLComponents(url: manifest, resolvingAgainstBaseURL: false) else { return nil }
        let path = components.percentEncodedPath
        guard path.hasSuffix("/manifest.json") else { return nil }
        let base = String(path.dropLast("manifest.json".count))
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~:"))
        guard let encodedType = type.addingPercentEncoding(withAllowedCharacters: allowed),
              let encodedID = id.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        var tail = resource + "/" + encodedType + "/" + encodedID
        if let search {
            guard let encoded = search.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
            tail += "/search=" + encoded
        }
        components.percentEncodedPath = base + tail + ".json"
        components.fragment = nil
        return components.url
    }

    func catalogs() async -> [NativeRail] {
        var rails: [NativeRail] = []
        for addon in addons {
            for catalog in addon.catalogs where !(catalog.extra ?? []).contains(where: { $0.isRequired == true }) {
                guard !Task.isCancelled else { return [] }
                guard let url = Self.endpoint(addon, resource: "catalog", type: catalog.type, id: catalog.id),
                      let response = try? await fetch(url, as: CatalogResponse.self), !response.metas.isEmpty else { continue }
                var seen = Set<String>()
                rails.append(NativeRail(id: addon.id + ":" + catalog.type + ":" + catalog.id,
                                        title: catalog.name ?? addon.name, items: response.metas.filter { seen.insert($0.id).inserted }))
            }
        }
        return rails
    }

    func search(_ term: String) async -> [NativeMedia] {
        var result: [NativeMedia] = []; var seen = Set<String>()
        for addon in addons {
            for catalog in addon.catalogs where (catalog.extra ?? []).contains(where: { $0.name == "search" }) {
                guard !Task.isCancelled else { return [] }
                guard let url = Self.endpoint(addon, resource: "catalog", type: catalog.type, id: catalog.id, search: term),
                      let response = try? await fetch(url, as: CatalogResponse.self) else { continue }
                result += response.metas.filter { seen.insert($0.id).inserted }
            }
        }
        return result
    }

    func metadata(_ item: NativeMedia) async -> NativeMeta? {
        for addon in addons {
            guard let url = Self.endpoint(addon, resource: "meta", type: item.type, id: item.mediaID) else { continue }
            if let response = try? await fetch(url, as: MetaResponse.self) { return response.meta }
        }
        return nil
    }

    func streams(type: String, id: String) async -> [NativeStream] {
        var result: [NativeStream] = []; var seen = Set<String>()
        for addon in addons {
            guard !Task.isCancelled else { return [] }
            guard let url = Self.endpoint(addon, resource: "stream", type: type, id: id),
                  let response = try? await fetch(url, as: StreamResponse.self) else { continue }
            result += response.streams.filter {
                guard let url = $0.url else { return false }
                return seen.insert(url).inserted
            }
        }
        return result
    }
}
