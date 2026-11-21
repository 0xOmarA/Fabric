import AppKit
import CoreImage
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

/// GIFs play in the tile on a manual clock. Each test supplies window exposure independently of AppKit.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct AnimatedPictureTests {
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
            context = TileAnimationContext(time: time.timeSource, options: self.options, surroundings: .fixed(window: .visible))
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.borderless], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            box = MediaBoxView(frame: NSRect(x: 20, y: 20, width: 200, height: 150))
            box.tileAnimations = context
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
        let firstPixels = stage.box.drawnImage?.dataProvider?.data
        await stage.advance(99)
        let early = stage.frame
        await stage.advance(1)
        let second = stage.frame
        let secondPixels = stage.box.drawnImage?.dataProvider?.data
        await stage.advance(100)
        let third = stage.frame
        await stage.advance(100)
        let looped = stage.frame

        // Assert
        #expect(before == 0)
        #expect(early == 0, "a frame moved before its delay")
        #expect(second == 1)
        #expect(firstPixels.map { $0 as Data } != secondPixels.map { $0 as Data })
        #expect(third == 2)
        #expect(looped == 0)
        #expect(!stage.box.offersPlay)
        #expect(stage.box.showsImage)
        stage.end()
    }

    /// Off draws the first frame and Play. The first click starts a loop and the second returns to the first frame.
    @Test func manualPlaybackTogglesAtThePlayControl() async throws {
        // Arrange
        let stage = Stage(options: DisplayOptions(autoplay: .off))
        let animation = try await Self.animation(frames: 3)
        stage.show(animation)
        await stage.advance(500)
        let before = stage.box.drawnImage
        let offered = stage.box.offersPlay
        let decoded = await animation.frameDecodes

        // Act
        _ = stage.box.playButton.sendAction(stage.box.playButton.action, to: stage.box.playButton.target)
        await stage.time.settle()
        var frames: [Int?] = []
        for _ in 0..<4 {
            await stage.advance(100)
            frames.append(stage.frame)
        }
        let action = stage.box.playbackAction
        _ = stage.box.playButton.sendAction(stage.box.playButton.action, to: stage.box.playButton.target)
        await stage.advance(500)

        // Assert
        #expect(before === animation.first.image)
        #expect(decoded == 0)
        #expect(offered)
        #expect(frames == [1, 2, 0, 1])
        #expect(action == L10n.mediaTileStopAnimation())
        #expect(stage.box.offersPlay)
        #expect(stage.box.playbackAction == L10n.mediaTilePlay())
        #expect(stage.box.drawnImage === animation.first.image)
        stage.end()
    }

    /// Reduce Motion leaves GIF playback governed by the separate autoplay setting.
    @Test func reduceMotionDoesNotDisableAnimatedPictures() async throws {
        // Arrange
        let stage = Stage(options: DisplayOptions(motion: .reduced))
        let animation = try await Self.animation(frames: 3)
        stage.show(animation)
        await stage.time.settle()

        // Act
        await stage.advance(100)

        // Assert
        #expect(stage.frame == 1)
        #expect(stage.box.drawnImage !== animation.first.image)
        #expect(!stage.box.offersPlay)
        stage.end()
    }

    /// A covered window holds the picture on its frame. Exposed again, it continues
    /// from that frame.
    @Test func aCoveredWindowHoldsPlaybackUntilExposed() async throws {
        // Arrange
        let stage = Stage()
        let animation = try await Self.animation(frames: 4)
        stage.show(animation)
        await stage.advance(100)
        await stage.advance(100)

        // Act
        stage.context.surroundings = .fixed(window: .hidden)
        await stage.advance(1_000)
        let held = stage.frame
        let circleWhileHeld = stage.box.offersPlay
        stage.context.surroundings = .fixed(window: .visible)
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
        #expect(stage.box.drawnImage === animation.first.image)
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
        let decodes = await animation.frameDecodes

        // Assert
        #expect(decodes == 1)
        #expect(away == 1)
        #expect(decision == .hold)
        stage.window.close()
    }

    /// Scrolling a manually playing tile out of the clip view cancels playback. Scrolling back leaves Play available.
    @Test func aManualAnimationStopsAtTheViewportEdge() async throws {
        // Arrange
        let stage = Stage(options: DisplayOptions(autoplay: .off))
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 250, height: 180))
        let document = NSView(frame: NSRect(x: 0, y: 0, width: 250, height: 800))
        scroll.documentView = document
        scroll.contentView.postsBoundsChangedNotifications = true
        stage.window.contentView?.addSubview(scroll)
        document.addSubview(stage.box)
        scroll.contentView.scroll(to: .zero)
        let animation = try await Self.animation(frames: 5)
        stage.show(animation)
        let started = stage.box.togglePlayback()
        await stage.time.settle()
        await stage.advance(100)
        let decodes = await animation.frameDecodes

        // Act
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 500))
        await stage.advance(500)
        scroll.contentView.scroll(to: .zero)
        await stage.advance(200)

        // Assert
        #expect(started)
        #expect(decodes == 1)
        #expect(await animation.frameDecodes == decodes)
        #expect(stage.box.drawnImage === animation.first.image)
        #expect(stage.box.offersPlay)
        #expect(stage.box.playbackAction == L10n.mediaTilePlay())
        stage.end()
    }

    /// Twenty visible tiles advance independently in one viewport while retaining two decoded frames apiece.
    @Test func twentyVisibleAnimationsStayWithinTheDecodedPixelBudget() async throws {
        // Arrange
        let stage = Stage()
        let data = Self.gif(frames: 24, width: 192, height: 144)
        let target = try TargetPixels(192)
        var animations: [AnimatedImage] = []
        var boxes: [MediaBoxView] = []
        for index in 0..<20 {
            let decoding = try await ImageDecoder.decode(.data(data), target: target)
            guard case .animated(let decoded) = decoding else {
                throw AnimatedPictureFailure.notAnimated
            }
            let animation = try #require(AnimatedImage.open(decoded))
            let origin = NSPoint(x: (index % 5) * 65, y: (index / 5) * 49)
            let box = MediaBoxView(frame: NSRect(origin: origin, size: NSSize(width: 64, height: 48)))
            box.tileAnimations = stage.context
            stage.window.contentView?.addSubview(box)
            box.show(box: nil, shown: .animation(animation), name: "colour.gif")
            animations.append(animation)
            boxes.append(box)
        }
        await stage.time.settle()

        // Act
        let start = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
        var peak = 0
        for _ in 0..<20 {
            await stage.advance(100)
            var bytes = 0
            for animation in animations {
                bytes += await animation.bufferedBytes
            }
            peak = max(peak, bytes)
        }
        let cpu = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - start
        let frames = boxes.compactMap { $0.player?.frame }
        boxes.forEach { $0.removeFromSuperview() }
        stage.end()

        // Assert
        print("20 GIFs, 192×144, 400 advances: \(peak) peak retained pixel bytes, \(cpu) ns process CPU")
        #expect(frames == Array(repeating: 20, count: 20))
        #expect(peak > 0 && peak <= 4_423_680)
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
        window.timeline.tileAnimations = TileAnimationContext(time: time.timeSource, options: options, surroundings: .fixed(window: .visible))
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
    static func gif(frames: Int, width: Int = 64, height: Int = 48) -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.gif.identifier as CFString, frames, nil) else {
            return Data()
        }
        let context = CIContext()
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        for index in 0..<frames {
            let shade = CGFloat(index + 1) / CGFloat(frames + 1)
            let frame = CIImage(color: CIColor(red: shade, green: shade, blue: shade)).cropped(to: bounds)
            guard let image = context.createCGImage(frame, from: bounds) else {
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
