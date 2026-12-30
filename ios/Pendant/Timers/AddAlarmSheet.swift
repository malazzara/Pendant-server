import SwiftUI

/// New timer (duration wheels + label) or reminder (date and time + text).
struct AddAlarmSheet: View {
    let model: TimersModel
    var draft = AlarmDraft()
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    private enum Kind: String, CaseIterable { case timer = "Timer", reminder = "Reminder" }
    @State private var kind: Kind = .timer
    @State private var hours = 0
    @State private var minutes = 10
    @State private var seconds = 0
    @State private var label = ""
    @State private var when = Date.now.addingTimeInterval(3600)
    @State private var saving = false

    private var totalSeconds: Int { hours * 3600 + minutes * 60 + seconds }
    private var canSave: Bool {
        switch kind {
        case .timer: totalSeconds >= 5
        case .reminder: !label.trimmingCharacters(in: .whitespaces).isEmpty && when > .now
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Picker("Kind", selection: $kind) {
                    ForEach(Kind.allCases, id: \.self) { Text($0.rawValue) }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)

                switch kind {
                case .timer:
                    Section {
                        HStack(spacing: 0) {
                            wheel(value: $hours, range: 0...23, unit: "hr")
                            wheel(value: $minutes, range: 0...59, unit: "min")
                            wheel(value: $seconds, range: 0...59, unit: "sec")
                        }
                        .frame(height: 160)
                        TextField("Label (optional)", text: $label)
                    }
                case .reminder:
                    Section {
                        TextField("Remind me to…", text: $label)
                        DatePicker("When", selection: $when, in: Date.now..., displayedComponents: [.date, .hourAndMinute])
                    }
                }
                if let error = model.error {
                    Section { Text(error).foregroundStyle(Color.pAmber) }
                }
            }
            .scrollContentBackground(.hidden)
            .pendantBackground()
            .navigationTitle(kind == .timer ? "New timer" : "New reminder")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Set") { Task { await save() } }.disabled(!canSave || saving)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .onAppear {
            kind = draft.isReminder ? .reminder : .timer
            label = draft.label
        }
    }

    private func wheel(value: Binding<Int>, range: ClosedRange<Int>, unit: String) -> some View {
        Picker(unit, selection: value) {
            ForEach(range, id: \.self) { Text("\($0) \(unit)").tag($0) }
        }
        .pickerStyle(.wheel)
        .frame(maxWidth: .infinity)
        .clipped()
    }

    private func save() async {
        saving = true
        defer { saving = false }
        let text = label.trimmingCharacters(in: .whitespaces)
        let ok = switch kind {
        case .timer: await model.addTimer(seconds: totalSeconds, label: text, app: app)
        case .reminder: await model.addReminder(at: when, label: text, app: app)
        }
        if ok {
            Haptics.success()
            dismiss()
        } else {
            Haptics.error()
        }
    }
}

#Preview {
    AddAlarmSheet(model: TimersModel()).environment(AppModel(demo: true)).preferredColorScheme(.dark)
}
