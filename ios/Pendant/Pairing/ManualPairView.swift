import SwiftUI

/// Type the server address and token instead of scanning.
struct ManualPairView: View {
    @Bindable var model: PairingModel
    let onPair: (Pairing) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://1-2-3-4.sslip.io", text: $model.urlText)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("Server address")
                }
                Section {
                    SecureField("Token", text: $model.token)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("Token")
                } footer: {
                    Text("Both are shown by sudo pendant-connect > 6 on the server.")
                }
                if let error = model.error {
                    Section { Text(error).foregroundStyle(Color.pAmber) }
                }
            }
            .scrollContentBackground(.hidden)
            .pendantBackground()
            .navigationTitle("Enter pairing")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Pair") {
                        if let p = model.manualPairing() { onPair(p) }
                    }
                    .disabled(model.urlText.isEmpty || model.token.isEmpty)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

#Preview {
    ManualPairView(model: PairingModel()) { _ in }.preferredColorScheme(.dark)
}
