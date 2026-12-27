import SwiftUI

/// Battery, online/last seen, network, signal, firmware.
struct PendantCard: View {
    let status: AppStatus?
    /// Find my pendant; returns false if the server couldn't be reached.
    var find: (() async -> Bool)?
    @State private var finding = FindState.idle

    enum FindState { case idle, asking, asked, failed }

    var body: some View {
        Card(title: "Pendant") {
            if let p = status?.pendant {
                TimelineView(.periodic(from: .now, by: 30)) { ctx in
                    let online = p.isOnline(now: ctx.date)
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 8) {
                            Circle().fill(online ? Color.pGreen : Color.pTertiary).frame(width: 9, height: 9)
                            Text(online ? "Online" : "Offline")
                                .font(.headline).foregroundStyle(Color.pText)
                            Text("· seen \(Format.ago(p.seenDate, now: ctx.date))")
                                .font(.subheadline).foregroundStyle(Color.pSecondary)
                        }
                        HStack(spacing: 0) {
                            stat(icon: batteryIcon(p), tint: p.battery >= 0 && p.battery <= 15 ? .pAmber : .pText,
                                 value: p.battery >= 0 ? "\(p.battery)%" : "—",
                                 caption: p.charging ? "Charging" : "Battery")
                            if p.ble == true {
                                stat(icon: "antenna.radiowaves.left.and.right", tint: .pText,
                                     value: "Bluetooth", caption: "via phone")
                                stat(icon: "wifi.slash", tint: .pText, value: "Off", caption: "Wi-Fi, saving battery")
                            } else {
                                stat(icon: p.away ? "iphone.radiowaves.left.and.right" : "wifi", tint: .pText,
                                     value: p.away ? "Away" : "Wi-Fi", caption: p.away ? "via phone" : "Network")
                                stat(icon: "cellularbars", tint: .pText, value: signalText(p.rssi), caption: "Signal",
                                     variable: signalLevel(p.rssi))
                            }
                        }
                        Text("Firmware \(p.fw)").font(.footnote).foregroundStyle(Color.pTertiary)
                        if let find { findButton(find) }
                        if let latest = status?.latestFirmware, !latest.isEmpty, latest != p.fw {
                            Label("Update available — tap Update now on the pendant", systemImage: "arrow.down.circle.fill")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(Color.pAmber)
                        }
                    }
                }
            } else {
                Text(status == nil ? "Loading…" : "The pendant hasn't checked in since the server started.")
                    .foregroundStyle(Color.pSecondary)
            }
        }
    }

    private func findButton(_ find: @escaping () async -> Bool) -> some View {
        Button {
            Haptics.tap()
            finding = .asking
            Task {
                finding = await find() ? .asked : .failed
                try? await Task.sleep(for: .seconds(60))
                finding = .idle
            }
        } label: {
            Label(findTitle, systemImage: finding == .asked ? "speaker.wave.2.fill" : "dot.radiowaves.left.and.right")
                .font(.subheadline.weight(.medium))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(Color.pHairline, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .foregroundStyle(finding == .failed ? Color.pAmber : Color.pLink)
        .disabled(finding == .asking || finding == .asked)
    }

    private var findTitle: String {
        switch finding {
        case .idle: "Find pendant"
        case .asking: "Asking…"
        case .asked: "It will chime within a minute"
        case .failed: "Couldn't reach the server. Try again"
        }
    }

    private func stat(icon: String, tint: Color, value: String, caption: String, variable: Double? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(systemName: icon, variableValue: variable).font(.title3).foregroundStyle(tint)
            Text(value).font(.headline).foregroundStyle(Color.pText)
            Text(caption).font(.caption).foregroundStyle(Color.pTertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func batteryIcon(_ p: PendantStatus) -> String {
        if p.charging { return "battery.100percent.bolt" }
        switch p.battery {
        case ..<0: return "battery.0percent"
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }

    private func signalLevel(_ rssi: Int) -> Double {
        if rssi == 0 { return 0 }
        return min(1, max(0, Double(rssi + 90) / 40))   // -90 dBm → 0, -50 dBm → 1
    }

    private func signalText(_ rssi: Int) -> String {
        guard rssi != 0 else { return "—" }
        switch rssi {
        case (-60)...: return "Strong"
        case (-72)...: return "Good"
        default: return "Weak"
        }
    }
}

#Preview {
    PendantCard(status: AppStatus(pendant: PendantStatus(seen: Date.now.timeIntervalSince1970 - 120, fw: "2026-12-07.2",
                                                         battery: 72, charging: false, away: false, rssi: -58),
                                  latestFirmware: "2026-12-08.1", connections: Connections(), push: true, jobs: [], unread: 0))
        .padding().pendantBackground().preferredColorScheme(.dark)
}
