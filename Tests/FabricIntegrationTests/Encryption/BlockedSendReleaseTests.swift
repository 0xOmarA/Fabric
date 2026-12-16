import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricStore
import FabricTestDoubles
import FabricTestScratchTesting
import FabricTestStore
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// Acknowledging an identity change releases the sends it blocked (EI 1.18, C69; PN-S50): the `e2ee.pin` command,
/// imported from the inbox as the app submits it, writes the pin and reopens in the same transaction every send
/// parked `blockedByPolicy` whose room's recipients the pins no longer block. A send another user's change still
/// blocks, and a send parked for another reason, stay parked. The pins are written by `/keys/query` answers
/// signed in the test (weaker oracle: no server); the sends are `GatedSendKind`, which parks as DC's send does
/// while a peer's change is unsettled, so the test needs neither encryption nor a homeserver.
@Suite(.scratchDirectory)
struct BlockedSendReleaseTests {
    /// The account.
    static let alice = try! UserId("@alice:fabric.test")
    /// The peer whose change the user acknowledges.
    static let bob = try! UserId("@bob:fabric.test")
    /// A peer whose change stays unacknowledged.
    static let carol = try! UserId("@carol:fabric.test")
    /// alice and bob.
    static let direct = try! RoomId("!direct:fabric.test")
    /// alice, bob and carol.
    static let group = try! RoomId("!group:fabric.test")
    /// alice and bob, with a send parked for interactive authentication.
    static let other = try! RoomId("!other:fabric.test")

    /// bob and carol both changed identity and each room's send parked; acknowledging bob reopens only the direct
    /// room's send, which then goes out, while the group's send (carol still blocks it) and the send parked for
    /// interactive authentication stay parked.
    @Test func acknowledgingAChangeReopensOnlyTheSendsItAloneBlocked() async throws {
        // Arrange
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let store = try await E2EEStore.create(account: account)
        let own = OwnDevice(user: Self.alice, device: try DeviceId("ALICEDEV"), account: account)
        let board = RoomRecipientsBoard()
        board.set(Self.direct, joined: [Self.alice, Self.bob])
        board.set(Self.group, joined: [Self.alice, Self.bob, Self.carol])
        board.set(Self.other, joined: [Self.alice, Self.bob])
        var kinds = IntentKindRegistry()
        try kinds.register(GatedSendKind())
        let context = EncryptionContext(device: own, facts: board, policy: FixedSharingPolicy(.crossSignedOrIdentityless), homeserverClock: ObservedHomeserverClock(continuous: TestClock()), time: ManualTimeSource().timeSource)
        var handlers = CommandHandlerRegistry()
        try handlers.register(PinCommandHandler(release: BlockedSendRelease(context: context, kinds: kinds)))
        let inbox = try await InboxWriter.open(store.location.paths, profile: ConnectionProfile(.app), sealing: TestSealingKey(), modules: .inbox)
        let submitter = InboxCommandSubmitter(inbox: inbox, account: account, role: .app, signals: LocalOnlySignals(), localImports: ImportTrigger())
        let importer = CommandImporter(inbox: inbox, writer: store.writer, handlers: handlers, time: ManualTimeSource().timeSource)
        let first = [try TestIdentity(user: Self.bob), try TestIdentity(user: Self.carol)]
        let second = [try TestIdentity(user: Self.bob), try TestIdentity(user: Self.carol)]
        try await KeysResponse.apply(try KeysResponse.result(devices: [:], identities: first, own: Self.alice), to: [Self.bob, Self.carol], in: store)
        try await EncryptionInspection.pinVerified(Self.bob, in: store)
        try await EncryptionInspection.pinVerified(Self.carol, in: store)
        try await KeysResponse.apply(try KeysResponse.result(devices: [:], identities: second, own: Self.alice), to: [Self.bob, Self.carol], in: store)
        let directSend = try await GatedSends.insert(in: Self.direct, gatedBy: [Self.bob], parking: .blockedByPolicy, kinds: kinds, store: store)
        let groupSend = try await GatedSends.insert(in: Self.group, gatedBy: [Self.bob, Self.carol], parking: .blockedByPolicy, kinds: kinds, store: store)
        let otherSend = try await GatedSends.insert(in: Self.other, gatedBy: [Self.bob], parking: .interactiveAuthRequired, kinds: kinds, store: store)
        var parked: [IntentOutcome] = []
        for send in [directSend, groupSend, otherSend] {
            parked.append(try await GatedSends.settle(send, kinds: kinds, store: store))
        }

        // Act
        _ = try await submitter.submit(try Command(PinCommand(.acknowledgeChange, user: Self.bob), lane: .independent, origin: .ui))
        _ = try await importer.importPending()
        var released: [IntentState?] = []
        for send in [directSend, groupSend, otherSend] {
            released.append(try await GatedSends.state(of: send, in: store))
        }
        _ = try await GatedSends.settle(directSend, kinds: kinds, store: store)
        let afterRun = try await GatedSends.state(of: directSend, in: store)

        // Assert
        #expect(parked == [.parked(.blockedByPolicy), .parked(.blockedByPolicy), .parked(.interactiveAuthRequired)])
        #expect(released == [.pending, .parked, .parked])
        #expect(afterRun == nil)
        #expect(try await store.read { txn throws(StoreFailure) in try TrustGraph.userIdentity(of: Self.bob, in: txn) } == .pinned)
    }

    /// bob's verified identity changes, the warning shows his second key, and it changes again before the user accepts:
    /// the acceptance names the second key, so nothing is accepted and the send stays held; accepting the third key, the
    /// one the store now pins, releases it (the audit's C-10: before, accepting pinned whatever key was stored).
    @Test func acceptingAKeyReplacedSinceAcceptsNothing() async throws {
        // Arrange
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let store = try await E2EEStore.create(account: account)
        let own = OwnDevice(user: Self.alice, device: try DeviceId("ALICEDEV"), account: account)
        let board = RoomRecipientsBoard()
        board.set(Self.direct, joined: [Self.alice, Self.bob])
        var kinds = IntentKindRegistry()
        try kinds.register(GatedSendKind())
        let context = EncryptionContext(device: own, facts: board, policy: FixedSharingPolicy(.crossSignedOrIdentityless), homeserverClock: ObservedHomeserverClock(continuous: TestClock()), time: ManualTimeSource().timeSource)
        var handlers = CommandHandlerRegistry()
        try handlers.register(PinCommandHandler(release: BlockedSendRelease(context: context, kinds: kinds)))
        let inbox = try await InboxWriter.open(store.location.paths, profile: ConnectionProfile(.app), sealing: TestSealingKey(), modules: .inbox)
        let submitter = InboxCommandSubmitter(inbox: inbox, account: account, role: .app, signals: LocalOnlySignals(), localImports: ImportTrigger())
        let importer = CommandImporter(inbox: inbox, writer: store.writer, handlers: handlers, time: ManualTimeSource().timeSource)
        let identities = try (0..<3).map { _ in try TestIdentity(user: Self.bob) }
        try await KeysResponse.apply(try KeysResponse.result(devices: [:], identities: [identities[0]], own: Self.alice), to: [Self.bob], in: store)
        try await EncryptionInspection.pinVerified(Self.bob, in: store)
        try await KeysResponse.apply(try KeysResponse.result(devices: [:], identities: [identities[1]], own: Self.alice), to: [Self.bob], in: store)
        let send = try await GatedSends.insert(in: Self.direct, gatedBy: [Self.bob], parking: .blockedByPolicy, kinds: kinds, store: store)
        let parked = try await GatedSends.settle(send, kinds: kinds, store: store)
        try await KeysResponse.apply(try KeysResponse.result(devices: [:], identities: [identities[2]], own: Self.alice), to: [Self.bob], in: store)

        // Act
        let shown = identities[1].master.publicKey.bytes
        _ = try await submitter.submit(try Command(PinCommand(.acknowledgeChange, user: Self.bob, master: shown), lane: .independent, origin: .ui))
        _ = try await importer.importPending()
        let afterStale = try await GatedSends.state(of: send, in: store)
        let standing = try await store.read { txn throws(StoreFailure) in try TrustGraph.userIdentity(of: Self.bob, in: txn) }
        let current = identities[2].master.publicKey.bytes
        _ = try await submitter.submit(try Command(PinCommand(.acknowledgeChange, user: Self.bob, master: current), lane: .independent, origin: .ui))
        _ = try await importer.importPending()
        let afterCurrent = try await GatedSends.state(of: send, in: store)
        let accepted = try await store.read { txn throws(StoreFailure) in try TrustGraph.userIdentity(of: Self.bob, in: txn) }

        // Assert
        #expect(parked == .parked(.blockedByPolicy))
        #expect(afterStale == .parked)
        #expect(standing == .verifiedThenChanged)
        #expect(afterCurrent == .pending)
        #expect(accepted == .pinned)
    }

    /// The command's JSON form keeps the key, and the form without it, a build's before the key existed, reads as none.
    @Test func thePinCommandKeepsTheKeyItNames() throws {
        // Arrange
        let master: [UInt8] = Array(repeating: 7, count: 32)
        let named = PinCommand(.acknowledgeChange, user: Self.bob, master: master)
        let older: JSONValue = ["action": "acknowledge", "user": Self.bob.jsonValue()]

        // Act
        let decoded = try PinCommand(json: try JSONDocument.parse(named.jsonValue().encoded()).root)
        let fromOlder = try PinCommand(json: try JSONDocument.parse(older.encoded()).root)

        // Assert
        #expect(decoded.master == master)
        #expect(decoded.user == Self.bob)
        #expect(fromOlder.master == nil)
        #expect(PinCommand(.acknowledgeChange, user: Self.bob).jsonValue() == older)
    }

    /// A send of a room whose member list is not known complete is reopened: no block is provable, and the send
    /// decides again from the store when it runs (EI 1.17 waits for the list before anything is shared).
    @Test func sendOfARoomWithoutACompleteMemberListIsReopened() async throws {
        // Arrange
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let store = try await E2EEStore.create(account: account)
        let own = OwnDevice(user: Self.alice, device: try DeviceId("ALICEDEV"), account: account)
        var kinds = IntentKindRegistry()
        try kinds.register(GatedSendKind())
        let release = BlockedSendRelease(
            context: EncryptionContext(device: own, facts: RoomRecipientsBoard(), policy: FixedSharingPolicy(.crossSignedOrIdentityless), homeserverClock: ObservedHomeserverClock(continuous: TestClock()), time: ManualTimeSource().timeSource),
            kinds: kinds)
        let identities = [try TestIdentity(user: Self.carol), try TestIdentity(user: Self.carol)]
        try await KeysResponse.apply(try KeysResponse.result(devices: [:], identities: [identities[0]], own: Self.alice), to: [Self.carol], in: store)
        try await EncryptionInspection.pinVerified(Self.carol, in: store)
        try await KeysResponse.apply(try KeysResponse.result(devices: [:], identities: [identities[1]], own: Self.alice), to: [Self.carol], in: store)
        let send = try await GatedSends.insert(in: Self.group, gatedBy: [Self.carol], parking: .blockedByPolicy, kinds: kinds, store: store)
        let parked = try await GatedSends.settle(send, kinds: kinds, store: store)

        // Act
        let reopened = try await store.write { txn throws(StoreFailure) in try release.release(in: &txn) }

        // Assert
        #expect(parked == .parked(.blockedByPolicy))
        #expect(reopened == [send])
        #expect(try await GatedSends.state(of: send, in: store) == .pending)
    }
}
