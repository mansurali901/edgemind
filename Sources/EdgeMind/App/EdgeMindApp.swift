#if os(iOS)
import SwiftUI
#if canImport(BackgroundTasks)
import BackgroundTasks
#endif

/// Reusable app scene. Owns the `AppShell`, drives startup, and registers the
/// background model-update task. The `EdgeMindHost` app target is the `@main`
/// entry point; this type is provided so a consumer can adopt EdgeMind's full
/// scene directly (`@main struct MyApp: App { var body: some Scene { EdgeMindApp().body } }`)
/// or use it as a reference. It is intentionally not `@main` so it can be linked
/// as a library without colliding with the host's entry point.
public struct EdgeMindApp: App {

    @StateObject private var shell = AppShell()
    @Environment(\.scenePhase) private var scenePhase

    public init() {
        registerBackgroundTasks()
    }

    public var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(shell)
                .task { await shell.start() }
        }
        .onChange(of: scenePhase) { phase in
            switch phase {
            case .background:
                Task { await shell.releaseResources() }
                scheduleModelUpdate()
            case .active:
                shell.refreshCapability()
            default:
                break
            }
        }
    }

    // MARK: - BackgroundTasks

    private static let updateTaskID = "com.edgemind.model.update"

    private func registerBackgroundTasks() {
        #if canImport(BackgroundTasks) && os(iOS)
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.updateTaskID, using: nil) { task in
            guard let processing = task as? BGProcessingTask else { task.setTaskCompleted(success: false); return }
            handleBackgroundUpdate(processing)
        }
        #endif
    }

    private func scheduleModelUpdate() {
        #if canImport(BackgroundTasks) && os(iOS)
        let request = BGProcessingTaskRequest(identifier: Self.updateTaskID)
        request.requiresNetworkConnectivity = true   // Wi-Fi (session is non-cellular)
        request.requiresExternalPower = true          // only while charging
        request.earliestBeginDate = Date(timeIntervalSinceNow: 6 * 3600)
        try? BGTaskScheduler.shared.submit(request)
        #endif
    }

    #if canImport(BackgroundTasks) && os(iOS)
    private func handleBackgroundUpdate(_ task: BGProcessingTask) {
        let work = Task {
            await shell.checkForUpdates(auto: true)
            task.setTaskCompleted(success: true)
        }
        task.expirationHandler = { work.cancel() }
    }
    #endif
}

/// Tab shell: Chat, Diagnostics, Settings.
struct RootView: View {
    @EnvironmentObject private var shell: AppShell

    var body: some View {
        TabView {
            ChatView()
                .tabItem { Label("Chat", systemImage: "bubble.left.and.bubble.right") }
            DiagnosticsDashboard()
                .tabItem { Label("Diagnostics", systemImage: "gauge.with.dots.needle.bottom.50percent") }
            SettingsView()
                .tabItem { Label("Settings", systemImage: "gear") }
        }
    }
}
#endif
