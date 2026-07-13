#if os(iOS)
import SwiftUI

/// Streaming chat UI. Keeps the main thread free by delegating generation to
/// the scheduler; only lightweight state updates happen here.
public struct ChatView: View {
    @EnvironmentObject private var shell: AppShell
    @StateObject private var model = ChatViewModel()

    public init() {}

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let banner = model.banner {
                    BannerView(text: banner)
                }
                if shell.activeModel == nil {
                    ContentUnavailableCompat(
                        title: "No model installed",
                        message: "Download a model from Settings to start chatting.",
                        systemImage: "square.and.arrow.down")
                } else {
                    messagesList
                }
                inputBar
            }
            .navigationTitle("EdgeMind")
            .toolbar { modelBadge }
        }
        .onAppear { model.bind(shell) }
    }

    private var messagesList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(model.messages) { message in
                        MessageBubble(message: message).id(message.id)
                    }
                }
                .padding()
            }
            .onChange(of: model.messages.last?.text) { _ in
                if let last = model.messages.last {
                    withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
        }
    }

    private var inputBar: some View {
        HStack(spacing: 8) {
            TextField("Message", text: $model.inputText, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...5)
                .disabled(model.isGenerating)
            if model.isGenerating {
                Button(role: .destructive) { model.stop() } label: {
                    Image(systemName: "stop.circle.fill").font(.title2)
                }
            } else {
                Button { model.send() } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.title2)
                }
                .disabled(!model.canSend)
            }
        }
        .padding()
        .background(.bar)
    }

    @ToolbarContentBuilder
    private var modelBadge: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            if let m = shell.activeModel {
                Text("\(m.manifest.displayName) v\(m.manifest.version)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct MessageBubble: View {
    let message: ChatMessage
    var isUser: Bool { message.role == .user }

    var body: some View {
        HStack {
            if isUser { Spacer(minLength: 40) }
            Text(message.text.isEmpty ? "…" : message.text)
                .padding(10)
                .background(isUser ? Color.accentColor.opacity(0.2) : Color(.secondarySystemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .frame(maxWidth: .infinity, alignment: isUser ? .trailing : .leading)
            if !isUser { Spacer(minLength: 40) }
        }
    }
}

struct BannerView: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.white)
            .padding(8)
            .frame(maxWidth: .infinity)
            .background(Color.orange)
    }
}

/// Backport of `ContentUnavailableView` for iOS 16.
struct ContentUnavailableCompat: View {
    let title: String; let message: String; let systemImage: String
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: systemImage).font(.largeTitle).foregroundStyle(.secondary)
            Text(title).font(.headline)
            Text(message).font(.subheadline).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }
}
#endif
