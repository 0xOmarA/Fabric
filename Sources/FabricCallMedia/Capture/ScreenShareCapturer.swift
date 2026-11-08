internal import CoreMedia
internal import CoreVideo
internal import FabricCore
internal import FabricVoIP
internal import Foundation
internal import os
internal import ScreenCaptureKit
internal import WebRTC

/// Screen or window video through ScreenCaptureKit (ES 1.6.6): `SCStream` sample buffers →
/// `CMSampleBufferGetImageBuffer` → `RTCCVPixelBuffer` → the session's video source.
///
/// The content filter comes from the user's choice in `SCContentSharingPicker`, which the call window resolves
/// into a `ScreenShareSelection` through `WebRTCCallEngine.registerScreenContent(_:)`. Frames are captured at the
/// content's pixel size, at most 30 a second, in the biplanar 4:2:0 format WebRTC encodes without conversion.
/// ScreenCaptureKit hands each buffer to the main queue, where wrapping it for WebRTC is one allocation and
/// one call into the source; capture and encoding stay on their own threads. A stream that stops on its own
/// (the system's menu bar item, the shared window closed, access revoked) reports `screenShareStopped`, which the
/// session takes as Stop Sharing; `share(_:)` switches the capture to content picked again, feeding the same
/// source and so the same track (CR-W14-17 (1)).
@MainActor
final class ScreenShareCapturer: NSObject {
    /// The highest frame rate asked for.
    private static let maximumFrameRate: Int32 = 30

    /// What to capture: the content picked first, then the content of each restart from the picker.
    private var filter: SCContentFilter
    /// The source the frames go to.
    private let source: RTCVideoSource
    /// The capturer WebRTC expects as the frames' origin.
    private let capturer: RTCVideoCapturer
    /// Reports a stream that stopped on its own.
    private let report: @Sendable (BridgeEvent) -> Void
    /// The stream while capturing.
    private var stream: StreamState = .stopped

    /// A screen capture of `filter` feeding `source`.
    init(filter: SCContentFilter, source: RTCVideoSource, report: @escaping @Sendable (BridgeEvent) -> Void) {
        self.filter = filter
        self.source = source
        capturer = RTCVideoCapturer(delegate: source)
        self.report = report
    }

    /// Whether the stream is capturing.
    var isRunning: Bool {
        switch stream {
        case .stopped: false
        case .running: true
        }
    }

    /// Starts the stream (nothing when it already runs). Only ScreenCaptureKit's user-declined error reads as
    /// screen recording being denied, which the window answers with the System Settings alert; every other
    /// failure reads as the screen being unavailable ("Couldn't share your screen", CR-W14-17 (1)). Nothing here
    /// preflights or requests screen-recording access: ScreenCaptureKit asks, through the system picker.
    func start() async throws(CallMediaFailure) {
        guard case .stopped = stream else {
            return
        }
        let configuration = SCStreamConfiguration()
        let scale = Double(filter.pointPixelScale)
        configuration.width = Self.pixels(Double(filter.contentRect.width) * scale)
        configuration.height = Self.pixels(Double(filter.contentRect.height) * scale)
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: Self.maximumFrameRate)
        configuration.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        configuration.showsCursor = true
        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        do {
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: .main)
            try await stream.startCapture()
        } catch {
            throw ScreenCaptureRefusal.failure(for: error)
        }
        self.stream = .running(stream)
        SCContentSharingPicker.shared.isActive = true
    }

    /// Captures `filter` from now on: the running stream, if any, stops, and a new one starts on the same source.
    /// A failure leaves the capture stopped, with the failures `start()` reports.
    func share(_ filter: SCContentFilter) async throws(CallMediaFailure) {
        await stop()
        self.filter = filter
        try await start()
    }

    /// Stops the stream, and with it the system's picker's activity, since one call shares at most one screen.
    func stop() async {
        guard case .running(let stream) = stream else {
            return
        }
        self.stream = .stopped
        SCContentSharingPicker.shared.isActive = false
        do {
            try await stream.stopCapture()
        } catch {
            Log.voip.debug("screen capture had already stopped")
        }
    }

    /// Hands one captured buffer to the source; status-only buffers without an image are skipped.
    private func forward(_ sampleBuffer: CMSampleBuffer) {
        guard case .running = stream, let image = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            return
        }
        let time = CMTimeConvertScale(
            CMSampleBufferGetPresentationTimeStamp(sampleBuffer), timescale: 1_000_000_000, method: .default)
        let frame = RTCVideoFrame(buffer: RTCCVPixelBuffer(pixelBuffer: image), rotation: ._0, timeStampNs: time.value)
        source.capturer(capturer, didCapture: frame)
    }

    /// A pixel dimension from a point dimension, at least 2 and even, as the encoder needs.
    private static func pixels(_ value: Double) -> Int {
        guard value.isFinite else {
            return 2
        }
        let whole = Int(min(16_384, max(2, value)).rounded(.down))
        return whole - whole % 2
    }
}

/// ScreenCaptureKit's frame callback, isolated to the main actor: the output was added with the main queue as its
/// sample-handler queue, so every buffer arrives in the engine's domain.
extension ScreenShareCapturer: SCStreamOutput {
    /// A captured screen buffer.
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen else {
            return
        }
        forward(sampleBuffer)
    }
}

/// ScreenCaptureKit's stop callback, which arrives on a queue of its own, so it only reports.
extension ScreenShareCapturer: nonisolated SCStreamDelegate {
    /// The stream stopped on its own; the main actor checks that it is still the running one, so a stream already
    /// stopped or replaced by `share(_:)` reports nothing.
    nonisolated func stream(_ stream: SCStream, didStopWithError error: any Error) {
        let stopped = ObjectIdentifier(stream)
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                self.stoppedOnItsOwn(stopped)
            }
        }
    }
}

extension ScreenShareCapturer {
    /// Marks the running stream `stopped` as stopped and reports it, unless another stream runs by now.
    func stoppedOnItsOwn(_ stopped: ObjectIdentifier) {
        guard case .running(let current) = stream, ObjectIdentifier(current) == stopped else {
            return
        }
        stream = .stopped
        SCContentSharingPicker.shared.isActive = false
        report(.screenShareStopped)
    }
}

/// The screen stream, while capturing.
private enum StreamState {
    /// Not capturing.
    case stopped
    /// Capturing through this stream.
    case running(SCStream)
}

/// How a screen capture that ScreenCaptureKit refused to start fails.
enum ScreenCaptureRefusal {
    /// `permissionDenied(.screen)` for the user-declined error (`SCStreamError.Code.userDeclined`), the one
    /// failure the System Settings alert answers; `deviceUnavailable(.screen)` for every other error.
    static func failure(for error: any Error) -> CallMediaFailure {
        guard let refusal = error as? SCStreamError, refusal.code == .userDeclined else {
            return .deviceUnavailable(.screen)
        }
        return .permissionDenied(.screen)
    }
}
