import SwiftUI

/// What's next: its name, a very large number, and a small line.
struct DayHeader: View {
    let focus: DayFocus
    let height: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(focus.label).font(.body).foregroundStyle(Color.pSecondary).lineLimit(1).minimumScaleFactor(0.6)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(focus.big)
                    .font(.system(size: min(92, height * 0.52), weight: .light))
                    .monospacedDigit()
                    .kerning(-2)
                    .foregroundStyle(Color.pText)
                Text(focus.unit).font(.title2).foregroundStyle(Color.pSecondary)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            Text(focus.sub).font(.subheadline).foregroundStyle(Color.pTertiary).lineLimit(1).minimumScaleFactor(0.6)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(focus.spoken)
        .accessibilityAddTraits(.updatesFrequently)
    }
}
