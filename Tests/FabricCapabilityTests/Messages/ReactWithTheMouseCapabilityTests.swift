import AppKit
import FabricComponents
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRichText
import FabricStrings
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Reacting with a mouse through the app as it ships, against tuwunel (owner, 2026-11-13: rows K6 and B5 saw no
/// reaction reach the server): the emoji picker is the app's own, opened from the hover bar's Add Reaction and from the
/// message's context menu, and an emoji is chosen by a mouse down and up delivered to the view the main window's own
/// hit test finds under the emoji (the main window's content view is flipped, as in the owner's build).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ReactWithTheMouseCapabilityTests {
    /// Clicks the `index`th emoji the open picker of `app`'s window shows at the centre of its Accessibility frame, where
    /// an assistive application or the real-click driver aims, through the window's hit test: the grid takes a
    /// press and chooses on release. Returns the key the reaction is sent with and what the hit test found there.
    static func clickEmoji(at index: Int, in app: CapabilityApp) throws -> (key: String, hit: String) {
        let window = try #require(app.window.window)
        let picker = try #require(EmojiPickerController.showing(in: window), "no emoji picker shows")
        picker.pickerView.layoutSubtreeIfNeeded()
        let grid = picker.pickerView.grid
        let cells = (grid.accessibilityChildren() ?? []).compactMap { $0 as? PressableElement }
        let cell = try #require(cells.dropFirst(index).first, "the picker shows \(cells.count) emoji")
        let frame = window.convertFromScreen(cell.accessibilityFrame())
        let point = NSPoint(x: frame.midX, y: frame.midY)
        let key = ReactionKey.outgoing(try #require(grid.layout.items.dropFirst(index).first).entry.emoji)
        let hit = try #require(window.contentView?.hitTest(point), "the window hits nothing under the emoji")
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(
                NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            if type == .leftMouseDown {
                hit.mouseDown(with: event)
            } else {
                hit.mouseUp(with: event)
            }
        }
        return (key, String(describing: type(of: hit)))
    }

    /// Alice opens the picker from the hover bar's Add Reaction on Bob's message and clicks its first emoji, then opens it
    /// from the message's context menu (Add reaction…) and clicks its second: tuwunel holds both her `m.reaction`s, each
    /// an annotation of Bob's message with the key she clicked, and the row shows both pills as hers.
    @Test func aReactionChosenWithTheMouseReachesTheServer() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let message = try await bob.sendText("Offsite on Friday", to: room)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            try await app.settle("Bob's message in Alice's timeline") { (try? app.shownItem(message)) != nil }
            app.prompts.showsRealPicker = true

            // Act
            try await app.pressHoverCell(L10n.actionsAddReaction(), on: message)
            let first = try Self.clickEmoji(at: 0, in: app)
            try await app.settle("the first reaction placed") { Self.reactions(on: message, in: app).contains { $0.key == first.key && Self.isPlaced($0.own) } }
            let row = try app.rowView(of: message, in: .conversation)
            let event = try #require(
                NSEvent.mouseEvent(
                    with: .rightMouseDown, location: row.convert(NSPoint(x: row.bounds.maxX - 24, y: row.bounds.midY), to: nil), modifierFlags: [],
                    timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            let menu = try #require(row.contextMenu(for: event))
            let react = try #require(menu.items.firstIndex { $0.title == L10n.actionsMenuAddReaction() }, "\(menu.items.map(\.title))")
            await app.act { menu.performActionForItem(at: react) }
            let second = try Self.clickEmoji(at: 1, in: app)
            try await app.settle("the second reaction placed") { Self.reactions(on: message, in: app).contains { $0.key == second.key && Self.isPlaced($0.own) } }

            // Assert
            let atTuwunel = try await scenario.server.messageEvents(of: room, as: bob.account).filter { $0.type == "m.reaction" }
            #expect(first.hit == "ComposerEmojiGridView" && second.hit == "ComposerEmojiGridView", "\(first.hit), \(second.hit)")
            #expect(first.key != second.key)
            #expect(atTuwunel.map(\.sender) == [alice.userID, alice.userID])
            let relations = atTuwunel.compactMap(\.relation)
            #expect(relations.count == 2)
            #expect(relations.contains(CapabilityRelation(type: "m.annotation", event: message, key: first.key)))
            #expect(relations.contains(CapabilityRelation(type: "m.annotation", event: message, key: second.key)))
            #expect(Set(Self.reactions(on: message, in: app).map(\.key)) == [first.key, second.key])
        }
    }

    /// The reaction pills the row of `event` shows, in order; none while the row is not a message.
    static func reactions(on event: EventId, in app: CapabilityApp) -> [ShownReaction] {
        ReactCapabilityTests.reactions(on: event, in: app)
    }

    /// Whether the account's reaction has the event the server gave it.
    static func isPlaced(_ own: OwnReactionMark) -> Bool {
        ReactCapabilityTests.isPlaced(own)
    }
}
