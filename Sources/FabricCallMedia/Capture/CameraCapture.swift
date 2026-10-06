internal import AVFoundation
internal import CoreMedia
internal import FabricCore
internal import FabricVoIP
internal import Foundation
internal import os
internal import WebRTC

/// Camera video through `RTCCameraVideoCapturer` (ES 1.6.6): the system default camera unless one is pinned,
/// a pinned camera that disappears falls back to the default, and device connect and disconnect notifications
/// re-evaluate the choice while capturing.
///
/// The format closest to 1280 × 720 is used at up to 30 frames a second. Capture runs on the capturer's own
/// session queue; this type only starts, switches and stops it from the engine's domain. When the last camera
/// goes away mid-call, `report` delivers `captureFailed(.noDevice(.camera))`, and the session machine ends the
/// call with `user_media_failed` (ES 1.6.4). Automated runs never construct it: the automated policy maps every
/// camera plan to no video before capture starts (ES E5).
@MainActor
final class CameraCapture {
    /// The preferred capture size, in pixels.
    private static let preferredArea = 1280 * 720
    /// The highest frame rate asked for.
    private static let maximumFrameRate = 30

    /// WebRTC's capturer, feeding the session's video source.
    private let capturer: RTCCameraVideoCapturer
    /// Which camera the user chose.
    private let choice: CameraChoice
    /// Reports a failure after start.
    private let report: @Sendable (BridgeEvent) -> Void
    /// The device being captured.
    private var state: CameraState = .stopped
    /// Device connect and disconnect observers, removed at `stop()`.
    private var observers: [any NSObjectProtocol] = []

    /// A camera capture feeding `source`.
    init(source: RTCVideoSource, choice: CameraChoice, report: @escaping @Sendable (BridgeEvent) -> Void) {
        capturer = RTCCameraVideoCapturer(delegate: source)
        self.choice = choice
        self.report = report
    }

    /// The capture session, for the call window's local preview (`AVCaptureVideoPreviewLayer`, ES 1.6.7).
    var previewSession: AVCaptureSession { capturer.captureSession }

    /// Whether a camera is being captured.
    var isRunning: Bool {
        switch state {
        case .stopped: false
        case .running: true
        }
    }

    /// Starts capturing the chosen camera and begins following device changes.
    func start() async throws(CallMediaFailure) {
        guard let device = selectDevice() else {
            throw .noDevice(.camera)
        }
        guard let format = Self.format(for: device) else {
            throw .deviceUnavailable(.camera)
        }
        do {
            try await capturer.startCapture(with: device, format: format, fps: Self.frameRate(of: format))
        } catch {
            throw .deviceUnavailable(.camera)
        }
        state = .running(uniqueID: device.uniqueID)
        observeDevices()
    }

    /// Stops capturing and following device changes.
    func stop() async {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers = []
        guard case .running = state else {
            return
        }
        state = .stopped
        await capturer.stopCapture()
    }

    /// The pinned camera when connected, otherwise the system default.
    private func selectDevice() -> AVCaptureDevice? {
        let devices = RTCCameraVideoCapturer.captureDevices()
        if case .pinned(let uniqueID) = choice, let pinned = devices.first(where: { $0.uniqueID == uniqueID }) {
            return pinned
        }
        return AVCaptureDevice.default(for: .video) ?? devices.first
    }

    /// Re-evaluates the camera after a device was connected or disconnected: switches to the newly selected one,
    /// or reports that no camera is left.
    private func devicesChanged() {
        guard case .running(let current) = state else {
            return
        }
        guard let device = selectDevice() else {
            state = .stopped
            capturer.stopCapture()
            report(.captureFailed(.noDevice(.camera)))
            return
        }
        guard device.uniqueID != current, let format = Self.format(for: device) else {
            return
        }
        Log.voip.notice("call camera switched after a device change")
        state = .running(uniqueID: device.uniqueID)
        let report = report
        capturer.stopCapture()
        capturer.startCapture(with: device, format: format, fps: Self.frameRate(of: format)) { error in
            if error != nil {
                report(.captureFailed(.deviceUnavailable(.camera)))
            }
        }
    }

    /// Follows camera connect and disconnect notifications on the main queue.
    private func observeDevices() {
        let names = [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification]
        observers = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.devicesChanged()
                }
            }
        }
    }

    /// The device format whose size is closest to 1280 × 720.
    private static func format(for device: AVCaptureDevice) -> AVCaptureDevice.Format? {
        RTCCameraVideoCapturer.supportedFormats(for: device).min { left, right in
            distance(left) < distance(right)
        }
    }

    /// How far a format's pixel area is from the preferred one.
    private static func distance(_ format: AVCaptureDevice.Format) -> Int {
        let dimensions = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        return abs(Int(dimensions.width) * Int(dimensions.height) - preferredArea)
    }

    /// The highest frame rate the format supports, capped at 30 and at least 1.
    private static func frameRate(of format: AVCaptureDevice.Format) -> Int {
        let highest = format.videoSupportedFrameRateRanges.map(\.maxFrameRate).filter(\.isFinite).max() ?? 1
        return Int(min(Double(maximumFrameRate), max(1, highest)).rounded(.down))
    }
}

/// The camera being captured.
private enum CameraState {
    /// Not capturing.
    case stopped
    /// Capturing the device with this unique ID.
    case running(uniqueID: String)
}
