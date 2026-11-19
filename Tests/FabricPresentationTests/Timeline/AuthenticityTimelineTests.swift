import FabricCore
import FabricCrypto
import FabricE2EE
import FabricPresentation
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// Decrypted timeline rows show trust marks and refuse messages that fail sender checks.
@MainActor
@Suite(.scratchDirectory)
struct AuthenticityTimelineTests {
    /// The room.
    static let room = try! RoomId("!trust:example.org")
    /// A bridge bot that encrypts for the users it puppets.
    static let bridge = try! UserId("@bridge:example.org")
    /// A puppeted user.
    static let carol = try! UserId("@carol:example.org")

    /// A cross-signed device cannot attribute its session to a different sender.
    @Test func sessionFromAnotherUserShowsSenderMismatch() async throws {
        // Arrange
        let store = try await Self.store()
        let bridge = try SessionCreator.of(Self.bridge, device: "BRIDGEDEVICE")
        let identity = try CrossSigningIdentity.create(for: Self.bridge)
        let keys = try identity.deviceKeys(of: bridge, crossSigned: true)
        try await store.write { txn throws(StoreFailure) in try identity.install([keys], in: &txn) }
        try await Self.decrypted("$bridged", from: Self.carol, creator: bridge, provenance: bridge.direct, in: store)

        // Act
        let timeline = await TimelineProbe.open(store, room: Self.room)
        let row = timeline.content(of: "$bridged")
        await store.release()

        // Assert
        guard case .undecryptable(_, .invalid(.senderMismatch))? = row else {
            Issue.record("expected the sender mismatch row")
            return
        }
    }

    /// Alice publishes an identity, but the device that created the session is not cross-signed: the row carries
    /// `notCrossSigned` and shows its text.
    @Test func nonCrossSignedDeviceMessageCarriesNotCrossSigned() async throws {
        // Arrange
        let store = try await Self.store()
        let alice = try SessionCreator.of(PresentationStore.alice, device: "ALICEDEVICE")
        let identity = try CrossSigningIdentity.create(for: PresentationStore.alice)
        let keys = try identity.deviceKeys(of: alice, crossSigned: false)
        try await store.write { txn throws(StoreFailure) in try identity.install([keys], in: &txn) }
        try await Self.decrypted("$unsigned", from: PresentationStore.alice, creator: alice, provenance: alice.direct, in: store)

        // Act
        let timeline = await TimelineProbe.open(store, room: Self.room)
        let header = timeline.content(of: "$unsigned")?.eventHeader
        await store.release()

        // Assert
        #expect(header?.authenticity == .decrypted(.notCrossSigned))
        #expect(header?.disclosure == .shown)
    }

    /// A previously decrypted event becomes unreadable when the sender's verified identity changes.
    @Test func aVerifiedIdentityChangeRefusesTheMessage() async throws {
        // Arrange
        let store = try await Self.store()
        let device = try SessionCreator.of(PresentationStore.alice, device: "ALICEDEVICE")
        let original = try CrossSigningIdentity.create(for: PresentationStore.alice)
        let replacement = try CrossSigningIdentity.create(for: PresentationStore.alice)
        let keys = try original.deviceKeys(of: device, crossSigned: true)
        try await store.write { txn throws(StoreFailure) in
            try original.install([keys], in: &txn)
            try original.verify(in: &txn)
        }
        try await Self.decrypted("$identity", from: PresentationStore.alice, creator: device, provenance: device.direct, in: store)
        let timeline = await TimelineProbe.open(store, room: Self.room)
        let before = timeline.content(of: "$identity")?.eventHeader?.authenticity

        // Act
        try await store.write { txn throws(StoreFailure) in try replacement.install([], in: &txn) }
        await timeline.nextWindow()
        let row = timeline.content(of: "$identity")
        await store.release()

        // Assert
        #expect(before == .decrypted(.verified))
        guard case .undecryptable(_, .invalid(.senderIdentityChanged))? = row else {
            Issue.record("expected the verified identity change row")
            return
        }
    }

    /// A message decrypted with keys from Bob's history bundle names Bob as the one who shared them.
    @Test func historyBundleMessageCarriesSharedByInviter() async throws {
        // Arrange
        let store = try await Self.store()
        let alice = try SessionCreator.of(PresentationStore.alice, device: "ALICEDEVICE")
        try await Self.decrypted(
            "$shared", from: PresentationStore.alice, creator: alice, provenance: .historyBundle(inviter: PresentationStore.bob), in: store)

        // Act
        let timeline = await TimelineProbe.open(store, room: Self.room)
        let header = timeline.content(of: "$shared")?.eventHeader
        await store.release()

        // Assert
        #expect(header?.authenticity == .decrypted(.sharedByInviter(PresentationStore.bob)))
    }

    /// Alice's cross-signed device sent the message while she was only pinned; verifying her is a trust change, and the
    /// next window shows the row verified while the clear row beside it keeps the same item.
    @Test func verificationLaterUpgradesTheItemOnTheNextRead() async throws {
        // Arrange
        let store = try await Self.store()
        let alice = try SessionCreator.of(PresentationStore.alice, device: "ALICEDEVICE")
        let identity = try CrossSigningIdentity.create(for: PresentationStore.alice)
        let keys = try identity.deviceKeys(of: alice, crossSigned: true)
        try await store.write { txn throws(StoreFailure) in try identity.install([keys], in: &txn) }
        try await store.sync([TestMessage("$clear", in: Self.room, from: PresentationStore.bob, body: "in the clear", at: 1_700_000_050_000)])
        try await Self.decrypted("$signed", from: PresentationStore.alice, creator: alice, provenance: alice.direct, in: store)
        let timeline = await TimelineProbe.open(store, room: Self.room)
        let before = timeline.content(of: "$signed")?.eventHeader?.authenticity
        let clearBefore = timeline.content(of: "$clear")

        // Act
        try await store.write { txn throws(StoreFailure) in try identity.verify(in: &txn) }
        await timeline.nextWindow()
        let after = timeline.content(of: "$signed")?.eventHeader?.authenticity
        let clearAfter = timeline.content(of: "$clear")
        await store.release()

        // Assert
        #expect(before == .decrypted(.crossSignedUnverifiedUser))
        #expect(after == .decrypted(.verified))
        #expect(clearBefore == clearAfter)
    }

    /// The sources whose copy of a session nothing authenticates: a backup, a key file and a forward.
    enum UnauthenticatedSource: CaseIterable, Sendable {
        /// A key backup.
        case backup
        /// A key file.
        case keyFile
        /// A device's forward.
        case forward
    }

    /// Alice is verified and her device cross-signed, but the key of her message came from a backup, a key file or a
    /// forward, which anyone holding the backup's public key, the file or a device could have written naming her: the row
    /// says the source is not authenticated, never verified (third test audit A7; EI 1.23).
    @Test(arguments: UnauthenticatedSource.allCases) func aKeyFromAnUnauthenticatedSourceNeverReadsAsVerified(source: UnauthenticatedSource)
        async throws
    {
        // Arrange
        let store = try await Self.store()
        let alice = try SessionCreator.of(PresentationStore.alice, device: "ALICEDEVICE")
        let identity = try CrossSigningIdentity.create(for: PresentationStore.alice)
        let keys = try identity.deviceKeys(of: alice, crossSigned: true)
        try await store.write { txn throws(StoreFailure) in
            try identity.install([keys], in: &txn)
            try identity.verify(in: &txn)
        }
        guard case .direct(let evidence) = alice.direct else {
            Issue.record("the creator's provenance is not direct")
            return
        }
        let provenance: SessionProvenance =
            switch source {
            case .backup: .backup(try BackupVersion("1"))
            case .keyFile: .imported(.keyExport)
            case .forward: .forwarded(by: evidence)
            }
        try await Self.decrypted("$unauthenticated", from: PresentationStore.alice, creator: alice, provenance: provenance, in: store)
        try await Self.decrypted("$direct", from: PresentationStore.alice, creator: alice, provenance: alice.direct, in: store)

        // Act
        let timeline = await TimelineProbe.open(store, room: Self.room)
        let header = timeline.content(of: "$unauthenticated")?.eventHeader
        let direct = timeline.content(of: "$direct")?.eventHeader
        await store.release()

        // Assert
        #expect(header?.authenticity == .decrypted(.unauthenticatedSource(provenance)))
        #expect(direct?.authenticity == .decrypted(.verified))
    }

    /// A clear message has nothing to authenticate and shows at once.
    @Test func unencryptedEventHasNoAuthenticity() async throws {
        // Arrange
        let store = try await Self.store()
        try await store.sync([TestMessage("$clear", in: Self.room, from: PresentationStore.alice, body: "hello", at: 1_700_000_100_000)])

        // Act
        let timeline = await TimelineProbe.open(store, room: Self.room)
        let header = timeline.content(of: "$clear")?.eventHeader
        await store.release()

        // Assert
        #expect(header?.authenticity == .notEncrypted)
        #expect(header?.disclosure == .shown)
    }

    /// A store with the room joined.
    static func store() async throws -> PresentationStore {
        let store = try await PresentationStore.make()
        try await store.join(room, name: "Trust", members: [PresentationStore.alice, PresentationStore.bob])
        return store
    }

    /// Stores `id` from `sender`, encrypted with a new session `creator` created, delivered with `provenance`, and decrypts
    /// it.
    static func decrypted(_ id: String, from sender: UserId, creator: SessionCreator, provenance: SessionProvenance, in store: PresentationStore)
        async throws
    {
        let crypto = PresentationCrypto(store: store)
        let initial = try Megolm.newOutbound()
        var session = initial
        let message = try PresentationCrypto.encrypted(
            id, in: room, from: sender, type: "m.room.message", content: #"{"msgtype":"m.text","body":"secret"}"#, session: &session,
            at: 1_700_000_100_000)
        try await crypto.deliver(initial, room: room, creator: creator, provenance: provenance)
        try await store.sync([message])
        try await crypto.decrypt([message], in: room)
    }
}
