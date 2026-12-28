import AppKit
import FabricComponents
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

    @Test func miniVideoKeepsTheShareAndParticipantsVisible() throws {
        let streams = CallMediaFacts(negotiated: Self.offered, sharing: true, cameraTrack: true, remoteCamera: true)
        let window = makeWindow(.test(.connected(.good), microphone: .muted, streams: streams))
        let controller = window.callViewController
        controller.toggleSize()
        let participants = controller.shownParticipants.compactMap { controller.tile($0) }
        #expect(controller.statusText.contains("Sharing Screen"))
        #expect(participants.map(\.pillWords.stringValue) == ["You", "@alice:example.org"])
        #expect(participants.allSatisfy { !$0.pill.isHidden })
        let own = try #require(controller.tile(.me))
        #expect(own.pill.subviews.contains { $0 is NSImageView && !$0.isHidden })
    }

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
    /// window's trailing edge (`huddles/013`) and 17 pt wide centred 31 pt in from the small window's and 13.75 pt down from its top (`huddles/037`).
    @Test func sizeButtonSwitchesBetweenTheLargeAndTheSmallWindow() throws {
        let video = makeWindow(.test(.connected(.good), streams: CallMediaFacts(negotiated: Self.offered, cameraTrack: true)))
        let voice = makeWindow(.test(.connected(.good), media: .voice, streams: CallMediaFacts(negotiated: Self.offered)))
        let controller = video.callViewController
        let content = { (window: CallWindowController) in window.window?.contentView?.frame.size }

        let large = (size: controller.windowSize, frame: content(video), widths: controller.drawnRow.map(\.frame.width))
        let largeGlyph = (ink: GlyphInk.size(of: controller.sizeButton.image), centre: 960 - controller.sizeButton.frame.midX)
        controller.sizeButton.performClick(nil)
        let small = (size: controller.windowSize, frame: content(video), widths: controller.drawnRow.dropLast().map(\.frame.width))
        controller.view.layoutSubtreeIfNeeded()
        let smallGlyph = (
            ink: GlyphInk.size(of: controller.sizeButton.image), centre: 388 - controller.sizeButton.frame.midX,
            fromTop: controller.view.bounds.height - controller.sizeButton.frame.midY
        )
        controller.sizeButton.performClick(nil)
        let back = (size: controller.windowSize, frame: content(video))

        #expect(large.size == .large && large.frame == CallWindowLayout.videoSize)
        #expect(large.widths.prefix(4) == [77, 77, 47, 47])
        #expect(small.size == .small && small.frame == CallWindowLayout.audioSize)
        #expect(small.widths == [64, 64, 40, 40])
        #expect(back.size == .large && back.frame == CallWindowLayout.videoSize)
        #expect(voice.callViewController.windowSize == .small && content(voice) == CallWindowLayout.audioSize)
        #expect(abs(largeGlyph.ink.width - 20) <= 1 && largeGlyph.ink.width > largeGlyph.ink.height && largeGlyph.centre == 32, "\(largeGlyph)")
        #expect(abs(smallGlyph.ink.width - 17) <= 1 && smallGlyph.ink.width > smallGlyph.ink.height && smallGlyph.centre == 31, "\(smallGlyph)")
        #expect(abs(smallGlyph.fromTop - 13.75) <= 0.5, "the small glyph centres 13.75 pt from the top, as Slack's spans 6.5 to 21 pt: \(smallGlyph)")
    }

    /// The small window keeps Slack's green zoom button (`huddles/031`, `huddles/037`) and has no resize edge: it stays
    /// resizable with its one size as its smallest and largest, so the system draws its zoom button enabled rather than
    /// grey, and AppKit gives none of its edges or corners a resize direction, so no resize cursor shows where a drag
    /// would resize nothing. Zooming it shows the large window, as the size button does, which resizes from 480 x 300 up
    /// with no largest size; the size button's small window again has the green zoom button and no resize edge.
    @Test func smallWindowKeepsSlacksGreenZoomButtonAndNoResizeEdge() throws {
        let voice = makeWindow(.test(.connected(.good), media: .voice, streams: CallMediaFacts(negotiated: Self.offered)))
        let panel = try #require(voice.window)
        let controller = voice.callViewController

        let small = (
            resizable: panel.styleMask.contains(.resizable), zoom: panel.standardWindowButton(.zoomButton)?.isEnabled, minimum: panel.contentMinSize,
            maximum: panel.contentMaxSize, edges: try panel.resizeDirections()
        )
        panel.zoom(nil)
        let zoomed = (size: controller.windowSize, content: panel.contentView?.frame.size, minimum: panel.contentMinSize, maximum: panel.contentMaxSize)
        controller.sizeButton.performClick(nil)
        let back = (size: controller.windowSize, zoom: panel.standardWindowButton(.zoomButton)?.isEnabled, edges: try panel.resizeDirections())

        #expect(small.resizable && small.zoom == true)
        #expect(small.minimum == CallWindowLayout.audioSize && small.maximum == CallWindowLayout.audioSize)
        #expect(small.edges.allSatisfy { $0 == NSWindow.noResizeDirection }, "\(small.edges)")
        #expect(zoomed.size == .large && zoomed.content == CallWindowLayout.videoSize && zoomed.minimum == CallWindowLayout.videoMinimum)
        #expect(zoomed.maximum.width > 10_000 && zoomed.maximum.height > 10_000)
        #expect(back.size == .small && back.zoom == true && back.edges.allSatisfy { $0 == NSWindow.noResizeDirection }, "\(back)")
    }

    /// While the large window's controls are hidden its bands go with them and the stage fills the window, as Slack never
    /// draws an empty band; a failure text brings the title back for its 3 s.
    @Test func hiddenControlsLeaveTheStageFillingTheWindow() throws {
        let window = makeWindow(.test(.connected(.good), streams: CallMediaFacts(negotiated: Self.offered, cameraTrack: true, remoteCamera: true)))
        let controller = window.callViewController
        let shownBands = controller.drawnBands

        controller.setControlsShown(false)
        let hidden = (bands: controller.drawnBands, row: controller.drawnRow, title: controller.titleShown)
        controller.showFailure("Couldn't share your screen")
        let failing = controller.titleShown

        #expect(shownBands.title.height == 36 && shownBands.controls.height == 60)
        #expect(shownBands.stage == CGRect(x: 0, y: 60, width: 960, height: 504))
        #expect(hidden.bands.title == .zero && hidden.bands.controls == .zero)
        #expect(hidden.bands.stage == CGRect(origin: .zero, size: CallWindowLayout.videoSize))
        #expect(hidden.row.isEmpty && !hidden.title)
        #expect(failing)
    }

    /// The large window's stage shows this side's and the peer's tiles side by side, equal squares 18 pt apart with
    /// their name pills; the small audio window leaves room under its 78 pt portraits for their 24 pt names. While the call rings for the peer
    /// its tile takes Slack's invited look (`huddles/037`): a 26 pt lilac badge flush in the top leading corner with only
    /// its bottom trailing corner rounded, radius 4, holding a paper plane whose ink is about 15 pt, over a black veil of at
    /// least half opacity covering the tile; this side's tile, and the peer's once the call connects, have neither.
    @Test func tilesStandSideBySideAsSlacksDo() throws {
        let video = makeWindow(.test(.connected(.good), streams: CallMediaFacts(negotiated: Self.offered, cameraTrack: true, remoteCamera: true)))
        let calling = makeWindow(.test(.calling, media: .voice, streams: CallMediaFacts.none))

        let roles = video.callViewController.shownParticipants
        let frames = roles.compactMap { video.callViewController.tile($0)?.frame }
        let pills = roles.compactMap { video.callViewController.tile($0)?.pillWords.stringValue }
        let small = calling.callViewController.shownParticipants.compactMap { calling.callViewController.tile($0) }
        small.forEach { $0.layoutSubtreeIfNeeded() }
        let invited = try #require(calling.callViewController.tile(.peer))
        let badge = (
            shown: !invited.badge.isHidden, frame: invited.badge.frame, shape: try #require(invited.badge.invitationOutline),
            ink: GlyphInk.size(of: invited.badge.symbol.image), glyphFrame: invited.badge.symbol.frame
        )
        let veil = invited.invitedDim.layer?.backgroundColor.flatMap { NSColor(cgColor: $0)?.usingColorSpace(.deviceRGB) }
        let unmarked = [calling.callViewController.tile(.me), video.callViewController.tile(.peer)].map { tile in
            tile.map { $0.badge.isHidden && $0.invitedDim.isHidden }
        }

        #expect(roles == [.me, .peer])
        #expect(frames.count == 2 && frames[0].size == frames[1].size && frames[0].width == frames[0].height)
        #expect(frames.count == 2 && frames[1].minX - frames[0].maxX == 18)
        #expect(pills == ["You", "@alice:example.org"])
        try #require(small.count == 2)
        #expect(small.allSatisfy { $0.frame.height == 102 && $0.pillWords.frame.width >= $0.pillWords.fittingSize.width })
        #expect(small[1].frame.minX - small[0].frame.maxX == 8)
        #expect(small.map(\.showsPill) == [false, false])
        #expect(small.map(\.pillWords.stringValue) == ["You", "@alice:example.org"])
        #expect(small.allSatisfy { !$0.pill.isHidden && $0.pill.frame.height == 24 })
        #expect(badge.shown && badge.frame == CGRect(x: 0, y: 78 - 26, width: 26, height: 26))
        #expect(CountBadgeStyle.invitationRadius == 4)
        #expect(!badge.shape.contains(CGPoint(x: 25.5, y: 0.5)) && badge.shape.contains(CGPoint(x: 25.5, y: 25.5)) && badge.shape.contains(CGPoint(x: 0.5, y: 0.5)))
        #expect((14...16.5).contains(badge.ink.width) && (14...16.5).contains(badge.ink.height), "\(badge.ink)")
        #expect(badge.glyphFrame == CGRect(x: 0, y: 0, width: 26, height: 26))
        let portrait = invited.invitedDim.frame
        #expect(!invited.invitedDim.isHidden && portrait.size == CGSize(width: 78, height: 78))
        #expect(abs(invited.bounds.midX - portrait.midX) <= 0.5 && portrait.minY == 24)
        #expect(veil.map { $0.alphaComponent >= 0.5 && $0.redComponent == 0 && $0.greenComponent == 0 && $0.blueComponent == 0 } == true, "\(String(describing: veil))")
        #expect(invited.badge.isDescendant(of: invited.invitedDim))
        #expect(unmarked == [true, true])
    }

    /// While the call is held with the two tiles side by side, the held label sits on the peer's tile, centred on it and
    /// 12 pt inside its edges, so it belongs to that tile and never lies across the gap onto the user's own tile: held
    /// here ("On hold") and held by the peer ("… put the call on hold", wrapping onto a second line inside the tile).
    @Test func heldLabelSitsOnThePeersTile() throws {
        let streams = CallMediaFacts(negotiated: Self.offered, cameraTrack: true, remoteCamera: true)
        var here = streams
        here.hold = .local
        var peer = streams
        peer.hold = .remote
        let windows = [makeWindow(.test(.connected(.good), streams: here)), makeWindow(.test(.connected(.good), streams: peer))]

        let readings = windows.map { window in
            let controller = window.callViewController
            controller.view.layoutSubtreeIfNeeded()
            return (
                text: controller.heldText, held: controller.heldFrame, peer: controller.tile(.peer)?.frame ?? .zero, me: controller.tile(.me)?.frame ?? .zero
            )
        }

        #expect(readings.map(\.text) == ["On hold", "\u{2068}@alice:example.org\u{2069} put the call on hold"])
        for reading in readings {
            #expect(reading.held.height > 0, "\(reading.held)")
            #expect(reading.peer.insetBy(dx: 12, dy: 0).contains(reading.held), "\(reading.held) on \(reading.peer)")
            #expect(!reading.held.intersects(reading.me), "\(reading.held) over \(reading.me)")
            #expect(abs(reading.held.midX - reading.peer.midX) <= 0.5 && abs(reading.held.midY - reading.peer.midY) <= 0.5)
        }
    }

    /// Each failure text is announced exactly once, however often the window redraws while it shows: one failure, a
    /// new content and the controls hiding, then a second failure.
    @Test func failureTextIsAnnouncedOnce() throws {
        let poster = RecordingPoster()
        let facts = CallFacts.test(.connected(.good), streams: CallMediaFacts(negotiated: Self.offered, cameraTrack: true))
        let window = makeWindow(facts, poster: poster)
        let controller = window.callViewController
        controller.loadViewIfNeeded()

        controller.showFailure("Couldn't share your screen")
        controller.apply(CallWindowContent(facts, connectedFor: .seconds(5)))
        controller.setControlsShown(false)
        let afterOne = poster.announcements
        controller.showFailure("Couldn't share your screen")

        #expect(afterOne == ["Couldn't share your screen"])
        #expect(poster.announcements == ["Couldn't share your screen", "Couldn't share your screen"])
    }
}

/// The window's own answer to where a drag would resize it, which AppKit has no public query for: an optional
/// requirement, so Swift sends `_resizeDirectionForMouseLocation:` only when the window answers it.
@MainActor
@objc private protocol ResizeDirectionAnswering {
    /// AppKit's resize direction for a drag at `location`, in window coordinates; -1 where it would resize nothing.
    @objc(_resizeDirectionForMouseLocation:) optional func resizeDirection(forMouseLocation location: NSPoint) -> Int
}

extension NSWindow: ResizeDirectionAnswering {
    /// AppKit's resize direction where a drag at no edge would resize nothing.
    fileprivate static let noResizeDirection = -1

    /// The resize direction AppKit gives a drag at each edge's middle and two opposite corners on the frame's edge, and
    /// 2 pt outside its leading edge and its bottom trailing corner, in window coordinates: what chooses the edge's resize
    /// cursor, and `noResizeDirection` where the window can neither grow nor shrink from there. Fails rather than passing
    /// when AppKit no longer answers the query.
    fileprivate func resizeDirections() throws -> [Int] {
        let size = frame.size
        let points = [
            NSPoint(x: 0, y: size.height / 2), NSPoint(x: size.width, y: size.height / 2), NSPoint(x: size.width / 2, y: 0),
            NSPoint(x: size.width / 2, y: size.height), NSPoint(x: 0, y: 0), NSPoint(x: size.width, y: size.height),
            NSPoint(x: -2, y: size.height / 2), NSPoint(x: size.width + 2, y: 2),
        ]
        return try points.map { point in
            try #require((self as any ResizeDirectionAnswering).resizeDirection?(forMouseLocation: point), "AppKit no longer answers _resizeDirectionForMouseLocation:")
        }
    }
}
