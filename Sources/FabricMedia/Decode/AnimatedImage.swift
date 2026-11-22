package import CoreGraphics
internal import FabricAPI
internal import Foundation
internal import ImageIO

/// An animated image whose frames are decoded on demand at display size (ES 1.5.4, MEDIA-11).
///
/// The actor keeps the first frame and the most recently requested frame. A player can also hold the previous
/// frame until it replaces the layer's contents. There is no lookahead decode.
///
/// ```swift
/// let next = await animation.frame(at: (index + 1) % animation.frameCount)
/// ```
package actor AnimatedImage {
    /// The first frame, shown while the animation does not play.
    package nonisolated let first: DecodedImage
    /// The number of frames.
    package nonisolated let frameCount: Int
    /// How long each frame stays on screen.
    package nonisolated let delays: [Duration]
    /// The frames' source; it never leaves the actor.
    private let source: CGImageSource
    /// The display size.
    private let target: TargetPixels
    /// The last nonzero frame decoded.
    private var buffer: [Int: CGImage] = [:]
    /// The gate shared with regular picture decodes in the account.
    private let gate: DecodeGate
    /// The number of nonzero frame decodes started, read by playback tests.
    package private(set) var frameDecodes = 0

    /// The maximum number of frames charged to the decoded image cache, including the displayed frame.
    static let bufferSize = 3
    /// The gate used when an animation is decoded outside an account repository.
    private static let standaloneGate = DecodeGate()
    /// Delays below this are shown as `slowDelay`, as browsers do for GIFs that ask for 0 or 10 ms.
    static let fastestDelay = Duration.milliseconds(20)
    /// The delay of a frame that asks for less than `fastestDelay` or states none.
    static let slowDelay = Duration.milliseconds(100)

    /// One bounded playback cycle for a viewer using AppKit to display the decoded frames.
    @concurrent
    package static func cycleDuration(of input: ImageInput) async -> Duration? {
        guard let source = try? ImageDecoder.makeSource(input) else { return nil }
        let count = CGImageSourceGetCount(source)
        guard count > 1, count <= ReceivedMediaBounds.animationFrames else { return nil }
        return delays(of: source, count: count).reduce(.zero, +)
    }

    /// The animation of `frames`; `nil` when its bytes no longer form an image source.
    package static func open(_ frames: AnimatedFrames) -> AnimatedImage? {
        open(frames, gate: standaloneGate)
    }

    /// The animation of these frames, using the same gate as the repository's still images.
    static func open(_ frames: AnimatedFrames, gate: DecodeGate) -> AnimatedImage? {
        guard let source = try? ImageDecoder.makeSource(frames.input, cache: false) else {
            return nil
        }
        return AnimatedImage(source: source, frames: frames, gate: gate)
    }

    /// The animation of `frames` over its own image source.
    private init(source: CGImageSource, frames: AnimatedFrames, gate: DecodeGate) {
        self.source = source
        first = frames.first
        frameCount = frames.frameCount
        target = frames.target
        delays = Self.delays(of: source, count: frames.frameCount)
        self.gate = gate
    }

    /// Frame `index` at display size. A cancelled player queued at the gate starts no decode.
    package func frame(at index: Int) async -> CGImage? {
        guard !Task.isCancelled, (0..<frameCount).contains(index) else {
            return nil
        }
        if index == 0 {
            return first.image
        }
        if let cached = buffer[index] {
            return cached
        }
        guard await gate.enter(.visible) == .admitted else {
            return nil
        }
        defer { gate.leave() }
        guard !Task.isCancelled else {
            return nil
        }
        if let cached = buffer[index] {
            return cached
        }
        frameDecodes += 1
        let decoded = ImageDecoder.frame(of: source, at: index, target: target)
        CGImageSourceRemoveCacheAtIndex(source, index)
        guard let image = decoded else {
            return nil
        }
        buffer = [index: image]
        return image
    }

    /// The byte count of the currently retained decoded pixels.
    package var bufferedBytes: Int {
        buffer.values.reduce(first.cost) { $0 + $1.bytesPerRow * $1.height }
    }

    /// The number of retained decoded frames, including the first frame.
    package var bufferedFrames: Int {
        buffer.count + 1
    }

    /// The delays of the first `count` frames of `source`.
    private static func delays(of source: CGImageSource, count: Int) -> [Duration] {
        (0..<count).map { delay(of: source, at: $0) }
    }

    /// The delay frame `index` asks for, from whichever format dictionary the source has.
    private static func delay(of source: CGImageSource, at index: Int) -> Duration {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] ?? [:]
        let formats: [(CFString, CFString, CFString)] = [
            (kCGImagePropertyGIFDictionary, kCGImagePropertyGIFUnclampedDelayTime, kCGImagePropertyGIFDelayTime),
            (kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGUnclampedDelayTime, kCGImagePropertyAPNGDelayTime),
            (kCGImagePropertyWebPDictionary, kCGImagePropertyWebPUnclampedDelayTime, kCGImagePropertyWebPDelayTime),
            (kCGImagePropertyHEICSDictionary, kCGImagePropertyHEICSUnclampedDelayTime, kCGImagePropertyHEICSDelayTime),
        ]
        let seconds = formats.lazy.compactMap { format -> Double? in
            guard let dictionary = properties[format.0] as? [CFString: Any] else {
                return nil
            }
            let unclamped = (dictionary[format.1] as? NSNumber)?.doubleValue
            return unclamped.flatMap { $0 > 0 ? $0 : nil } ?? (dictionary[format.2] as? NSNumber)?.doubleValue
        }.first
        guard let seconds, seconds.isFinite, seconds >= 0 else {
            return slowDelay
        }
        let delay = Duration.milliseconds(Int64((min(seconds, 60) * 1_000).rounded()))
        return delay < fastestDelay ? slowDelay : delay
    }
}

/// One animation equals only itself: the repository hands every row of a picture the same animation, and two decodes of
/// the same bytes are two animations.
extension AnimatedImage: Equatable {
    /// Whether `left` and `right` are one animation.
    package static func == (left: AnimatedImage, right: AnimatedImage) -> Bool {
        left === right
    }
}
