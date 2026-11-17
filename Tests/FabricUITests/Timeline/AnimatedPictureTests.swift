import AppKit
import FabricAPI
import FabricCore
import FabricMedia
import FabricPresentation
import FabricProtocol
import FabricStore
import FabricStrings
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import FabricUI

/// An animated picture in a row moves (DESIGN C42, ES 1.5.4, the lead's order of 2026-11-17: "play by themselves unless
/// the setting is off, follow Reduce Motion; off, the first frame and a play button"). Each frame shows for its delay
/// while the window is key, the app active and the tile on screen; either setting keeps it on its first frame with the
/// play circle, which plays it once; a window that is not key holds it on its frame and it goes on from there.
///
/// The tile's frames are timed on a manual clock, so a frame advances exactly when the test moves the clock by its delay,
/// and the window's focus is the test's word.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct AnimatedPictureTests {
    /// The setting that keeps an animation still.
    enum StillSetting: String, CaseIterable, Sendable, CustomStringConvertible {
        /// Auto-play animated images off.
        case autoplayOff
        /// Reduce Motion on.
        case reduceMotion

        /// The display options with this setting.
        var options: DisplayOptions {
            switch self {
            case .autoplayOff: DisplayOptions(autoplay: .off)
            case .reduceMotion: DisplayOptions(motion: .reduced)
            }
        }

        /// The name in results.
        var description: String { rawValue }
    }

    /// A box in a window of its own, playing on a manual clock with `options`, its window key and the app active.
    @MainActor
    struct Stage {
        /// The clocks.
        let time: ManualTimeSource
        /// The options, which a test may change.
        let options: DisplayOptionsSource
        /// The context.
        let context: TileAnimationContext
        /// The window.
        let window: NSWindow
        /// The box.
        let box: MediaBoxView

        /// A stage with `options`.
        init(options: DisplayOptions = .standard) {
            time = ManualTimeSource()
            self.options = .fixed(options)
            context = TileAnimationContext(time: time.timeSource, options: self.options, surroundings: .fixed(window: .key, app: .active))
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.borderless], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            box = MediaBoxView(frame: NSRect(x: 20, y: 20, width: 200, height: 150))
            box.animations = context
            window.contentView?.addSubview(box)
        }

        /// Shows `animation` in the box.
        func show(_ animation: AnimatedImage) {
            box.show(box: nil, shown: .animation(animation), name: "dance.gif")
        }

        /// Moves the clock by `milliseconds` and waits for every frame it brings.
        func advance(_ milliseconds: Int64) async {
            await time.advance(by: .milliseconds(milliseconds))
            await time.settle()
        }

        /// The index of the frame shown.
        var frame: Int? {
            box.player?.frame
        }

        /// Ends the stage.
        func end() {
            box.removeFromSuperview()
            window.close()
        }
    }

    /// With both settings as a Mac ships them, the picture moves to its next frame after each frame's delay, and loops; no
    /// play circle shows.
    @Test func anAnimatedPictureMovesFrameByFrameAndLoops() async throws {
        // Arrange
        let stage = Stage()
        let animation = try await Self.animation(frames: 3)

        // Act
        stage.show(animation)
        await stage.time.settle()
        let before = stage.frame
        await stage.advance(99)
        let early = stage.frame
        await stage.advance(1)
        let second = stage.frame
        await stage.advance(100)
        let third = stage.frame
        await stage.advance(100)
        let looped = stage.frame

        // Assert
        #expect(before == 0)
        #expect(early == 0, "a frame moved before its delay")
        #expect(second == 1)
        #expect(third == 2)
        #expect(looped == 0)
        #expect(!stage.box.offersPlay)
        #expect(stage.box.showsImage)
        stage.end()
    }

    /// Either setting keeps the picture on its first frame with the play circle; a press plays it once through to its first
    /// frame, and the circle is back.
    @Test(arguments: StillSetting.allCases)
    func aSettingKeepsItStillAndThePlayCirclePlaysItOnce(_ setting: StillSetting) async throws {
        // Arrange
        let stage = Stage(options: setting.options)
        let animation = try await Self.animation(frames: 3)
        stage.show(animation)
        await stage.advance(500)
        let stillFrame = stage.frame
        let circleBefore = stage.box.offersPlay

        // Act
        _ = stage.box.playButton.sendAction(stage.box.playButton.action, to: stage.box.playButton.target)
        let circleWhilePlaying = stage.box.offersPlay
        var frames: [Int?] = []
        for _ in 0..<5 {
            await stage.advance(100)
            frames.append(stage.frame)
        }

        // Assert
        #expect(stillFrame == 0)
        #expect(circleBefore)
        #expect(!circleWhilePlaying)
        #expect(frames == [1, 2, 0, 0, 0], "the frames after one press were \(frames)")
        #expect(stage.box.offersPlay, "the play circle did not come back")
        stage.end()
    }

    /// A window that stops being key holds the picture on the frame it shows, with nothing over it; key again, it goes on
    /// from that frame.
    @Test func aWindowThatIsNotKeyHoldsTheFrameAndItGoesOnFromThere() async throws {
        // Arrange
        let stage = Stage()
        let animation = try await Self.animation(frames: 4)
        stage.show(animation)
        await stage.advance(100)
        await stage.advance(100)

        // Act
        stage.context.surroundings = .fixed(window: .notKey, app: .active)
        await stage.advance(1_000)
        let held = stage.frame
        let circleWhileHeld = stage.box.offersPlay
        stage.context.surroundings = .fixed(window: .key, app: .active)
        await stage.advance(100)
        let resumed = stage.frame

        // Assert
        #expect(held == 2)
        #expect(!circleWhileHeld, "a held picture shows the play circle")
        #expect(resumed == 3)
        stage.end()
    }

    /// Turning a setting on while the picture plays brings it back to its first frame with the play circle.
    @Test func aSettingTurnedOnWhileItPlaysStillsItOnItsFirstFrame() async throws {
        // Arrange
        let stage = Stage()
        let animation = try await Self.animation(frames: 4)
        stage.show(animation)
        await stage.advance(100)
        await stage.advance(100)
        let playing = stage.frame

        // Act
        stage.options.set(DisplayOptions(autoplay: .off))
        await stage.advance(300)

        // Assert
        #expect(playing == 2)
        #expect(stage.frame == 0)
        #expect(stage.box.offersPlay)
        #expect(stage.box.layer?.contents.map { $0 as AnyObject } === animation.first.image as AnyObject)
        stage.end()
    }

    /// A tile out of its window holds its frame and advances none.
    @Test func aTileOutOfItsWindowAdvancesNoFrame() async throws {
        // Arrange
        let stage = Stage()
        let animation = try await Self.animation(frames: 4)
        stage.show(animation)
        await stage.advance(100)

        // Act
        stage.box.removeFromSuperview()
        await stage.advance(1_000)
        let away = stage.frame
        let decision = stage.box.player?.decision

        // Assert
        #expect(away == 1)
        #expect(decision == .hold)
        stage.window.close()
    }

    /// A picture that may move asks the server for an animated thumbnail (`animated=true`); a still kind, or one the sender
    /// marked `is_animated: false`, asks for a still one; the sender's `is_animated: true` asks for an animated one whatever
    /// the type.
    @Test func aPictureThatMayMoveAsksTheServerForAnAnimatedThumbnail() throws {
        // Arrange
        func animation(_ type: String?, isAnimated: Bool? = nil) throws -> ThumbnailAnimation? {
            let declared: DeclaredMimeType = try type.map { DeclaredMimeType.hint(try MIMEType($0)) } ?? .absent
            let media = try ImageLoadingRig.item(
                MediaMessage(
                    url: ImageLoadingRig.uri("dance"),
                    info: MediaInfo(size: ImageLoadingRig.size(64, 48), mimeType: declared, isAnimated: isAnimated)))
            let first = TimelineImageSources.sources(of: media, pixels: try TargetPixels(400), automaticLimit: 5 << 20).first
            guard case .serverThumbnail(_, let animation)? = first?.key.variant else {
                return nil
            }
            return animation
        }

        // Act
        let gif = try animation("image/gif")
        let webp = try animation("image/WebP")
        let jpeg = try animation("image/jpeg")
        let none = try animation(nil)
        let markedStill = try animation("image/gif", isAnimated: false)
        let markedMoving = try animation("image/jpeg", isAnimated: true)

        // Assert
        #expect(gif == .animatedIfAvailable)
        #expect(webp == .animatedIfAvailable)
        #expect(jpeg == .still)
        #expect(none == .still)
        #expect(markedStill == .still)
        #expect(markedMoving == .animatedIfAvailable)
    }

    /// The repository's animation reaches the row as an animation, never as its first frame alone.
    @Test func anAnimationFromTheRepositoryReachesTheTileWhole() async throws {
        // Arrange
        let animation = try await Self.animation(frames: 2)

        // Act
        let step = TimelineImageSources.step(.ready(.animated(animation)), last: true)

        // Assert
        #expect(step == .show(.animation(animation)))
    }

    /// In the timeline, a row's animated picture plays on the controller's context; kept still by a setting, the row offers
    /// Play to VoiceOver and Return on the selected message plays it, where Return otherwise opens the picture.
    @Test func aRowsAnimatedPictureKeptStillPlaysFromVoiceOverAndReturn() async throws {
        // Arrange
        let time = ManualTimeSource()
        let options = DisplayOptionsSource.fixed(DisplayOptions(autoplay: .off))
        let media = TimelineMediaInterestTests.RecordingMedia()
        let store = try await ListsStore.make(named: "animated-row")
        try await store.join(Self.room, name: "Moving", members: [ListsStore.alice])
        try await store.sync(Self.messages())
        let window = TimelineWindow(store: store, media: TimelineMediaInterest(source: media))
        window.timeline.animations = TileAnimationContext(time: time.timeSource, options: options, surroundings: .fixed(window: .key, app: .active))
        _ = await window.show(Self.room)
        window.layout()
        let id = TimelineRowID.item(.event(try EventId("$dance")))
        let deliver = try #require(media.deliveries[id])
        let animation = try await Self.animation(frames: 3)

        // Act
        deliver(.animation(animation))
        let row = try #require(PictureTileTests.row("$dance", in: window))
        await time.settle()
        let play = row.accessibilityCustomActions()?.first { $0.name == L10n.mediaTilePlay() }
        let circle = row.mediaBox.offersPlay
        let index = try #require(window.timeline.displayed.firstIndex { $0.id == id })
        window.timeline.table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        let handled = window.timeline.selectionKey(.return)
        await time.advance(by: .milliseconds(100))
        await time.settle()
        let afterReturn = row.mediaBox.player?.frame

        // Assert
        #expect(play != nil, "the row offers no Play action")
        #expect(circle)
        #expect(handled)
        #expect(afterReturn == 1)
        #expect(row.mediaBox.player?.animation === animation)
        window.close()
        await store.release()
    }

    /// The room.
    static let room = try! RoomId("!moving:example.org")

    /// Alice's animated picture.
    static func messages() -> [ListsMessage] {
        [
            ListsMessage(
                "$dance", in: room, from: ListsStore.alice, type: "m.room.message",
                content: #"{"msgtype":"m.image","body":"dance.gif","url":"mxc://example.org/dance","info":{"w":64,"h":48,"size":3000,"mimetype":"image/gif"}}"#,
                at: 1_700_000_100_000)
        ]
    }

    /// An animation of `frames` frames of 64 × 48, each shown for 100 ms, as the repository decodes it for a tile.
    static func animation(frames: Int) async throws -> AnimatedImage {
        let decoding = try await ImageDecoder.decode(.data(gif(frames: frames)), target: try TargetPixels(64))
        guard case .animated(let decoded) = decoding, let animation = AnimatedImage.open(decoded) else {
            throw AnimatedPictureFailure.notAnimated
        }
        return animation
    }

    /// A GIF of `frames` frames, each a different grey, each shown for 0.1 s.
    static func gif(frames: Int) -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.gif.identifier as CFString, frames, nil) else {
            return Data()
        }
        for index in 0..<frames {
            guard
                let context = CGContext(
                    data: nil, width: 64, height: 48, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else {
                return Data()
            }
            let shade = CGFloat(index + 1) / CGFloat(frames + 1)
            context.setFillColor(CGColor(red: shade, green: shade, blue: shade, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 64, height: 48))
            guard let image = context.makeImage() else {
                return Data()
            }
            let properties: [CFString: Any] = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1]]
            CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        }
        CGImageDestinationFinalize(destination)
        return data as Data
    }
}

/// Why a test animation could not be made.
enum AnimatedPictureFailure: Error {
    /// The GIF decoded as a still picture.
    case notAnimated
}
