import SwiftUI

/// One chat bubble. Long-press to copy.
struct MessageBubble: View {
    let message: ChatMessage

    var body: some View {
        HStack {
            if message.role == .me { Spacer(minLength: 48) }
            content
            if message.role == .assistant { Spacer(minLength: 48) }
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private var content: some View {
        switch message.role {
        case .system:
            Text(message.text)
                .font(.subheadline)
                .foregroundStyle(Color.pSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
                .frame(maxWidth: .infinity)
                .contextMenu { copyButton }
        case .me, .assistant:
            Text(message.text)
                .font(.body)
                .foregroundStyle(message.role == .me ? .white : Color.pText)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(message.role == .me ? Color.pAccent : Color.pCard,
                            in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .contextMenu { copyButton }
        }
    }

    private var copyButton: some View {
        Button("Copy", systemImage: "doc.on.doc") {
            UIPasteboard.general.string = message.text
            Haptics.tap()
        }
    }
}

#Preview {
    VStack {
        MessageBubble(message: ChatMessage(role: .me, text: "What's on my calendar tomorrow?"))
        MessageBubble(message: ChatMessage(role: .assistant, text: "The health inspector at 10 and the accountant at 2."))
        MessageBubble(message: ChatMessage(role: .system, text: "On it. I'll let you know when it's done."))
    }
    .padding().pendantBackground().preferredColorScheme(.dark)
}
