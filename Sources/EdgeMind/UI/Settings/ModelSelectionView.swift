#if os(iOS)
import SwiftUI

/// Manual model selection: lists every catalog model this device can run and
/// lets the user install one directly. Sits alongside auto-recommend/update —
/// whichever model the user installs then participates in auto-update as usual.
public struct ModelSelectionView: View {
    @EnvironmentObject private var shell: AppShell
    @State private var isLoading = false
    @State private var installingID: String?

    public init() {}

    public var body: some View {
        Form {
            statusSection
            modelsSection
        }
        .navigationTitle("Choose Model")
        .task { await load() }
        .refreshable { await load() }
    }

    private var modelsSection: some View {
        Section {
            if shell.availableModels.isEmpty {
                if isLoading {
                    HStack { ProgressView(); Text("Loading catalog…") }
                } else {
                    Text("No compatible models found for this device.")
                        .foregroundStyle(.secondary)
                }
            } else {
                ForEach(shell.availableModels) { model in
                    modelRow(model)
                }
            }
        } header: {
            Text("Available Models")
        } footer: {
            Text("Only models your device can run are shown. Installing here replaces the active model; auto-update continues for whichever you choose.")
        }
    }

    @ViewBuilder
    private func modelRow(_ model: ModelManifest) -> some View {
        let isActive = shell.activeModel?.manifest.modelID == model.modelID
        Button {
            Task { await install(model) }
        } label: {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.displayName).font(.headline)
                    Text("\(model.backend.rawValue) · \(model.quantization.rawValue) · \(ByteFormat.gb(model.sizeBytes))")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("v\(model.version)")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
                if installingID == model.id {
                    ProgressView()
                } else if isActive {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                }
            }
        }
        .disabled(installingID != nil || isActive)
    }

    @ViewBuilder
    private var statusSection: some View {
        switch shell.updatePhase {
        case .idle:
            EmptyView()
        case .downloading(let f):
            Section { LabeledValue("Downloading", "\(Int(f * 100))%") }
        case .verifying:
            Section { LabeledValue("Status", "Verifying…") }
        case .smokeTesting:
            Section { LabeledValue("Status", "Testing model…") }
        case .promoting:
            Section { LabeledValue("Status", "Installing…") }
        case .completed(let id, let v):
            Section { LabeledValue("Installed", "\(id) v\(v)") }
        case .failed(let e):
            Section { LabeledValue("Failed", e.userMessage, tint: .orange) }
        }
    }

    private func load() async {
        isLoading = true
        await shell.loadAvailableModels()
        isLoading = false
    }

    private func install(_ model: ModelManifest) async {
        installingID = model.id
        await shell.installModel(model)
        installingID = nil
    }
}
#endif
