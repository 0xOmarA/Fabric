internal import FabricAccount
internal import SwiftUI

/// The "Sign in with another device" step (ES 1.4.3): the code as text, the address as text and, when the server
/// gave one, as a QR image, while the grant is polled.
///
/// ```swift
/// DeviceGrantView(prompt: prompt) { model.cancel() }
/// ```
struct DeviceGrantView: View {
    /// What the user needs to approve the device.
    let prompt: DeviceGrantPrompt
    /// Stops the grant.
    let cancel: () -> Void

    /// The code, the address and the QR image.
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(AuthCopy.deviceGrantTitle)
                .font(.title2)
            Text(AuthCopy.deviceGrantInstruction)
                .fixedSize(horizontal: false, vertical: true)
            Text(prompt.userCode)
                .font(Font(FabricFont.font(.recoveryKey) as CTFont))
                .textSelection(.enabled)
            Text(prompt.verificationURI)
                .textSelection(.enabled)
            if let complete = prompt.verificationURIComplete {
                QRCodeImage(text: complete, label: AuthCopy.deviceGrantQRLabel)
            }
            BusyRow(text: AuthCopy.deviceGrantWaiting, cancelLabel: AuthCopy.cancelButton, cancel: cancel)
        }
    }
}
