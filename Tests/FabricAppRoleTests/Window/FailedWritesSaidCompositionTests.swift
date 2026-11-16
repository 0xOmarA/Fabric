import AppKit
import FabricAccount
@testable import FabricAppRole
import FabricCore
import FabricPresentation
import FabricSQLite
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestStore
import FabricUI
import Foundation
import Testing

/// Every press whose local write fails says so in the window, through the production composition (A11): the account's
/// store refuses writes (the test file system holds the disk full over the account's folder, where its inbox lives),
/// and each press then shows "Fabric could not save this on your Mac." once, as Pin and Send Anyway already do. Before
/// the fix each of these only logged.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct FailedWritesSaidCompositionTests {
    /// Alice's message in Room 0.
    nonisolated static let message = try! EventId("$m0-0:fabric.test")

    /// The sentence a refused write says.
    static let refusal = "Fabric could not save this on your Mac."

    /// Each press, with the disk full: the reaction pill, Mark as Read and Unread from the list's menu and the
    /// Conversation menu, Hide Alerts from both, Low Priority, the bell's and the details' notification level, the
    /// details' key sharing, Delete, Try Again, Delete unsent, Block, Unblock and Show When I'm Online. The bell's levels
    /// are each chosen in turn: the ones that differ from the room's write, and each of those says so.
    @Test func everyPressWhoseWriteFailsSaysSo() async throws {
        // Arrange
        var account: SQLiteTestWorld?
        let open = try await OpenWindow.launch(rooms: 2, messages: 1) { scene, registered in
            account = try TestStorage.world(at: StoreLocation(root: scene.paths, account: registered.key).paths.directory)
        }
        let store = try #require(account)
        let window = open.window
        let session = open.session
        let room = open.rooms[0]
        let key = TimelineKey(account: open.account.key, room: room, thread: .main)
        try await open.showRoomWithRows(room)
        window.openConversationDetails(tab: .about)
        await open.scene.settle { window.details.facts?.notifications != nil }
        let row = try #require(window.timeline.displayed.first { $0.id == .item(.event(Self.message)) })
        let level = try #require(window.details.facts?.notifications)
        let other: DetailsNotificationLevel = DetailsPlan.notifications(level).level == .everyMessage ? .hidden : .everyMessage
        let bob = try UserId("@bob:fabric.test")
        store.arm([SQLiteFaultRule(at: try #require(SQLiteIOOrdinal((store.ledger.lastOrdinal?.value ?? 0) + 1)), .fullUntilReleased)])
        var said: [String: [String]] = [:]

        // Act
        let presses: [(String, @MainActor () -> Void)] = [
            ("reaction", { window.interact(.toggleReaction("👍"), on: row, in: key, anchor: nil) }),
            ("list Mark as Unread", { window.setRead(room, to: false, in: session) }),
            ("list Mark as Read", { window.setRead(open.rooms[1], to: true, in: session) }),
            ("list Hide Alerts", { window.setAlertsHidden(room, to: true, in: session) }),
            ("Conversation › Hide Alerts", { window.toggleAlerts() }),
            ("Low Priority", { window.setLowPriority(room, to: true, in: session) }),
            ("bell level", { (0..<3).forEach { window.notificationLevelChosen(Self.item(tag: $0)) } }),
            ("details level", { window.handleDetails(.notificationLevel(other), room: room) }),
            ("key sharing", { window.handleDetails(.keySharing(.verifiedDevices), room: room) }),
            ("Delete", { window.deleteEvent(Self.message, in: key) }),
            ("Try Again", { window.retryOutgoing(TransactionId.generate(), in: key) }),
            ("Delete unsent", { window.discardOutgoing(TransactionId.generate(), in: key) }),
            ("Block", { window.confirmBlock(bob, name: "Bob") }),
            ("Unblock", { window.unblock(bob) }),
            ("Show When I'm Online", { window.toggleShowOnline(Self.item(tag: 0)) }),
        ]
        for (name, press) in presses {
            let before = open.scene.prompts.informations.count
            await open.scene.settled { press() }
            await open.scene.settle { open.scene.prompts.informations.count > before }
            said[name] = Array(open.scene.prompts.informations.dropFirst(before))
        }
        store.releaseFull()
        await open.close()

        // Assert
        for (name, _) in presses where name != "bell level" {
            #expect(said[name] == [Self.refusal], "\(name) said \(said[name] ?? [])")
        }
        let bell = said["bell level"] ?? []
        #expect(!bell.isEmpty && bell.allSatisfy { $0 == Self.refusal }, "the bell said \(bell)")
    }

    /// A menu item standing for the one chosen, at `tag`, unchecked.
    static func item(tag: Int) -> NSMenuItem {
        let item = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        item.tag = tag
        item.state = .off
        return item
    }
}
