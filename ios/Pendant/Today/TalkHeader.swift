import SwiftUI

/// Your words, then the answer, at the top of Today. A long answer scrolls.
struct TalkHeader: View {
    let turn: TalkTurn
    let stage: TalkStage
    @State private var position = ScrollPosition(edge: .top)

    private var reply: String { turn.answer.isEmpty ? turn.notice : turn.answer }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                if reply.isEmpty {
                    if turn.question.isEmpty {
                        Text(stage == .listening ? "I'm listening" : "One moment")
                            .foregroundStyle(Color.pTertiary)
                            .font(.title.weight(.medium))
                    } else {
                        WordReveal(text: turn.question)
                            .font(.title.weight(.medium))
                    }
                } else {
                    if !turn.question.isEmpty {
                        Text(turn.question).font(.subheadline).foregroundStyle(Color.pTertiary)
                    }
                    WordReveal(text: reply)
                        .font(reply.count > 110 ? .title3.weight(.medium) : .title2.weight(.medium))
                        .textSelection(.enabled)
                }
            }
            .foregroundStyle(Color.pText)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 14)
        }
        .defaultScrollAnchor(.bottom, for: .alignment)   // short text sits just above the ring
        .scrollPosition($position)
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(.hidden)
        .onChange(of: turn.answer) { old, _ in
            // Follow along as sentences arrive; an answer that comes all at once starts at its top.
            if !old.isEmpty { withAnimation(.smooth) { position.scrollTo(edge: .bottom) } }
        }
    }
}
