import AppKit
import FabricCore
import FabricUI
import FabricVoIP
import Testing

/// The call window's two sizes, its hidden controls and its announcements (DESIGN.md 3.25.4, 3.25.5): Slack's large
/// huddle window and its mini window, the size button between them, the stage filling the window while the large
/// window's controls are hidden, and each failure text spoken once.
@MainActor
@Suite
struct CallWindowSizeTests {
    /// Every negotiated control offered and enabled.
    static let offered = NegotiatedControls(hold: .enabled, camera: .enabled, sharing: .enabled)

    /// A call window over `facts` announcing through `poster`.
    private func makeWindow(_ facts: CallFacts, poster: any AccessibilityPosting = RecordingPoster()) -> CallWindowController {
        let controller = CallViewController(
            content: CallWindowContent(facts), actions: RecordingActions(), surfaces: QuietSurfaces(),
            deviceMenu: CallDeviceMenu(listing: FixedCameras(list: []), choice: CallDeviceChoice()), menus: RecordingMenus(), labels: UserIdLabels(),
            poster: poster)
        return CallWindowController(room: facts.room, callViewController: controller) { _ in }
    }

    /// A video call opens Slack's large window, 960 x 600 pt with the microphone's and the camera's chevron segments; the
    /// title's size button switches it to the 388 x 270 pt small window of 40 pt rounded squares with the same 64 pt
    /// splits (Slack's current mini window, `huddles/031`), and back; a voice call opens the small window. The size button draws Slack's landscape size glyph, its ink 20 pt wide centred 32 pt from the large
    /// window's trailing edge (`huddles/013`) and 17 pt wide centred 31 pt in from the small window's (`huddles/037`).
    @Test func sizeButtonSwitchesBetweenTheLargeAndTheSmallWindow() throws {
        // Arrange
        let video = makeWindow(.test(.connected(.good), streams: CallMediaFacts(negotiated: Self.offered, cameraTrack: true)))
        let voice = makeWindow(.test(.connected(.good), media: .voice, streams: CallMediaFacts(negotiated: Self.offered)))
        let controller = video.callViewController
        let content = { (window: CallWindowController) in window.window?.contentView?.frame.size }

        // Act
        let large = (size: controller.windowSize, frame: content(video), widths: controller.drawnRow.map(\.frame.width))
        let largeGlyph = (ink: GlyphInk.size(of: controller.sizeButton.image), centre: 960 - controller.sizeButton.frame.midX)
        controller.sizeButton.performClick(nil)
        let small = (size: controller.windowSize, frame: content(video), widths: controller.drawnRow.dropLast().map(\.frame.width))
        controller.view.layoutSubtreeIfNeeded()
        let smallGlyph = (ink: GlyphInk.size(of: controller.sizeButton.image), centre: 388 - controller.sizeButton.frame.midX)
        controller.sizeButton.performClick(nil)
        let back = (size: controller.windowSize, frame: content(video))

        // Assert
        #expect(large.size == .large && large.frame == CallWindowLayout.videoSize)
        #expect(large.widths.prefix(4) == [77, 77, 47, 47])
        #expect(small.size == .small && small.frame == CallWindowLayout.audioSize)
        #expect(small.widths == [64, 64, 40, 40])
        #expect(back.size == .large && back.frame == CallWindowLayout.videoSize)
        #expect(voice.callViewController.windowSize == .small && content(voice) == CallWindowLayout.audioSize)
        #expect(abs(largeGlyph.ink.width - 20) <= 1 && largeGlyph.ink.width > largeGlyph.ink.height && largeGlyph.centre == 32, "\(largeGlyph)")
        #expect(abs(smallGlyph.ink.width - 17) <= 1 && smallGlyph.ink.width > smallGlyph.ink.height && smallGlyph.centre == 31, "\(smallGlyph)")
    }

    /// The small window has one size and so no resizable edges: `.resizable` is off, so no resize cursor shows on edges
    /// that resize nothing; the size button's large window is resizable again with no largest size, and the small window
    /// it switches back to drops the style once more.
    @Test func smallWindowHasOneSizeAndNoResizableEdges() throws {
        // Arrange
        let voice = makeWindow(.test(.connected(.good), media: .voice, streams: CallMediaFacts(negotiated: Self.offered)))
        let panel = try #require(voice.window)
        let controller = voice.callViewController

        // Act
        let small = (resizable: panel.styleMask.contains(.resizable), minimum: panel.contentMinSize, maximum: panel.contentMaxSize)
        controller.sizeButton.performClick(nil)
        let large = (
            size: controller.windowSize, resizable: panel.styleMask.contains(.resizable), content: panel.contentView?.frame.size, maximum: panel.contentMaxSize
        )
        controller.sizeButton.performClick(nil)
        let back = (size: controller.windowSize, resizable: panel.styleMask.contains(.resizable))

        // Assert
        #expect(!small.resizable)
        #expect(small.minimum == CallWindowLayout.audioSize && small.maximum == CallWindowLayout.audioSize)
        #expect(large.size == .large && large.resizable && large.content == CallWindowLayout.videoSize)
        #expect(large.maximum.width > 10_000 && large.maximum.height > 10_000)
        #expect(back.size == .small && !back.resizable)
    }

    /// While the large window's controls are hidden its bands go with them and the stage fills the window, as Slack never
    /// draws an empty band; a failure text brings the title back for its 3 s.
    @Test func hiddenControlsLeaveTheStageFillingTheWindow() throws {
        // Arrange
        let window = makeWindow(.test(.connected(.good), streams: CallMediaFacts(negotiated: Self.offered, cameraTrack: true, remoteCamera: true)))
        let controller = window.callViewController
        let shownBands = controller.drawnBands

        // Act
        controller.setControlsShown(false)
        let hidden = (bands: controller.drawnBands, row: controller.drawnRow, title: controller.titleShown)
        controller.showFailure("Couldn't share your screen")
        let failing = controller.titleShown

        // Assert
        #expect(shownBands.title.height == 36 && shownBands.controls.height == 60)
        #expect(shownBands.stage == CGRect(x: 0, y: 60, width: 960, height: 504))
        #expect(hidden.bands.title == .zero && hidden.bands.controls == .zero)
        #expect(hidden.bands.stage == CGRect(origin: .zero, size: CallWindowLayout.videoSize))
        #expect(hidden.row.isEmpty && !hidden.title)
        #expect(failing)
    }

    /// The large window's stage shows this side's and the peer's tiles side by side, equal squares 18 pt apart with
    /// their name pills; the small window's are 78 pt squares 8 pt apart with no pill. While the call rings for the peer
    /// its tile takes Slack's invited look (`huddles/037`): a 26 pt lilac badge flush in the top leading corner with only
    /// its bottom trailing corner rounded, radius 4, holding a paper plane whose ink is about 15 pt, over a black veil of at
    /// least half opacity covering the tile; this side's tile, and the peer's once the call connects, have neither.
    @Test func tilesStandSideBySideAsSlacksDo() throws {
        // Arrange
        let video = makeWindow(.test(.connected(.good), streams: CallMediaFacts(negotiated: Self.offered, cameraTrack: true, remoteCamera: true)))
        let calling = makeWindow(.test(.calling, media: .voice, streams: CallMediaFacts.none))

        // Act
        let roles = video.callViewController.shownParticipants
        let frames = roles.compactMap { video.callViewController.tile($0)?.frame }
        let pills = roles.compactMap { video.callViewController.tile($0)?.pillWords.stringValue }
        let small = calling.callViewController.shownParticipants.compactMap { calling.callViewController.tile($0) }
        small.forEach { $0.layoutSubtreeIfNeeded() }
        let invited = try #require(calling.callViewController.tile(.peer))
        let badge = (
            shown: !invited.badge.isHidden, frame: invited.badge.frame, radius: invited.badge.radius, shape: invited.badge.shape,
            ink: GlyphInk.size(of: invited.badgeGlyph.image), glyphFrame: invited.badgeGlyph.frame
        )
        let veil = invited.invitedDim.layer?.backgroundColor.flatMap { NSColor(cgColor: $0)?.usingColorSpace(.deviceRGB) }
        let unmarked = [calling.callViewController.tile(.me), video.callViewController.tile(.peer)].map { tile in
            tile.map { $0.badge.isHidden && $0.invitedDim.isHidden }
        }

        // Assert
        #expect(roles == [.me, .peer])
        #expect(frames.count == 2 && frames[0].size == frames[1].size && frames[0].width == frames[0].height)
        #expect(frames.count == 2 && frames[1].minX - frames[0].maxX == 18)
        #expect(pills == ["You", "@alice:example.org"])
        #expect(small.map(\.frame.size) == [CGSize(width: 78, height: 78), CGSize(width: 78, height: 78)])
        #expect(small.map(\.showsPill) == [false, false])
        #expect(badge.shown && badge.frame == CGRect(x: 0, y: 78 - 26, width: 26, height: 26))
        #expect(badge.radius == 4)
        #expect(!badge.shape.contains(CGPoint(x: 25.5, y: 0.5)) && badge.shape.contains(CGPoint(x: 25.5, y: 25.5)) && badge.shape.contains(CGPoint(x: 0.5, y: 0.5)))
        #expect((14...16.5).contains(badge.ink.width) && (14...16.5).contains(badge.ink.height), "\(badge.ink)")
        #expect(badge.glyphFrame == CGRect(x: 0, y: 0, width: 26, height: 26))
        #expect(!invited.invitedDim.isHidden && invited.invitedDim.frame == invited.bounds)
        #expect(veil.map { $0.alphaComponent >= 0.5 && $0.redComponent == 0 && $0.greenComponent == 0 && $0.blueComponent == 0 } == true, "\(String(describing: veil))")
        #expect(invited.subviews.firstIndex(of: invited.invitedDim).map { $0 < (invited.subviews.firstIndex(of: invited.badge) ?? 0) } == true)
        #expect(unmarked == [true, true])
    }

    /// Each failure text is announced exactly once, however often the window redraws while it shows: one failure, a
    /// new content and the controls hiding, then a second failure.
    @Test func failureTextIsAnnouncedOnce() throws {
        // Arrange
        let poster = RecordingPoster()
        let facts = CallFacts.test(.connected(.good), streams: CallMediaFacts(negotiated: Self.offered, cameraTrack: true))
        let window = makeWindow(facts, poster: poster)
        let controller = window.callViewController
        controller.loadViewIfNeeded()

        // Act
        controller.showFailure("Couldn't share your screen")
        controller.apply(CallWindowContent(facts, connectedFor: .seconds(5)))
        controller.setControlsShown(false)
        let afterOne = poster.announcements
        controller.showFailure("Couldn't share your screen")

        // Assert
        #expect(afterOne == ["Couldn't share your screen"])
        #expect(poster.announcements == ["Couldn't share your screen", "Couldn't share your screen"])
    }
}
