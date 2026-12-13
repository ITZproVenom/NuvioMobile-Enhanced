import SwiftUI
import ComposeApp

@main
struct iOSApp: App {
    @UIApplicationDelegateAdaptor(OrientationLockAppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var bitChordHost = NuvioBitChordHost()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .preferredColorScheme(.dark)
                .onAppear { bitChordHost.register() }
                .onChange(of: scenePhase) { value in
                    bitChordHost.sceneChanged(value == .active)
                }
                .sheet(isPresented: $bitChordHost.showSettings) {
                    NavigationStack {
                        NativeRPCSettings()
                            .toolbar {
                                ToolbarItem(placement: .confirmationAction) {
                                    Button("Done") { bitChordHost.showSettings = false }
                                }
                            }
                    }
                }
                .onOpenURL { url in
                    AppUrlBridgeKt.handleAppUrl(url: url.absoluteString)
                }
        }
    }
}
