internal import AVKit
internal import AppKit
internal import SwiftUI

/// Why the camera cannot scan.
enum CameraScanFailure: Equatable {
    /// The user denied camera access, or a policy forbids it.
    case notAllowed
    /// No camera is available, or it cannot read QR codes.
    case unavailable
}

/// The camera view that scans the other device's verification code (ES 1.8.11): the live preview, and the exact bytes
/// of the first QR code seen, handed over once. Camera access is asked for only when the view appears, which the user
/// caused by choosing to scan.
///
/// The camera has no unattended test (it needs a person, a screen and a permission); the decoding it relies on,
/// `QRPayloadDetector`, is tested with generated codes.
///
/// ```swift
/// CameraScanView(found: { bytes in actions.perform(.scanQR(bytes)) }, failed: { showFailure($0) })
/// ```
struct CameraScanView: NSViewRepresentable {
    /// Receives the bytes of the first code seen.
    let found: @MainActor ([UInt8]) -> Void
    /// Receives the reason the camera cannot be used.
    let failed: @MainActor (CameraScanFailure) -> Void

    /// A preview view whose session starts when it is made.
    func makeNSView(context: Context) -> CameraPreviewView {
        let view = CameraPreviewView()
        view.start(found: found, failed: failed)
        return view
    }

    /// Nothing changes while the view is shown.
    func updateNSView(_ view: CameraPreviewView, context: Context) {}

    /// Stops the camera when the view goes away.
    static func dismantleNSView(_ view: CameraPreviewView, coordinator: ()) {
        view.stop()
    }
}

/// The layer-backed view that shows the camera and owns its capture session.
final class CameraPreviewView: NSView, AVCaptureMetadataOutputObjectsDelegate {
    /// The capture session.
    private let session = AVCaptureSession()
    /// Receives the first code.
    private var found: (@MainActor ([UInt8]) -> Void)?

    /// Asks for camera access, then shows the camera and reports the first QR code.
    func start(found: @escaping @MainActor ([UInt8]) -> Void, failed: @escaping @MainActor (CameraScanFailure) -> Void) {
        self.found = found
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            configure(failed: failed)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        if granted {
                            self.configure(failed: failed)
                        } else {
                            failed(.notAllowed)
                        }
                    }
                }
            }
        case .denied, .restricted:
            failed(.notAllowed)
        @unknown default:
            failed(.unavailable)
        }
    }

    /// Stops the camera.
    func stop() {
        session.stopRunning()
        found = nil
    }

    /// Connects the camera to the preview and to a QR metadata output.
    private func configure(failed: @MainActor (CameraScanFailure) -> Void) {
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
        wantsLayer = true
        layer = preview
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
