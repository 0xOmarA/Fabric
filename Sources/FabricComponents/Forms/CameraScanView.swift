package import AppKit
package import SwiftUI

/// Why the camera cannot scan.
nonisolated package enum CameraScanFailure: Sendable, Equatable {
    /// The user denied camera access, or a policy forbids it.
    case notAllowed
    /// No camera is available, or it cannot read QR codes.
    case unavailable
    /// This process is not the shipping app (a test process, a suite bundle, an unbundled `swift run Fabric`), whose
    /// device gate refuses the camera before anything is asked (`SystemDeviceGate`).
    case outsideTheBundledApp
}

/// Where the verification sheet's scan view gets its camera (ES 1.8.11, E5): the Mac's camera through
/// `SystemQRCodeCameras` in the shipping app, behind `SystemDeviceGate`; a stand-in in a suite bundle and in every test
/// (`InterfaceParts.capture`), so opening the scan view there never opens a camera or raises the permission prompt.
@MainActor
package protocol QRCodeCameras: AnyObject {
    /// Starts a scan shown in `view`: the bytes of the first QR code seen go to `found` once, the reason the camera
    /// cannot be used to `failed`. The scan runs until it is stopped.
    func scan(
        in view: NSView, found: @escaping @MainActor ([UInt8]) -> Void, failed: @escaping @MainActor (CameraScanFailure) -> Void
    ) -> any QRCodeScan
}

/// One running scan of `QRCodeCameras`.
@MainActor
package protocol QRCodeScan: AnyObject {
    /// Stops the camera; nothing is reported after it.
    func stop()
}

/// The camera view that scans the other device's verification code (ES 1.8.11): the live preview, and the exact bytes
/// of the first QR code seen, handed over once. The camera is `cameras`' (`InterfaceParts.capture`): camera access is
/// requested by the camera provider when the view appears after the user chooses to scan.
///
/// The decoding it relies on, `QRPayloadDetector`, is tested with generated codes; the view itself with a scripted
/// camera that hands it a code or a failure.
///
/// ```swift
/// CameraScanView(cameras: cameras, found: { bytes in actions.perform(.scanQR(bytes)) }, failed: { showFailure($0) })
/// ```
package struct CameraScanView: View {
    /// The clipped camera preview with its capture lifetime.
    private let preview: CameraScanPreview

    /// Supplies the account's scan provider and its callbacks.
    package init(cameras: any QRCodeCameras, found: @escaping @MainActor ([UInt8]) -> Void, failed: @escaping @MainActor (CameraScanFailure) -> Void) {
        preview = CameraScanPreview(cameras: cameras, found: found, failed: failed)
    }

    /// The camera viewport in DESIGN 3.14.9.
    package var body: some View {
        preview.frame(width: Metrics.size.width, height: Metrics.size.height)
            .clipShape(RoundedRectangle(cornerRadius: Metrics.radius))
            .frame(maxWidth: .infinity)
    }

    /// Verification camera geometry.
    private enum Metrics {
        /// The camera viewport.
        static let size = CGSize(width: 320, height: 240)
        /// The viewport's corner radius.
        static let radius: CGFloat = 12
    }
}

/// Ties the native scan to its visible SwiftUI viewport.
private struct CameraScanPreview: NSViewRepresentable {
    /// Where the camera comes from.
    let cameras: any QRCodeCameras
    /// Receives the bytes of the first code seen.
    let found: @MainActor ([UInt8]) -> Void
    /// Receives the reason the camera cannot be used.
    let failed: @MainActor (CameraScanFailure) -> Void

    /// Starts a preview from the camera supplied by the caller.
    init(cameras: any QRCodeCameras, found: @escaping @MainActor ([UInt8]) -> Void, failed: @escaping @MainActor (CameraScanFailure) -> Void) {
        self.cameras = cameras
        self.found = found
        self.failed = failed
    }

    /// A preview view whose scan starts when it is made.
    func makeNSView(context: Context) -> CameraScanHostView {
        let view = CameraScanHostView()
        view.scan = cameras.scan(in: view, found: found, failed: failed)
        return view
    }

    /// Nothing changes while the view is shown.
    func updateNSView(_ view: CameraScanHostView, context: Context) {}

    /// Stops the camera when the view goes away.
    static func dismantleNSView(_ view: CameraScanHostView, coordinator: ()) {
        view.scan?.stop()
        view.scan = nil
    }
}

/// The view a scan shows its preview in, holding the scan until the view goes away.
package final class CameraScanHostView: NSView {
    /// The running scan.
    var scan: (any QRCodeScan)?
}

