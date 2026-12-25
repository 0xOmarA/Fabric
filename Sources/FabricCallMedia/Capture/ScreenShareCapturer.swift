internal import AVFoundation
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
/// source and so the same track (CR-W14-17 (1)); `retarget(_:)` follows content the user changed from the picker's
/// menu bar item, at that content's size. The running stream is registered with `ScreenSharingActivity`, which keeps
/// the system's picker active while it runs (3.25.6).
@MainActor
final class ScreenShareCapturer: NSObject, RetargetableCapture {
    /// The highest frame rate asked for.
    private static let maximumFrameRate: Int32 = 30

    /// What to capture: the content picked first, then the content of each restart from the picker or the menu bar item.
    private(set) var filter: SCContentFilter
    /// The size the stream captures at now, in pixels.
    private(set) var pixelSize = CGSize.zero
    /// The source the frames go to.
    private let source: RTCVideoSource
    /// The capturer WebRTC expects as the frames' origin.
    private let capturer: RTCVideoCapturer
    /// Reports a stream that stopped on its own.
    private let report: @Sendable (BridgeEvent) -> Void
    /// Whether the system's picker is active.
    private let sharing: ScreenSharingActivity
    /// Makes the stream of a filter.
    private let makeStream: ScreenCaptureStreams.Maker
    /// The content's rectangle in points and its points' pixel scale.
    private let geometry: (SCContentFilter) -> ScreenContentGeometry
    /// The stream while capturing.
    private var stream: StreamState = .stopped
    /// Only the visible preview tile owns a display layer. It reads the buffers already being sent.
    private weak var preview: AVSampleBufferDisplayLayer?

    func previewLayer() -> AVSampleBufferDisplayLayer? {
        guard isRunning else { return nil }
        if let preview { return preview }
        let layer = AVSampleBufferDisplayLayer()
        layer.videoGravity = .resizeAspect
        preview = layer
        return layer
    }

    private func clearPreview() {
        preview?.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
    }

    /// A screen capture of `filter` feeding `source`, registering its stream with `sharing`; `makeStream` and
    /// `geometry` are ScreenCaptureKit's unless a test hands its own.
    init(
        filter: SCContentFilter, source: RTCVideoSource, sharing: ScreenSharingActivity, report: @escaping @Sendable (BridgeEvent) -> Void,
        makeStream: @escaping ScreenCaptureStreams.Maker = ScreenCaptureStreams.system,
        geometry: @escaping (SCContentFilter) -> ScreenContentGeometry = ScreenContentGeometry.init(of:)
    ) {
        self.filter = filter
        self.source = source
        capturer = RTCVideoCapturer(delegate: source)
        self.sharing = sharing
        self.report = report
        self.makeStream = makeStream
        self.geometry = geometry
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
        let configuration = configuration(for: filter)
        let stream: any ScreenCaptureStream
        do {
            stream = try makeStream(filter, configuration, self)
            try await stream.startCapture()
        } catch {
            throw ScreenCaptureRefusal.failure(for: error)
        }
        self.stream = .running(stream)
        sharing.began(self, stream: stream.identity)
    }

    /// Captures `filter` from now on: the running stream, if any, stops, and a new one starts on the same source.
    /// A failure leaves the capture stopped, with the failures `start()` reports.
    func share(_ filter: SCContentFilter) async throws(CallMediaFailure) {
        await stop()
        self.filter = filter
        try await start()
    }

    /// The user chose `filter` for the running stream from the picker's menu bar item: the stream captures it at its
    /// own size from now on, and a later restart starts from it.
    func retarget(_ filter: SCContentFilter) {
        guard case .running(let running) = stream else {
            return
        }
        self.filter = filter
        clearPreview()
        running.update(filter, configuration: configuration(for: filter))
    }

    /// Stops the stream, and with it the system's picker's activity, since one call shares at most one screen.
    func stop() async {
        guard case .running(let running) = stream else {
            return
        }
        stream = .stopped
        clearPreview()
        sharing.ended(stream: running.identity)
        do {
            try await running.stopCapture()
        } catch {
            Log.voip.debug("screen capture had already stopped")
        }
    }

    /// The stream's configuration for `filter`: its pixel size, at most 30 frames a second, the encoder's format and
    /// the pointer; it is the size the capture now runs at.
    private func configuration(for filter: SCContentFilter) -> SCStreamConfiguration {
        let content = geometry(filter)
        let configuration = SCStreamConfiguration()
        configuration.width = Self.pixels(Double(content.rect.width) * content.scale)
        configuration.height = Self.pixels(Double(content.rect.height) * content.scale)
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: Self.maximumFrameRate)
        configuration.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        configuration.showsCursor = true
        pixelSize = CGSize(width: configuration.width, height: configuration.height)
        return configuration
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
        if let renderer = preview?.sampleBufferRenderer, renderer.isReadyForMoreMediaData {
            renderer.enqueue(sampleBuffer)
        }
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

/// Where a filter's content lies and at what scale its points are captured.
struct ScreenContentGeometry: Sendable, Equatable {
    /// The content's rectangle in points.
    let rect: CGRect
    /// Pixels per point.
    let scale: Double

    init(rect: CGRect, scale: Double) {
        self.rect = rect
        self.scale = scale
    }

    /// The geometry ScreenCaptureKit reports for `filter`.
    init(of filter: SCContentFilter) {
        self.init(rect: filter.contentRect, scale: Double(filter.pointPixelScale))
    }
}

/// A screen capture stream: `SCStream` in the app, a recording double in the tests.
@MainActor
protocol ScreenCaptureStream: AnyObject {
    /// The identity the picker's observer names the stream by.
    var identity: ObjectIdentifier { get }
    /// Starts capturing.
    func startCapture() async throws
    /// Stops capturing.
    func stopCapture() async throws
    /// Captures `filter` with `configuration` from now on; a refusal is logged and the stream keeps what it captured.
    func update(_ filter: SCContentFilter, configuration: SCStreamConfiguration)
}

/// How the capturer makes its streams.
enum ScreenCaptureStreams {
    /// Makes the stream capturing a filter with a configuration, its frames and its stop going to the capturer.
    typealias Maker = @MainActor (SCContentFilter, SCStreamConfiguration, ScreenShareCapturer) throws -> any ScreenCaptureStream

    /// ScreenCaptureKit's stream, delivering its frames on the main queue.
    static let system: Maker = { filter, configuration, capturer in
        try SystemCaptureStream(SCStream(filter: filter, configuration: configuration, delegate: capturer), output: capturer)
    }
}

/// `SCStream` as a `ScreenCaptureStream`.
@MainActor
private final class SystemCaptureStream: ScreenCaptureStream {
    private let stream: SCStream

    /// A wrapper of `stream`, its frames going to `output` on the main queue.
    init(_ stream: SCStream, output: ScreenShareCapturer) throws {
        self.stream = stream
        try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: .main)
    }

    /// The stream's own identity, which the picker's observer and the stop callback name.
    var identity: ObjectIdentifier {
        ObjectIdentifier(stream)
    }

    /// Starts capturing.
    func startCapture() async throws {
        try await stream.startCapture()
    }

    /// Stops capturing.
    func stopCapture() async throws {
        try await stream.stopCapture()
    }

    func update(_ filter: SCContentFilter, configuration: SCStreamConfiguration) {
        stream.updateConfiguration(configuration) { error in
            if let error {
                Log.voip.notice("the shared content's size could not change: \(cases: error)")
            }
        }
        stream.updateContentFilter(filter) { error in
            if let error {
                Log.voip.notice("the shared content could not change: \(cases: error)")
            }
        }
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
        guard case .running(let current) = stream, current.identity == stopped else {
            return
        }
        stream = .stopped
        clearPreview()
        sharing.ended(stream: stopped)
        report(.screenShareStopped)
    }
}

/// The screen stream, while capturing.
private enum StreamState {
    /// Not capturing.
    case stopped
    /// Capturing through this stream.
    case running(any ScreenCaptureStream)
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
