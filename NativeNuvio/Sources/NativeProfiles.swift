import SwiftUI
import Foundation

struct NativeProfile: Codable, Identifiable, Hashable {
    let id: String
    var name: String
}

enum NativeProfileStorage {
    static let defaultID = "default"
    static var activeID: String {
        UserDefaults.standard.string(forKey: "native.activeProfile.v1") ?? defaultID
    }
    static func key(_ base: String, id: String) -> String {
        id == defaultID ? base : base + "." + id
    }
}

@MainActor
final class NativeProfiles: ObservableObject {
    static let shared = NativeProfiles()
    @Published private(set) var profiles: [NativeProfile]
    @Published private(set) var activeID: String
    var activeName: String { profiles.first(where: { $0.id == activeID })?.name ?? "Default" }
    private init() {
        let saved = UserDefaults.standard.data(forKey: "native.profiles.v1")
            .flatMap { try? JSONDecoder().decode([NativeProfile].self, from: $0) } ?? []
        let initialProfiles = saved.contains(where: { $0.id == NativeProfileStorage.defaultID })
            ? saved : [NativeProfile(id: NativeProfileStorage.defaultID, name: "Default")] + saved
        let requested = NativeProfileStorage.activeID
        profiles = initialProfiles
        activeID = initialProfiles.contains(where: { $0.id == requested }) ? requested : NativeProfileStorage.defaultID
        persist()
    }
    func create(_ raw: String) {
        let name = String(raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        guard !name.isEmpty, profiles.count < 12 else { return }
        profiles.append(NativeProfile(id: UUID().uuidString, name: name))
        persist()
    }
    func select(_ id: String, onSwitch: (String) -> Void) {
        guard id != activeID, profiles.contains(where: { $0.id == id }) else { return }
        onSwitch(id)
        activeID = id
        persist()
    }
    func remove(_ id: String) {
        guard id != activeID, id != NativeProfileStorage.defaultID else { return }
        do {
            try NativeDAVVault.forget(profile: id)
            try NativeServerVault.forget(owner: id)
        } catch { return }
        NativeDownloads.shared.removeProfile(id)
        profiles.removeAll { $0.id == id }
        for base in ["native.addons", "native.saved", "native.watchHistory.v1", "native.collections.v1", "native.channels", "native.channelFavorites.v1", "native.server.progressSync", "native.server.deviceID"] {
            UserDefaults.standard.removeObject(forKey: NativeProfileStorage.key(base, id: id))
        }
        persist()
    }
    private func persist() {
        UserDefaults.standard.set(activeID, forKey: "native.activeProfile.v1")
        if let data = try? JSONEncoder().encode(profiles) { UserDefaults.standard.set(data, forKey: "native.profiles.v1") }
    }
}

struct NativeProfilesScreen: View {
    @ObservedObject var profiles: NativeProfiles
    let onSwitch: (String) -> Void
    @State private var name = ""
    @State private var removal: NativeProfile?
    var body: some View {
        Form {
            Section("Profiles") {
                ForEach(profiles.profiles) { profile in
                    Button {
                        profiles.select(profile.id, onSwitch: onSwitch)
                    } label: {
                        HStack {
                            Label(profile.name, systemImage: "person.crop.circle")
                            Spacer()
                            if profile.id == profiles.activeID { Image(systemName: "checkmark") }
                        }
                    }
                    .swipeActions {
                        if profile.id != profiles.activeID && profile.id != NativeProfileStorage.defaultID {
                            Button("Delete", role: .destructive) { removal = profile }
                        }
                    }
                }
            }
            Section("Add profile") {
                TextField("Profile name", text: $name)
                Button("Create") { profiles.create(name); name = "" }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || profiles.profiles.count >= 12)
            }
            Section("Scope") {
                Text("Add-ons, saved titles, collections, live TV, downloads and watch history are separated by profile. Switching profiles turns Discord activity sharing off until you enable it again. Local profiles are not password-protected accounts.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Profiles")
        .alert("Delete profile?", isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } })) {
            Button("Delete", role: .destructive) {
                if let removal { profiles.remove(removal.id) }
                removal = nil
            }
            Button("Cancel", role: .cancel) { removal = nil }
        } message: { Text("This removes the profile's local add-ons, saved titles, collections, history, downloaded videos and saved server credentials.") }
    }
}
