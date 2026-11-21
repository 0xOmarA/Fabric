internal import AVKit
package import AppKit
package import FabricCallMedia
internal import FabricCore
internal import SwiftUI
internal import os

package import FabricComponents

/// The capture failure reported to the verification flow.
package typealias CameraScanFailure = FabricComponents.CameraScanFailure

/// The camera provider installed by the application.
package typealias QRCodeCameras = FabricComponents.QRCodeCameras

/// The lifetime of the camera provider's scan.
package typealias QRCodeScan = FabricComponents.QRCodeScan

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
