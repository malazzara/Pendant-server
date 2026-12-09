import SwiftUI
import VisionKit

/// First launch: the orb, then scan the server's pairing code (or type it in).
struct WelcomeView: View {
    @Environment(AppModel.self) private var app
    @State private var model = PairingModel()
    @State private var showScanner = false
    @State private var showManual = false

    var body: some View {
        VStack(spacing: 24) {
            Spacer()
            OrbView(state: model.isChecking ? .thinking : .idle, size: 170)
            VStack(spacing: 10) {
                Text("Pair your pendant server")
                    .font(.system(.title, design: .rounded, weight: .bold))
                    .foregroundStyle(Color.pText)
                    .multilineTextAlignment(.center)
                Text("On the server, run sudo pendant-connect and choose 6 to show a pairing code.")
                    .font(.body)
                    .foregroundStyle(Color.pSecondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 32)
            .readableWidth(560)

            if let error = model.error {
                Text(error)
                    .font(.subheadline)
                    .foregroundStyle(Color.pAmber)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }
            Spacer()

            VStack(spacing: 12) {
                Button {
                    Haptics.tap()
                    model.error = nil
                    showScanner = true
                } label: {
                    Label("Scan pairing code", systemImage: "qrcode.viewfinder")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 54)
                        .foregroundStyle(.white)
                        .background(Color.pAccent, in: RoundedRectangle(cornerRadius: Theme.corner, style: .continuous))
                }
                Button("Enter it manually") { showManual = true }
                    .font(.headline)
                    .foregroundStyle(Color.pLink)
                    .frame(minHeight: 44)
            }
            .disabled(model.isChecking)
            .padding(.horizontal, 24)
            .readableWidth(480)
            .padding(.bottom, 16)
        }
        .frame(maxWidth: .infinity)
        .pendantBackground()
        .fullScreenCover(isPresented: $showScanner) {
            ScannerSheet { payload in
                showScanner = false
                if let pairing = model.accept(scanned: payload) { connect(pairing) }
            }
        }
        .sheet(isPresented: $showManual) {
            ManualPairView(model: model) { pairing in
                showManual = false
                connect(pairing)
            }
        }
    }

    private func connect(_ pairing: Pairing) {
        Task {
            if await model.verify(pairing) {
                Haptics.success()
                app.pair(pairing)
            } else {
                Haptics.error()
            }
        }
    }
}

#Preview {
    WelcomeView().environment(AppModel(demo: false)).preferredColorScheme(.dark)
}
