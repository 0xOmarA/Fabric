import AppKit
import FabricComponents
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import Testing

@testable import FabricUI

/// The conversation's rows under a real pointer, in the main window's own flipped content view
/// (`MessageContextMenuTests.hostInTheMainWindowsField`), with enter, move and exit delivered from the views' own
/// tracking areas (`PointerPath`): only the row under the pointer is lit and a continuation shows its gutter time there,
/// nothing stays lit once the pointer leaves, a move lays no row out and redraws only the rows whose hover changed; a
/// message the arrow keys chose draws Slack's 2 pt accent bar and a ring inset 2 pt with 6 pt corners; a reply's context,
/// its quote and the replies bar show the hand and act on release over them, never on a press dragged off; one click
/// opens a picture or a file; every time carries Slack's time tooltip (DESIGN C40, C42, C52, C53).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RowPointerTests {
    static let room = try! RoomId("!pointer:example.org")
    /// The first message's time: Tuesday, November 14, 2023, 08:20:00 UTC.
    static let base: Int64 = 1_699_950_000_000

    static func row(_ event: String) -> TimelineRowID {
        .item(.event(try! EventId(event)))
    }

    /// Alice's message and its continuation a minute later, Bob's rich reply to it, Bob's thread root with Alice's reply
    /// in the thread, Bob's picture and Bob's file.
    static func events() -> [ListsMessage] {
        [
            ListsMessage("$first", in: room, from: ListsStore.alice, body: "first words", at: base),
            ListsMessage("$more", in: room, from: ListsStore.alice, body: "more words", at: base + 60_000),
            ListsMessage(
                "$reply", in: room, from: ListsStore.bob, type: "m.room.message",
                content: #"{"msgtype":"m.text","body":"> <@alice:example.org> first words\n\nan answer","m.relates_to":{"m.in_reply_to":{"event_id":"$first"}}}"#,
                at: base + 120_000),
            ListsMessage("$root", in: room, from: ListsStore.bob, body: "a thread", at: base + 600_000),
            ListsMessage(
                "$inThread", in: room, from: ListsStore.alice, type: "m.room.message",
                content: #"{"msgtype":"m.text","body":"in thread","m.relates_to":{"rel_type":"m.thread","event_id":"$root","is_falling_back":true,"m.in_reply_to":{"event_id":"$root"}}}"#,
                at: base + 610_000),
            ListsMessage(
                "$picture", in: room, from: ListsStore.bob, type: "m.room.message",
                content: #"{"msgtype":"m.image","body":"cat.png","url":"mxc:\/\/example.org\/cat","info":{"w":200,"h":100,"mimetype":"image/png","size":9}}"#,
                at: base + 1_200_000),
            ListsMessage(
                "$file", in: room, from: ListsStore.bob, type: "m.room.message",
                content: #"{"msgtype":"m.file","body":"notes.pdf","url":"mxc:\/\/example.org\/notes","info":{"mimetype":"application/pdf","size":9}}"#,
                at: base + 1_260_000),
        ]
    }

    /// A window over the room in `direction`, its timeline in the main window's flipped field, every row laid out.
    static func scene(direction: LayoutDirection = .leftToRight) async throws -> (store: ListsStore, window: TimelineWindow) {
        let store = try await ListsStore.make()
        try await store.join(room, name: "Pointer", members: [ListsStore.alice, ListsStore.bob])
        try await store.sync(events())
        let window = TimelineWindow(store: store, manualMotion: true)
        window.timeline.view.userInterfaceLayoutDirection = direction == .rightToLeft ? .rightToLeft : .leftToRight
        let model = await window.show(room)
        await window.run { model.backward == .idle && window.scheduler.state == .paused && HoverBarCells.sendPermission(window.timeline.rowContext) == .allowed }
        _ = MessageContextMenuTests.hostInTheMainWindowsField(window)
        window.layout()
        return (store, window)
    }

    /// The loaded row view of `event`.
    static func rowView(_ event: String, in window: TimelineWindow) throws -> TimelineRowView {
        let index = try #require(window.timeline.displayed.firstIndex { $0.id == row(event) }, "no row \(event)")
        return try #require(window.timeline.table.rowView(atRow: index, makeIfNecessary: false) as? TimelineRowView, "no view of \(event)")
    }

    /// The middle of `rect` (in `view`) in window coordinates.
    static func middle(of rect: NSRect, in view: NSView) -> NSPoint {
        view.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
    }

    /// The events a word names, in the order the rows show them, that draw a hover fill or a selection now.
    static func lit(in window: TimelineWindow) -> [String] {
        window.rowViews().sorted { $0.key < $1.key }.compactMap { _, view in
            guard view.drawsHighlight, case .item(.event(let event))? = view.item?.id else {
                return nil
            }
            return event.rawValue
        }
    }

    /// Every loaded row's layout passes so far.
    static func layouts(in window: TimelineWindow) -> Int {
        window.rowViews().values.reduce(0) { $0 + $1.layoutPasses }
    }

    /// A mouse event of `type` at `point` (window coordinates).
    static func mouse(_ type: NSEvent.EventType, at point: NSPoint, in window: TimelineWindow) throws -> NSEvent {
        try #require(
            NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.window.windowNumber, context: nil, eventNumber: 0,
                clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
    }

    /// A press at `down` and its release at `up` (window coordinates), sent to the view the window's hit test finds at
    /// the press, as AppKit sends both to the view that took the press; the view hit.
    @discardableResult
    static func click(at down: NSPoint, releasedAt up: NSPoint? = nil, in window: TimelineWindow) throws -> NSView? {
        let hit = window.window.contentView?.hitTest(down)
        hit?.mouseDown(with: try mouse(.leftMouseDown, at: down, in: window))
        hit?.mouseUp(with: try mouse(.leftMouseUp, at: up ?? down, in: window))
        return hit
    }

    /// Closes the window and releases the store.
    static func close(_ scene: (store: ListsStore, window: TimelineWindow)) async {
        scene.window.close()
        await scene.store.release()
    }

    // MARK: Hover

    /// The pointer walks from Alice's first message onto its continuation, along the continuation, then out of the
    /// window: at each place only the row under the pointer is lit, the continuation shows its gutter time only while
    /// hovered, nothing is lit after the hover bar's linger ends, no row was laid out, and each crossing between rows redraws two
    /// looks (the row left and the row entered) while a move inside a row redraws none.
    /// Out of the window the hover bar lingers (`hoverBarLinger`) before the row lets its look go.
    @Test(arguments: PointerPath.Order.allCases)
    func onlyTheRowUnderThePointerIsLitAndAMoveLaysNothingOut(order: PointerPath.Order) async throws {
        let scene = try await Self.scene()
        let window = scene.window
        let first = try Self.rowView("$first", in: window)
        let more = try Self.rowView("$more", in: window)
        let pointer = PointerPath(window: window.window, order: order)
        let inFirst = Self.middle(of: NSRect(x: 300, y: first.bounds.maxY - 6, width: 0, height: 0), in: first)
        let inMore = Self.middle(of: NSRect(x: 300, y: more.bounds.midY, width: 0, height: 0), in: more)
        let alongMore = Self.middle(of: NSRect(x: 360, y: more.bounds.midY, width: 0, height: 0), in: more)
        let gutter = { more.drawnLines.contains { $0.style == .gutterTime } }
        pointer.move(to: inFirst)
        let layoutsBefore = Self.layouts(in: window)
        let lookChanges = { window.rowViews().values.reduce(0) { $0 + $1.hoverLookChanges } }

        var seen: [String] = ["first: \(Self.lit(in: window)), gutter \(gutter())"]
        var looks: [Int] = []
        for (name, point) in [("more", inMore), ("along more", alongMore), ("outside", NSPoint(x: -40, y: inMore.y))] {
            let before = lookChanges()
            pointer.move(to: point)
            if name == "outside" {
                await window.endLinger { Self.lit(in: window).isEmpty }
            }
            looks.append(lookChanges() - before)
            seen.append("\(name): \(Self.lit(in: window)), gutter \(gutter())")
        }
        let laidOut = Self.layouts(in: window) - layoutsBefore
        await Self.close(scene)

        #expect(
            seen == [
                "first: [\"$first\"], gutter false", "more: [\"$more\"], gutter true", "along more: [\"$more\"], gutter true", "outside: [], gutter false",
            ], "\(seen)")
        #expect(laidOut == 0, "rows laid out by moving the pointer: \(laidOut)")
        #expect(looks == [2, 0, 1], "looks redrawn per move: \(looks)")
    }

    /// Scrolling under a pointer resting on a message: the message now under the pointer is the one lit, and only it.
    @Test(arguments: [LayoutDirection.leftToRight, .rightToLeft])
    func afterAScrollTheRowUnderTheRestingPointerIsTheOneLit(direction: LayoutDirection) async throws {
        let scene = try await HoverScene.make(direction: direction, messages: 40)
        let window = scene.window
        let pointer = PointerPath(window: window.window, order: .exitsFirst)
        let resting = scene.inLowerRowAwayFromBar
        pointer.move(to: resting)
        window.timeline.pointerSource = { resting }
        let before = Self.lit(in: window)

        scene.scroll(by: 160)
        let after = Self.lit(in: window)
        let under = scene.rowItem(under: resting)
        await scene.close()

        let underEvent: String? = if case .item(.event(let event))? = under?.id { event.rawValue } else { nil }
        #expect(before.count == 1)
        #expect(underEvent != nil && after == [underEvent!], "lit \(after), under the pointer \(String(describing: underEvent)), before \(before)")
    }

    /// Scrolling and pausing to read leaves the transcript clear until the pointer moves again.
    @Test(arguments: [LayoutDirection.leftToRight, .rightToLeft])
    func aReadingPauseWaitsForTheNextPointerMove(direction: LayoutDirection) async throws {
        let scene = try await HoverScene.make(direction: direction, messages: 40)
        let window = scene.window
        let timeline = window.timeline
        let pointer = PointerPath(window: window.window, order: .exitsFirst)
        let resting = scene.inLowerRowAwayFromBar
        timeline.pointerSource = { resting }
        pointer.move(to: resting)
        let scroll = try #require(timeline.scrollView as? TimelineScrollView)
        #expect(!timeline.hoverBar.isHidden)
        for _ in 0..<4 {
            scroll.personScrolled(67)
            scene.scroll(by: 67)
            pointer.move(to: resting)
            #expect(timeline.hoverBar.isHidden && Self.lit(in: window).isEmpty)
            await window.time.advance(by: .milliseconds(80))
        }
        #expect(timeline.hoverBar.isHidden)
        await window.time.advance(by: TimelineViewController.scrollerRest)
        await window.run { timeline.scrollerHide == nil }
        pointer.settle()
        #expect(timeline.hoverBar.isHidden && Self.lit(in: window).isEmpty)
        let near = CGPoint(x: resting.x + 3, y: resting.y)
        timeline.pointerSource = { near }
        pointer.move(to: near)
        #expect(!timeline.hoverBar.isHidden)
        #expect(timeline.hoveredItem == scene.rowItem(under: near)?.id)
        #expect(Self.lit(in: window).count == 1)
        scroll.personScrolled(67)
        scene.scroll(by: 67)
        timeline.pointerSource = { resting }
        pointer.move(to: resting)
        #expect(!timeline.hoverBar.isHidden && timeline.hoveredItem == scene.rowItem(under: resting)?.id)
        scroll.personScrolled(67)
        timeline.pointerSource = { nil }
        await window.time.advance(by: TimelineViewController.scrollerRest)
        await window.run { timeline.scrollerHide == nil }
        #expect(timeline.hoverBar.isHidden && Self.lit(in: window).isEmpty)
        await scene.close()
    }

    // MARK: Keyboard selection

    /// Reading by keyboard reveals one outline, without a moving pointer toolbar.
    @Test(arguments: [LayoutDirection.leftToRight, .rightToLeft])
    func aKeyboardSelectionShowsOnlyTheReadingPosition(direction: LayoutDirection) async throws {
        let scene = try await Self.scene(direction: direction)
        let window = scene.window
        let table = window.timeline.table
        let arrow = try #require(TimelineClickSelectionTests.downArrow(in: window.window))

        window.window.makeFirstResponder(table)
        let hovered = try Self.rowView("$more", in: window)
        let pointer = PointerPath(window: window.window)
        pointer.move(to: Self.middle(of: hovered.bounds, in: hovered))
        #expect(!window.timeline.hoverBar.isHidden)
        table.keyDown(with: arrow)
        let selected = try #require(table.selectedRowIndexes.first.flatMap { table.rowView(atRow: $0, makeIfNecessary: false) as? TimelineRowView })
        selected.userInterfaceLayoutDirection = direction == .rightToLeft ? .rightToLeft : .leftToRight
        selected.layoutSubtreeIfNeeded()
        let look = selected.selectionLook
        let bounds = selected.bounds
        #expect(window.timeline.hoverBar.isHidden)
        var colour: CGColor?
        selected.effectiveAppearance.performAsCurrentDrawingAppearance {
            colour = FabricColor.color(.messageFocusRing).cgColor
        }
        window.window.makeFirstResponder(nil)
        let afterFocusLeft = selected.selectionLook
        #expect(window.timeline.hoverBar.isHidden)
        await Self.close(scene)

        let ring = try #require(look, "no selection look")
        #expect(ring.ring == bounds.insetBy(dx: 4, dy: 2), "ring \(ring.ring) in \(bounds)")
        #expect(ring.ringWidth == 1 && ring.ringRadius == 8)
        #expect(ring.ringColour == colour)
        #expect(afterFocusLeft == nil)
    }

    // MARK: Reply context, quote and replies bar

    /// Over a reply's context and the thread root's replies bar the pointer is the hand; a press with its release over
    /// the part acts once, a press dragged off before its release does nothing, and a press alone does nothing.
    @Test func replyPartsShowTheHandAndActOnReleaseOverThem() async throws {
        let scene = try await Self.scene()
        let window = scene.window
        let reply = try Self.rowView("$reply", in: window)
        let root = try Self.rowView("$root", in: window)
        var originals = 0
        reply.replyContext.onActivate = { originals += 1 }
        let context = Self.middle(of: reply.replyContext.bounds, in: reply.replyContext)
        let bar = Self.middle(of: root.repliesBar.bounds, in: root.repliesBar)
        let away = NSPoint(x: bar.x, y: bar.y + 80)

        let shapes = [reply.replyContext.click.shape(at: context), root.repliesBar.click.shape(at: bar)]
        let pressOnly = try Self.mouse(.leftMouseDown, at: context, in: window)
        window.window.contentView?.hitTest(context)?.mouseDown(with: pressOnly)
        let afterPressOnly = originals
        try Self.click(at: context, in: window)
        try Self.click(at: context, releasedAt: away, in: window)
        let threadsBefore = window.actions.interactions.count
        try Self.click(at: bar, releasedAt: away, in: window)
        let afterDraggedOff = window.actions.interactions.count - threadsBefore
        try Self.click(at: bar, in: window)
        let opened = window.actions.interactions.suffix(1).map { "\($0.interaction)" }
        await Self.close(scene)

        #expect(shapes == [.pointingHand, .pointingHand])
        #expect(afterPressOnly == 0, "a press alone acted")
        #expect(originals == 1, "the context acted \(originals) times for one click and one dragged off")
        #expect(afterDraggedOff == 0)
        #expect(opened == ["openThread"], "\(opened)")
    }

    // MARK: Pictures and files

    /// One click on a picture, on its name, or on a file's card opens it, as Slack's do, and the pointer over each is the
    /// hand; a press dragged off opens nothing.
    @Test func oneClickOpensAPictureAndAFileWithTheHand() async throws {
        let scene = try await Self.scene()
        let window = scene.window
        let picture = try Self.rowView("$picture", in: window)
        let file = try Self.rowView("$file", in: window)
        let box = Self.middle(of: picture.mediaBox.bounds, in: picture.mediaBox)
        let name = Self.middle(of: try #require(picture.openTargetFrame, "no name target"), in: picture)
        let card = Self.middle(of: try #require(file.openTargetFrame, "no card target"), in: file)

        let shapes = [
            picture.mediaBox.click.shape(at: box), picture.openTargetClick.shape(at: name), file.openTargetClick.shape(at: card),
        ]
        try Self.click(at: box, releasedAt: NSPoint(x: box.x, y: box.y + 300), in: window)
        let afterDraggedOff = window.actions.performed.count
        try Self.click(at: box, in: window)
        try Self.click(at: name, in: window)
        try Self.click(at: card, in: window)
        let performed = window.actions.performed
        await Self.close(scene)

        #expect(shapes == [.pointingHand, .pointingHand, .pointingHand])
        #expect(afterDraggedOff == 0)
        #expect(
            performed
                == [
                    PerformedAction(action: .open, row: Self.row("$picture")), PerformedAction(action: .open, row: Self.row("$picture")),
                    PerformedAction(action: .open, row: Self.row("$file")),
                ], "\(performed)")
    }

    @Test(arguments: [LayoutDirection.leftToRight, .rightToLeft])
    func aFilePressCanBeCancelledOverItsDownloadButton(direction: LayoutDirection) async throws {
        let scene = try await Self.scene(direction: direction)
        let window = scene.window
        let file = try Self.rowView("$file", in: window)
        let card = Self.middle(of: try #require(file.openTargetFrame), in: file)
        let download = try #require(file.downloadButton)
        let save = Self.middle(of: download.frame, in: file)
        let target = try #require(window.window.contentView?.hitTest(card) as? MessageOverlayTarget)
        let pointer = PointerPath(window: window.window)
        pointer.move(to: card)
        #expect(target.cardFace == .hovered)
        target.mouseDown(with: try Self.mouse(.leftMouseDown, at: card, in: window))
        #expect(target.cardFace == .pressed)
        target.mouseDragged(with: try Self.mouse(.leftMouseDragged, at: save, in: window))
        #expect(target.cardFace == .rest)
        target.mouseUp(with: try Self.mouse(.leftMouseUp, at: save, in: window))
        #expect(window.actions.performed.isEmpty)
        #expect(window.window.contentView?.hitTest(save) === download)
        #expect(file.drawnLines.contains { $0.style == .fileName && $0.text.contains("PDF") && $0.text.contains("9") })
        download.performClick(nil)
        #expect(window.actions.performed == [PerformedAction(action: .saveToFile, row: Self.row("$file"))])
        await Self.close(scene)
    }

    // MARK: Times

    /// The name row's time and a continuation's gutter time each carry Slack's time tooltip, the time with its seconds,
    /// over where the time is drawn; the gutter time's lies over the gutter while the row is hovered.
    @Test func everyTimeCarriesSlacksTimeTooltip() async throws {
        let scene = try await Self.scene()
        let window = scene.window
        let first = try Self.rowView("$first", in: window)
        let more = try Self.rowView("$more", in: window)
        PointerPath(window: window.window).move(to: Self.middle(of: NSRect(x: 300, y: more.bounds.midY, width: 0, height: 0), in: more))

        let firstTip = first.timeToolTip
        let moreTip = more.timeToolTip
        let firstHelp = first.timeLink.accessibilityHelp()
        let moreHelp = more.timeLink.accessibilityHelp()
        let firstTime = first.drawnLines.first { $0.style == .secondary }?.frame
        let gutterTime = more.drawnLines.first { $0.style == .gutterTime }?.frame
        await Self.close(scene)

        let calendar = Calendar.autoupdatingCurrent
        let seconds = Date.FormatStyle(locale: Locale(identifier: "en_US"), calendar: calendar, timeZone: calendar.timeZone).hour().minute().second()
        let plain = { (text: String?) in text.map { TranscriptRowTests.withoutIsolates($0).replacingOccurrences(of: "\u{202F}", with: " ") } }
        // The scene's day is unknown, so the tooltip is the time with its seconds (`ThreadTimeLabelTests` names the day).
        #expect(plain(firstTip?.text) == plain(Date(timeIntervalSince1970: Double(Self.base) / 1000).formatted(seconds)), "\(String(describing: firstTip))")
        #expect(plain(moreTip?.text) == plain(Date(timeIntervalSince1970: Double(Self.base + 60_000) / 1000).formatted(seconds)))
        #expect(firstTip?.frame == firstTime && firstTime != nil)
        #expect(moreTip?.frame == gutterTime && gutterTime != nil)
        #expect(firstHelp == firstTip?.text && moreHelp == moreTip?.text)
    }

    /// The pointer on a time underlines it at once and finds Slack's tooltip there, which waits about a second; off the
    /// time, in the same row, neither.
    @Test func theTimeUnderlinesAndOffersItsTooltipUnderThePointer() async throws {
        let scene = try await Self.scene()
        let window = scene.window
        let first = try Self.rowView("$first", in: window)
        let time = try #require(first.timeToolTip?.frame)
        let onTime = Self.middle(of: time, in: first)
        let offTime = Self.middle(of: NSRect(x: time.maxX + 200, y: time.midY, width: 0, height: 0), in: first)
        let path = PointerPath(window: window.window)

        path.move(to: onTime)
        let underlinedOn = first.timeUnderlined
        let tipOn = Tooltips.tooltip(at: onTime, in: window.window)
        path.move(to: offTime)
        let underlinedOff = first.timeUnderlined
        let tipOff = Tooltips.tooltip(at: offTime, in: window.window)
        await Self.close(scene)

        #expect(underlinedOn)
        #expect(!underlinedOff)
        #expect(tipOn?.1.title == first.timeToolTip?.text && tipOn?.1.delay == MotionToken.timeTooltipDelay.seconds)
        #expect(tipOn?.1.placement == .above)
        #expect(tipOff == nil)
    }

    /// Both the picture and its name open the file. A separate target saves
    /// it, leaving every corner of the picture available on hover.
    @Test(arguments: [LayoutDirection.leftToRight, .rightToLeft])
    func theDownloadBelongsToTheFileName(direction: LayoutDirection) async throws {
        let scene = try await Self.scene(direction: direction)
        let window = scene.window
        let picture = try Self.rowView("$picture", in: window)
        let box = picture.mediaBox.frame
        let name = try #require(picture.openTargetFrame)
        let download = try #require(picture.downloadButton)
        let path = PointerPath(window: window.window)
        let position = download.frame
        let corner = picture.convert(CGPoint(x: box.maxX - 15, y: box.minY + 15), to: nil)
        path.move(to: corner)
        let hit = try Self.click(at: corner, in: window)
        let button = window.window.contentView?.hitTest(Self.middle(of: position, in: picture))
        download.performClick(nil)
        let performed = window.actions.performed
        let stayed = !download.isHidden && download.frame == position
        await Self.close(scene)

        #expect(hit === picture.mediaBox)
        #expect(button === download && stayed)
        #expect(!position.intersects(name) && !position.intersects(box))
        #expect(performed.contains(PerformedAction(action: .open, row: Self.row("$picture"))))
        #expect(performed.contains(PerformedAction(action: .saveToFile, row: Self.row("$picture"))))
    }

    /// A sender's picture and name track the pointer over their own bounds: an unclipped view's visible rect spans its
    /// whole row, which would rest the pointer on the picture, and open the profile card, from anywhere in the row.
    @Test func theSendersTargetsTrackOnlyTheirOwnBounds() async throws {
        let scene = try await Self.scene()
        let first = try Self.rowView("$first", in: scene.window)

        let targets = first.subviews.compactMap { $0 as? SenderTargetView }.filter { !$0.isHidden }
        for target in targets { target.updateTrackingAreas() }
        let areas = targets.flatMap { target in target.trackingAreas.filter { $0.owner === target }.map { (target.bounds, $0) } }
        await Self.close(scene)

        #expect(targets.count == 2)
        #expect(!areas.isEmpty && areas.allSatisfy { bounds, area in !area.options.contains(.inVisibleRect) && area.rect == bounds })
    }
}
