import SwiftUI

/// Every ring is laid out on a 360-unit square, like the design, then scaled to its real size.
/// 0° is the top and angles go clockwise.
enum Ring {
    static let units: CGFloat = 360

    static func point(radius: CGFloat, degrees: Double, in rect: CGRect) -> CGPoint {
        let u = min(rect.width, rect.height) / units
        let a = (degrees - 90) * .pi / 180
        return CGPoint(x: rect.midX + radius * u * cos(a), y: rect.midY + radius * u * sin(a))
    }

    /// The angle of a touch, 0..<360.
    static func degrees(at point: CGPoint, side: CGFloat) -> Double {
        let d = atan2(point.y - side / 2, point.x - side / 2) * 180 / .pi + 90
        return d < 0 ? d + 360 : d
    }

    /// The shorter way round from one angle to another, -180...180.
    static func turn(from: Double, to: Double) -> Double {
        let d = (to - from).truncatingRemainder(dividingBy: 360)
        if d > 180 { return d - 360 }
        if d < -180 { return d + 360 }
        return d
    }
}

/// Radial ticks from `start` up to (not including) `end`, every `step` degrees.
struct RingTicks: Shape {
    var step: Double
    var start: Double = 0
    var end: Double = 360
    var inner: CGFloat
    var outer: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        for a in stride(from: start, to: end - 0.01, by: step) {
            path.move(to: Ring.point(radius: inner, degrees: a, in: rect))
            path.addLine(to: Ring.point(radius: outer, degrees: a, in: rect))
        }
        return path
    }
}

/// An arc from the top, clockwise.
struct RingArc: Shape {
    var radius: CGFloat
    var degrees: Double

    var animatableData: Double {
        get { degrees }
        set { degrees = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let u = min(rect.width, rect.height) / Ring.units
        var path = Path()
        path.addArc(center: CGPoint(x: rect.midX, y: rect.midY), radius: radius * u,
                    startAngle: .degrees(-90), endAngle: .degrees(-90 + min(360, max(0.5, degrees))), clockwise: false)
        return path
    }
}

/// The touchable band of a ring. Fill it even-odd, so touches in the middle pass through.
struct RingBand: Shape {
    var inner: CGFloat
    var outer: CGFloat

    func path(in rect: CGRect) -> Path {
        let u = min(rect.width, rect.height) / Ring.units
        var path = Path()
        for r in [inner * u, outer * u] {
            path.addEllipse(in: CGRect(x: rect.midX - r, y: rect.midY - r, width: r * 2, height: r * 2))
        }
        return path
    }
}

/// The small ring in a timer's row.
struct MiniRing: View {
    var degrees: Double
    var color: Color

    var body: some View {
        ZStack {
            Circle().stroke(Color.pTrack, lineWidth: 3.5)
            Circle().trim(from: 0, to: min(1, max(0.004, degrees / 360)))
                .stroke(color, style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .padding(3)
        .frame(width: 30, height: 30)
        .accessibilityHidden(true)
    }
}
