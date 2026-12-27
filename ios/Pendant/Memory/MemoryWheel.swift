import SwiftUI

/// One line on the wheel.
struct WheelItem: Identifiable, Hashable {
    let id: String
    let text: String
    var detail: String?
    var lines: Int?

    /// Ids made from the text, so rows keep their place across reloads; repeats get a number.
    static func unique(_ items: [(key: String, text: String, detail: String?, lines: Int?)]) -> [WheelItem] {
        var seen: [String: Int] = [:]
        return items.map {
            let n = seen[$0.key, default: 0]
            seen[$0.key] = n + 1
            return WheelItem(id: "\($0.key)#\(n)", text: $0.text, detail: $0.detail, lines: $0.lines)
        }
    }
}

/// How far the wheel has turned. Its own object, so scrolling redraws the ticks and not the rows.
@MainActor @Observable
final class WheelTurn { var offset: CGFloat = 0 }

/// Rows along the edge of a big wheel that turns as you scroll. The teal marker is the focus line.
struct MemoryWheel<Trailing: View>: View {
    let items: [WheelItem]
    let hint: String
    let tap: (WheelItem) -> Void
    @ViewBuilder let trailing: (WheelItem) -> Trailing

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var turn = WheelTurn()
    @State private var focused: String?

    var body: some View {
        GeometryReader { geo in
            let focus = geo.size.height * 0.3
            let still = reduceMotion
            ZStack(alignment: .topLeading) {
                WheelTicks(turn: turn, still: still)
                Capsule().fill(Color.pTeal)
                    .frame(width: 48, height: 4)
                    .offset(x: -4, y: focus - 2)
                    .accessibilityHidden(true)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(items) { item in
                            row(item)
                                .visualEffect { content, proxy in
                                    let dy = proxy.frame(in: .named("wheel")).midY - focus
                                    let far = min(1, abs(dy) / 300)
                                    return content
                                        .scaleEffect(still ? 1 : 1 - 0.16 * far, anchor: .leading)
                                        .offset(x: Wheel.shift(dy))
                                        .opacity(1 - 0.3 * far)
                                }
                                .onGeometryChange(for: Bool.self) { proxy in
                                    let frame = proxy.frame(in: .named("wheel"))
                                    return frame.minY <= focus && frame.maxY > focus
                                } action: { on in
                                    guard on, focused != item.id else { return }
                                    if focused != nil { Haptics.step() }
                                    focused = item.id
                                }
                        }
                    }
                    .scrollTargetLayout()
                }
                .contentMargins(.top, max(0, focus - Wheel.row / 2), for: .scrollContent)
                .contentMargins(.bottom, max(0, geo.size.height - focus - Wheel.row / 2), for: .scrollContent)
                .scrollTargetBehavior(.viewAligned(limitBehavior: .never))
                .scrollIndicators(.hidden)
                .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, y in
                    turn.offset = y
                }
            }
            .coordinateSpace(.named("wheel"))
        }
        .clipped()
    }

    private func row(_ item: WheelItem) -> some View {
        HStack(spacing: 12) {
            Button { tap(item) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.text).font(.title3.weight(.medium)).foregroundStyle(Color.pText).lineLimit(item.lines)
                    if let detail = item.detail {
                        Text(detail).font(.subheadline).foregroundStyle(Color.pSecondary).lineLimit(1)
                    }
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, minHeight: Wheel.row - 16, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(hint)
            trailing(item)
        }
        .padding(.vertical, 8)
        .padding(.leading, 64)
        .padding(.trailing, 20)
        .frame(maxWidth: 700, alignment: .leading)
        .contextMenu {
            Button("Copy", systemImage: "doc.on.doc") {
                UIPasteboard.general.string = [item.text, item.detail].compactMap { $0 }.joined(separator: "\n")
            }
        }
    }
}

/// The wheel's shape: its rim is 40 pt in from the left edge at the focus line.
private enum Wheel {
    static let radius: CGFloat = 700
    static let rim: CGFloat = 40
    static let row: CGFloat = 78

    /// Rows follow a slightly tighter circle and never slide more than 40 pt.
    nonisolated static func shift(_ dy: CGFloat) -> CGFloat {
        let r: CGFloat = 660, y = max(-420, min(420, dy))
        return max(-40, (r * r - y * y).squareRoot() - r)
    }
}

private struct WheelTicks: View {
    let turn: WheelTurn
    let still: Bool

    var body: some View {
        let turned = still ? 0 : Double(turn.offset / 660) * 180 / .pi
        Canvas { canvas, size in
            let center = CGPoint(x: Wheel.rim - Wheel.radius, y: size.height * 0.3)
            // One tick a degree, every fifth longer; only the ones that can be on screen.
            let first = Int((turned - 60).rounded(.down))
            for mark in first...(first + 120) {
                let a = (Double(mark) - turned) * .pi / 180
                let long = mark.isMultiple(of: 5)
                var path = Path()
                for (i, r) in [long ? 676.0 : 684.0, 698.0].enumerated() {
                    let p = CGPoint(x: center.x + r * cos(a), y: center.y + r * sin(a))
                    if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
                }
                canvas.stroke(path, with: .color(long ? .pSecondary : .pTick), style: StrokeStyle(lineWidth: 2, lineCap: .round))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
