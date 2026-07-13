import SwiftUI
import EdgeMind

/// Thin host app so the package can run in the Simulator / on device.
/// It owns the `AppShell` and composes EdgeMind's public screens. The package's
/// own `EdgeMindApp` lives in a separate module and is inert here (no @main
/// conflict), so this file is the single entry point.
@main
struct EdgeMindHostApp: App {
    #if DEBUG
    @StateObject private var shell = AppShell(configuration: .localTest)
    #else
    @StateObject private var shell = AppShell()
    #endif
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            TabView {
                ChatView()
                    .tabItem { Label("Chat", systemImage: "bubble.left.and.bubble.right") }
                DiagnosticsDashboard()
                    .tabItem { Label("Diagnostics", systemImage: "gauge.with.dots.needle.bottom.50percent") }
                SettingsView()
                    .tabItem { Label("Settings", systemImage: "gear") }
            }
            .environmentObject(shell)
            .task { await shell.start() }
        }
        .onChange(of: scenePhase) { phase in
            if phase == .background {
                Task { await shell.releaseResources() }
            } else if phase == .active {
                shell.refreshCapability()
            }
        }
    }
}
