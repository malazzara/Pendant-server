import SwiftUI

/// Text that arrives word by word. When more is added to the end, only the new words fade in.
/// Give it a new `.id` for a new message.
struct WordReveal: View {
    let text: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = 0.0

    var body: some View {
        Text(text)
            .textRenderer(WordRenderer(shown: reduceMotion ? .infinity : shown, words: Self.wordOfEachCharacter(text)))
            .onChange(of: text, initial: true) {
                let total = Double(text.split(whereSeparator: \.isWhitespace).count) + 1
                let left = max(1, total - shown)
                // A long typed answer arrives all at once, so don't make it wait.
                withAnimation(.linear(duration: min(left * 0.17, 3))) { shown = total }
            }
    }

    private static func wordOfEachCharacter(_ text: String) -> [Int] {
        var word = 0
        return text.map { c in
            defer { if c.isWhitespace { word += 1 } }
            return word
        }
    }
}

private struct WordRenderer: TextRenderer, Animatable {
    var shown: Double
    let words: [Int]

    var animatableData: Double {
        get { shown }
        set { shown = newValue }
    }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        var i = 0
        for line in layout {
            for run in line {
                for glyph in run {
                    let word = i < words.count ? words[i] : (words.last ?? 0)
                    let opacity = min(1, max(0, shown - Double(word)))
                    if opacity > 0 {
                        var copy = context
                        copy.opacity = opacity
                        copy.draw(glyph)
                    }
                    i += 1
                }
            }
        }
    }
}
