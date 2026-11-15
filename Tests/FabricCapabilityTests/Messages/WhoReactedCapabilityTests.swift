import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Who reacted, through the app as it ships (DESIGN.md C49; the owner: "I cannot see who reacted to a message"): Bob and
/// Carol react to Bob's message from their own clients, and the tooltip of the pill in Alice's open conversation names
/// them by the names her timeline shows; it follows Carol taking hers back and Bob changing his name while it is on
/// screen, and reading it asks the server for nothing. The tooltip is read as the pointer would find it at the middle of
/// the pill in the main window (its content view is flipped, as in the owner's build); no tooltip window opens and no
/// event is sent.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct WhoReactedCapabilityTests {
    /// Bob and Carol react with 🎉 to Bob's message: Alice's pill names both; Carol removes hers and the pill names Bob
    /// alone; Bob becomes "Robert" and the pill says so. Reading the tooltip makes no request of the server.
    @Test(arguments: HomeserverKind.allCases) func whoReactedTooltipFollowsTheServer(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let carol = try await scenario.server.counterpart(prefix: "carol")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            try await bob.setDisplayName("Bob Rivera")
            try await carol.setDisplayName("Carol Diaz")
            let room = try await bob.createRoom(named: "Plans", members: [alice, carol.account])
            let message = try await bob.sendText("Offsite on Friday", to: room)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            try await app.settle("Bob's message in Alice's timeline") { (try? app.shownItem(message)) != nil }

            // Act
            _ = try await bob.react(to: message, with: "🎉", in: room)
            let carols = try await carol.react(to: message, with: "🎉", in: room)
            let both = "Bob Rivera and Carol Diaz reacted with Party Popper"
            try await app.settle("both reactors named") { (try? Self.tooltip(on: message, in: app)) == both }
            let mark = try await app.listener.logMark()
            let named = try Self.tooltip(on: message, in: app)
            let namedAgain = try Self.tooltip(on: message, in: app)
            let asked = try await app.listener.log(since: mark).filter { !$0.path.hasPrefix("/_matrix/client/v3/sync") }
            _ = try await carol.redact(carols, in: room)
            try await app.settle("Carol's reaction gone") { (try? Self.tooltip(on: message, in: app)) == "Bob Rivera reacted with Party Popper" }
            let afterRemoval = try Self.tooltip(on: message, in: app)
            try await bob.setDisplayName("Robert")
            try await app.settle("Bob's new name") { (try? Self.tooltip(on: message, in: app)) == "Robert reacted with Party Popper" }
            let afterRename = try Self.tooltip(on: message, in: app)

            // Assert
            #expect(named == both)
            #expect(namedAgain == both)
            #expect(asked.isEmpty, "requests while the tooltip was read: \(asked.map { "\($0.method) \($0.path)" })")
            #expect(afterRemoval == "Bob Rivera reacted with Party Popper")
            #expect(afterRename == "Robert reacted with Party Popper")
        }
    }

    /// The tooltip the pointer finds resting at the middle of the first pill of `event`'s row in the conversation: the
    /// tooltip the pill's rectangle answers there, without its bidirectional isolates; nil when something other than the
    /// conversation lies over the pill.
    static func tooltip(on event: EventId, in app: CapabilityApp) throws -> String? {
        let row = try app.rowView(of: event, in: .conversation)
        row.layoutSubtreeIfNeeded()
        guard let pill = row.pillFrames.first else {
            return nil
        }
        let frame = row.convert(pill, to: nil)
        // Nothing lies over the pill: the main window's hit test there reaches the conversation's table, which takes the
        // hit test of its rows' parts, or a part of this row.
        guard case .view(let hit) = row.windowHit(at: CGPoint(x: frame.midX, y: frame.midY)), hit is TimelineTableView || hit.isDescendant(of: row) else {
            return nil
        }
        return row.pillToolTip(at: CGPoint(x: frame.midX, y: frame.midY)).map { String($0.unicodeScalars.filter { !(0x2066...0x2069).contains($0.value) }.map(Character.init)) }
    }
}
