import SwiftUI

/// One question and its full answer.
struct ExchangeDetailView: View {
    let exchange: Exchange

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(exchange.date.formatted(date: .abbreviated, time: .shortened))
                    .font(.subheadline).foregroundStyle(Color.pTertiary)
                MessageBubble(message: ChatMessage(role: .me, text: exchange.q))
                MessageBubble(message: ChatMessage(role: .assistant, text: exchange.a))
            }
            .padding()
        }
        .pendantBackground()
        .navigationTitle("Exchange")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ShareLink(item: "Q: \(exchange.q)\n\nA: \(exchange.a)") }
    }
}

#Preview {
    NavigationStack {
        ExchangeDetailView(exchange: Exchange(q: "What's the weather?", a: "Sunny and 55.", t: Date.now.timeIntervalSince1970))
    }
    .preferredColorScheme(.dark)
}
