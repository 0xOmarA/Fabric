import AppKit
import FabricAppRole
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricPresentation
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Foundation
import Testing

/// A message the trust policy holds back (DESIGN 3.12.2 `blocked(.trustPolicy)`, C69; EI 1.18) through the production
/// composition: Alice, a member of the encrypted room, published a new master key since the account pinned hers, so the
/// owner parks the account's message there. Its row offers Review Devices…, Send Anyway and Delete Message, and each does
/// what the encryption design says: Review Devices… shows Alice, whose profile offers Verify; Send Anyway accepts her
/// changed identity, which releases the message; Delete Message drops it. The oracles are the row's fixes, the
/// inspector, Alice's pin and the message's phase in the store.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct HeldMessageCompositionTests {
    /// Review Devices… opens the profile of the person whose changed identity holds the message (with its Verify), and
    /// changes nothing: the message stays held and Alice's change unaccepted.
    @Test func reviewDevicesShowsThePersonHoldingTheMessage() async throws {
        // Arrange
        let (open, send, row) = try await Self.heldMessage()
        let window = open.window

        // Act
        let offered = SendingFixes.of(row)
        window.pane.perform(.reviewDevices, on: row, in: Self.key(open))
        await open.scene.settle { window.inspector.content == .profile(AppScene.alice) }
        await open.commandsSettled()
        let pin = try await Self.alicesPin(in: open)
        let item = try await Self.item(send.transaction, in: open)
        await open.close()

        // Assert
        #expect(offered?.inline == .reviewDevices)
        #expect(offered?.actions == [.reviewDevices, .sendAnyway, .deleteUnsent])
        #expect(window.statistics.heldDeviceReviews == 1)
        #expect(pin == .changedUnacknowledged)
        #expect(item?.phase == .blocked(.trustPolicy))
    }

    /// Send Anyway accepts Alice's changed identity (her pin is `pinned` on the new key), which reopens the held message
    /// in the same transaction: it is no longer held, and nothing was said to the user.
    @Test func sendAnywayAcceptsTheChangeAndReleasesTheMessage() async throws {
        // Arrange
        let (open, send, row) = try await Self.heldMessage()

        // Act
        open.window.pane.perform(.sendAnyway, on: row, in: Self.key(open))
        let released = await SendQueueCompositionTests.settledItem(send.transaction, in: open) { $0.phase != .blocked(.trustPolicy) }
        await open.commandsSettled()
        let pin = try await Self.alicesPin(in: open)
        await open.close()

        // Assert
        #expect(released != nil && released != .gone)
        #expect(pin == .pinned)
        #expect(open.window.statistics.heldSendsReleased == 1)
        #expect(open.scene.prompts.informations.isEmpty)
    }

    /// Delete Message drops the held message, and accepts nothing: Alice's change stays unaccepted.
    @Test func deleteMessageDropsTheHeldMessage() async throws {
        // Arrange
        let (open, send, row) = try await Self.heldMessage()

        // Act
        let offered = SendingFixes.of(row)?.actions ?? []
        open.window.pane.perform(.deleteUnsent, on: row, in: Self.key(open))
        let gone = await SendQueueCompositionTests.settledItem(send.transaction, in: open) { _ in false }
        await open.commandsSettled()
        let pin = try await Self.alicesPin(in: open)
        await open.close()

        // Assert
        #expect(offered.contains(.deleteUnsent))
        #expect(gone == .gone)
        #expect(pin == .changedUnacknowledged)
    }

    /// The main timeline of the room.
    static func key(_ open: OpenWindow) -> TimelineKey {
        TimelineKey(account: open.account.key, room: SendQueueCompositionTests.room, thread: .main)
    }

    /// Launches over the encrypted room 0 of the account and Alice, Alice's master key pinned and then replaced by a new
    /// one the account has not accepted, submits a message and returns it with its row once the row shows it held.
    static func heldMessage() async throws -> (OpenWindow, SendRoomEventCommand, TimelineItem) {
        let encryption = SceneState(type: "m.room.encryption", content: #"{"algorithm":"m.megolm.v1.aes-sha2"}"#)
        let first = try masterKey(of: AppScene.alice)
        let second = try masterKey(of: AppScene.alice)
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, state: [0: [encryption]]) { scene, account in
            try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
                let nid = try txn.intern(AppScene.alice)
                for master in [first, second] {
                    try CrossSigningKeys.store(ListedCrossSigningKeys(master: master, selfSigning: nil, userSigning: nil), of: AppScene.alice, nid: nid, in: &txn)
                    _ = try IdentityPins.observe(AppScene.alice, nid: nid, in: &txn)
                }
            }
        }
        await open.waitUntilOwned()
        let send = SendQueueCompositionTests.message("held back")
        _ = try await open.session.surface.sends.submit(send, origin: .ui)
        try await open.showRoomWithRows(SendQueueCompositionTests.room)
        var row: TimelineItem?
        await open.scene.settle {
            row = open.window.timeline.displayed.first {
                if case .outgoing(let echo) = $0.content, echo.transaction == send.transaction, echo.phase == .blocked(.trustPolicy), !echo.heldBy.isEmpty {
                    true
                } else {
                    false
                }
            }
            return row != nil
        }
        return (open, send, try #require(row))
    }

    /// A new master key object of `user`, as `/keys/query` lists it.
    static func masterKey(of user: UserId) throws -> CrossSigningKeyObject {
        let key = try Ed25519PrivateKey.generate().publicKey.base64
        let value: JSONValue = ["user_id": user.jsonValue(), "usage": ["master"], "keys": [JSONKey("ed25519:\(key)"): .string(key)]]
        return try CrossSigningKeyObject(json: try JSONDocument.parse(value.encoded()).root)
    }

    /// Alice's pin in the account's store.
    static func alicesPin(in open: OpenWindow) async throws -> PinState? {
        try await open.session.surface.readers.read { snapshot throws(StoreFailure) -> PinState? in
            guard case .interned(let nid) = try snapshot.lookup(AppScene.alice), case .found(let pin) = try IdentityPins.pin(of: nid, in: snapshot) else {
                return nil
            }
            return pin.state
        }.value
    }

    /// The store's outgoing item `transaction`, if it is still there.
    static func item(_ transaction: TransactionId, in open: OpenWindow) async throws -> OutgoingItem? {
        try await open.session.surface.echoes.echoes(in: SendQueueCompositionTests.room).first { $0.transaction == transaction }
    }
}
