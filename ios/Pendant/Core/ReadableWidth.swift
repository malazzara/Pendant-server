import SwiftUI

/// Layout helpers for wide windows (iPhone Duo open, landscape). The width is measured, not guessed
/// from the device, so the layout follows the window as it changes size.
enum Layout {
    /// Comfortable line length for chat and forms.
    static let readable: CGFloat = 700
    /// Wide enough for Home's two columns.
    static let twoColumn: CGFloat = 720
}

extension View {
    /// Caps the content at `maxWidth` and centers it in whatever space there is.
    func readableWidth(_ maxWidth: CGFloat = Layout.readable) -> some View {
        frame(maxWidth: maxWidth).frame(maxWidth: .infinity)
    }

    /// For List and Form: widens the side margins on a wide window so rows keep a readable width.
    func readableContentMargins(_ maxWidth: CGFloat = Layout.readable) -> some View {
        modifier(ReadableContentMargins(maxWidth: maxWidth))
    }
}

private struct ReadableContentMargins: ViewModifier {
    let maxWidth: CGFloat
    @State private var width: CGFloat = 0

    func body(content: Content) -> some View {
        // nil keeps the system's own margins when the window is narrow (iPhone Duo closed).
        let extra: CGFloat? = width > maxWidth ? (width - maxWidth) / 2 : nil
        content
            .contentMargins(.horizontal, extra, for: .scrollContent)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}
