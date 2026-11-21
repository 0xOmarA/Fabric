import AppKit
import FabricCore
import FabricComponents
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
    @MainActor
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

        /// The opacity each part of the chrome is drawn at, read from its layer: the control row, the bands, the title,
        /// the size button and the status pill.
        func drawnOpacities() throws -> [Float] {
            let stage = try #require(controller.view as? CallStageView)
            let leave = controller.leave
            let row = try #require(stage.subviews.first { $0.subviews.contains(leave) })
            let bands = stage.subviews.filter { $0 is CallBandView }
            let title = try #require(stage.subviews.first { $0 is CallTitleView })
            let pill = try #require(stage.subviews.first { $0 is CallStatusPill })
            return try ([row] + bands + [title, controller.sizeButton, pill]).map { try #require($0.layer?.opacity) }
        }

        /// The one opacity the chrome is drawn at, or nil when its parts differ.
        func chromeOpacity() throws -> Float? {
            let all = try drawnOpacities()
            return Set(all).count == 1 ? all.first : nil
        }

        /// What a click at Leave's middle reaches in the real window.
        func clickOnLeave() throws -> NSView? {
            let leave = controller.leave
            // The stage is the panel's content view, whose frame view has the window's coordinates.
            return controller.view.hitTest(leave.convert(CGPoint(x: leave.bounds.midX, y: leave.bounds.midY), to: nil))
        }

        /// Whether the large window's chrome shows: the controls, the control band and the title band.
        var chromeShown: Bool {
            let bands = controller.drawnBands
            return controller.controlsShown && !controller.drawnRow.isEmpty && bands.controls != .zero && bands.title != .zero
        }
    }

    /// A connected call's window of `media`, never shown, laid out, with VoiceOver and Full Keyboard Access off, and with
    /// `motion`: the tests of when the controls hide run with Reduce Motion, where they hide and return at once; the fade's
    /// own tests run with motion as designed.
    private func makeWindow(media: FabricVoIP.CallMedia = .video, motion: MotionSetting = .reduced, actions: RecordingActions = RecordingActions()) -> Fixture {
        let time = ManualTimeSource()
        let menus = RecordingMenus()
        let facts = CallFacts.test(.connected(.good), media: media, streams: CallMediaFacts(negotiated: Self.offered, cameraTrack: media == .video))
        let controller = CallViewController(
            content: CallWindowContent(facts), actions: actions, surfaces: QuietSurfaces(),
            deviceMenu: CallDeviceMenu(listing: FixedCameras(list: []), choice: CallDeviceChoice()), menus: menus, labels: UserIdLabels(),
            time: time.timeSource)
        controller.assistiveTechnologyRuns = { false }
        controller.displayOptions = { DisplayOptions(motion: motion) }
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

    /// An expanded voice call keeps its title, size toggle and controls as long as the small one.
    @Test func anExpandedAudioCallKeepsItsControlsAtIdle() async throws {
        // Arrange
        let fixture = makeWindow(media: .voice, motion: .standard)
        fixture.controller.toggleSize()

        // Act
        try fixture.movePointer()
        await fixture.time.advance(by: .seconds(4))
        let opacity = try fixture.chromeOpacity()

        // Assert
        #expect(fixture.controller.windowSize == .large)
        #expect(fixture.chromeShown)
        #expect(opacity == 1)
    }

    /// More shows its open plate immediately and holds its anchor while the capability read waits.
    @Test func pendingMoreReadKeepsOneOpenAnchor() async throws {
        // Arrange
        let actions = RecordingActions()
        let request = AsyncStream<Bool>.makeStream()
        let result = AsyncStream<KeypadAvailability>.makeStream()
        actions.readKeypad = {
            request.continuation.yield(true)
            var iterator = result.stream.makeAsyncIterator()
            return await iterator.next()
        }
        let fixture = makeWindow(actions: actions)
        let controller = fixture.controller
        let more = try #require(controller.circle(for: .more))
        var reads = request.stream.makeAsyncIterator()
        try fixture.movePointer()

        // Act
        controller.perform(.more)
        let immediate = more.look(of: .main)
        _ = await reads.next()
        controller.perform(.more)
        await fixture.time.advance(by: .seconds(4))
        let chromeHeld = fixture.chromeShown
        let beforeResponse = fixture.menus.shown.count
        result.continuation.yield(.unavailable)
        result.continuation.finish()
        _ = await fixture.menus.next()
        let readCount = actions.keypadReadCount
        fixture.menus.close()

        // Assert
        #expect(immediate == .open && chromeHeld)
        #expect(beforeResponse == 0)
        #expect(readCount == 1 && fixture.menus.shown.count == 1)
        #expect(more.look(of: .main) == .rest)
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

    /// An expanded voice call keeps its title, size toggle and controls as long as the small one.
    @Test func anExpandedAudioCallKeepsItsControlsAtIdle() async throws {
        // Arrange
        let fixture = makeWindow(media: .voice, motion: .standard)
        fixture.controller.toggleSize()

        // Act
        try fixture.movePointer()
        await fixture.time.advance(by: .seconds(4))
        let opacity = try fixture.chromeOpacity()

        // Assert
        #expect(fixture.controller.windowSize == .large)
        #expect(fixture.chromeShown)
        #expect(opacity == 1)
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

    /// The opacity a fade draws `elapsed` into it from `from`, at the last frame drawn by then.
    static func expected(_ elapsed: Duration, showing: Bool, from: CGFloat) -> Float {
        let frames = Int((elapsed / CallViewController.fadeFrame).rounded(.down))
        let fade = ChromeFade(showing: showing, start: ClockReading(sinceOrigin: .zero), from: from, number: 0)
        let drawn = min(CallViewController.fadeFrame * frames, fade.length)
        return Float(fade.opacity(at: fade.progress(at: ClockReading(sinceOrigin: drawn))))
    }

    /// The controls fade out over `standard` (0.25 s) once the 3 s are up: whole at the start, past half gone at the
    /// middle (eased out), hidden at the end, when the stage takes the window. From the start of the fade a click on
    /// Leave reaches the stage, not Leave.
    @Test func theControlsFadeOutOverAQuarterSecond() async throws {
        // Arrange
        let fixture = makeWindow(motion: .standard)
        try fixture.movePointer()
        let clickBefore = try fixture.clickOnLeave()

        // Act
        await fixture.time.advance(by: .seconds(3))
        let start = try fixture.chromeOpacity()
        let clickAtStart = try fixture.clickOnLeave()
        await fixture.time.advance(by: .milliseconds(125))
        let middle = try fixture.chromeOpacity()
        let shownInMiddle = fixture.chromeShown
        await fixture.time.advance(by: .milliseconds(125))
        let endShown = fixture.chromeShown
        let endOpacities = try fixture.drawnOpacities()

        // Assert
        #expect(clickBefore === fixture.controller.leave)
        #expect(start == 1)
        #expect(clickAtStart === fixture.controller.view, "a control fading out took a click")
        let middleExpected = Self.expected(.milliseconds(125), showing: false, from: 1)
        #expect(middle.map { abs($0 - middleExpected) < 0.001 } == true, "\(String(describing: middle)), expected \(middleExpected)")
        #expect((middle ?? 1) < 0.5 && (middle ?? 0) > 0, "not eased out: \(String(describing: middle))")
        #expect(shownInMiddle)
        #expect(!endShown, "the controls did not hide at the end of the fade")
        #expect(endOpacities.allSatisfy { $0 == 1 }, "a hidden part kept the fade's opacity: \(endOpacities)")
    }

    /// A pointer movement brings hidden controls back at once, clickable at once, fading in over `quick` (0.15 s): from
    /// nothing at the start, past half at the middle, whole at the end.
    @Test func theControlsFadeInOverASixthOfASecondAndTakeClicksAtOnce() async throws {
        // Arrange
        let fixture = makeWindow(motion: .standard)
        try fixture.movePointer()
        await fixture.time.advance(by: .milliseconds(3300))
        let hidden = !fixture.chromeShown

        // Act
        try fixture.movePointer()
        let shownAtOnce = fixture.chromeShown
        let start = try fixture.chromeOpacity()
        let click = try fixture.clickOnLeave()
        await fixture.time.advance(by: .milliseconds(75))
        let middle = try fixture.chromeOpacity()
        await fixture.time.advance(by: .milliseconds(75))
        let end = try fixture.chromeOpacity()

        // Assert
        #expect(hidden)
        #expect(shownAtOnce)
        #expect(start == 0)
        #expect(click === fixture.controller.leave, "a control fading in took no click")
        let middleExpected = Self.expected(.milliseconds(75), showing: true, from: 0)
        #expect(middle.map { abs($0 - middleExpected) < 0.001 } == true, "\(String(describing: middle)), expected \(middleExpected)")
        #expect((middle ?? 0) > 0.5 && (middle ?? 1) < 1, "not eased out: \(String(describing: middle))")
        #expect(end == 1)
    }

    /// A pointer movement in the middle of a fade-out brings the controls straight back: they never hide, take clicks
    /// at once, and fade in from where the fade-out had got to.
    @Test func aMovementInTheMiddleOfAFadeOutBringsTheControlsStraightBack() async throws {
        // Arrange
        let fixture = makeWindow(motion: .standard)
        try fixture.movePointer()
        await fixture.time.advance(by: .milliseconds(3125))
        let fadingFrom = try #require(try fixture.chromeOpacity())

        // Act
        try fixture.movePointer()
        let click = try fixture.clickOnLeave()
        let start = try fixture.chromeOpacity()
        await fixture.time.advance(by: .milliseconds(200))
        let after = try fixture.chromeOpacity()
        let shownAfter = fixture.chromeShown

        // Assert
        #expect(fadingFrom < 1 && fadingFrom > 0)
        #expect(click === fixture.controller.leave)
        #expect(start == fadingFrom, "the fade-in did not start from the fade-out's opacity")
        #expect(after == 1)
        #expect(shownAfter, "the controls hid after a movement")
    }

    /// With Reduce Motion there is no fade: the controls hide at once when the 3 s are up and come back whole at once.
    @Test func withReduceMotionTheControlsHideAndReturnAtOnce() async throws {
        // Arrange
        let fixture = makeWindow(motion: .reduced)
        try fixture.movePointer()

        // Act
        await fixture.time.advance(by: .seconds(3))
        let hiddenAtOnce = !fixture.chromeShown
        try fixture.movePointer()
        let back = (fixture.chromeShown, try fixture.chromeOpacity())

        // Assert
        #expect(hiddenAtOnce)
        #expect(back.0 && back.1 == 1)
    }

    /// The fade costs no layout: each frame sets the opacity of six layers and nothing else, which the window server
    /// composites without redrawing them. Counted: a fade-out of 16 frames lays the stage out once, when the controls
    /// hide at its end; a fade-in of 10 frames lays it out once, at its start.
    @Test func theFadeLaysNothingOutFrameByFrame() async throws {
        // Arrange
        let fixture = makeWindow(motion: .standard)
        let stage = try #require(fixture.controller.view as? CallStageView)
        var layouts = 0
        let laysOut = stage.onLayout
        stage.onLayout = {
            layouts += 1
            laysOut()
        }
        try fixture.movePointer()
        await fixture.time.advance(by: .seconds(3))
        stage.layoutSubtreeIfNeeded()
        layouts = 0

        // Act
        var duringOut = 0
        for _ in 0..<14 {
            await fixture.time.advance(by: CallViewController.fadeFrame)
            stage.layoutSubtreeIfNeeded()
            duringOut = layouts
        }
        await fixture.time.advance(by: .milliseconds(100))
        stage.layoutSubtreeIfNeeded()
        let fadeOut = layouts
        layouts = 0
        try fixture.movePointer()
        stage.layoutSubtreeIfNeeded()
        for _ in 0..<9 {
            await fixture.time.advance(by: CallViewController.fadeFrame)
            stage.layoutSubtreeIfNeeded()
        }
        let fadeIn = layouts

        // Assert
        #expect(duringOut == 0, "\(duringOut) layouts during the fade-out's frames")
        #expect(fadeOut == 1, "\(fadeOut) layouts for the whole fade-out")
        #expect(fadeIn == 1, "\(fadeIn) layouts for the whole fade-in")
    }
}
