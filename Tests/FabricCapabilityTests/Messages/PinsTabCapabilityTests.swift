import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricStrings
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The conversation header's Pins tab through the app as it ships (DESIGN.md 3.13.7), against tuwunel and Synapse: Bob
/// pins and unpins from nio's own client, and Alice's open Pins tab follows the room's `m.room.pinned_events` as the
/// server syncs it, without a reload; Alice, whose power does not reach the pinned list's level, is offered no Unpin.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct PinsTabCapabilityTests {
    /// Alice opens the Pins tab of Bob's room, which pins nothing: it says pinned messages appear here (she may not pin).
    /// Bob pins his two messages, then unpins the first: her tab lists both in the list's order, then only the second,
    /// with the header's count following, and each card's menu offers the message menu's Copy text and Copy link, no Unpin.
    @Test(arguments: HomeserverKind.allCases)
    func pinsTabFollowsAnotherClientsPinsAndOffersNoUnpinWithoutThePower(_ homeserver: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: homeserver) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let first = try await bob.sendText("Offsite agenda", to: room)
            let second = try await bob.sendText("Room booked", to: room)
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            let window = try app.window
            await app.act { window.header.select(.pins) }
            try await app.settle("the empty Pins tab") { (window.pinsTab?.stateView as? TextStateView) != nil }
            let emptyBody = (window.pinsTab?.stateView as? TextStateView)?.bodyLabel?.stringValue.replacingOccurrences(of: "\u{00A0}", with: " ")

            // Act
            _ = try await bob.pin([first, second], in: room)
            try await app.settle("both of Bob's pins listed") { Self.events(in: window) == [first, second] && window.header.pinCount == 2 }
            let listed = Self.events(in: window)
            let menu = window.pinsTab?.menu(of: first).items.map(\.title)
            let actions = window.pinsTab?.card(of: first)?.target.accessibilityCustomActions()?.map(\.name)
            _ = try await bob.pin([second], in: room)
            try await app.settle("Bob's first pin gone") { Self.events(in: window) == [second] && window.header.pinCount == 1 }
            let afterUnpin = Self.events(in: window)

            // Assert
            #expect(emptyBody == L10n.pinsTabEmptyBody())
            #expect(listed == [first, second])
            #expect(menu == [L10n.pinsMenuViewInConversation(), "", L10n.messageMenuCopy(), L10n.messageMenuCopyLink()])
            #expect(actions == [L10n.messageMenuCopy(), L10n.messageMenuCopyLink()])
            #expect(afterUnpin == [second])
            #expect(try await scenario.server.pinnedEvents(of: room, as: bob.account) == [second])
        }
    }

    /// The events of the Pins tab's cards, in their shown order; empty while the tab does not show.
    static func events(in window: MainWindowController) -> [EventId] {
        (window.pinsTab?.shownCards ?? []).compactMap { card in
            guard let event = card.row.item?.shownEvent else {
                return nil
            }
            return event
        }
    }
}
