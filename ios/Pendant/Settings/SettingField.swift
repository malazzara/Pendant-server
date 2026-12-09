import SwiftUI

/// One server setting, drawn by its kind: text, secret, time, or choice.
struct SettingField: View {
    @Environment(AppModel.self) private var app
    let key: String
    @Bindable var model: SettingsModel

    private var setting: SettingValue? { model.settings[key] }
    private var label: String { SettingLabels.title(for: key) }

    var body: some View {
        if let setting {
            switch setting.kind {
            case "secret": secret(setting)
            case "time": time
            case let k where k.hasPrefix("choice:"): choice(setting)
            default: text
            }
        }
    }

    private var binding: Binding<String> {
        Binding(get: { model.current(key) }, set: { model.set(key, $0) })
    }

    private var text: some View {
        LabeledContent(label) {
            TextField(SettingLabels.placeholder(for: key), text: binding)
                .multilineTextAlignment(.trailing)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .foregroundStyle(Color.pText)
        }
    }

    @ViewBuilder private func secret(_ s: SettingValue) -> some View {
        let pending = model.drafts[key]
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(label)
                Spacer()
                if pending == "" {
                    Text("Will be removed").foregroundStyle(Color.pAmber)
                } else if pending != nil {
                    Text("Not saved yet").foregroundStyle(Color.pAmber)
                } else {
                    Label(s.set ? "Connected" : "Not set", systemImage: s.set ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(s.set ? Color.pGreen : Color.pTertiary)
                }
            }
            HStack {
                SecureField(s.set ? "Paste a new value to replace" : "Paste to connect",
                            text: Binding(get: { pending ?? "" },
                                          set: { model.drafts[key] = $0.isEmpty ? nil : $0 }))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if s.set && pending == nil {
                    Button("Remove", role: .destructive) { model.drafts[key] = "" }
                        .buttonStyle(.borderless)
                        .font(.subheadline)
                } else if let pending, !pending.isEmpty {
                    Button(model.saving ? "Saving…" : "Save") {
                        Task { if await model.save(app: app) { Haptics.success() } else { Haptics.error() } }
                    }
                    .buttonStyle(.borderedProminent)
                    .font(.subheadline.weight(.semibold))
                    .disabled(model.saving)
                }
            }
        }
        // The Remove button would otherwise pull the row divider in to start under it.
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
    }

    private var time: some View {
        let raw = model.current(key)
        let isOn = !raw.isEmpty && raw.lowercased() != "off"
        return VStack(alignment: .leading) {
            Toggle(label, isOn: Binding(get: { isOn },
                                        set: { model.set(key, $0 ? (isOn ? raw : "07:00") : "off") }))
            if isOn {
                DatePicker("Time", selection: Binding(get: { Self.date(from: raw) },
                                                      set: { model.set(key, Self.hhmm($0)) }),
                           displayedComponents: .hourAndMinute)
            }
        }
    }

    private func choice(_ s: SettingValue) -> some View {
        Picker(label, selection: binding) {
            ForEach(s.choices, id: \.self) { Text(SettingLabels.choice($0)).tag($0) }
            if !s.choices.contains(model.current(key)) { Text(model.current(key)).tag(model.current(key)) }
        }
    }

    static func date(from hhmm: String) -> Date {
        let parts = hhmm.split(separator: ":").compactMap { Int($0) }
        let h = parts.first ?? 7, m = parts.count > 1 ? parts[1] : 0
        return Calendar.current.date(bySettingHour: h, minute: m, second: 0, of: .now) ?? .now
    }

    static func hhmm(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }
}
