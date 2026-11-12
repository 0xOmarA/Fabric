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

/// Pinned messages through the app as it ships (PLAN W15.2; trace row CAP-pins): Alice pins Bob's message from its row,
/// and tuwunel and Bob's nio client hold the room's `m.room.pinned_events` naming it; the reverse, Bob's pin from nio,
/// marks Alice's row pinned. The pattern is `SendReceiveCapabilityTests`'.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct PinCapabilityTests {
    /// Alice, whom Bob made a moderator, takes Pin to Conversation on Bob's message's row: tuwunel serves the room's
    /// pinned list as that message alone, sent by her, nio delivers the state event to Bob, and the row then offers Unpin
    /// from Conversation in place of Pin.
    @Test func pinFromTheRowReachesNioAndTuwunel() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            try await scenario.server.setPowerLevel(of: alice.userID, to: 50, in: room, as: bob.account)
            let message = try await bob.sendText("Offsite agenda", to: room)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            try await app.settle("Bob's message offering Pin to Conversation") {
                app.offeredActions(on: message).contains(TimelineRowAction.pin.title)
            }

            // Act
            try await app.perform(.pin, on: message)
            try await app.settle("Bob's message pinned in Alice's timeline") { Self.pinned(message, in: app) }

            // Assert
            let pinStates = try await scenario.server.messageEvents(of: room, as: bob.account).filter { $0.type == "m.room.pinned_events" }
            let atNio = try await bob.messageEvents(in: room).filter { $0.type == "m.room.pinned_events" }
            #expect(try await scenario.server.pinnedEvents(of: room, as: bob.account) == [message])
            #expect(pinStates.map(\.sender) == [alice.userID])
            #expect(atNio.map(\.event) == pinStates.map(\.event))
            #expect(atNio.map(\.pinned) == [[message]])
            #expect(app.offeredActions(on: message).contains(TimelineRowAction.unpin.title))
            #expect(!app.offeredActions(on: message).contains(TimelineRowAction.pin.title))
        }
    }

    /// Bob pins Alice's message from nio (the state event sent by nio's own client with his session): her open room marks
    /// the row pinned, and, since her power does not reach the pinned list's level, offers her neither Pin nor Unpin on it.
    @Test func pinFromNioMarksTheRowPinned() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            try await app.send("Offsite agenda")
            try await app.settle("the sent message placed in Alice's timeline") {
                (try? app.shownMessages().contains { $0.sender == alice.userID }) == true
            }
            let message = try #require(try app.shownMessages().first { $0.sender == alice.userID }).event

            // Act
            _ = try await bob.pin([message], in: room)
            try await app.settle("Alice's message pinned in her timeline") { Self.pinned(message, in: app) }

            // Assert
            let offered = app.offeredActions(on: message)
            #expect(!offered.contains(TimelineRowAction.pin.title))
            #expect(!offered.contains(TimelineRowAction.unpin.title))
            #expect(offered.contains(TimelineRowAction.copyLink.title))
        }
    }

    /// Whether the conversation's row of `event` shows it pinned.
    static func pinned(_ event: EventId, in app: CapabilityApp) -> Bool {
        guard let item = try? app.shownItem(event), let header = TimelineRowHeader.header(of: item.content) else {
            return false
        }
        return header.pinned == .pinned
    }
}
