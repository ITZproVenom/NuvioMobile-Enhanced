import SwiftUI
import AVKit
import UIKit

@main
struct NativeNuvioApp: App {
    @UIApplicationDelegateAdaptor(NativeAppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var library = NativeLibrary()
    @StateObject private var profiles = NativeProfiles.shared
    @StateObject private var history = NativeHistory.shared
    @StateObject private var downloads = NativeDownloads.shared
    @StateObject private var collections = NativeCollections.shared

    var body: some Scene {
        WindowGroup {
            TabView {
                NavigationStack { BrowseScreen(library: library) }
                    .tabItem { Label("Home", systemImage: "house") }
                NavigationStack { NativeSearchScreen(library: library) }
                    .tabItem { Label("Search", systemImage: "magnifyingglass") }
                NavigationStack { SavedScreen(library: library) }
                    .tabItem { Label("Library", systemImage: "books.vertical") }
                NavigationStack { NativeLiveTVScreen() }
                    .tabItem { Label("Live TV", systemImage: "tv") }
                NavigationStack {
                    List {
                        NavigationLink {
                            NativeProfilesScreen(profiles: profiles) { profile in
                                NativeRPC.shared.clear()
                                NativeRPC.shared.setEnabled(false)
                                library.activateProfile(profile)
                                history.activateProfile(profile)
                                collections.activateProfile(profile)
                                downloads.activateProfile(profile)
                            }
                        } label: {
                            Label(profiles.activeName, systemImage: "person.crop.circle")
                        }
                        NavigationLink { AddonScreen(library: library) } label: {
                            Label("Add-ons", systemImage: "puzzlepiece.extension")
                        }
                        NavigationLink { NativeMediaServerScreen() } label: {
                            Label("Jellyfin / Emby", systemImage: "server.rack")
                        }
                        NavigationLink { NativeWebDAVScreen() } label: {
                            Label("WebDAV media server", systemImage: "externaldrive.connected.to.line.below")
                        }
                        NavigationLink { NativeDownloadsScreen() } label: {
                            Label("Downloads", systemImage: "arrow.down.circle")
                        }
                        NavigationLink { NativeHistoryScreen() } label: {
                            Label("Watch history", systemImage: "clock.arrow.circlepath")
                        }
                        NavigationLink { NativePlayerSettings() } label: {
                            Label("Player", systemImage: "play.rectangle")
                        }
                        NavigationLink { NativeRPCSettings() } label: {
                            Label("Discord RPC", systemImage: "person.wave.2")
                        }
                        Section("Native preview") {
                            Text("SwiftUI • AVPlayer • STRATA Swift RPC")
                            Text("Native rewrite candidate. See the migration ledger for verified features and missing integrations. This build is not a full replacement for the original app.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }.navigationTitle("Settings")
                }.tabItem { Label("Settings", systemImage: "gear") }
            }
            .id(profiles.activeID)
            .environmentObject(history)
            .environmentObject(downloads)
            .environmentObject(collections)
            .preferredColorScheme(.dark)
            .onChange(of: scenePhase) { _, phase in
                NativeRPC.shared.sceneChanged(active: phase == .active)
            }
        }
    }
}

struct BrowseScreen: View {
    @ObservedObject var library: NativeLibrary
    @EnvironmentObject private var history: NativeHistory
    @State private var rails: [NativeRail] = []
    @State private var loading = false
    @State private var message: String?
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if !featuredItems.isEmpty {
                    NativeFeaturedCarousel(items: featuredItems, library: library)
                }
                if history.entries.contains(where: { !$0.completed }) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Continue Watching").font(.title2.bold()).padding(.horizontal)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 12) {
                                ForEach(history.entries.filter { !$0.completed }) { entry in
                                    NavigationLink {
                                        DetailScreen(library: library, item: entry.media, initialVideoID: entry.videoID)
                                    } label: {
                                        VStack(alignment: .leading) {
                                            PosterCard(item: entry.media)
                                            ProgressView(value: entry.fraction)
                                            Text(entry.subtitle ?? "Resume").font(.caption).lineLimit(1)
                                        }.frame(width: 128)
                                    }.buttonStyle(.plain)
                                }
                            }.padding(.horizontal)
                        }
                    }
                }
                if loading { ProgressView().frame(maxWidth: .infinity) }
                if library.addons.isEmpty {
                    ContentUnavailableView("Add a media source", systemImage: "puzzlepiece.extension", description: Text("Open Settings → Add-ons and add your own compatible manifest."))
                } else if rails.isEmpty && !loading {
                    ContentUnavailableView("No catalog items", systemImage: "film", description: Text(message ?? "Pull to refresh."))
                }
                ForEach(rails) { rail in
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(rail.title).font(.title2.bold())
                            Spacer()
                            NavigationLink("See all") { NativeCatalogScreen(library: library, rail: rail) }.font(.subheadline)
                        }.padding(.horizontal)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(alignment: .top, spacing: 12) {
                                ForEach(rail.items) { item in
                                    NavigationLink { DetailScreen(library: library, item: item) } label: { PosterCard(item: item) }
                                        .buttonStyle(.plain)
                                }
                            }.padding(.horizontal)
                        }
                    }
                }
            }.padding(.vertical)
        }
        .navigationTitle("Nuvio")
        .task(id: library.addons) { await refresh() }
        .refreshable { await refresh() }
    }
    private var featuredItems: [NativeMedia] {
        var seen = Set<String>()
        var result: [NativeMedia] = []
        for rail in rails {
            for item in rail.items {
                guard let poster = item.poster, let url = URL(string: poster),
                      url.scheme?.lowercased() == "https", url.host != nil,
                      seen.insert(item.id).inserted else { continue }
                result.append(item)
                if result.count == 6 { return result }
            }
        }
        return result
    }

    private func refresh() async {
        loading = true; message = nil
        defer { loading = false }
        let result = await library.catalogs()
        guard !Task.isCancelled else { return }
        rails = result
        if rails.isEmpty { message = "Check your add-on URL and network connection." }
    }
}


private struct NativeFeaturedCarousel: View {
    let items: [NativeMedia]
    let library: NativeLibrary

    var body: some View {
        TabView {
            ForEach(items) { item in
                NavigationLink {
                    DetailScreen(library: library, item: item)
                } label: {
                    GeometryReader { geometry in
                        ZStack(alignment: .bottomLeading) {
                            Color.black
                            AsyncImage(url: item.poster.flatMap(URL.init(string:))) { image in
                                image.resizable().scaledToFill()
                            } placeholder: {
                                Color(white: 0.13)
                            }
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .clipped()

                            LinearGradient(colors: [.clear, .black.opacity(0.25), .black.opacity(0.9)], startPoint: .top, endPoint: .bottom)

                            VStack(alignment: .leading, spacing: 8) {
                                Text("Featured")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.white.opacity(0.85))
                                Text(item.name)
                                    .font(.largeTitle.bold())
                                    .lineLimit(2)
                                Label("View details", systemImage: "play.circle")
                                    .font(.subheadline.weight(.semibold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 22)
                            .padding(.bottom, 46)
                        }
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.name)
                .accessibilityHint("Opens title details")
            }
        }
        .tabViewStyle(.page(indexDisplayMode: items.count > 1 ? .automatic : .never))
        .frame(height: 420)
        .accessibilityIdentifier("home.featured")
    }
}

struct PosterCard: View {
    let item: NativeMedia
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            AsyncImage(url: item.poster.flatMap(URL.init(string:))) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                ZStack { Color.gray.opacity(0.2); Image(systemName: "film").foregroundStyle(.secondary) }
            }.frame(width: 128, height: 190).clipped().clipShape(RoundedRectangle(cornerRadius: 12))
            Text(item.name).font(.subheadline.weight(.medium)).lineLimit(2)
        }.frame(width: 128, alignment: .leading)
    }
}

struct NativeSearchScreen: View {
    @ObservedObject var library: NativeLibrary
    @State private var query = ""
    @State private var results: [NativeMedia] = []
    @State private var loading = false
    var body: some View {
        List {
            if loading { ProgressView() }
            ForEach(results) { item in
                NavigationLink(item.name) { DetailScreen(library: library, item: item) }
            }
            if !loading && !query.isEmpty && results.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }.navigationTitle("Search").searchable(text: $query)
        .task(id: query) {
            let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !term.isEmpty else { results = []; loading = false; return }
            loading = true
            do { try await Task.sleep(nanoseconds: 350_000_000) } catch { return }
            let found = await library.search(term)
            guard !Task.isCancelled else { return }
            results = found
            loading = false
        }
    }
}

struct SavedScreen: View {
    @ObservedObject var library: NativeLibrary
    @EnvironmentObject private var collections: NativeCollections
    @State private var create = false
    @State private var name = ""
    @State private var query = ""
    private var filtered: [NativeMedia] {
        query.isEmpty ? library.saved : library.saved.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }
    var body: some View {
        List {
            Section("Collections") {
                ForEach(collections.items) { collection in
                    NavigationLink {
                        NativeCollectionScreen(library: library, collectionID: collection.id)
                    } label: {
                        HStack {
                            Label(collection.name, systemImage: "folder")
                            Spacer()
                            Text("\(collection.media.count)").foregroundStyle(.secondary)
                        }
                    }
                }.onDelete { offsets in
                    let ids = offsets.map { collections.items[$0].id }
                    for id in ids { collections.remove(id) }
                }
                Button("New collection", systemImage: "plus") { create = true }
            }
            Section("Saved titles") {
                ForEach(filtered) { item in
                    NavigationLink(item.name) { DetailScreen(library: library, item: item) }
                        .swipeActions { Button("Remove", role: .destructive) { library.toggleSaved(item) } }
                }
                if filtered.isEmpty { Text("No saved titles").foregroundStyle(.secondary) }
            }
        }.navigationTitle("Library").searchable(text: $query)
        .alert("New collection", isPresented: $create) {
            TextField("Name", text: $name)
            Button("Create") { collections.create(name); name = "" }
            Button("Cancel", role: .cancel) { name = "" }
        }
    }
}

struct AddonScreen: View {
    @ObservedObject var library: NativeLibrary
    @State private var input = ""
    @State private var error: String?
    @State private var busy = false
    var body: some View {
        Form {
            Section("Add a source") {
                SecureField("https://…/manifest.json", text: $input)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                Button(busy ? "Checking…" : "Add manifest") {
                    busy = true; error = nil
                    Task {
                        defer { busy = false }
                        do { try await library.add(input); input = "" }
                        catch { self.error = error.localizedDescription }
                    }
                }.disabled(busy || input.isEmpty)
                if let error { Text(error).foregroundStyle(.red) }
            }
            Section("Installed for this profile") {
                ForEach(library.addons) { addon in
                    VStack(alignment: .leading) {
                        Text(addon.name)
                        Text(URL(string: addon.url)?.host ?? "Add-on").font(.caption).foregroundStyle(.secondary)
                        if let version = addon.version { Text("Version " + version).font(.caption2).foregroundStyle(.secondary) }
                        if let description = addon.description { Text(description).font(.caption).lineLimit(3) }
                        Button("Refresh manifest", systemImage: "arrow.clockwise") {
                            busy = true; error = nil
                            Task {
                                defer { busy = false }
                                do { try await library.refreshAddon(addon) }
                                catch { self.error = "Could not refresh the manifest." }
                            }
                        }.buttonStyle(.borderless).disabled(busy)
                    }
                }.onDelete { library.removeAddons(at: $0) }
                 .onMove { library.moveAddons(from: $0, to: $1) }
            }
        }.navigationTitle("Add-ons")
        .toolbar { EditButton() }
    }
}

struct DetailScreen: View {
    @ObservedObject var library: NativeLibrary
    let item: NativeMedia
    var initialVideoID: String? = nil
    @EnvironmentObject private var history: NativeHistory
    @EnvironmentObject private var downloads: NativeDownloads
    @EnvironmentObject private var collections: NativeCollections
    @State private var metadata: NativeMeta?
    @State private var streams: [NativeStream] = []
    @State private var externalSubtitles: [NativeExternalSubtitle] = []
    @State private var streamFilter = ""
    @State private var videoID: String?
    @State private var videoTitle: String?
    @State private var selected: NativePlayback?
    @State private var loading = false
    var body: some View {
        List {
            Section {
                Text(metadata?.description ?? item.description ?? "No description available.")
                Button(library.saved.contains(where: { $0.id == item.id }) ? "Remove from library" : "Save to library") { library.toggleSaved(item) }
                if !collections.items.isEmpty {
                    Menu("Collections", systemImage: "folder") {
                        ForEach(collections.items) { collection in
                            Button {
                                collections.toggle(item, in: collection.id)
                            } label: {
                                if collection.media.contains(where: { $0.id == item.id }) { Label(collection.name, systemImage: "checkmark") }
                                else { Text(collection.name) }
                            }
                        }
                    }
                }
                if item.type == "movie" {
                    let watched = history.isWatched(media: item, videoID: item.mediaID)
                    Button(watched ? "Mark unwatched" : "Mark watched", systemImage: watched ? "circle" : "checkmark.circle") {
                        history.setWatched(!watched, media: item, videoID: item.mediaID, subtitle: nil)
                    }.disabled(NativeRPC.shared.privateViewing)
                }
            }
            if let videos = metadata?.videos, !videos.isEmpty {
                Section("Episodes") {
                    ForEach(videos) { video in
                        Button {
                            videoID = video.id
                            videoTitle = video.title ?? video.name
                        } label: {
                            HStack {
                                Text(video.title ?? video.name ?? video.id)
                                if history.isWatched(media: item, videoID: video.id) { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                                if videoID == video.id { Spacer(); Image(systemName: "checkmark") }
                            }
                        }
                        .contextMenu {
                            let watched = history.isWatched(media: item, videoID: video.id)
                            Button(watched ? "Mark unwatched" : "Mark watched", systemImage: watched ? "circle" : "checkmark.circle") {
                                history.setWatched(!watched, media: item, videoID: video.id, subtitle: video.title ?? video.name)
                            }.disabled(NativeRPC.shared.privateViewing)
                        }
                    }
                }
            }
            Section("Streams") {
                if loading { ProgressView() }
                if !streams.isEmpty {
                    TextField("Filter sources", text: $streamFilter)
                        .textInputAutocapitalization(.never)
                }
                ForEach(Array(streams.enumerated()).filter { pair in
                    streamFilter.isEmpty || [pair.element.title, pair.element.name, pair.element.description, pair.element.provider]
                        .compactMap { $0 }.joined(separator: " ").localizedCaseInsensitiveContains(streamFilter)
                }, id: \.offset) { _, stream in
                    if let url = stream.playableURL {
                        VStack(alignment: .leading, spacing: 8) {
                            Button(stream.title ?? stream.name ?? "Play video") {
                                let subs = (stream.subtitles ?? []) + externalSubtitles
                                var seen = Set<String>()
                                selected = NativePlayback(url: url, title: item.name, subtitle: videoTitle, media: item, videoID: videoID ?? item.mediaID, externalSubtitles: subs.filter { seen.insert($0.url).inserted })
                            }
                            if let provider = stream.provider { Text(provider).font(.caption).foregroundStyle(.secondary) }
                            if let description = stream.description { Text(description).font(.caption).foregroundStyle(.secondary) }
                            if NativeDownloads.supports(url) {
                                Button("Download", systemImage: "arrow.down.circle") {
                                    downloads.enqueue(url: url, media: item, videoID: videoID ?? item.mediaID, subtitle: videoTitle)
                                }.buttonStyle(.borderless).font(.caption)
                            }
                        }
                    } else {
                        VStack(alignment: .leading) {
                            Text(stream.title ?? stream.name ?? "Unsupported source")
                            Text(stream.infoHash != nil ? "Torrent transport not migrated" : "This stream requires an unsupported transport or headers.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if !loading && streams.isEmpty {
                    Text("No streams returned by the installed add-ons.").foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle(item.name)
        .task {
            metadata = await library.metadata(item)
            if videoID == nil {
                let chosen = metadata?.videos?.first(where: { $0.id == initialVideoID }) ?? metadata?.videos?.first
                videoID = chosen?.id ?? initialVideoID ?? item.mediaID
                videoTitle = chosen?.title ?? chosen?.name
            }
        }
        .task(id: videoID) {
            guard let videoID else { return }
            loading = true
            streams = []
            externalSubtitles = []
            async let found = library.streams(type: item.type, id: videoID)
            async let subtitles = library.subtitles(type: item.type, id: videoID)
            let result = await (found, subtitles)
            guard !Task.isCancelled else { return }
            streams = result.0; externalSubtitles = result.1; loading = false
        }
        .fullScreenCover(item: $selected) { playback in NativePlayerScreen(playback: playback) }
    }
}
