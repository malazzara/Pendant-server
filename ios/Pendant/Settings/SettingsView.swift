import SwiftUI

/// Every editable server setting, grouped, plus connection status, push and pairing.
struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var model = SettingsModel()
    @State private var confirmForget = false

    var body: some View {
        NavigationStack {
            Form {
                if let error = model.error {
                    Section { Text(error).foregroundStyle(Color.pAmber) }
                }
                ForEach(SettingsModel.groups, id: \.title) { group in
                    Section {
                        ForEach(group.keys.filter { model.settings[$0] != nil }, id: \.self) {
                            SettingField(key: $0, model: model)
                        }
                        if group.title == "Push" { pushRows }
                    } header: {
                        sectionHeader(group.title)
                    } footer: {
                        footer(for: group.title)
                    }
                    .listRowBackground(Color.pCard)
                }
                if !model.otherKeys.isEmpty {
                    Section("Other") {
                        ForEach(model.otherKeys, id: \.self) { SettingField(key: $0, model: model) }
                    }
                    .listRowBackground(Color.pCard)
                }
                if !app.isDemo { bluetoothSection }
                pairingSection
            }
            .scrollContentBackground(.hidden)
            .readableContentMargins()
            .pendantBackground()
            .navigationTitle("Settings")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.disabled(model.isDirty)   // the bar below saves or discards
                }
            }
            .interactiveDismissDisabled(model.isDirty)
            // Unsaved changes: a bar along the bottom, always in view (the top of the screen
            // scrolls away, and the keyboard covers the rest).
            .safeAreaInset(edge: .bottom) {
                if model.isDirty { saveBar }
            }
            .animation(.snappy, value: model.isDirty)
            .refreshable { await model.load(app: app) }
            .task { await model.load(app: app) }
            .confirmationDialog("Forget this server?", isPresented: $confirmForget, titleVisibility: .visible) {
                Button("Forget and re-pair", role: .destructive) { app.forget() }
            } message: {
                Text("The address and token are removed from this iPhone. Scan a new pairing code to connect again.")
            }
        }
    }

    // MARK: pieces

    private var saveBar: some View {
        HStack(spacing: 12) {
            Button("Discard") { model.drafts = [:] }
                .buttonStyle(.bordered)
            Button {
                Task { if await model.save(app: app) { Haptics.success() } else { Haptics.error() } }
            } label: {
                Text(model.saving ? "Saving…" : "Save changes").fontWeight(.semibold).frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.saving)
        }
        .controlSize(.large)
        .padding(.horizontal, Theme.spacing)
        .padding(.vertical, 10)
        .background(.bar)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    @ViewBuilder private func sectionHeader(_ title: String) -> some View {
        let c = model.status?.connections
        let on: Bool? = switch title {
        case "Calendar": c?.calendar
        case "Email": c?.email
        case "Voice": c?.premiumVoice
        case "Hearing": c?.instantTranscription
        case "Push": model.status?.push
        default: nil
        }
        HStack {
            Text(title)
            Spacer()
            if let on {
                Text(on ? "On" : "Off")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(on ? Color.pGreen : Color.pTertiary)
            }
        }
    }

    @ViewBuilder private func footer(for title: String) -> some View {
        switch title {
        case "Calendar":
            Text("One or more private iCal links, separated by commas. In Google: calendar.google.com > Settings > your calendar > Integrate calendar > \"Secret address in iCal format\".")
        case "Email":
            Text("Read-only. Gmail needs an app password from myaccount.google.com/apppasswords.")
        case "Voice":
            Text("Off uses the built-in voice.")
        case "Hearing":
            Text("Off uses the built-in transcription.")
        case "Assistant":
            Text("Fast answers quickest; Smarter thinks harder.")
        case "Push":
            Text("The .p8 key file itself is copied to the server with sudo pendant-connect > 6.")
        default:
            EmptyView()
        }
    }

    @ViewBuilder private var pushRows: some View {
        LabeledContent("This iPhone") {
            Text(app.pushRegistered ? "Registered" : "Not registered")
                .foregroundStyle(app.pushRegistered ? Color.pGreen : Color.pTertiary)
        }
        if !app.pushRegistered && !app.isDemo {
            Button("Turn on notifications") { Task { await app.enablePush() } }
                .foregroundStyle(Color.pLink)
        }
    }

    @ViewBuilder private var bluetoothSection: some View {
        let link = LinkStatus.shared
        Section {
            Toggle("Connect over Bluetooth", isOn: Binding(
                get: { UserDefaults.standard.object(forKey: PendantLink.enabledKey) as? Bool ?? true },
                set: { on in
                    UserDefaults.standard.set(on, forKey: PendantLink.enabledKey)
                    if on, let p = app.pairing { PendantLink.shared.start(pairing: p) } else { PendantLink.shared.stop() }
                }))
            LabeledContent("Status") {
                HStack(spacing: 6) {
                    if link.isLinked { Circle().fill(Color.pGreen).frame(width: 8, height: 8) }
                    Text(link.title).foregroundStyle(link.isLinked ? Color.pText : Color.pSecondary)
                }
            }
        } header: {
            Text("Pendant link")
        } footer: {
            Text("When your phone is nearby, the pendant uses its internet over Bluetooth and turns its own Wi-Fi off to save battery. Away from your phone it goes back to Wi-Fi.")
        }
        .listRowBackground(Color.pCard)
    }

    private var pairingSection: some View {
        Section {
            LabeledContent("Server") {
                Text(app.isDemo ? "Demo" : (app.pairing?.url.host() ?? "—"))
                    .foregroundStyle(Color.pSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Button("Re-pair") { app.forget() }
                .foregroundStyle(Color.pLink)
            Button("Forget this server", role: .destructive) { confirmForget = true }
        } header: {
            Text("Pairing")
        } footer: {
            Text("Pendant \(Bundle.main.appVersion)")
        }
        .listRowBackground(Color.pCard)
    }
}

extension Bundle {
    var appVersion: String {
        let v = object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let b = object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "\(v) (\(b))"
    }
}

#Preview {
    SettingsView().environment(AppModel(demo: true)).preferredColorScheme(.dark)
}
