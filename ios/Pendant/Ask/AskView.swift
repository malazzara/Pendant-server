import SwiftUI

/// The whole conversation, typed and spoken, with Hand off for background jobs.
/// Opens over Today; talking itself happens on the orb.
struct AskView: View {
    let model: AskModel
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 12) {
                        if model.messages.isEmpty && !model.isWaiting { emptyState }
                        ForEach(model.messages) { MessageBubble(message: $0).id($0.id) }
                        if model.isWaiting {
                            HStack {
                                OrbView(state: .thinking, size: 26)
                                Spacer()
                            }
                            .id("typing")
                            .accessibilityLabel("Thinking")
                        }
                    }
                    .padding()
                    .readableWidth()
                }
                .defaultScrollAnchor(model.messages.isEmpty ? .top : .bottom)
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: model.messages.count) {
                    withAnimation { proxy.scrollTo(model.messages.last?.id, anchor: .bottom) }
                }
                .onChange(of: model.isWaiting) {
                    if model.isWaiting { withAnimation { proxy.scrollTo("typing", anchor: .bottom) } }
                }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 0) {
                    if model.voice != .off {
                        VoicePanel(phase: model.voice, handsFree: model.handsFree, level: { model.micLevel },
                                   stop: { model.stop() }, send: { model.stopListening(app: app) })
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    Composer(model: model, focus: $focused) {
                        MicButton(phase: model.voice,
                                  press: { Task { await model.startListening(app: app) } },
                                  release: { model.stopListening(app: app) },
                                  stop: { model.stop() })
                    }
                    .padding(.horizontal)
                    .padding(.vertical, 8)
                    .readableWidth()
                }
                .animation(.spring(duration: 0.35), value: model.voice)
                .background(.black)
            }
            .onAppear { focused = true }
            .pendantBackground()
            .navigationTitle("Chat")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !model.messages.isEmpty {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Clear", systemImage: "trash") { model.clear() }
                    }
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Text("Ask anything").font(.title2.weight(.medium)).foregroundStyle(Color.pText)
            Text("Same memory and tools as your pendant. Use Hand off for longer tasks that run in the background.")
                .font(.subheadline).foregroundStyle(Color.pSecondary).multilineTextAlignment(.center)
                .frame(maxWidth: 420)
        }
        .padding(.top, 60)
        .padding(.horizontal, 24)
    }
}

#Preview {
    AskView(model: AskModel()).environment(AppModel(demo: true)).preferredColorScheme(.dark)
}
