import SwiftUI
import VisionKit

/// Full-screen QR scanner. Calls `onCode` once with the first QR payload it reads.
struct ScannerSheet: View {
    let onCode: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    private var canScan: Bool {
        DataScannerViewController.isSupported && DataScannerViewController.isAvailable
    }

    var body: some View {
        ZStack(alignment: .top) {
            if canScan {
                QRScanner(onCode: onCode).ignoresSafeArea()
            } else {
                VStack(spacing: 16) {
                    Image(systemName: "camera.fill").font(.largeTitle).foregroundStyle(Color.pTertiary)
                    Text("The camera isn't available.")
                        .font(.headline).foregroundStyle(Color.pText)
                    Text("Allow camera access for Pendant in the Settings app, or enter the code manually. (The simulator has no camera.)")
                        .multilineTextAlignment(.center).foregroundStyle(Color.pSecondary)
                    Button("Open Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                    .foregroundStyle(Color.pLink)
                }
                .padding(32)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .pendantBackground()
            }
            HStack {
                Text("Point at the pairing code")
                    .font(.headline).foregroundStyle(.white)
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark.circle.fill").font(.title).symbolRenderingMode(.hierarchical)
                }
                .foregroundStyle(.white)
                .accessibilityLabel("Close")
            }
            .padding()
            .background(.black.opacity(0.4))
        }
    }
}

/// VisionKit's live-text scanner, limited to QR codes.
private struct QRScanner: UIViewControllerRepresentable {
    let onCode: (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let vc = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
                                           qualityLevel: .balanced,
                                           isHighlightingEnabled: true)
        vc.delegate = context.coordinator
        try? vc.startScanning()
        return vc
    }

    func updateUIViewController(_ vc: DataScannerViewController, context: Context) {}

    static func dismantleUIViewController(_ vc: DataScannerViewController, coordinator: Coordinator) {
        vc.stopScanning()
    }

    func makeCoordinator() -> Coordinator { Coordinator(onCode: onCode) }

    @MainActor
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let onCode: (String) -> Void
        private var done = false
        init(onCode: @escaping (String) -> Void) { self.onCode = onCode }

        func dataScanner(_ scanner: DataScannerViewController, didAdd addedItems: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            guard !done else { return }
            for item in addedItems {
                if case .barcode(let code) = item, let payload = code.payloadStringValue {
                    done = true
                    scanner.stopScanning()
                    Haptics.tap()
                    onCode(payload)
                    return
                }
            }
        }
    }
}
