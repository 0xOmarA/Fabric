import AppKit
import FabricComponents
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRichText
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Editing a message starts the way a person starts it, and the editor is there to see (rows B5 and D8): Alice opens
/// the editor of her own message from the menu bar's Conversation › Edit Last Message, from Edit message in the menu
/// the hover bar's More actions opens, and from the same item in the menu a right-click on the message opens, and finds it in her window, in the message's row, holding the message's text, with the keyboard in it and its text
/// drawn. Save sends the `m.replace` tuwunel holds; Cancel and Escape put the row back as it was.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct EditOpensCapabilityTests {
    /// How the editor is opened.
    enum Route: String, CaseIterable, CustomTestStringConvertible {
        /// Conversation › Edit Last Message in the menu bar.
        case menuBar
        /// Edit message in the menu card the More actions button of the bar over the hovered message opens (C51, C65).
        case moreActions
        /// Edit message in the context menu a right-click on the message opens.
        case rightClick

        var testDescription: String {
            rawValue
        }
    }

    /// Alice opens the editor of her message by `route`: its view is in the window, shown, inside the message's row,
    /// holds the message's text and is the window's first responder, and drawing the window puts ink where its text is.
    @Test(arguments: Route.allCases) func theEditorShowsInTheMessagesRow(route: Route) async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let (app, original, _) = try await Self.aliceSent("Lunch at noon?", in: scenario)

            // Act
            try await Self.open(original, by: route, in: app)

            // Assert
            let window = try app.window
            let editor = try #require(window.pane.inlineEditor)
            let view = editor.view
            let text = editor.composer.textView
            let table = window.timeline.table
            let row = try #require(TimelineItem.index(ofRow: .item(.event(original)), in: window.timeline.displayed))
            let rowRect = table.rect(ofRow: row)
            let editorRect = view.convert(view.bounds, to: table)
            #expect(FormKit.window(of: view) === window.window)
            #expect(!view.isHiddenOrHasHiddenAncestor)
            #expect(editorRect.width > 0 && editorRect.height > 0)
            #expect(rowRect.insetBy(dx: -0.5, dy: -0.5).contains(editorRect), "editor \(editorRect) outside its row \(rowRect)")
            #expect(text.string == "Lunch at noon?")
            #expect(window.window?.firstResponder === text)
            #expect(try Self.inkedPixels(of: text, in: window) > 20)
        }
    }

    /// Save in the editor opened from the hover bar sends an `m.replace` of the message with the new text, which
    /// tuwunel holds, and the editor goes.
    @Test func saveSendsTheReplacementTheServerHolds() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let (app, original, held) = try await Self.aliceSent("Lunch at noon?", in: scenario)
            try await Self.open(original, by: .moreActions, in: app)
            let editor = try #require(try app.window.pane.inlineEditor)
            await app.act { editor.composer.textView.setDocument(CapabilityApp.document("Lunch at one?")) }

            // Act
            await app.act { editor.view.saveButton.performClick(nil) }
            try await app.settle("the edited text in Alice's row") {
                (try? app.shownMessages().contains { $0.event == original && $0.text == "Lunch at one?" }) == true
            }

            // Assert
            let edits = try await held().filter { $0.relation?.type == "m.replace" }
            #expect(edits.map(\.relation) == [CapabilityRelation(type: "m.replace", event: original)])
            #expect(edits.map(\.newBody) == ["Lunch at one?"])
            #expect(try app.window.pane.inlineEditor == nil)
        }
    }

    /// The editor opened by a right-click: at the centre of where each of its controls is drawn (Save, Cancel, the text,
    /// Aa, Emoji, and each formatting cell once Aa showed the bar), the window's own hit test finds that control, a button
    /// there takes the first click from another app except Save, which refuses it (an edit is seen by everyone in the
    /// room, so that click only brings the window forward, `FirstClick.swift`), and the frame Accessibility reports for it (the one VoiceOver's
    /// cursor and an assistive application's click use) has its centre on the control: for Save, Cancel and the text, the
    /// drawn frame's own centre (a button's cell reports its 1 pt bezel round it); for the symbol buttons, AppKit reports
    /// the symbol's frame inside the 28 pt square. Measured before typing, after a short text and after a text that wraps, set as
    /// an assistive application sets it.
    @Test(arguments: [nil, "Lunch at one?", String(repeating: "Lunch at one, then a walk along the river and back. ", count: 6)])
    func eachPartIsHitAndReportedWhereItIsDrawn(after typed: String?) async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let (app, original, _) = try await Self.aliceSent("Lunch at noon?", in: scenario)
            try await Self.open(original, by: .rightClick, in: app)
            let window = try #require(try app.window.window)
            let editor = try #require(try app.window.pane.inlineEditor)
            if let typed {
                await app.act { editor.composer.textView.setAccessibilityValue(typed) }
                try await app.settle("the editor laid out") { true }
            }
            let view = editor.view
            let first: [(String, NSView)] = [
                ("Save", view.saveButton), ("Cancel", view.cancelButton), ("text", editor.composer.textView), ("Aa", view.formattingButton),
                ("Emoji", view.emojiButton),
            ]

            // Act
            var found = first.map { Self.measure($0.0, $0.1, in: window) }
            if !view.formatting.shown {
                await app.act { view.formattingButton.performClick(nil) }
                try await app.settle("the formatting bar shown") { view.formatting.shown }
            }
            window.contentView?.layoutSubtreeIfNeeded()
            found += view.formattingRow.cells.enumerated().map { Self.measure("formatting cell \($0.offset)", $0.element, in: window) }

            // Assert
            #expect(found.count > first.count, "the formatting bar shows no cells")
            for part in found {
                #expect(part.isHit, "\(part.name) drawn at \(part.drawn): the window's hit test finds \(part.hitName)")
                if part.name == "Save" {
                    #expect(part.takesFirstClick == false, "Save takes the first click from another app")
                } else {
                    #expect(part.takesFirstClick != false, "\(part.name) does not take the first click")
                }
                #expect(part.reportedCentreHits, "\(part.name) drawn at \(part.drawn), Accessibility reports \(part.reported), whose centre misses it")
            }
            for part in found.prefix(3) {
                #expect(part.reportedExactly, "\(part.name) drawn at \(part.drawn), Accessibility reports \(part.reported)")
            }
        }
    }

    /// A click at the centre of where Save is drawn reaches Save, and saves the edit only once the window is the one the
    /// person works in: the window's own hit test there finds Save; the first click from another app (the test's window
    /// is never key) is refused by Save, so AppKit spends it on bringing the window forward and nothing is sent, the
    /// editor stays and the server holds no replacement; the next click at the same point, which AppKit delivers to the
    /// key window's view without asking, presses the view hit, which sends the `m.replace` the server holds, and the
    /// editor goes.
    @Test func aClickAtSavesDrawnCentreSavesOnlyAfterTheFirstClickFromAnotherApp() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let (app, original, held) = try await Self.aliceSent("Lunch at noon?", in: scenario)
            try await Self.open(original, by: .rightClick, in: app)
            let window = try #require(try app.window.window)
            let editor = try #require(try app.window.pane.inlineEditor)
            await app.act { editor.composer.textView.setDocument(CapabilityApp.document("Lunch at one?")) }
            let save = editor.view.saveButton
            let drawn = save.convert(save.bounds, to: nil)
            let centre = NSPoint(x: drawn.midX, y: drawn.midY)
            let hit = Self.hit(centre, in: window)

            // Act
            let fromAnotherApp = !window.isKeyWindow
            let firstDelivered = try await Self.click(hit, at: centre, in: window, windowIsKey: false, app: app)
            try await app.settle("the app at rest after the first click") { true }
            let afterFirst = (editorOpen: (try? app.window.pane.inlineEditor) != nil, edits: try await held().filter { $0.relation?.type == "m.replace" })
            let secondDelivered = try await Self.click(hit, at: centre, in: window, windowIsKey: true, app: app)
            try await app.settle("the edited text in Alice's row") {
                (try? app.shownMessages().contains { $0.event == original && $0.text == "Lunch at one?" }) == true
            }

            // Assert
            let edits = try await held().filter { $0.relation?.type == "m.replace" }
            #expect(hit === save, "the window's hit test at Save's centre \(centre) finds \(hit.map { String(describing: type(of: $0)) } ?? "nothing")")
            #expect(fromAnotherApp, "the test's window is key, so its first click is not one from another app")
            #expect(!firstDelivered, "Save took the first click from another app")
            #expect(afterFirst.editorOpen && afterFirst.edits.isEmpty, "after the first click: editor open \(afterFirst.editorOpen), replacements \(afterFirst.edits.count)")
            #expect(secondDelivered)
            #expect(edits.map(\.newBody) == ["Lunch at one?"])
            #expect(try app.window.pane.inlineEditor == nil)
        }
    }

    /// Cancel, by the editor's button or by Escape in its text, takes the editor away with the text typed into it, and
    /// the row shows the message as it was; nothing is sent.
    @Test(arguments: ["Cancel", "Escape"]) func cancelPutsTheRowBack(by key: String) async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let (app, original, held) = try await Self.aliceSent("Lunch at noon?", in: scenario)
            try await Self.open(original, by: .moreActions, in: app)
            let editor = try #require(try app.window.pane.inlineEditor)
            await app.type("!", into: editor.composer)

            // Act
            if key == "Cancel" {
                await app.act { editor.view.cancelButton.performClick(nil) }
            } else {
                await app.act { editor.composer.textView.doCommand(by: #selector(NSResponder.cancelOperation(_:))) }
            }
            try await app.settle("the editor gone") { (try? app.window.pane.inlineEditor) == nil }

            // Assert
            let window = try app.window
            #expect(FormKit.window(of: editor.view) == nil)
            #expect(try app.shownMessages().first { $0.event == original }?.text == "Lunch at noon?")
            #expect(try await held().filter { $0.relation?.type == "m.replace" }.isEmpty)
            #expect(window.window?.firstResponder === window.pane.composer?.textView)
        }
    }

    // MARK: Helpers

    /// A signed-in app showing a room in which Alice sent `text`, that message's event, and what tuwunel holds of
    /// Alice's messages in the room when asked.
    static func aliceSent(
        _ text: String,
        in scenario: CapabilityScenario
    ) async throws -> (CapabilityApp, EventId, @MainActor () async throws -> [CapabilityMessageEvent]) {
        let bob = try await scenario.server.counterpart(prefix: "bob")
        let alice = try await scenario.server.registerUser(prefix: "alice")
        let room = try await bob.createRoom(named: "Plans", members: [alice])
        let app = try await scenario.launchApp()
        _ = try await app.signIn(alice)
        try await app.open(room)
        try await app.send(text)
        try await app.settle("the sent message placed in Alice's timeline") {
            (try? app.shownMessages().contains { $0.sender == alice.userID && $0.text == text }) == true
        }
        let original = try #require(try app.shownMessages().first { $0.sender == alice.userID }).event
        let server = scenario.server
        let held: @MainActor () async throws -> [CapabilityMessageEvent] = {
            try await server.messageEvents(of: room, as: bob.account).messages(from: alice.userID)
        }
        return (app, original, held)
    }

    /// Opens the editor of `event` by `route` and settles until the pane shows it.
    static func open(_ event: EventId, by route: Route, in app: CapabilityApp) async throws {
        let window = try app.window
        switch route {
        case .menuBar:
            try await app.choose(.editLastMessage)
        case .moreActions:
            _ = try await app.hoverCells(on: event)
            let more = try #require(window.timeline.hoverBar.cellButtons.last)
            await app.act { more.performClick(nil) }
            try await chooseEditMessage(in: app)
        case .rightClick:
            let row = try app.rowView(of: event, in: .conversation)
            let point = row.convert(NSPoint(x: row.bounds.midX, y: row.bounds.midY), to: nil)
            let click = try #require(NSEvent.mouseEvent(
                with: .rightMouseDown, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: window.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ))
            let menu = try #require(row.contextMenu(for: click), "the right-click on the message opens no menu")
            let titles = menu.items.map(\.title)
            let edit = try #require(titles.firstIndex { $0.lowercased() == "edit message" }, "the context menu lists \(titles)")
            await app.act { menu.performActionForItem(at: edit) }
        }
        try await app.settle("the editor in the message's row") { (try? app.window.pane.inlineEditor) != nil }
    }

    /// What a click at the centre of where `part` is drawn meets in `window`, and where Accessibility says it is.
    struct Measured {
        let name: String
        let drawn: NSRect
        let reported: NSRect
        let isHit: Bool
        let hitName: String
        /// For a control: whether the view hit takes the first click from another app; nil for the text.
        let takesFirstClick: Bool?

        /// Whether the window's hit test at the centre of the reported frame (where an assistive application clicks)
        /// finds the control.
        let reportedCentreHits: Bool

        /// The reported frame has the drawn one's centre and holds it (a button's cell reports its 1 pt bezel round it).
        var reportedExactly: Bool {
            abs(reported.midX - drawn.midX) < 0.5 && abs(reported.midY - drawn.midY) < 0.5 && reported.insetBy(dx: -0.5, dy: -0.5).contains(drawn)
        }
    }

    static func measure(_ name: String, _ part: NSView, in window: NSWindow) -> Measured {
        let drawn = part.convert(part.bounds, to: nil)
        let centre = NSPoint(x: drawn.midX, y: drawn.midY)
        let hit = hit(centre, in: window)
        let reported = window.convertFromScreen(accessibilityFrame(of: part))
        let down = NSEvent.mouseEvent(
            with: .leftMouseDown, location: centre, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1
        )
        return Measured(
            name: name, drawn: drawn, reported: reported,
            isHit: hit.map { $0 === part || $0.isDescendant(of: part) } == true, hitName: hit.map { String(describing: type(of: $0)) } ?? "nothing",
            takesFirstClick: part is NSControl ? hit?.acceptsFirstMouse(for: down) : nil,
            reportedCentreHits: Self.hit(NSPoint(x: reported.midX, y: reported.midY), in: window).map { $0 === part || $0.isDescendant(of: part) } == true
        )
    }

    /// The view the window's hit test finds at `point`, in the window's coordinates: the frame view's, which is where
    /// `NSWindow` looks for the view a click lands on.
    static func hit(_ point: NSPoint, in window: NSWindow) -> NSView? {
        // `hitTest(_:)` takes a point in the superview's coordinates: the content view's superview is the frame view, whose
        // coordinates are the window's.
        window.contentView?.hitTest(point)
    }

    /// The frame Accessibility reports for `part`, in screen coordinates: for a control, its cell's, the element AppKit
    /// serves an assistive application (`VoiceOverGroup.element(of:)`).
    static func accessibilityFrame(of part: NSView) -> NSRect {
        if let control = part as? NSControl, let cell = control.cell {
            return cell.accessibilityFrame()
        }
        return part.accessibilityFrame()
    }

    /// A left mouse-down at `point` in the window's coordinates, as AppKit delivers one to `window`.
    static func mouseDown(at point: NSPoint, in window: NSWindow) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1
        ))
    }

    /// Clicks at `point` the view the window's hit test found there, by AppKit's rule for a click: while the window is
    /// not key (`windowIsKey` false: the click that brings it forward from another app) the view gets the click only
    /// when it takes the first click (`acceptsFirstMouse(for:)`), else the click only brings the window forward; in the
    /// key window it always gets it. A button that gets it is pressed: the click its mouse-down and mouse-up make. A
    /// button's own mouse-down tracks the mouse until a real mouse-up, which never comes to a test (as the timeline's
    /// table does, `SenderProfileClickTests.click`); a real click is row A16's. Whether the view got the click.
    static func click(_ hit: NSView?, at point: NSPoint, in window: NSWindow, windowIsKey: Bool, app: CapabilityApp) async throws -> Bool {
        guard let hit else {
            return false
        }
        let down = try mouseDown(at: point, in: window)
        guard windowIsKey || hit.acceptsFirstMouse(for: down) else {
            return false
        }
        await app.act { (hit as? NSButton)?.performClick(nil) }
        return true
    }

    /// Chooses Edit message in the message menu card the window shows, as a click on the item does.
    static func chooseEditMessage(in app: CapabilityApp) async throws {
        let window = try app.window
        try await app.settle("the message menu card") { MenuCard.showing(in: window.window) != nil }
        let card = try #require(MenuCard.showing(in: window.window))
        let titles = card.view.cardMenu.items.map { MenuCardLayout.words(of: $0).title }
        let edit = try #require(titles.firstIndex(of: "Edit message"), "the message menu lists \(titles)")
        await app.act { card.view.choose(edit) }
    }

    /// The pixels where `text` lies that the editor's text adds to the window: the window's content view drawn in this
    /// process over the text's frame, once as it is and once with the text view hidden, compared pixel by pixel. Ink of
    /// the row under the editor, or of anything else, does not count; an editor drawn under an opaque row, transparent,
    /// or without its letters adds none.
    static func inkedPixels(of text: NSView, in window: MainWindowController) throws -> Int {
        let content = try #require(window.window?.contentView)
        content.layoutSubtreeIfNeeded()
        let rect = text.convert(text.bounds, to: content).intersection(content.bounds)
        let shown = try render(content, in: rect)
        text.isHidden = true
        let without = try render(content, in: rect)
        text.isHidden = false
        return zip(shown, without).count { abs($0.0 - $1.0) + abs($0.1 - $1.1) + abs($0.2 - $1.2) > 0.6 }
    }

    /// The sRGB colours of `rect` of `view`, drawn in this process, row by row.
    static func render(_ view: NSView, in rect: NSRect) throws -> [(Double, Double, Double)] {
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: rect))
        view.cacheDisplay(in: rect, to: rep)
        var pixels: [(Double, Double, Double)] = []
        for y in 0..<rep.pixelsHigh {
            for x in 0..<rep.pixelsWide {
                let colour = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)
                pixels.append((Double(colour?.redComponent ?? 0), Double(colour?.greenComponent ?? 0), Double(colour?.blueComponent ?? 0)))
            }
        }
        return pixels
    }
}
