import Foundation
import SwiftUI

struct NativeCollection: Codable, Identifiable {
    var id: UUID
    var name: String
    var media: [NativeMedia]
}

@MainActor
final class NativeCollections: ObservableObject {
    static let shared = NativeCollections()
    @Published private(set) var items: [NativeCollection] = []
    private var owner = NativeProfileStorage.activeID
    private var key: String { NativeProfileStorage.key("native.collections.v1", id: owner) }
    private init() { activateProfile(owner) }

    func activateProfile(_ id: String) {
        owner = id
        items = UserDefaults.standard.data(forKey: key)
            .flatMap { try? JSONDecoder().decode([NativeCollection].self, from: $0) } ?? []
    }

    nonisolated static func normalizedName(_ raw: String) -> String {
        String(raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
    }
    func create(_ raw: String) {
        let name = Self.normalizedName(raw)
        guard !name.isEmpty, items.count < 100,
              !items.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else { return }
        items.append(NativeCollection(id: UUID(), name: name, media: []))
        persist()
    }
    func rename(_ id: UUID, to raw: String) {
        let name = Self.normalizedName(raw)
        guard !name.isEmpty, let index = items.firstIndex(where: { $0.id == id }),
              !items.contains(where: { $0.id != id && $0.name.caseInsensitiveCompare(name) == .orderedSame }) else { return }
        items[index].name = name
        persist()
    }
    func toggle(_ media: NativeMedia, in id: UUID) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        if items[index].media.contains(where: { $0.id == media.id }) {
            items[index].media.removeAll { $0.id == media.id }
        } else if items[index].media.count < 1000 {
            items[index].media.append(media)
        }
        persist()
    }
    func remove(_ id: UUID) { items.removeAll { $0.id == id }; persist() }
    private func persist() {
        if let data = try? JSONEncoder().encode(items) { UserDefaults.standard.set(data, forKey: key) }
    }
}

struct NativeCollectionScreen: View {
    @ObservedObject var library: NativeLibrary
    @EnvironmentObject private var collections: NativeCollections
    let collectionID: UUID
    @State private var rename = false
    @State private var name = ""
    var body: some View {
        let collection = collections.items.first { $0.id == collectionID }
        List {
            if let collection {
                ForEach(collection.media) { item in
                    NavigationLink(item.name) { DetailScreen(library: library, item: item) }
                        .swipeActions { Button("Remove", role: .destructive) { collections.toggle(item, in: collectionID) } }
                }
                if collection.media.isEmpty { ContentUnavailableView("Empty collection", systemImage: "folder") }
            } else { ContentUnavailableView("Collection unavailable", systemImage: "folder.badge.questionmark") }
        }
        .navigationTitle(collection?.name ?? "Collection")
        .toolbar { Button("Rename") { name = collection?.name ?? ""; rename = true }.disabled(collection == nil) }
        .alert("Rename collection", isPresented: $rename) {
            TextField("Name", text: $name)
            Button("Save") { collections.rename(collectionID, to: name) }
            Button("Cancel", role: .cancel) { }
        }
    }
}

struct NativeCatalogScreen: View {
    @ObservedObject var library: NativeLibrary
    let rail: NativeRail
    @State private var items: [NativeMedia] = []
    @State private var offset = 0
    @State private var loading = false
    @State private var exhausted = false
    @State private var error: String?
    private let columns = [GridItem(.adaptive(minimum: 128), spacing: 12)]
    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 16) {
                ForEach(items) { item in
                    NavigationLink { DetailScreen(library: library, item: item) } label: { PosterCard(item: item) }.buttonStyle(.plain)
                }
            }.padding()
            if let error { Text(error).foregroundStyle(.secondary).font(.caption) }
            if rail.canPaginate && !exhausted {
                Button(loading ? "Loading…" : "Load more") { Task { await load() } }.disabled(loading).padding()
            }
        }.navigationTitle(rail.title)
        .onAppear {
            if items.isEmpty { items = rail.items; offset = rail.items.count }
        }
    }
    private func load() async {
        guard !loading, !exhausted else { return }
        loading = true; error = nil
        defer { loading = false }
        do {
            let page = try await library.catalogPage(rail, skip: offset)
            guard !Task.isCancelled else { return }
            offset += page.count
            var seen = Set(items.map(\.id))
            let added = page.filter { seen.insert($0.id).inserted }
            items.append(contentsOf: added)
            exhausted = page.isEmpty || added.isEmpty
        } catch is CancellationError { } catch {
            self.error = "Could not load the next page. Try again."
        }
    }
}
