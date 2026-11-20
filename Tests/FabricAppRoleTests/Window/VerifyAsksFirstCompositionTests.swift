import AppKit
import FabricAPI
import FabricAccount
@testable import FabricAppRole
import FabricCore
import FabricSQLite
import FabricStore
import FabricTestScratchTesting
import FabricTestStore
import FabricUI
import Foundation
import Testing

/// Verify on a person, the one function the member menu's, the person page's and the Conversation menu's Verify call,
/// through the production composition: with no direct chat it asks first, since the request starts a chat and invites
/// the person, which they see; with a joined direct chat it asks nothing; a request that fails says why.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct VerifyAsksFirstCompositionTests {
    /// Alice, who shares Room 0 with the account and no direct chat.
    static let alice = AppScene.alice

    /// No direct chat with Alice: Verify asks "Verifying Alice starts a direct chat with them and sends a verification
    /// request." with Start Chat and Verify; Cancel creates no room and sends nothing.
    @Test func verifyWithNoDirectChatAsksFirstAndCancelCreatesNothing() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        await open.waitUntilOwned()
        let window = open.window
        let session = open.session
        open.scene.prompts.confirmation = .cancelled

        // Act
        await open.scene.settled { window.verify(Self.alice, name: "Alice", in: session) }
        await open.scene.settle { !open.scene.prompts.confirmations.isEmpty }
        _ = await open.scene.rest()
        let asked = open.scene.prompts.confirmations.map { ($0.message, $0.confirmTitle) }
        let created = open.scene.transport.count(.post, "/_matrix/client/v3/createRoom")
        let work = try await open.scene.intentKinds(of: open.account.key)
        await open.close()

        // Assert
        #expect(asked.map(\.0) == ["Verifying \u{2068}Alice\u{2069} starts a direct chat with them and sends a verification request."])
        #expect(asked.map(\.1) == ["Start Chat and Verify"])
        #expect(created == 0)
        #expect(!work.contains("sync.openDM"))
    }

    /// A joined direct chat with Carol: Verify asks nothing.
    @Test func verifyWithADirectChatAsksNothing() async throws {
        // Arrange
        let open = try await DetailsActionsCompositionTests.launchWithDirectChat()
        let window = open.window
        let session = open.session

        // Act
        await open.scene.settled { window.verify(DetailsActionsCompositionTests.carol, name: "Carol Chen", in: session) }
        _ = await open.scene.rest()
        let asked = open.scene.prompts.confirmations.count
        await open.close()

        // Assert
        #expect(asked == 0)
    }

    /// No direct chat, Start Chat and Verify chosen, and the account's store refusing writes: the window says the
    /// request could not be saved, once.
    @Test func aVerifyThatFailsSaysWhy() async throws {
        // Arrange
        var account: SQLiteTestWorld?
        let open = try await OpenWindow.launch(rooms: 1, messages: 1) { scene, registered in
            account = try TestStorage.world(at: StoreLocation(root: scene.paths, account: registered.key).paths.directory)
        }
        let store = try #require(account)
        let window = open.window
        let session = open.session
        open.scene.prompts.confirmation = .confirmed
        let faultAt = try #require(SQLiteIOOrdinal((store.ledger.lastOrdinal?.value ?? 0) + 1))
        store.arm([SQLiteFaultRule(at: faultAt, .fullUntilReleased)])
        let lastAtArm = store.ledger.lastOrdinal

        // Act
        await open.scene.settled { window.verify(Self.alice, name: "Alice", in: session) }
        await open.scene.settle { !open.scene.prompts.informations.isEmpty }
        let said = open.scene.prompts.informations
        let confirmations = open.scene.prompts.confirmations.count
        let events = store.ledger.events.filter { $0.ordinal >= faultAt }
        store.releaseFull()
        await open.close()

        // Assert
        let firstRefused = events.first { if case .failed = $0.outcome { true } else { false } }
        let inboxCalls = events.lazy.filter { $0.file.hasPrefix("inbox.sqlite") }.prefix(8)
        #expect(said == ["Fabric could not save this on your Mac."], """
            Confirmations: \(confirmations). Fault ordinal: \(faultAt). Last call after arming: \(String(describing: lastAtArm)). \
            First I/O at or after the fault ordinal: \(String(describing: events.first)). \
            First refused I/O: \(String(describing: firstRefused)). Inbox I/O: \(Array(inboxCalls))
            """)
    }
}
