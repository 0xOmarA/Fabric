import AppKit
import FabricCore
import FabricTestTime
import FabricVoIP
import Testing

@testable import FabricUI

/// The call window around the pointer (DESIGN.md 3.25.4, "Controls hiding"): the large window's bands, controls and title
/// hide after 3 s with no pointer movement and come back when the pointer moves; they stay while a menu is open or
/// VoiceOver or Full Keyboard Access runs; More and a chevron show their open look exactly while their menu is open. Built
/// in the real call panel, never shown; the pointer's movement comes in through the stage's own tracking area as AppKit
/// delivers it, and time is a manual clock the test moves.
@MainActor
@Suite
struct CallControlsHidingTests {
    /// Every negotiated control offered and enabled.
    static let offered = NegotiatedControls(hold: .enabled, camera: .enabled, sharing: .enabled)

    /// A call window, its controller's doubles and its clock.
    struct Fixture {
        let window: CallWindowController
        let menus: RecordingMenus
        let time: ManualTimeSource

        var controller: CallViewController { window.callViewController }

        /// The stage's tracking area that follows the pointer's movement.
        func motionArea() throws -> NSTrackingArea {
            try #require(controller.view.trackingAreas.first { $0.options.contains(.mouseMoved) })
        }

        /// The pointer moves to the stage's middle, delivered to the stage's tracking area as AppKit delivers it.
        func movePointer() throws {
            let panel = try #require(window.window)
            let view = controller.view
            let event = try #require(
                NSEvent.mouseEvent(
                    with: .mouseMoved, location: view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil), modifierFlags: [],
                    timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0))
            let owner = try #require(try motionArea().owner as? NSResponder)
            owner.mouseMoved(with: event)
        }

        /// Whether the large window's chrome shows: the controls, the control band and the title band.
        var chromeShown: Bool {
            let bands = controller.drawnBands
            return controller.controlsShown && !controller.drawnRow.isEmpty && bands.controls != .zero && bands.title != .zero
        }
    }

    /// A connected call's window of `media`, never shown, laid out, with VoiceOver and Full Keyboard Access off.
    private func makeWindow(media: FabricVoIP.CallMedia = .video) -> Fixture {
        let time = ManualTimeSource()
        let menus = RecordingMenus()
        let facts = CallFacts.test(.connected(.good), media: media, streams: CallMediaFacts(negotiated: Self.offered, cameraTrack: media == .video))
        let controller = CallViewController(
            content: CallWindowContent(facts), actions: RecordingActions(), surfaces: QuietSurfaces(),
            deviceMenu: CallDeviceMenu(listing: FixedCameras(list: []), choice: CallDeviceChoice()), menus: menus, labels: UserIdLabels(),
            time: time.timeSource)
        controller.assistiveTechnologyRuns = { false }
        let window = CallWindowController(room: facts.room, callViewController: controller) { _ in }
        window.window?.layoutIfNeeded()
        controller.view.layoutSubtreeIfNeeded()
        return Fixture(window: window, menus: menus, time: time)
    }

    /// The stage follows the pointer over all of itself, also while another app is active.
    @Test func theStageFollowsThePointerOverAllOfItself() throws {
        // Arrange
        let fixture = makeWindow()

        // Act
        let area = try fixture.motionArea()

        // Assert
        #expect(area.options.isSuperset(of: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect]))
        #expect(area.owner === fixture.controller.view)
    }

    /// The controls hide 3 s after the pointer last moved, not before; a movement within the 3 s starts them again, and
    /// a movement after they hid brings them back.
    @Test func theControlsHideAfterThreeStillSecondsAndComeBackOnMovement() async throws {
        // Arrange
        let fixture = makeWindow()

        // Act
        try fixture.movePointer()
        await fixture.time.advance(by: .milliseconds(2000))
        let after2s = fixture.chromeShown
        try fixture.movePointer()
        await fixture.time.advance(by: .milliseconds(2900))
        let after2_9sMore = fixture.chromeShown
        await fixture.time.advance(by: .milliseconds(200))
        let after3_1sStill = fixture.chromeShown
        let stageWhileHidden = fixture.controller.drawnBands.stage
        try fixture.movePointer()
        let backOnMovement = fixture.chromeShown
        await fixture.time.advance(by: .milliseconds(3100))
        let hiddenAgain = fixture.chromeShown

        // Assert
        #expect(after2s, "the controls hid 2 s after a movement")
        #expect(after2_9sMore, "a movement did not start the 3 s again")
        #expect(!after3_1sStill, "the controls stayed after 3 s without a movement")
        let content = try #require(fixture.window.window?.contentView)
        #expect(stageWhileHidden.height >= content.bounds.height - 1, "the stage does not fill the window while hidden")
        #expect(backOnMovement, "a movement did not bring the controls back")
        #expect(!hiddenAgain)
    }

    /// While More's menu is open the controls stay and More alone shows its open look; when it closes, the look goes at
    /// once and the controls hide 3 s later. The menu still asks the call whether it can send keypad tones as it opens.
    @Test func moreKeepsTheControlsAndItsOpenLookWhileItsMenuIsOpen() async throws {
        // Arrange
        let fixture = makeWindow()
        let controller = fixture.controller
        let circles = try [CallControl.microphone, .camera, .screenShare, .more].map { try #require(controller.circle(for: $0)) }
        func looks() -> [String] {
            circles.flatMap { [$0.look(of: .main), $0.look(of: .chevron)].map { "\($0)" } }
        }
        let rest = looks()
        try fixture.movePointer()

        // Act
        controller.button(for: .more)?.performClick(nil)
        let entries = await fixture.menus.next()
        let open = looks()
        await fixture.time.advance(by: .seconds(10))
        let heldOpen = fixture.chromeShown
        fixture.menus.close()
        let closed = looks()
        await fixture.time.advance(by: .milliseconds(2900))
        let soonAfter = fixture.chromeShown
        await fixture.time.advance(by: .milliseconds(200))
        let later = fixture.chromeShown

        // Assert
        #expect(entries.map(\.title).contains(CallStrings.holdCall), "\(entries)")
        #expect(open == ["rest", "rest", "rest", "rest", "rest", "rest", "open", "rest"], "\(open)")
        #expect(heldOpen, "the controls hid while More's menu was open")
        #expect(closed == rest, "the open look stayed after the menu closed: \(closed)")
        #expect(soonAfter, "the 3 s did not start again when the menu closed")
        #expect(!later)
    }

    /// A chevron shows its open look while its device menu is open, the other chevron and the controls do not; the
    /// controls stay meanwhile.
    @Test(arguments: [CallControl.microphone, .camera])
    func aChevronShowsItsOpenLookWhileItsDeviceMenuIsOpen(control: CallControl) async throws {
        // Arrange
        let fixture = makeWindow()
        let controller = fixture.controller
        let circle = try #require(controller.circle(for: control))
        let other = try #require(controller.circle(for: control == .microphone ? .camera : .microphone))
        let more = try #require(controller.circle(for: .more))
        try fixture.movePointer()

        // Act
        circle.chevron?.performClick(nil)
        let shown = fixture.menus.shown.count
        let open = (circle.look(of: .chevron), circle.look(of: .main), other.look(of: .chevron), more.look(of: .main))
        await fixture.time.advance(by: .seconds(5))
        let held = fixture.chromeShown
        fixture.menus.close()
        let closed = circle.look(of: .chevron)

        // Assert
        #expect(shown == 1)
        #expect(open.0 != .rest, "the chevron does not show its menu open")
        #expect(open.1 == .rest && open.2 == .rest && open.3 == .rest, "another control lit: \(open)")
        #expect(held)
        #expect(closed == .rest, "the open look stayed after the menu closed")
    }

    /// While VoiceOver or Full Keyboard Access runs the controls never hide.
    @Test func theControlsStayWhileVoiceOverOrFullKeyboardAccessRuns() async throws {
        // Arrange
        let fixture = makeWindow()
        fixture.controller.assistiveTechnologyRuns = { true }

        // Act
        try fixture.movePointer()
        await fixture.time.advance(by: .seconds(10))

        // Assert
        #expect(fixture.chromeShown)
        #expect(fixture.controller.controlsHeld)
    }

    /// The small window's controls never hide: Slack's mini window keeps its row.
    @Test func theSmallWindowsControlsNeverHide() async throws {
        // Arrange
        let fixture = makeWindow(media: .voice)

        // Act
        try fixture.movePointer()
        await fixture.time.advance(by: .seconds(10))

        // Assert
        #expect(fixture.controller.windowSize == .small)
        #expect(fixture.controller.controlsShown)
        #expect(!fixture.controller.drawnRow.isEmpty)
    }

    /// Moving the pointer while the controls show lays nothing out; bringing hidden controls back lays the stage out
    /// once. The counts: 200 movements, no layout; one movement after hiding, one layout.
    @Test func movingThePointerLaysNothingOutWhileTheControlsShow() async throws {
        // Arrange
        let fixture = makeWindow()
        let stage = try #require(fixture.controller.view as? CallStageView)
        var layouts = 0
        let laysOut = stage.onLayout
        stage.onLayout = {
            layouts += 1
            laysOut()
        }

        // Act
        for _ in 0..<200 {
            try fixture.movePointer()
            stage.layoutSubtreeIfNeeded()
        }
        let whileShown = layouts
        await fixture.time.advance(by: .seconds(4))
        stage.layoutSubtreeIfNeeded()
        layouts = 0
        try fixture.movePointer()
        stage.layoutSubtreeIfNeeded()
        let bringingBack = layouts

        // Assert
        #expect(whileShown == 0, "\(whileShown) layouts for 200 movements")
        #expect(bringingBack == 1, "\(bringingBack) layouts to bring the controls back")
    }

    /// Opening and closing a menu and hiding the controls leave what VoiceOver reads of a control alone.
    @Test func voiceOverReadsTheSameWhileAMenuIsOpen() async throws {
        // Arrange
        let fixture = makeWindow()
        let more = try #require(fixture.controller.button(for: .more))
        let before = (more.accessibilityLabel(), more.accessibilityRole(), more.isAccessibilityEnabled())

        // Act
        more.performClick(nil)
        _ = await fixture.menus.next()
        let during = (more.accessibilityLabel(), more.accessibilityRole(), more.isAccessibilityEnabled())
        fixture.menus.close()

        // Assert
        #expect(during.0 == before.0 && during.1 == before.1 && during.2 == before.2)
    }
}
