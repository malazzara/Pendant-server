import SwiftUI

/// Typed chat with the same assistant as the pendant, plus "Hand off" for background jobs.
struct AskView: View {
    @Environment(AppModel.self) private var app
    @State private var model = AskModel()
    @State private var askingTitle = false
    @State private var title = ""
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
                                   stop: { model.interrupt() }, send: { model.stopListening(app: app) })
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    composer
                }
                .animation(.spring(duration: 0.35), value: model.voice)
                .background(.black)
            }
            .onDisappear { model.endVoice() }
            .onChange(of: app.talkRequested, initial: true) {
                // "Talk to Pendant" (Action Button, Siri, Control Center): start listening right away.
                guard app.talkRequested else { return }
                app.talkRequested = false
                Task { await model.startListening(app: app, handsFree: true) }
            }
            .pendantBackground()
            .navigationTitle("Ask")
            .toolbar {
                if !model.messages.isEmpty {
                    Button("Clear", systemImage: "trash") { model.clear() }
                }
            }
            .alert("Hand off to the pendant", isPresented: $askingTitle) {
                TextField("Title (2–4 words)", text: $title)
                Button("Start") {
                    Haptics.success()
                    Task { await model.handOff(title: title, app: app) }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("It works on this in the background and lets you know when it's done.")
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            OrbView(state: .idle, size: 80)
            Text("Ask anything").font(.system(.title2, design: .rounded, weight: .bold)).foregroundStyle(Color.pText)
            Text("Same memory, tools and voice as your pendant. Tap the mic and talk (or hold it), or type. Use Hand off for longer tasks that run in the background.")
                .font(.subheadline).foregroundStyle(Color.pSecondary).multilineTextAlignment(.center)
                .frame(maxWidth: 420)
        }
        .padding(.top, 60)
        .padding(.horizontal, 24)
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Message", text: $model.draft, axis: .vertical)
                .lineLimit(1...6)
                .focused($focused)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color.pCard, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            Button {
                title = model.suggestedTitle
                askingTitle = true
            } label: {
                Image(systemName: "arrow.uturn.forward.circle.fill").font(.system(size: 34))
            }
            .foregroundStyle(model.canSend ? Color.pAmber : Color.pTertiary)
            .disabled(!model.canSend)
            .accessibilityLabel("Hand off")
            if model.draft.isEmpty || model.voice != .off {
                MicButton(phase: model.voice,
                          press: { Task { await model.startListening(app: app) } },
                          release: { model.stopListening(app: app) },
                          stop: { model.interrupt() })
            } else {
                Button {
                    Haptics.tap()
                    Task { await model.send(app: app) }
                } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 34))
                }
                .foregroundStyle(model.canSend ? Color.pAccent : Color.pTertiary)
                .disabled(!model.canSend)
                .accessibilityLabel("Send")
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .readableWidth()
    }
}

#Preview {
    AskView().environment(AppModel(demo: true)).preferredColorScheme(.dark)
}
