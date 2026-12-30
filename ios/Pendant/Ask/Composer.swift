import SwiftUI

/// The typing field, with Send and a labeled Hand off once there's something to send.
/// Used in the chat history and for follow-ups on Today.
struct Composer<Trailing: View>: View {
    @Bindable var model: AskModel
    var placeholder = "Message"
    var focus: FocusState<Bool>.Binding
    /// Shown while the field is empty (the chat's mic button).
    @ViewBuilder var trailing: Trailing

    @Environment(AppModel.self) private var app
    @State private var askingTitle = false
    @State private var title = ""

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField(placeholder, text: $model.draft, prompt: Text(placeholder).foregroundStyle(Color.pSecondary), axis: .vertical)
                .lineLimit(1...6)
                .focused(focus)
                .padding(.horizontal, 18)
                .padding(.vertical, 13)
                .background(Color.pCard, in: RoundedRectangle(cornerRadius: 25, style: .continuous))
            if model.canSend {
                Button("Hand off") {
                    title = model.suggestedTitle
                    askingTitle = true
                }
                .font(.body.weight(.medium))
                .foregroundStyle(Color.pAmber)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 14)
                .frame(minHeight: 48)
                .background(Color.pCard, in: Capsule())
                .accessibilityHint("Works on it in the background and tells you when it's done.")
                Button {
                    Haptics.tap()
                    focus.wrappedValue = false
                    model.send(app: app)
                } label: {
                    Image(systemName: "arrow.up").font(.body.weight(.semibold))
                        .foregroundStyle(.black)
                        .frame(width: 48, height: 48)
                        .background(Color.pText, in: Circle())
                }
                .accessibilityLabel("Send")
            } else {
                trailing
            }
        }
        .buttonStyle(.plain)
        .animation(.snappy(duration: 0.25), value: model.canSend)
        .alert("Hand off to the pendant", isPresented: $askingTitle) {
            TextField("Title (2–4 words)", text: $title)
            Button("Start") {
                Haptics.success()
                focus.wrappedValue = false
                Task { await model.handOff(title: title, app: app) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("It works on this in the background and lets you know when it's done.")
        }
    }
}
