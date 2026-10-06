internal import FabricCore
internal import Foundation
internal import os
internal import WebRTC

/// Synthetic call video for tests and the host (ES 1.6.5 `VideoCapture.synthetic`): 30 frames a second of the
/// frame-counter picture, fed into the session's video source like a camera would.
///
/// A dispatch timer on the main queue drives it, so the frames are made in the engine's domain, which owns the
/// non-`Sendable` source; drawing one 320 × 240 frame is a few hundred row fills in the unsafe island
/// (`SyntheticFrameSource`). Each frame carries the next counter, wrapping at 65,535, so the receiving side can
/// tell which frames arrived. `stop()` cancels the timer; a cancelled main-queue timer runs no handler after it,
/// so no frame is produced once the session released its capture.
@MainActor
final class SyntheticCapture {
    /// Frames per second.
    static let framesPerSecond = 30

    /// The source the frames go to.
    private let source: RTCVideoSource
    /// The capturer WebRTC expects as the frames' origin.
    private let capturer: RTCVideoCapturer
    /// The timer while running.
    private var timer: TimerState = .stopped
    /// The counter of the next frame.
    private var nextCounter: UInt16 = 0
    /// Frames handed to the source so far.
    private(set) var framesProduced = 0

    /// A capture feeding `source`.
    init(source: RTCVideoSource) {
        self.source = source
        capturer = RTCVideoCapturer(delegate: source)
    }

    /// Whether frames are being produced.
    var isRunning: Bool {
        switch timer {
        case .stopped: false
        case .running: true
        }
    }

    /// Starts producing frames, the first at once.
    func start() {
        guard case .stopped = timer else {
            return
        }
        let source = DispatchSource.makeTimerSource(queue: .main)
        source.schedule(deadline: .now(), repeating: .nanoseconds(1_000_000_000 / Self.framesPerSecond))
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.produceFrame()
            }
        }
        source.resume()
        timer = .running(source)
    }

    /// Stops producing frames.
    func stop() {
        guard case .running(let source) = timer else {
            return
        }
        source.cancel()
        timer = .stopped
    }

    /// Draws the next frame and hands it to the source.
    private func produceFrame() {
        guard case .running = timer else {
            return
        }
        let counter = nextCounter
        nextCounter = counter &+ 1
        let buffer: CVPixelBuffer
        do {
            buffer = try SyntheticFrameSource.pixelBuffer(counter: counter, size: .synthetic)
        } catch {
            Log.voip.error("synthetic frame not drawn: \(String(describing: error), privacy: .public)")
            return
        }
        let timestamp = Int64(clamping: DispatchTime.now().uptimeNanoseconds)
        let frame = RTCVideoFrame(buffer: RTCCVPixelBuffer(pixelBuffer: buffer), rotation: ._0, timeStampNs: timestamp)
        source.capturer(capturer, didCapture: frame)
        framesProduced += 1
    }
}

/// The frame timer, while running.
private enum TimerState {
    /// No timer.
    case stopped
    /// The running timer.
    case running(any DispatchSourceTimer)
}
