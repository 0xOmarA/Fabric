import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// A search result looked at is not a conversation read (the rule: nothing another person sees follows from looking,
/// searching or selecting). Bob has written in three conversations; Alice searches, and choosing a result by the arrow
/// keys or one click shows its conversation beside the results as a preview: tuwunel and Bob's nio hold no read receipt
/// of hers, her read marker does not move and Bob sees no typing from her, however long the preview shows with her
/// window in front and her input recent. Return or a double click opens the result for real, and the receipt comes as it
/// does for any conversation opened.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SearchPreviewCapabilityTests {
    /// Alice arrows down through the three results, each conversation shown for longer than the receipt gate's dwell:
    /// no receipt of hers at tuwunel or nio in any of them, and no read marker. Return on the third opens it, and her
    /// receipt of Bob's message arrives in that conversation only.
    @Test func arrowingThroughResultsSendsNothingUntilReturnOpensOne() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let three = try await Self.threeConversations(in: scenario)
            let app = three.app
            try await app.searchMessages(for: "lantern")
            try await app.attend()

            // Act
            var previewed: [RoomId] = []
            for _ in three.rooms {
                try await Self.pressDownArrow(in: app)
                previewed.append(try #require(try app.session.shownRoom))
                try await scenario.server.timeline.advance(by: AttentionFacts.seenDwell * 3)
                try await app.settle("the preview on screen past the dwell") { true }
            }
            let whilePreviewed = try await Self.aliceSeen(in: three, scenario: scenario)
            let opened = try #require(previewed.last)
            let results = try Self.results(of: app)
            await app.act { results.document.insertNewline(nil) }
            try await scenario.server.timeline.advance(by: AttentionFacts.seenDwell * 3)
            try await app.settle("Alice's receipt in the conversation she opened", untilAsync: {
                (try? await scenario.server.served(opened, as: three.bob.account).receipts.contains { $0.user == three.alice.userID }) == true
            })
            let afterOpening = try await Self.aliceSeen(in: three, scenario: scenario)
            let openedEvent = try #require(three.sent[opened])

            // Assert
            #expect(Set(previewed) == Set(three.rooms), "the arrow keys previewed \(previewed)")
            #expect(whilePreviewed.receipts.values.flatMap { $0 } == [], "\(whilePreviewed.receipts)")
            #expect(whilePreviewed.atNio.values.flatMap { $0 } == [], "\(whilePreviewed.atNio)")
            #expect(whilePreviewed.markers.values.compactMap { $0 } == [], "\(whilePreviewed.markers)")
            #expect(afterOpening.receipts[opened] == [CapabilityReceipt(user: three.alice.userID, event: openedEvent, thread: "main")])
            #expect(three.rooms.filter { $0 != opened }.flatMap { afterOpening.receipts[$0] ?? [] } == [], "\(afterOpening.receipts)")
        }
    }

    /// Alice chooses one result with one click and types in its message box: Bob sees no typing from her and no receipt.
    /// A double click on the result opens it for real, and her receipt arrives.
    @Test func oneClickAndTypingSendNothingUntilADoubleClickOpensIt() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let three = try await Self.threeConversations(in: scenario)
            let app = three.app
            try await app.searchMessages(for: "lantern")
            try await app.attend()
            let chosen = try #require(three.rooms.dropFirst().first)
            let event = try #require(three.sent[chosen])

            // Act
            _ = try await app.openSearchResult(event)
            try await app.type("on my way")
            try await scenario.server.timeline.advance(by: AttentionFacts.seenDwell * 3)
            try await app.settle("the preview on screen past the dwell") { true }
            let typingAtTuwunel = try await scenario.server.served(chosen, as: three.bob.account).typing
            let typingAtNio = try await three.bob.signals(in: chosen).typing
            let whilePreviewed = try await Self.aliceSeen(in: three, scenario: scenario)
            let results = try Self.results(of: app)
            let card = try #require(results.cards.first { $0.result.record.event == event })
            let window = try app.window
            let frame = card.convert(card.bounds, to: nil)
            let doubleClick = try #require(NSEvent.mouseEvent(
                with: .leftMouseDown, location: CGPoint(x: frame.midX, y: frame.midY), modifierFlags: [], timestamp: 0,
                windowNumber: window.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 2, pressure: 1))
            let doubleRelease = try #require(NSEvent.mouseEvent(
                with: .leftMouseUp, location: CGPoint(x: frame.midX, y: frame.midY), modifierFlags: [], timestamp: 0,
                windowNumber: window.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 2, pressure: 1))
            await app.act {
                card.mouseDown(with: doubleClick)
                card.mouseUp(with: doubleRelease)
            }
            try await scenario.server.timeline.advance(by: AttentionFacts.seenDwell * 3)
            try await app.settle("Alice's receipt in the conversation she opened", untilAsync: {
                (try? await scenario.server.served(chosen, as: three.bob.account).receipts.contains { $0.user == three.alice.userID }) == true
            })
            let afterOpening = try await scenario.server.served(chosen, as: three.bob.account).receipts.filter { $0.user == three.alice.userID }
            let shown = try app.session.shownRoom

            // Assert
            #expect(shown == chosen)
            #expect(!typingAtTuwunel.contains(three.alice.userID), "\(typingAtTuwunel)")
            #expect(!typingAtNio.contains(three.alice.userID), "\(typingAtNio)")
            #expect(whilePreviewed.receipts.values.flatMap { $0 } == [], "\(whilePreviewed.receipts)")
            #expect(whilePreviewed.markers.values.compactMap { $0 } == [], "\(whilePreviewed.markers)")
            #expect(afterOpening == [CapabilityReceipt(user: three.alice.userID, event: event, thread: "main")])
        }
    }

    // MARK: Helpers

    /// Three conversations Bob made with Alice, each holding one message of his with "lantern", and Alice's app signed in
    /// with all three in her list, none opened.
    struct Three {
        let app: CapabilityApp
        let alice: TestAccount
        let bob: CapabilityCounterpart
        let rooms: [RoomId]
        let sent: [RoomId: EventId]
    }

    static func threeConversations(in scenario: CapabilityScenario) async throws -> Three {
        let bob = try await scenario.server.counterpart(prefix: "bob")
        let alice = try await scenario.server.registerUser(prefix: "alice")
        var rooms: [RoomId] = []
        var sent: [RoomId: EventId] = [:]
        for name in ["Harbour", "Market", "Station"] {
            let room = try await bob.createRoom(named: name, members: [alice])
            sent[room] = try await bob.sendText("Bring the \(name.lowercased()) lantern", to: room)
            rooms.append(room)
        }
        let app = try await scenario.launchApp()
        let session = try await app.signIn(alice)
        try await app.settle("the three conversations in the list") {
            rooms.allSatisfy { room in session.listModel.content.items.contains { $0.id == room } }
        }
        return Three(app: app, alice: alice, bob: bob, rooms: rooms, sent: sent)
    }

    /// What of Alice's reading Bob sees in each of the three conversations: her public receipts at tuwunel and at nio,
    /// and where her read marker stands at tuwunel.
    static func aliceSeen(in three: Three, scenario: CapabilityScenario) async throws
        -> (receipts: [RoomId: [CapabilityReceipt]], atNio: [RoomId: [CapabilityReceipt]], markers: [RoomId: EventId?])
    {
        var receipts: [RoomId: [CapabilityReceipt]] = [:]
        var atNio: [RoomId: [CapabilityReceipt]] = [:]
        var markers: [RoomId: EventId?] = [:]
        for room in three.rooms {
            receipts[room] = try await scenario.server.served(room, as: three.bob.account).receipts.filter { $0.user == three.alice.userID }
            atNio[room] = try await three.bob.signals(in: room).receipts.filter { $0.user == three.alice.userID }
            markers[room] = .some(try await scenario.server.readMarker(in: room, of: three.alice))
        }
        return (receipts, atNio, markers)
    }

    /// The window's results card.
    static func results(of app: CapabilityApp) throws -> SearchResultsPageController {
        guard let search = try app.window.search else {
            throw CapabilityFailure.rested("a search", report: "the window has no search")
        }
        return search.page
    }

    /// Presses the down arrow in the results list, as the keyboard does: the table moves its selection to the next
    /// result, which shows its conversation beside the results.
    static func pressDownArrow(in app: CapabilityApp) async throws {
        let results = try results(of: app)
        let window = try app.window
        let before = results.chosen
        let down = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.numericPad, .function], timestamp: 0, windowNumber: window.window?.windowNumber ?? 0,
            context: nil, characters: "\u{F701}", charactersIgnoringModifiers: "\u{F701}", isARepeat: false, keyCode: 125
        ))
        await app.act { results.document.keyDown(with: down) }
        try await app.settle("the next result chosen and its conversation beside the results") {
            results.chosen != nil && results.chosen != before && !window.timeline.displayed.isEmpty
        }
    }
}
