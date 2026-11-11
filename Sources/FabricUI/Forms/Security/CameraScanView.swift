internal import AVKit
package import AppKit
package import FabricCallMedia
internal import FabricCore
internal import SwiftUI
internal import os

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
/// asked for only when the view appears, which the user caused by choosing to scan, and only in the shipping app.
///
/// The decoding it relies on, `QRPayloadDetector`, is tested with generated codes; the view itself with a scripted
/// camera that hands it a code or a failure.
///
/// ```swift
/// CameraScanView(cameras: cameras, found: { bytes in actions.perform(.scanQR(bytes)) }, failed: { showFailure($0) })
/// ```
struct CameraScanView: NSViewRepresentable {
    /// Where the camera comes from.
    let cameras: any QRCodeCameras
    /// Receives the bytes of the first code seen.
    let found: @MainActor ([UInt8]) -> Void
    /// Receives the reason the camera cannot be used.
    let failed: @MainActor (CameraScanFailure) -> Void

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
final class CameraScanHostView: NSView {
    /// The running scan.
    var scan: (any QRCodeScan)?
}

/// The Mac's camera behind the process's device gate (`SystemDeviceGate`, ES 1.8.11, E5): only the shipping app reads
/// the camera's access (through `access`), asks for it and opens the camera. Anywhere else a scan is refused before
/// access is read or anything is asked: it reports `outsideTheBundledApp`, is counted and logged.
package final class SystemQRCodeCameras: QRCodeCameras {
    /// Whether this process may open the Mac's camera, read once from the process's main bundle.
    package let devices: SystemDeviceGate
    /// The scans refused because this process is not the shipping app.
    package private(set) var refusedScans = 0
    /// The camera's presence, authorisation and prompt.
    private let access: any CaptureAccessProvider

    /// The Mac's camera, asking for access through `access`.
    package init(access: any CaptureAccessProvider) {
        devices = SystemDeviceGate.standing(of: .main)
        self.access = access
    }

    /// Asks for camera access when the user has not decided, then shows the camera in `view` and reports the first QR
    /// code; outside the shipping app reports `outsideTheBundledApp` at once.
    package func scan(
        in view: NSView, found: @escaping @MainActor ([UInt8]) -> Void, failed: @escaping @MainActor (CameraScanFailure) -> Void
    ) -> any QRCodeScan {
        let scan = CameraQRScan(view: view, found: found)
        guard devices == .allowed else {
            refusedScans += 1
            Log.ui.fault("the verification camera was refused: \(SystemDeviceGate.refusal, privacy: .public)")
            failed(.outsideTheBundledApp)
            return scan
        }
        switch access.authorization(for: .camera) {
        case .authorized:
            scan.configure(failed: failed)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        if granted {
                            scan.configure(failed: failed)
                        } else {
                            failed(.notAllowed)
                        }
                    }
                }
            }
        case .denied:
            failed(.notAllowed)
        }
        return scan
    }
}

/// One scan of the Mac's camera: its capture session, made only when the camera is configured, and the first code.
final class CameraQRScan: NSObject, QRCodeScan, AVCaptureMetadataOutputObjectsDelegate {
    /// The view the preview is shown in.
    private weak var view: NSView?
    /// The capture session, once the camera is configured.
    private var session: AVCaptureSession?
    /// Receives the first code.
    private var found: (@MainActor ([UInt8]) -> Void)?

    /// A scan showing its preview in `view` and handing the first code to `found`.
    init(view: NSView, found: @escaping @MainActor ([UInt8]) -> Void) {
        self.view = view
        self.found = found
    }

    /// Stops the camera.
    func stop() {
        session?.stopRunning()
        found = nil
    }

    /// Connects the camera to the preview and to a QR metadata output, unless the scan was stopped first.
    func configure(failed: @MainActor (CameraScanFailure) -> Void) {
        guard found != nil, let view else {
            return
        }
        let session = AVCaptureSession()
        let output = AVCaptureMetadataOutput()
        guard let device = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: device),
            session.canAddInput(input), session.canAddOutput(output)
        else {
            failed(.unavailable)
            return
        }
        session.addInput(input)
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main)
        guard output.availableMetadataObjectTypes.contains(.qr) else {
            failed(.unavailable)
            return
        }
        output.metadataObjectTypes = [.qr]
        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspectFill
        view.wantsLayer = true
        view.layer = preview
        self.session = session
        session.startRunning()
    }

    /// Reports the bytes of the first byte-mode QR code in `metadataObjects`.
    nonisolated func metadataOutput(
        _ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection
    ) {
        let payload = metadataObjects.lazy.compactMap { object -> [UInt8]? in
            guard let code = object as? AVMetadataMachineReadableCodeObject, let descriptor = code.descriptor as? CIQRCodeDescriptor else {
                return nil
            }
            return QRPayloadDetector.bytes(of: descriptor)
        }.first
        guard let payload else {
            return
        }
        MainActor.assumeIsolated {
            found?(payload)
            found = nil
        }
    }
}

/// A Mac without a camera: every scan reports `unavailable` at once. A suite bundle's verification camera, and the one a
/// composition gets when it gives no camera of its own (`CaptureParts.silent()`).
package final class AbsentQRCodeCameras: QRCodeCameras {
    /// The scans asked for, none of them shown.
    package private(set) var scans = 0

    /// No camera.
    package init() {}

    /// Reports `unavailable`.
    package func scan(
        in view: NSView, found: @escaping @MainActor ([UInt8]) -> Void, failed: @escaping @MainActor (CameraScanFailure) -> Void
    ) -> any QRCodeScan {
        scans += 1
        failed(.unavailable)
        return EndedQRCodeScan()
    }
}

/// A scan that never ran.
private final class EndedQRCodeScan: QRCodeScan {
    /// Nothing to stop.
    func stop() {}
}
