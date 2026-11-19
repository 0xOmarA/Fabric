import CoreGraphics
import FabricAPI
import FabricCore
import FabricMedia
import FabricProtocol
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// ImageIO decoding at display size, animation and the decode gate (ES 1.5.4). The oracle is ImageIO itself
/// (generated corpora, ES 4.1).
struct ImageDecodingTests {
    /// A JPEG four times larger than the target on each side (1600 × 1200 for 400 px) is decoded with its longer
    /// side at the target, never at full resolution.
    @Test func largeJPEGIsDecodedAtTargetSize() async throws {
        // Arrange
        let jpeg = ImageFixtures.jpeg(width: 1_600, height: 1_200)

        // Act
        let decoding = try await ImageDecoder.decode(.data(jpeg), target: try TargetPixels(400))

        // Assert
        guard case .still(let image) = decoding else {
            Issue.record("expected a still image")
            return
        }
        #expect(image.pixelSize == (try PixelSize(width: 400, height: 300)))
    }

    /// The EXIF orientation is applied: a 200 × 100 image tagged "rotate 90°" decodes as 100 × 200.
    @Test func exifOrientationIsAppliedWhileDecoding() async throws {
        // Arrange
        let jpeg = ImageFixtures.jpeg(width: 200, height: 100, orientation: 6)

        // Act
        let decoding = try await ImageDecoder.decode(.data(jpeg), target: try TargetPixels(200))

        // Assert
        guard case .still(let image) = decoding else {
            Issue.record("expected a still image")
            return
        }
        #expect(image.pixelSize == (try PixelSize(width: 100, height: 200)))
    }

    /// A 20,000 × 10,001 image (just above 200 megapixels, a few kilobytes on disk) is refused before any
    /// pixel is decoded.
    @Test func imageAboveTwoHundredMegapixelsIsRefused() async throws {
        // Arrange
        let bomb = try ImageFixtures.pngBomb(width: 20_000, height: 10_001)
        let target = try TargetPixels(400)

        // Act
        let result = await Result { () async throws(MediaFailure) in try await ImageDecoder.decode(.data(bomb), target: target) }

        // Assert
        #expect(throws: MediaFailure.tooManyPixels) { try result.get() }
    }

    /// Bytes ImageIO does not recognise fail as unsupported, whatever an event would have declared.
    @Test func unrecognisedBytesFailAsUnsupportedFormat() async throws {
        // Arrange
        let bytes = Data("just some words, no image signature".utf8)
        let target = try TargetPixels(400)

        // Act
        let result = await Result { () async throws(MediaFailure) in try await ImageDecoder.decode(.data(bytes), target: target) }

        // Assert
        #expect(throws: MediaFailure.unsupportedFormat(.unrecognized)) { try result.get() }
    }

    /// A cached file that is gone fails as storage, which is retried, rather than as an unsupported format.
    @Test(.scratchDirectory) func missingFileFailsAsStorageRatherThanFormat() async throws {
        // Arrange
        let missing = try TestScratch.newFolder(named: "missing").appending(path: "absent.jpg")
        let target = try TargetPixels(400)

        // Act
        let result = await Result { () async throws(MediaFailure) in try await ImageDecoder.decode(.file(missing), target: target) }

        // Assert
        #expect(throws: MediaFailure.storage(.io)) { try result.get() }
    }

    /// An animated GIF is decided after decoding: its first frame at display size, every frame on demand with
    /// at most three buffered, and its delays.
    @Test func animatedGIFDecodesFramesOnDemandWithThreeBuffered() async throws {
        // Arrange
        let gif = ImageFixtures.gif(frames: 6, width: 120, height: 60)
        let decoding = try await ImageDecoder.decode(.data(gif), target: try TargetPixels(60))
        guard case .animated(let frames) = decoding, let animation = AnimatedImage.open(frames) else {
            Issue.record("expected an animation")
            return
        }

        // Act
        let fourth = await animation.frame(at: 3)
        let buffered = await animation.bufferedFrames
        let outside = await animation.frame(at: 6)

        // Assert
        #expect(animation.frameCount == 6)
        #expect(animation.first.pixelSize == (try PixelSize(width: 60, height: 30)))
        #expect(fourth.map { [$0.width, $0.height] } == [60, 30])
        #expect(buffered == 3)
        #expect(outside == nil)
        #expect(animation.delays == Array(repeating: .milliseconds(100), count: 6))
    }

    /// An animation plays only with autoplay on, Reduce Motion off, the cell visible, its window key and the app active;
    /// either setting keeps it still on its first frame whatever else holds, and any other combination holds it on its
    /// frame (MEDIA-11, DESIGN C42). Once the person asked, the settings no longer keep it still.
    @Test(arguments: AutoplaySetting.allCases, MotionPreference.allCases)
    func animationPolicyHonoursAutoplayAndReduceMotion(_ autoplay: AutoplaySetting, _ motion: MotionPreference) {
        // Arrange
        let combinations = CellVisibility.allCases.flatMap { visibility in
            WindowFocus.allCases.flatMap { window in
                AppActivity.allCases.map { app in
                    AnimationConditions(autoplay: autoplay, motion: motion, visibility: visibility, window: window, app: app)
                }
            }
        }
        let open = AnimationConditions(autoplay: autoplay, motion: motion, visibility: .visible, window: .key, app: .active)

        // Act
        let playing = combinations.filter { AnimationPolicy.decide($0) == .play }
        let still = combinations.filter { AnimationPolicy.decide($0) == .still }
        let askedPlaying = combinations.filter { AnimationPolicy.decideAsked($0) == .play }

        // Assert
        let settingsAllow = autoplay == .on && motion == .full
        #expect(playing == (settingsAllow ? [open] : []))
        #expect(still == (settingsAllow ? [] : combinations))
        #expect(askedPlaying == [open])
        #expect(combinations.filter { $0 != open }.allSatisfy { AnimationPolicy.decideAsked($0) == .hold })
    }

    /// The gate admits four decodes at once and then the waiting one with the highest priority, the most
    /// recent among equals. Each waiter parks as a tracked wait, so the activity is quiescent exactly when it waits
    /// at the gate, and each `leave()` makes it busy again until its decode is admitted.
    @Test
    func decodeGateAdmitsFourThenHighestPriorityMostRecentFirst() async {
        // Arrange
        let gate = DecodeGate()
        for _ in 0..<4 {
            _ = await gate.enter(.visible)
        }
        let recorder = OrderRecorder()
        let activity = Activity.tracked()
        let waiters = [("prefetch", RequestPriority.prefetch), ("visible-old", .visible), ("visible-new", .visible)]
        var waitingAfterEachArrival: [Int] = []
        var admittedAfterEachLeave: [[String]] = []

        // Act
        await withTrackedDiscardingTaskGroup(in: activity) { group in
            for waiter in waiters {
                group.addTask("decode.\(waiter.0)") {
                    if await gate.enter(waiter.1) == .admitted {
                        recorder.append(waiter.0)
                    }
                }
                await activity.quiescent()
                waitingAfterEachArrival.append(gate.waiting)
            }
            for _ in 1...3 {
                gate.leave()
                await activity.quiescent()
                admittedAfterEachLeave.append(recorder.labels)
            }
        }

        // Assert
        #expect(waitingAfterEachArrival == [1, 2, 3])
        #expect(admittedAfterEachLeave == [["visible-new"], ["visible-new", "visible-old"], ["visible-new", "visible-old", "prefetch"]])
        #expect(gate.running == 4)
    }
}

/// The decoding bounds of `ReceivedMediaBounds` (hostile-input audit B5, C11): a picture whose properties state no size
/// is not decoded, an animation of more than 1,000 frames is a still whose other frames are never read, and Copy Image's
/// decode holds at most its pixel limit and refuses a picture past the decode cap before allocating it.
struct DecodingBoundsTests {
    /// A PDF page decodes in ImageIO but states no pixel size, so the cap cannot be checked: it is refused as a format,
    /// for display and for Copy Image.
    @Test func aPictureThatStatesNoSizeIsNotDecoded() async throws {
        // Arrange
        let pdf = ImageFixtures.pdf()
        let target = try TargetPixels(400)

        // Act
        let shown = await Result { () async throws(MediaFailure) in try await ImageDecoder.decode(.data(pdf), target: target) }
        let copied = await Result { () async throws(MediaFailure) in try await ImageDecoder.decodeOriginal(.data(pdf)) }

        // Assert
        #expect(throws: MediaFailure.unsupportedFormat(.uniformType("com.adobe.pdf"))) { try shown.get() }
        #expect(throws: MediaFailure.unsupportedFormat(.uniformType("com.adobe.pdf"))) { try copied.get() }
    }

    /// A 2.3 MB GIF of 100,000 frames (whose frame properties take seconds to read when an animation opens) decodes as
    /// its first frame, still, as one of 1,001 frames does; one of 1,000 frames still animates.
    @Test func anAnimationOfTooManyFramesIsShownStill() async throws {
        // Arrange
        let target = try TargetPixels(16)
        let counts = [100_000, ReceivedMediaBounds.animationFrames + 1, ReceivedMediaBounds.animationFrames]

        // Act
        var animated: [Int?] = []
        for count in counts {
            switch try await ImageDecoder.decode(.data(ImageFixtures.tinyGIF(frames: count)), target: target) {
            case .still: animated.append(nil)
            case .animated(let frames): animated.append(frames.frameCount)
            }
        }

        // Assert
        #expect(animated == [nil, nil, 1_000])
    }

    /// Copy Image's decode: a 64 × 48 PNG whole, the same PNG with a 768-pixel limit at 32 × 24, and a PNG whose header
    /// states 20,000 × 10,001 pixels refused before any pixel is decoded.
    @Test func copyDecodesAtMostItsPixelLimitAndRefusesAPictureOverTheCap() async throws {
        // Arrange
        let png = ImageFixtures.png(width: 64, height: 48)
        let bomb = try ImageFixtures.pngBomb(width: 20_000, height: 10_001)

        // Act
        let whole = try await ImageDecoder.decodeOriginal(.data(png))
        let scaled = try await ImageDecoder.decodeOriginal(.data(png), pixelLimit: 768)
        let refused = await Result { () async throws(MediaFailure) in try await ImageDecoder.decodeOriginal(.data(bomb)) }

        // Assert
        #expect((whole.width, whole.height) == (64, 48))
        #expect((scaled.width, scaled.height) == (32, 24))
        #expect(throws: MediaFailure.tooManyPixels) { try refused.get() }
    }
}
