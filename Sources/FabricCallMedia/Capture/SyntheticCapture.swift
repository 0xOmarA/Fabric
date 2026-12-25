internal import FabricCore
internal import FabricVoIP
internal import Foundation
internal import os
internal import QuartzCore
internal import WebRTC

/// Synthetic call video for tests and the host (ES 1.6.5 `VideoCapture.synthetic`): 30 frames a second of the
/// frame-counter picture, fed into the session's video source like a camera would.
///
/// A tick loop on the engine's injected clock drives it, a main-actor tracked root of the time source's activity that
/// the capture owns (BB 6.4, 3.7), so the frames are made in the engine's domain, which owns the non-`Sendable`
/// source; drawing one 320 × 240 frame is a few hundred row fills in the unsafe island (`SyntheticFrameSource`). The
/// frames are due on the grid of `n / 30` s after `start()` and carry the reading they were due at as their timestamp,
/// so a test on a manual clock counts exactly the frames of the duration it advanced. A frame drawn late (a main-actor
/// stall, a machine sleep the continuous clock counted) is followed by the next grid point after the clock's reading,
/// not by a burst of the frames it missed, which would hold the main actor longer still. Each frame carries the next
/// counter, wrapping at 65,535, so the receiving side can tell which frames arrived. `stop()` cancels the loop, and a
/// frame is drawn only while the capture runs, so no frame is produced once the session released its capture.
@MainActor
final class SyntheticCapture {
    /// Frames per second.
    static let framesPerSecond = 30

    /// The time between two frames.
    static let frameInterval = Duration.seconds(1) / framesPerSecond

    /// The source the frames go to.
    private let source: RTCVideoSource
    /// The clock the frames are timed and stamped on and the activity the loop is counted in.
    private let time: TimeSource
    /// The capturer WebRTC expects as the frames' origin.
    private let capturer: RTCVideoCapturer
    /// The loop while running.
    private var timer: TimerState = .stopped
    /// The counter of the next frame.
    private var nextCounter: UInt16 = 0
    /// Frames handed to the source so far.
    private(set) var framesProduced = 0
    /// What the frames show.
    let pattern: SyntheticPattern
    /// The self view's picture of what is sent: each frame drawn becomes its contents, so a test copy's self tile shows
    /// the stand-in camera as a camera's preview layer shows the camera (A76).
    let previewLayer = SyntheticCapture.makePreviewLayer()

    /// The self view's layer: the frame filling it, on black, since the drawn frame's alpha is its grey and its dark
    /// cells read dark on black, as the receiving side shows them.
    private nonisolated static func makePreviewLayer() -> CALayer {
        let preview = CALayer()
        preview.contentsGravity = .resizeAspectFill
        preview.backgroundColor = CGColor(gray: 0, alpha: 1)
        return preview
    }

    /// A capture feeding `source`, timed on `time`.
    init(source: RTCVideoSource, time: TimeSource, pattern: SyntheticPattern = .frameCounter) {
        self.source = source
        self.time = time
        self.pattern = pattern
        if pattern == .sharedScreen { previewLayer.contentsGravity = .resizeAspect }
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
        let clock = OpenedClock.continuous(of: time)
        let task = time.activity.root("callMedia.syntheticFrames") { [self] in
            await self.produceFrames(on: clock)
        }
        timer = .running(task)
    }

    /// Draws a frame at each point `n / 30` s of `clock` after now, from now until the loop is cancelled (`stop()`,
    /// which the session's release calls); a frame drawn late is followed by the next point after the clock's reading,
    /// not by the frames it missed (`TickGrid`).
    private func produceFrames(on clock: OpenedClock) async {
        let grid = TickGrid(interval: Self.frameInterval)
        var due = clock.now
        while true {
            do {
                try await clock.sleep(until: due)
            } catch {
                return
            }
            produceFrame(at: due)
            due = grid.deadline(after: due, now: clock.now)
        }
    }

    /// Stops producing frames.
    func stop() {
        guard case .running(let task) = timer else {
            return
        }
        task.cancel()
        timer = .stopped
    }

    /// Draws the next frame, stamped with the clock reading `due` it was due at, and hands it to the source.
    private func produceFrame(at due: ClockReading) {
        guard case .running = timer else {
            return
        }
        let counter = nextCounter
        nextCounter = counter &+ 1
        let buffer: CVPixelBuffer
        do {
            buffer = switch pattern {
            case .frameCounter: try SyntheticFrameSource.pixelBuffer(counter: counter, size: .synthetic)
            case .sharedScreen: try SyntheticFrameSource.pixelBuffer(counter: counter, size: .sharedScreen, field: .bright)
            }
        } catch {
            Log.voip.error("synthetic frame not drawn: \(cases: error)")
            return
        }
        let timestamp = Int64(clamping: due.sinceOrigin.attoseconds / 1_000_000_000)
        let frame = RTCVideoFrame(buffer: RTCCVPixelBuffer(pixelBuffer: buffer), rotation: ._0, timeStampNs: timestamp)
        source.capturer(capturer, didCapture: frame)
        // A layer draws a picture, not a pixel buffer: the frame becomes one for the self view.
        if let picture = SyntheticFrameSource.picture(of: buffer) {
            previewLayer.contents = picture
        }
        framesProduced += 1
    }
}

/// The frame loop, while running.
private enum TimerState {
    /// No loop.
    case stopped
    /// The running loop.
    case running(Task<Void, Never>)
}
