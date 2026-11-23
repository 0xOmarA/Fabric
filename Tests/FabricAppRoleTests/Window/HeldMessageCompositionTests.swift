import AppKit
import FabricAppRole
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Foundation
import Testing
@testable import FabricPresentation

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
        #expect(pin == .verifiedThenChanged)
        #expect(item?.phase == .blocked(.trustPolicy))
    }

    /// An old row naming a different holder cannot open someone else from the room's trust warning.
    @Test func reviewDevicesReportsStaleHoldersForTheSelectedMessage() async throws {
        // Arrange
        let (open, _, row) = try await Self.heldMessage(carol: true)
        let stale = try #require(Self.row(row, naming: [Self.carol]))

        // Act
        open.window.pane.perform(.reviewDevices, on: stale, in: Self.key(open))
        await open.commandsSettled()
        let opened = open.window.inspector.content
        let updates = open.scene.prompts.informations
        await open.close()

        // Assert
        #expect(opened != .profile(AppScene.alice))
        #expect(updates.count == 1)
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
        #expect(pin == .verifiedThenChanged)
    }

    /// When both verified identities change, the row names both people and Send Anyway asks before accepting either.
    @Test func sendAnywayWarnsForAVerifiedPersonAndAcceptsEveryoneItsRowNames() async throws {
        // Arrange
        let (open, send, row) = try await Self.heldMessage(carol: true)
        let shown = Self.echo(of: row)?.heldPeople ?? []

        // Act
        open.window.pane.perform(.sendAnyway, on: row, in: Self.key(open))
        let released = await SendQueueCompositionTests.settledItem(send.transaction, in: open) { $0.phase != .blocked(.trustPolicy) }
        await open.commandsSettled()
        let pins = [try await Self.pin(of: AppScene.alice, in: open), try await Self.pin(of: Self.carol, in: open)]
        await open.close()

        // Assert
        #expect(shown.map(\.user) == [AppScene.alice, Self.carol])
        #expect(shown.map(\.verified) == [true, true])
        #expect(open.scene.prompts.confirmations.map(\.message) == [MainWindowController.verifiedChangeQuestion(shown.map(\.name))])
        #expect(pins == [.pinned, .pinned])
        #expect(released != nil && released != .gone)
        #expect(open.window.statistics.heldSendsReleased == 1)
    }

    /// Cancelling the warning for a verified person's changed identity accepts no one: the message stays held, both pins
    /// stay changed, and nothing is recorded.
    @Test func cancellingTheVerifiedWarningAcceptsNoOne() async throws {
        // Arrange
        let (open, send, row) = try await Self.heldMessage(carol: true)
        open.scene.prompts.confirmation = .cancelled

        // Act
        open.window.pane.perform(.sendAnyway, on: row, in: Self.key(open))
        await open.commandsSettled()
        let pins = [try await Self.pin(of: AppScene.alice, in: open), try await Self.pin(of: Self.carol, in: open)]
        let item = try await Self.item(send.transaction, in: open)
        await open.close()

        // Assert
        #expect(open.scene.prompts.confirmations.count == 1)
        #expect(open.window.statistics.heldSendsKept == 1)
        #expect(open.window.statistics.heldSendsReleased == 0)
        #expect(pins == [.verifiedThenChanged, .verifiedThenChanged])
        #expect(item?.phase == .blocked(.trustPolicy))
    }

    /// Send Anyway accepts exactly the people its row named, not those the store holds when it is clicked: a row drawn
    /// before Alice's verified identity changed names only Carol, so Send Anyway on it asks about and accepts Carol alone, and Alice keeps her changed verified pin. The message stays held, and its row then names Alice.
    @Test func sendAnywayAcceptsOnlyThePeopleItsRowNamed() async throws {
        // Arrange
        let (open, send, row) = try await Self.heldMessage(carol: true)
        let drawnEarlier = try #require(Self.row(row, naming: [Self.carol]))

        // Act
        open.window.pane.perform(.sendAnyway, on: drawnEarlier, in: Self.key(open))
        await open.commandsSettled()
        var named: [HeldPerson] = []
        await open.scene.settle {
            named = Self.heldPeople(of: send.transaction, in: open)
            return named.map(\.user) == [AppScene.alice]
        }
        let pins = [try await Self.pin(of: AppScene.alice, in: open), try await Self.pin(of: Self.carol, in: open)]
        let item = try await Self.item(send.transaction, in: open)
        await open.close()

        // Assert
        #expect(open.scene.prompts.confirmations.count == 1)
        #expect(pins == [.verifiedThenChanged, .pinned])
        #expect(item?.phase == .blocked(.trustPolicy))
        #expect(named.map(\.verified) == [true])
    }

    /// Send Anyway on a held row that names no one (drawn while the people holding it were not known) runs the message
    /// again (`sync.retryOutgoing`) and accepts no one. On a row naming Alice, it asks first and records the exact
    /// replacement key. The lease is held elsewhere, so both commands stay in the inbox to be read.
    @Test func sendAnywayWithNobodyNamedRunsTheMessageAgain() async throws {
        // Arrange
        let bench = try await WindowBench.launch(rooms: 1, messages: 1)
        try await bench.open.showRoomWithRows(bench.open.rooms[0])
        let transaction = try TransactionId("held-1")
        var echo = OutgoingEchoItem(transaction: transaction, kind: .message, body: UserText("hi"), phase: .blocked(.trustPolicy), queue: .waiting)
        let unnamed = TimelineItem(id: .item(.outgoing(transaction)), content: .outgoing(echo))
        let master = try Ed25519PrivateKey.generate().publicKey.bytes
        let person = HeldPerson(user: AppScene.alice, name: UserText("Alice"), verified: true, master: master)
        echo.heldPeople = [person]
        bench.scene.prompts.confirmation = .confirmed
        echo.heldBy = [UserText("Alice")]
        let named = TimelineItem(id: .item(.outgoing(transaction)), content: .outgoing(echo))
        let before = try await bench.commandKinds()

        // Act
        bench.window.pane.perform(.sendAnyway, on: unnamed, in: bench.open.timelineKey)
        let restAfterUnnamed = await bench.scene.rest()
        let afterUnnamed = try await bench.commandKinds()
        let promptsAfterUnnamed = bench.scene.prompts.confirmations
        bench.window.pane.perform(.sendAnyway, on: named, in: bench.open.timelineKey)
        let restAfterNamed = await bench.scene.rest()
        let after = try await bench.commandKinds()
        let retries = try await bench.commands(of: RetryOutgoingCommand.self)
        let pins = try await bench.commands(of: PinCommand.self)
        await bench.close()

        // Assert
        #expect(restAfterUnnamed == .resting && restAfterNamed == .resting)
        #expect(afterUnnamed == before + [RetryOutgoingCommand.kind.rawValue])
        #expect(after == afterUnnamed + [PinCommand.kind.rawValue])
        #expect(retries.map(\.item) == [transaction])
        #expect(pins.map(\.user) == [AppScene.alice])
        #expect(pins.map(\.action) == [.acknowledgeChange])
        #expect(pins.first?.master == master)
        #expect(promptsAfterUnnamed.isEmpty)
        #expect(bench.scene.prompts.confirmations.map(\.message) == [MainWindowController.verifiedChangeQuestion([person.name])])
    }

    /// Carol, the third member of the room when `heldMessage` adds her.
    static let carol = try! UserId("@carol:fabric.test")

    /// The echo of `row`, an outgoing row.
    static func echo(of row: TimelineItem) -> OutgoingEchoItem? {
        guard case .outgoing(let echo) = row.content else {
            return nil
        }
        return echo
    }

    /// `row` as it was drawn while only `users` held its message back.
    static func row(_ row: TimelineItem, naming users: [UserId]) -> TimelineItem? {
        guard var echo = echo(of: row) else {
            return nil
        }
        echo.heldPeople = echo.heldPeople.filter { users.contains($0.user) }
        echo.heldBy = echo.heldPeople.map(\.name)
        return TimelineItem(id: row.id, content: .outgoing(echo), placement: row.placement)
    }

    /// The people the shown row of `transaction` names now.
    static func heldPeople(of transaction: TransactionId, in open: OpenWindow) -> [HeldPerson] {
        open.window.timeline.displayed.lazy.compactMap(echo(of:)).first { $0.transaction == transaction }?.heldPeople ?? []
    }

    /// The main timeline of the room.
    static func key(_ open: OpenWindow) -> TimelineKey {
        TimelineKey(account: open.account.key, room: SendQueueCompositionTests.room, thread: .main)
    }

    /// The held row keeps, for each person it names, the changed master key it read, which Send Anyway accepts and nothing
    /// newer (the audit's C-10): the row's key for Alice is the key her pin holds.
    @Test func aHeldRowKeepsTheChangedKeyItShows() async throws {
        // Arrange
        let (open, _, row) = try await Self.heldMessage()

        // Act
        let pinned = try await open.session.surface.readers.read { snapshot throws(StoreFailure) -> [UInt8]? in
            guard case .interned(let nid) = try snapshot.lookup(AppScene.alice), case .found(let pin) = try IdentityPins.pin(of: nid, in: snapshot) else {
                return nil
            }
            return pin.masterKey
        }.value
        await open.close()

        // Assert
        guard case .outgoing(let echo) = row.content else {
            Issue.record("the held row is not an outgoing message")
            return
        }
        #expect(pinned != nil)
        #expect(echo.heldPeople.map(\.user) == [AppScene.alice])
        #expect(echo.heldPeople.map(\.master) == [pinned])
    }

    /// Launches over the encrypted room 0 of the account and Alice (and Carol with `carol`), each one's master key pinned
    /// and verified, then replaced by a new one the account has not accepted, submits
    /// a message and returns it with its row once the row shows it held by everyone changed.
    static func heldMessage(carol: Bool = false) async throws -> (OpenWindow, SendRoomEventCommand, TimelineItem) {
        let encryption = SceneState(type: "m.room.encryption", content: #"{"algorithm":"m.megolm.v1.aes-sha2"}"#)
        let people = carol ? [AppScene.alice, Self.carol] : [AppScene.alice]
        let keys = try people.map { user in (user, try masterKey(of: user), try masterKey(of: user)) }
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, crowdedIn: carol ? [0] : [], state: [0: [encryption]]) { scene, account in
            try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
                for (user, first, second) in keys {
                    let nid = try txn.intern(user)
                    try CrossSigningKeys.store(ListedCrossSigningKeys(master: first, selfSigning: nil, userSigning: nil), of: user, nid: nid, in: &txn)
                    _ = try IdentityPins.observe(user, nid: nid, in: &txn)
                    if case .found(let pin) = try IdentityPins.pin(of: nid, in: txn) {
                        _ = try IdentityPins.adoptVerified(user, master: pin.masterKey, in: &txn)
                    }
                    try CrossSigningKeys.store(ListedCrossSigningKeys(master: second, selfSigning: nil, userSigning: nil), of: user, nid: nid, in: &txn)
                    _ = try IdentityPins.observe(user, nid: nid, in: &txn)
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
                if case .outgoing(let echo) = $0.content, echo.transaction == send.transaction, echo.phase == .blocked(.trustPolicy),
                    echo.heldPeople.count == people.count
                {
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
        try await pin(of: AppScene.alice, in: open)
    }

    /// The pin of `user` in the account's store.
    static func pin(of user: UserId, in open: OpenWindow) async throws -> PinState? {
        try await open.session.surface.readers.read { snapshot throws(StoreFailure) -> PinState? in
            guard case .interned(let nid) = try snapshot.lookup(user), case .found(let pin) = try IdentityPins.pin(of: nid, in: snapshot) else {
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
