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

    /// A video call opens Slack's large window, 960 x 600 pt with the camera's chevron segment; the title's size button
    /// switches it to the 388 x 270 pt small window of 48 pt circles with no chevron, and back; a voice call opens the
    /// small window.
    @Test func sizeButtonSwitchesBetweenTheLargeAndTheSmallWindow() throws {
        // Arrange
        let video = makeWindow(.test(.connected(.good), streams: CallMediaFacts(negotiated: Self.offered, cameraTrack: true)))
        let voice = makeWindow(.test(.connected(.good), media: .voice, streams: CallMediaFacts(negotiated: Self.offered)))
        let controller = video.callViewController
        let content = { (window: CallWindowController) in window.window?.contentView?.frame.size }

        // Act
        let large = (size: controller.windowSize, frame: content(video), widths: controller.drawnRow.map(\.frame.width))
        controller.sizeButton.performClick(nil)
        let small = (size: controller.windowSize, frame: content(video), widths: controller.drawnRow.dropLast().map(\.frame.width))
        controller.sizeButton.performClick(nil)
        let back = (size: controller.windowSize, frame: content(video))

        // Assert
        #expect(large.size == .large && large.frame == CallWindowLayout.videoSize)
        #expect(large.widths.prefix(4) == [44, 71, 44, 44])
        #expect(small.size == .small && small.frame == CallWindowLayout.audioSize)
        #expect(small.widths == [48, 48, 48, 48])
        #expect(back.size == .large && back.frame == CallWindowLayout.videoSize)
        #expect(voice.callViewController.windowSize == .small && content(voice) == CallWindowLayout.audioSize)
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
    /// their name pills; the small window's are 78 pt squares 8 pt apart with no pill; the peer's tile carries Slack's
    /// invited badge while the call rings for the peer.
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

        // Assert
        #expect(roles == [.me, .peer])
        #expect(frames.count == 2 && frames[0].size == frames[1].size && frames[0].width == frames[0].height)
        #expect(frames.count == 2 && frames[1].minX - frames[0].maxX == 18)
        #expect(pills == ["You", "@alice:example.org"])
        #expect(small.map(\.frame.size) == [CGSize(width: 78, height: 78), CGSize(width: 78, height: 78)])
        #expect(small.map(\.showsPill) == [false, false])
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
