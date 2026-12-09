import SwiftUI

/// A faint amber band sweeping left to right.
struct Shimmer: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            let base = Color.pAmber.opacity(0.06)
            ZStack { base }
                .overlay {
                    if !reduceMotion {
                        LinearGradient(colors: [.clear, Color.pAmber.opacity(0.16), .clear],
                                       startPoint: .leading, endPoint: .trailing)
                            .frame(width: geo.size.width * 0.5)
                            .phaseAnimator([false, true]) { v, end in
                                v.offset(x: end ? geo.size.width * 0.75 : -geo.size.width * 0.75)
                            } animation: { end in
                                end ? .linear(duration: 1.8) : .linear(duration: 0)
                            }
                    }
                }
        }
    }
}
