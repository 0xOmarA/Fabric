internal import FabricCore
internal import Foundation
internal import WebRTC

/// A frame a remote video track delivered, as the call tests and the test host see it.
package struct ReceivedVideoFrame: Sendable, Equatable {
    /// Width in pixels.
    package let width: Int
    /// Height in pixels.
    package let height: Int
    /// The frame counter the picture shows, when the sender draws the frame-counter picture.
    package let counter: FrameCounterReading
}

/// A renderer that reads the frame-counter picture of every frame it receives (ES E7): the receiving half of
/// the synthetic-video check, which the aiortc call peer's frames pass through after a real VP8 or H.264 round
/// trip.
///
/// WebRTC calls `renderFrame` on its decoding thread; the probe converts the frame to I420 there, reads the
/// counter through the unsafe island and yields a `Sendable` value, so its only state is the continuation. The
/// engine finishes the stream when the session ends.
final class RemoteFrameProbe: NSObject, RTCVideoRenderer, Sendable {
    /// Where frames go.
    private let continuation: TrackedStream<ReceivedVideoFrame>.Continuation

    /// A probe yielding into `continuation`.
    init(continuation: TrackedStream<ReceivedVideoFrame>.Continuation) {
        self.continuation = continuation
    }

    /// Sizes are carried by each frame.
    func setSize(_ size: CGSize) {}

    /// Reads and yields one frame.
    func renderFrame(_ frame: RTCVideoFrame?) {
        guard let frame else {
            return
        }
        let reading = SyntheticFrameSource.reading(of: frame.buffer.toI420())
        continuation.yield(ReceivedVideoFrame(width: Int(frame.width), height: Int(frame.height), counter: reading))
    }

    /// Ends the stream.
    func finish() {
        continuation.finish()
    }
}
