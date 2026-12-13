import Foundation
import SwiftUI
import AVKit

enum NativePlayerPreferences {
    static let speeds: [Float] = [0.5, 0.75, 1, 1.25, 1.5, 2]
    static let seeks = [5, 10, 15, 30]
    static func validSpeed(_ raw: Float) -> Float { speeds.contains(raw) ? raw : 1 }
    static func validSeek(_ raw: Int) -> Int { seeks.contains(raw) ? raw : 10 }
    static var defaultSpeed: Float { validSpeed(UserDefaults.standard.object(forKey: "native.player.speed") == nil ? 1 : UserDefaults.standard.float(forKey: "native.player.speed")) }
    static var seekSeconds: Int { validSeek(UserDefaults.standard.integer(forKey: "native.player.seek")) }
    static var resume: Bool { UserDefaults.standard.object(forKey: "native.player.resume") as? Bool ?? true }
    static var maxBitRate: Double {
        let raw = UserDefaults.standard.double(forKey: "native.player.maxBitRate")
        return [0, 2_000_000, 5_000_000, 10_000_000].contains(raw) ? raw : 0
    }
    static func safeTime(_ seconds: Double) -> Double? {
        guard seconds.isFinite, seconds >= 0, seconds < 31_536_000 else { return nil }
        return seconds
    }
}

struct NativePlayerSettings: View {
    @AppStorage("native.player.speed") private var speed = 1.0
    @AppStorage("native.player.seek") private var seek = 10
    @AppStorage("native.player.resume") private var resume = true
    @AppStorage("native.player.maxBitRate") private var bitrate = 0.0
    @AppStorage("native.player.subtitleSize") private var subtitleSize = 22.0
    var body: some View {
        Form {
            Section("Playback") {
                Toggle("Resume saved position", isOn: $resume)
                Picker("Default speed", selection: $speed) {
                    ForEach(NativePlayerPreferences.speeds, id: \.self) { value in
                        Text(String(format: "%.2g×", value)).tag(Double(value))
                    }
                }
                Picker("Seek interval", selection: $seek) {
                    ForEach(NativePlayerPreferences.seeks, id: \.self) { value in
                        Text("\(value) seconds").tag(value)
                    }
                }
                Picker("Preferred bitrate limit", selection: $bitrate) {
                    Text("Automatic").tag(0.0)
                    Text("2 Mbps").tag(2_000_000.0)
                    Text("5 Mbps").tag(5_000_000.0)
                    Text("10 Mbps").tag(10_000_000.0)
                }
                Text("Bitrate is a preference for adaptive streams, not a resolution guarantee.").font(.caption).foregroundStyle(.secondary)
            }
            Section("External subtitles") {
                Slider(value: $subtitleSize, in: 16...36, step: 2)
                Text("Subtitle preview").font(.system(size: subtitleSize, weight: .semibold))
            }
        }.navigationTitle("Player")
    }
}

struct NativeAirPlayPicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.prioritizesVideoDevices = true
        picker.tintColor = .white
        picker.activeTintColor = .systemBlue
        return picker
    }
    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}
