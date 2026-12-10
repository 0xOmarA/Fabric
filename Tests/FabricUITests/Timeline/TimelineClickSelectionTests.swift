import AppKit
import FabricComponents
import Foundation
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import FabricTextLayout
import FabricUI
import Testing

/// A click on a message never leaves it highlighted, as in Slack (owner, 2026-11-13), proved in three halves that need
/// no event loop (AppKit's own click tracking does not run in a test host): the table's decision on a pointer press,
/// the row's drawing of a selection, and the routing of a real click point in the main window's own flipped content
/// view to the view whose press handling decides.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct TimelineClickSelectionTests {
    /// The room.
    static let room = try! RoomId("!clicks:example.org")

    /// Alice's three messages.
    static func events() -> [ListsMessage] {
        (0..<3).map { index in
            ListsMessage("$m\(index)", in: room, from: ListsStore.alice, body: "words of message \(index)", at: 1_700_000_100_000 + Int64(index) * 240_000)
        }
    }

    /// The index of `event`'s row.
    static func index(of event: String, in window: TimelineWindow) -> Int? {
        window.timeline.displayed.firstIndex { $0.id == .item(.event(try! EventId(event))) }
    }

    /// The down arrow, as the keyboard sends it.
    static func downArrow(in window: NSWindow) -> NSEvent? {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.function, .numericPad], timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: String(UnicodeScalar(NSDownArrowFunctionKey)!), charactersIgnoringModifiers: String(UnicodeScalar(NSDownArrowFunctionKey)!),
            isARepeat: false, keyCode: 125)
    }

    /// The up arrow, as the keyboard sends it.
    static func upArrow(in window: NSWindow) -> NSEvent? {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.function, .numericPad], timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: String(UnicodeScalar(NSUpArrowFunctionKey)!), charactersIgnoringModifiers: String(UnicodeScalar(NSUpArrowFunctionKey)!),
            isARepeat: false, keyCode: 126)
    }

    /// `window`'s timeline in the main window's own content view, a flipped `FieldView`, under a 52 pt band where the
    /// real window has its header; the window stays off screen.
    static func hostInTheMainWindowsField(_ window: TimelineWindow) -> FieldView {
        let size = TimelineWindow.size
        let field = FieldView(state: FieldState(options: .shared), frame: CGRect(origin: .zero, size: CGSize(width: size.width, height: size.height + 52)))
        window.window.contentViewController = nil
        window.window.setContentSize(field.frame.size)
        window.window.contentView = field
        window.timeline.view.frame = CGRect(x: 0, y: 52, width: size.width, height: size.height)
        window.timeline.view.autoresizingMask = [.width, .height]
        field.addSubview(window.timeline.view)
        window.layout()
        return field
    }

    /// The decision: while the table handles a pointer press (`press`, which its mouse-down runs), the selection it
    /// proposes for the pressed message is answered with none, as the table's delegate answers it, and a message the
    /// arrows chose before is no longer selected; outside a press, the same proposal (the arrows', an assistive
    /// application's) is taken.
    @Test func aPressOnAMessageSelectsNothing() async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Clicks", members: [ListsStore.alice])
        try await store.sync(Self.events())
        let window = TimelineWindow(store: store)
        let model = await window.show(Self.room)
        await window.run { model.backward == .idle && window.scheduler.state == .paused }
        let table = window.timeline.table
        let first = try #require(Self.index(of: "$m0", in: window))
        let pressed = try #require(Self.index(of: "$m1", in: window))
        let answer = { (proposal: IndexSet) in table.delegate?.tableView?(table, selectionIndexesForProposedSelection: proposal) ?? proposal }
        table.selectRowIndexes(IndexSet(integer: first), byExtendingSelection: false)

        // Act
        var duringPress = IndexSet()
        table.press {
            duringPress = answer(IndexSet(integer: pressed))
            table.selectRowIndexes(duringPress, byExtendingSelection: false)
        }
        let afterPress = table.selectedRowIndexes
        let outsidePress = answer(IndexSet(integer: pressed))
        window.close()
        await store.release()

        // Assert
        #expect(duringPress.isEmpty)
        #expect(afterPress.isEmpty)
        #expect(outsidePress == IndexSet(integer: pressed))
    }

    /// The drawing: the arrow keys choose a message, which draws its selected look (the fill and the keyboard focus
    /// ring) while the table holds keyboard focus; once focus is elsewhere the same selected row draws nothing; the next
    /// arrow moves the selection on with its focus ring. In the main window's flipped content view.
    @Test func aSelectedMessageDrawsItsLookOnlyWhileTheTableHasFocus() async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Clicks", members: [ListsStore.alice])
        try await store.sync(Self.events())
        let window = TimelineWindow(store: store)
        let model = await window.show(Self.room)
        await window.run { model.backward == .idle && window.scheduler.state == .paused }
        let field = Self.hostInTheMainWindowsField(window)
        let table = window.timeline.table
        let arrow = try #require(Self.downArrow(in: window.window))
        let drawn = { window.rowViews().filter { $0.value.drawsHighlight }.keys.sorted() }

        // Act
        window.window.makeFirstResponder(table)
        table.keyDown(with: arrow)
        let focusedSelection = Array(table.selectedRowIndexes)
        let focusedDrawn = drawn()
        window.window.makeFirstResponder(nil)
        let unfocusedSelection = Array(table.selectedRowIndexes)
        let unfocusedDrawn = drawn()
        window.window.makeFirstResponder(table)
        table.keyDown(with: arrow)
        let movedSelection = Array(table.selectedRowIndexes)
        let ring = movedSelection.first.flatMap { table.rowView(atRow: $0, makeIfNecessary: false) as? TimelineRowView }.map {
            $0.drawsHighlight && $0.selectionLook != nil
        }
        window.close()
        await store.release()

        // Assert
        #expect(field.isFlipped)
        #expect(focusedSelection.count == 1 && focusedDrawn == focusedSelection, "\(focusedSelection) drawn \(focusedDrawn)")
        #expect(unfocusedSelection == focusedSelection && unfocusedDrawn.isEmpty, "\(unfocusedSelection) drawn \(unfocusedDrawn)")
        #expect(movedSelection.count == 1 && movedSelection != focusedSelection && ring == true, "\(movedSelection)")
    }

    /// The keyboard arriving in the message list by F6 or Tab with no message chosen shows a focus ring around the list,
    /// so a keyboard user sees where the keyboard went; an arrow then chooses a message, whose own ring takes over, and
    /// the list's ring goes, as it goes when the keyboard leaves. Focus given back to the list some other way (a thread
    /// closing) draws nothing new (N28F-5: after F6 the list held the keyboard and nothing on screen showed it).
    /// Mistake: no ring after F6; the ring kept beside a chosen message or after the keyboard left; a ring on any focus.
    @Test func theKeyboardArrivingInTheListShowsARingAroundIt() async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Clicks", members: [ListsStore.alice])
        try await store.sync(Self.events())
        let window = TimelineWindow(store: store)
        let model = await window.show(Self.room)
        await window.run { model.backward == .idle && window.scheduler.state == .paused }
        let timeline = window.timeline
        let table = timeline.table
        let ring = timeline.keyboardArrivalRing
        let up = try #require(Self.upArrow(in: window.window))

        // Act
        window.window.makeFirstResponder(table)
        let plainFocus = ring.isHidden
        timeline.showKeyboardArrival()
        let arrived = (shown: !ring.isHidden, frame: ring.frame, list: table.enclosingScrollView?.frame)
        table.keyDown(with: up)
        let chosen = (ringHidden: ring.isHidden, selected: table.selectedRow)
        table.deselectAll(nil)
        timeline.showKeyboardArrival()
        window.window.makeFirstResponder(nil)
        let left = ring.isHidden
        window.close()
        await store.release()

        // Assert
        #expect(plainFocus)
        #expect(arrived.shown && arrived.frame == arrived.list, "\(arrived)")
        #expect(chosen.ringHidden && chosen.selected >= 0, "\(chosen)")
        #expect(left)
    }

    /// The mounted transcript shows its C40 tint after an arrow key, with readable body and sender ink.
    @Test(arguments: [DesignAppearance.light, .dark])
    func aKeyboardSelectedMessageUsesOnlyItsReadableRowFace(_ appearance: DesignAppearance) async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Clicks", members: [ListsStore.alice])
        try await store.sync(Self.events())
        let window = TimelineWindow(store: store)
        let model = await window.show(Self.room)
        await window.run { model.backward == .idle && window.scheduler.state == .paused }
        let card = FabricColor.resolved(.cardBackground, in: appearance)
        let host = SurfaceHost(colour: card, size: TimelineWindow.size)
        host.appearance = NSAppearance(named: appearance.name)
        window.window.contentViewController = nil
        window.window.contentView = host
        let transcript = window.timeline.view
        transcript.frame = host.bounds
        host.addSubview(transcript)
        window.layout()

        // Act
        let table = window.timeline.table
        let message = try #require(Self.index(of: "$m0", in: window))
        let arrow = try #require(Self.downArrow(in: window.window))
        window.window.makeFirstResponder(table)
        for _ in 0...message {
            if table.selectedRow == message { break }
            table.keyDown(with: arrow)
        }
        try #require(table.selectedRow == message)
        let row = try #require(table.rowView(atRow: message, makeIfNecessary: false) as? TimelineRowView)
        let look = row.selectionLook
        let ringFrame = row.bounds.insetBy(dx: 4, dy: 4)
        let point = row.convert(CGPoint(x: row.bounds.midX, y: row.bounds.midY), to: host)
        let render = try GalleryRenderer.bitmap(of: host)
        if let destination = ProcessInfo.processInfo.environment["FABRIC_COMPONENT_GALLERY_DIR"] {
            let url = URL(fileURLWithPath: destination).appendingPathComponent("message-selection-\(appearance.rawValue).png")
            try #require(render.representation(using: .png, properties: [:])).write(to: url)
        }
        let bitmap = try PixelGrid(render)
        let background = bitmap.colour(atPoint: CGPoint(x: point.x, y: host.bounds.height - point.y))
        let mode = table.selectionHighlightStyle
        window.close()
        await store.release()

        // Assert
        #expect(mode == .none)
        #expect(look?.ringWidth == 1 && look?.ring == ringFrame)
        #expect(background.deltaE(to: FabricColor.resolved(.rowHover, in: appearance).over(card)) < 1)
        #expect(FabricColor.resolved(.bodyText, in: appearance).contrast(with: background) >= 4.5)
        #expect(FabricColor.resolved(.nameText, in: appearance).contrast(with: background) >= 4.5)
    }

    /// The routing: in the main window's flipped content view, the window's hit test takes a click on a message's text
    /// to that message's text view (whose own press selects text and never a row), a click on its avatar to the sender's
    /// target (whose own press opens the sender's profile), and a click on its time to a view inside the row with no
    /// press handling of its own (the row's drawn text, the avatar's picture, the row itself: none overrides
    /// `mouseDown`), so that press goes up to the table's (`press`).
    @Test func aClickOnAMessageReachesTheViewThatDecides() async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Clicks", members: [ListsStore.alice])
        try await store.sync(Self.events())
        let window = TimelineWindow(store: store)
        let model = await window.show(Self.room)
        await window.run { model.backward == .idle && window.scheduler.state == .paused }
        _ = Self.hostInTheMainWindowsField(window)
        let row = try #require(Self.index(of: "$m0", in: window).flatMap { window.timeline.table.rowView(atRow: $0, makeIfNecessary: false) as? TimelineRowView })
        let text = try #require(row.textFrames.last)
        let avatar = try #require(row.avatarFrame)
        let time = try #require(row.drawnLines.first { $0.style == .secondary }?.frame)
        let content = try #require(window.window.contentView)
        let hit = { (rect: NSRect) in content.hitTest(row.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)) }
        let passesPressUp = { (view: NSView) -> Bool in view is AvatarView || view is RowTextView || view === row }

        // Act
        let onText = hit(text)
        let onAvatar = hit(avatar)
        let onTime = hit(time)
        window.close()
        await store.release()

        // Assert
        #expect(onText === row.textView)
        #expect(onAvatar is SenderTargetView, "avatar: \(String(describing: onAvatar.map { type(of: $0) }))")
        let timeView = try #require(onTime, "time: nothing")
        #expect(timeView.isDescendant(of: row) && passesPressUp(timeView), "time: \(type(of: timeView))")
    }

    @Test func doubleClickingTheTrailingEdgeOfAWordSelectsThatWord() async throws {
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Clicks", members: [ListsStore.alice])
        try await store.sync(Self.events())
        let window = TimelineWindow(store: store)
        let model = await window.show(Self.room)
        await window.run { model.backward == .idle && window.scheduler.state == .paused }
        let field = Self.hostInTheMainWindowsField(window)
        let table = window.timeline.table
        let index = try #require(Self.index(of: "$m0", in: window))
        let row = try #require(table.rowView(atRow: index, makeIfNecessary: false) as? TimelineRowView)
        let prepared = try #require(row.textView.text)
        let word = prepared.snapped(9..<16)
        let rect = try #require(prepared.selectionRects(for: word).first)
        let point = row.textView.convert(NSPoint(x: rect.maxX - 0.25, y: rect.y + rect.height / 2), to: nil)
        let hit = try #require(field.hitTest(point) as? MessageTextView)

        for count in 1...2 {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try #require(NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: count, pressure: 1))
                if type == .leftMouseDown {
                    hit.mouseDown(with: event)
                } else {
                    hit.mouseUp(with: event)
                }
            }
            #expect(hit.selectedText == (count == 1 ? nil : "message"))
        }
        #expect(table.selectedRowIndexes.isEmpty)
        window.close()
        await store.release()
    }

    /// Selecting text by dragging across a message still works and highlights no row: a press, a drag and a release
    /// across the message's text, sent to the view the window's hit test finds under the press, leave the text with a
    /// selection (it offers the selection to Services, which it does only while it has one), and no row is selected or
    /// drawn highlighted.
    @Test func draggingAcrossAMessageSelectsItsTextAndNoRow() async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Clicks", members: [ListsStore.alice])
        try await store.sync(Self.events())
        let window = TimelineWindow(store: store)
        let model = await window.show(Self.room)
        await window.run { model.backward == .idle && window.scheduler.state == .paused }
        _ = Self.hostInTheMainWindowsField(window)
        let table = window.timeline.table
        let row = try #require(Self.index(of: "$m0", in: window).flatMap { table.rowView(atRow: $0, makeIfNecessary: false) as? TimelineRowView })
        let line = try #require(row.textFrames.last)
        let start = row.convert(NSPoint(x: line.minX + 1, y: line.midY), to: nil)
        let end = row.convert(NSPoint(x: line.maxX - 1, y: line.midY), to: nil)
        let mouse = { (type: NSEvent.EventType, point: NSPoint) in
            NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.window.windowNumber, context: nil, eventNumber: 0,
                clickCount: 1, pressure: 1)
        }
        let hit = try #require(window.window.contentView?.hitTest(start))

        // Act
        if let down = mouse(.leftMouseDown, start), let drag = mouse(.leftMouseDragged, end), let up = mouse(.leftMouseUp, end) {
            hit.mouseDown(with: down)
            hit.mouseDragged(with: drag)
            hit.mouseUp(with: up)
        }
        let selects = row.textView.validRequestor(forSendType: .string, returnType: nil) != nil
        let rows = (table.selectedRowIndexes, window.rowViews().filter { $0.value.drawsHighlight }.keys.sorted())
        window.close()
        await store.release()

        // Assert
        #expect(hit === row.textView)
        #expect(selects)
        #expect(rows.0.isEmpty && rows.1.isEmpty, "\(rows)")
    }
}
