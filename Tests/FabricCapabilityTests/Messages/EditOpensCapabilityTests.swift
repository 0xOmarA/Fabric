import AppKit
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
        /// Edit message in the menu card a right-click on the message opens (C65).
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
            let row = try #require(window.timeline.displayed.firstIndex { $0.id == .item(.event(original)) })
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
            await app.act { _ = row.menu(for: click) }
            try await chooseEditMessage(in: app)
        }
        try await app.settle("the editor in the message's row") { (try? app.window.pane.inlineEditor) != nil }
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
