#if os(iOS)
import SwiftUI

/// Settings: performance profile override, safety opt-ins, privacy switches,
/// and manual model update. All changes persist through `AppShell`.
public struct SettingsView: View {
    @EnvironmentObject private var shell: AppShell
    @State private var working: AppSettings = .default
    @State private var isChecking = false

    public init() {}

    public var body: some View {
        NavigationStack {
            Form {
                performanceSection
                safetySection
                privacySection
                modelSection
                aboutSection
            }
            .navigationTitle("Settings")
            .onAppear { working = shell.settings }
        }
    }

    private var performanceSection: some View {
        Section("Performance Profile") {
            Picker("Profile", selection: $working.profileOverride) {
                Text("Automatic").tag(AppSettings.ProfileOverride.automatic)
                Text("Low-Spec").tag(AppSettings.ProfileOverride.lowSpec)
                Text("Balanced").tag(AppSettings.ProfileOverride.balanced)
                Text("High-Performance").tag(AppSettings.ProfileOverride.highPerformance)
            }
            .onChange(of: working.profileOverride) { _ in persist() }
            if let cap = shell.capability {
                Text("Detected tier: \(cap.tier.displayName) (score \(cap.score))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Text("Temperature")
                Slider(value: $working.samplingTemperature, in: 0...1.5, step: 0.05)
                    .onChange(of: working.samplingTemperature) { _ in persist() }
                Text(String(format: "%.2f", working.samplingTemperature)).monospacedDigit()
            }
        }
    }

    private var safetySection: some View {
        Section("Safety") {
            Toggle("Allow AI in Low Power Mode", isOn: $working.allowInferenceInLowPowerMode)
                .onChange(of: working.allowInferenceInLowPowerMode) { _ in persist() }
            Text("EdgeMind always pauses generation when the device is hot, memory is low, or the battery is critically low.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var privacySection: some View {
        Section("Privacy") {
            Toggle("Upload anonymous telemetry", isOn: $working.telemetryUploadEnabled)
                .onChange(of: working.telemetryUploadEnabled) { _ in persist() }
            Label("Your prompts and the model's responses never leave this device.",
                  systemImage: "lock.shield")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var modelSection: some View {
        Section("Models") {
            if let active = shell.activeModel {
                LabeledValue("Active model", active.manifest.displayName)
            }
            NavigationLink {
                ModelSelectionView()
            } label: {
                Text("Choose a model")
            }
            Toggle("Auto-update over Wi-Fi while charging", isOn: $working.autoUpdateModels)
                .onChange(of: working.autoUpdateModels) { _ in persist() }
            Button {
                isChecking = true
                Task {
                    await shell.checkForUpdates(auto: false)
                    isChecking = false
                }
            } label: {
                HStack {
                    Text("Check for updates now")
                    Spacer()
                    if isChecking { ProgressView() }
                }
            }
            .disabled(isChecking)
            updatePhaseRow
            if let notice = shell.updateNotice {
                Label(notice, systemImage: "info.circle")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var updatePhaseRow: some View {
        switch shell.updatePhase {
        case .idle: EmptyView()
        case .downloading(let f):
            LabeledValue("Downloading", "\(Int(f * 100))%")
        case .verifying:   LabeledValue("Status", "Verifying…")
        case .smokeTesting: LabeledValue("Status", "Testing model…")
        case .promoting:   LabeledValue("Status", "Installing…")
        case .completed(let id, let v): LabeledValue("Updated", "\(id) v\(v)")
        case .failed(let e): LabeledValue("Update", e.userMessage, tint: .orange)
        }
    }

    private var aboutSection: some View {
        Section("About") {
            LabeledValue("Mode", "On-device inference")
            LabeledValue("Network", "Model updates only")
            if let err = shell.startupError {
                LabeledValue("Startup", err, tint: .orange)
            }
        }
    }

    private func persist() {
        Task { await shell.updateSettings(working) }
    }
}
#endif
