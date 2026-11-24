package import SwiftUI

/// A list card row's stand-in while its value is read: the device list's long loading bar, in the caller's skeleton
/// ink, hidden from VoiceOver (the status line beside the card says what is happening).
package struct FormRowPlaceholder: View {
    /// The skeleton ink.
    private let ink: Color

    /// A placeholder bar drawn in `ink`.
    package init(ink: Color) {
        self.ink = ink
    }

    /// The bar.
    package var body: some View {
        Capsule().fill(ink)
            .frame(width: DeviceListMetrics.longBar.width, height: DeviceListMetrics.longBar.height)
            .accessibilityHidden(true)
    }
}
