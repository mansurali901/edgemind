#if os(iOS)
import SwiftUI

/// Read-only diagnostics: device capability, live thermal/battery/memory, the
/// active model, and recent privacy-safe telemetry. Refreshes on appear and on
/// a light timer so it reflects dynamic state without polling aggressively.
public struct DiagnosticsDashboard: View {
    @EnvironmentObject private var shell: AppShell
    @State private var events: [TelemetryEvent] = []
    @State private var refreshTick = 0

    private let timer = Timer.publish(every: 3, on: .main, in: .common).autoconnect()

    public init() {}

    public var body: some View {
        NavigationStack {
            List {
                deviceSection
                if let model = shell.activeModel { modelSection(model) }
                telemetrySection
            }
            .navigationTitle("Diagnostics")
            .onAppear { reload() }
            .onReceive(timer) { _ in
                shell.refreshCapability()
                reload()
            }
        }
    }

    private var deviceSection: some View {
        Section("Device") {
            if let cap = shell.capability {
                LabeledValue("Tier", cap.tier.displayName)
                LabeledValue("Capability score", "\(cap.score) / 100")
                LabeledValue("Model", cap.snapshot.modelIdentifier)
                LabeledValue("RAM", ByteFormat.gb(cap.snapshot.totalRAMBytes))
                LabeledValue("Available memory", ByteFormat.gb(cap.snapshot.availableMemoryBytes))
                LabeledValue("Free disk", ByteFormat.gb(cap.snapshot.freeDiskBytes))
                LabeledValue("Thermal", cap.snapshot.thermal.displayName, tint: thermalColor(cap.snapshot.thermal))
                LabeledValue("Battery", batteryText(cap.snapshot))
                LabeledValue("Low Power Mode", cap.snapshot.isLowPowerMode ? "On" : "Off")
                LabeledValue("Neural Engine", cap.snapshot.hasNeuralEngine ? "Yes" : "No")
            } else {
                Text("Detecting…").foregroundStyle(.secondary)
            }
        }
    }

    private func modelSection(_ model: InstalledModel) -> some View {
        Section("Active Model") {
            LabeledValue("Name", model.manifest.displayName)
            LabeledValue("Version", model.manifest.version)
            LabeledValue("Backend", model.manifest.backend.rawValue)
            LabeledValue("Quantization", model.manifest.quantization.rawValue)
            LabeledValue("Size", ByteFormat.gb(model.manifest.sizeBytes))
            LabeledValue("Est. peak memory", ByteFormat.gb(model.manifest.estimatedMemoryBytes))
        }
    }

    private var telemetrySection: some View {
        Section("Recent Telemetry (on-device only)") {
            if events.isEmpty {
                Text("No events yet.").foregroundStyle(.secondary)
            } else {
                ForEach(events) { event in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(event.kind.rawValue).font(.subheadline.bold())
                        HStack(spacing: 12) {
                            if let l = event.latencyMs { Text("\(Int(l)) ms").font(.caption) }
                            if let t = event.tokensPerSecond, t > 0 { Text(String(format: "%.1f tok/s", t)).font(.caption) }
                            if let d = event.denialReason { Text(d).font(.caption).foregroundStyle(.orange) }
                        }
                        .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func reload() {
        Task {
            let recent = await shell.telemetry.recentEvents(limit: 20)
            await MainActor.run { events = recent }
        }
    }

    private func batteryText(_ s: DeviceSnapshot) -> String {
        guard s.batteryLevel >= 0 else { return "Unknown" }
        return "\(Int(s.batteryLevel * 100))%\(s.isCharging ? " (charging)" : "")"
    }

    private func thermalColor(_ level: ThermalLevel) -> Color {
        switch level {
        case .nominal:  return .green
        case .fair:     return .yellow
        case .serious:  return .orange
        case .critical: return .red
        }
    }
}

struct LabeledValue: View {
    let label: String; let value: String; var tint: Color?
    init(_ label: String, _ value: String, tint: Color? = nil) {
        self.label = label; self.value = value; self.tint = tint
    }
    var body: some View {
        HStack {
            Text(label)
            Spacer()
            Text(value).foregroundStyle(tint ?? .secondary)
        }
    }
}

enum ByteFormat {
    static func gb(_ bytes: UInt64) -> String {
        String(format: "%.2f GB", Double(bytes) / 1_073_741_824.0)
    }
}
#endif
