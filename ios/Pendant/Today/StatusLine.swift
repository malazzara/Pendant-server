import SwiftUI

/// Battery and connection in one quiet line. It turns amber and says what's wrong when
/// something needs you. Tap it for the details; Settings sits next to it.
struct StatusLine: View {
    let status: AppStatus?
    @Environment(AppModel.self) private var app

    var body: some View {
        HStack(spacing: 8) {
            Button { app.sheet = .pendant } label: {
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    let alert = status?.alert(now: context.date)
                    HStack(spacing: 8) {
                        if alert != nil { Image(systemName: "exclamationmark.circle.fill").accessibilityHidden(true) }
                        Text(alert ?? status?.summary ?? "Connecting…").lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .foregroundStyle(alert == nil ? Color.pTertiary : Color.pAmber)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .accessibilityHint("Shows the pendant's details.")
            Button("Settings") { app.sheet = .settings }
                .foregroundStyle(Color.pTertiary)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .font(.footnote)
        .buttonStyle(.plain)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .padding(.horizontal, 24)
    }
}

extension AppStatus {
    /// "Pendant 72% · Bluetooth"
    var summary: String {
        guard let p = pendant else { return "The pendant hasn't checked in yet" }
        let link = p.ble == true ? "Bluetooth" : (p.away ? "Away, via phone" : "Wi-Fi")
        return p.battery >= 0 ? "Pendant \(p.battery)%\(p.charging ? ", charging" : "") · \(link)" : "Pendant · \(link)"
    }

    /// The one thing worth interrupting for, if any.
    func alert(now: Date) -> String? {
        guard let p = pendant else { return nil }
        if !p.isOnline(now: now) { return "Pendant offline, seen \(Format.ago(p.seenDate, now: now))" }
        if p.battery >= 0, p.battery <= 15, !p.charging { return "Pendant battery at \(p.battery)%" }
        if let latestFirmware, !latestFirmware.isEmpty, latestFirmware != p.fw { return "Pendant update available" }
        return nil
    }
}
