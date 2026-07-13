#if os(iOS)
import SwiftUI

/// View model for the chat screen. `@MainActor` so all `@Published` mutations
/// are main-thread-safe; heavy work is delegated to the `InferenceScheduler`
/// actor. Streaming tokens are appended to the in-flight assistant message.
///
/// The `AppShell` is injected via `bind(_:)` on first appearance so the view
/// can create the VM with `@StateObject` (which cannot access the environment
/// at init time) without allocating a throwaway shell.
@MainActor
public final class ChatViewModel: ObservableObject {

    @Published public private(set) var messages: [ChatMessage] = []
    @Published public private(set) var isGenerating = false
    @Published public var inputText: String = ""
    @Published public var banner: String?

    private weak var shell: AppShell?
    private var generationTask: Task<Void, Never>?

    public init() {}

    public func bind(_ shell: AppShell) {
        if self.shell == nil { self.shell = shell }
    }

    public var hasActiveModel: Bool { shell?.activeModel != nil }

    public var canSend: Bool {
        !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !isGenerating
            && hasActiveModel
    }

    public func send() {
        let text = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isGenerating, let shell else { return }
        guard let model = shell.activeModel, let capability = shell.capability else {
            banner = EdgeMindError.noActiveModel.userMessage
            return
        }
        inputText = ""
        banner = nil
        messages.append(ChatMessage(role: .user, text: text))

        var assistant = ChatMessage(role: .assistant, text: "")
        messages.append(assistant)
        let assistantID = assistant.id
        isGenerating = true

        let history = Array(messages.dropLast()) // exclude empty placeholder
        let settings = shell.settings
        let scheduler = shell.scheduler

        generationTask = Task { [weak self] in
            guard let self else { return }
            let stream = await scheduler.run(
                messages: history, model: model, capability: capability, settings: settings)
            do {
                for try await token in stream {
                    if token.isFinal { break }
                    assistant.text += token.text
                    self.updateMessage(id: assistantID, text: assistant.text)
                }
            } catch let error as EdgeMindError {
                self.handleFailure(error, assistantID: assistantID, partial: assistant.text)
            } catch {
                self.handleFailure(.inferenceCancelled, assistantID: assistantID, partial: assistant.text)
            }
            self.isGenerating = false
        }
    }

    public func stop() {
        generationTask?.cancel()
        generationTask = nil
        isGenerating = false
    }

    private func updateMessage(id: UUID, text: String) {
        guard let idx = messages.firstIndex(where: { $0.id == id }) else { return }
        messages[idx].text = text
    }

    private func handleFailure(_ error: EdgeMindError, assistantID: UUID, partial: String) {
        banner = error.userMessage
        if partial.isEmpty, let idx = messages.firstIndex(where: { $0.id == assistantID }) {
            messages.remove(at: idx)
        }
    }
}
#endif
