import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// What the reactions list reads (owner report R3 of 2026-11-17): every reaction of a message with everyone who gave it,
/// the keys in the order they first appeared, each key's people the earliest first and once each, the account marked,
/// names as the room knows them and the Matrix ID where it knows none; a removed reaction and an ignored person's are
/// not there, as the pill does not count them. Only the store is read.
@MainActor
@Suite(.scratchDirectory)
struct ReactionsListReadingTests {
    /// The room.
    static let room = try! RoomId("!reactions-read:example.org")
    /// Someone the room has no name for.
    static let carol = try! UserId("@carol:example.org")
    /// Someone the account ignores.
    static let dan = try! UserId("@dan:example.org")

    /// The list of a message reacted to by Bob, the account, Carol, Dan (ignored) and Alice (removed), with two keys.
    @Test func theListHoldsEveryoneCountedInOrder() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Reactions", members: [PresentationStore.alice, PresentationStore.bob])
        try await store.syncGlobalAccountData(type: "m.ignored_user_list", content: #"{"ignored_users":{"@dan:example.org":{}}}"#)
        let base: Int64 = 1_700_000_100_000
        try await store.sync([
            TestMessage("$message", in: Self.room, from: PresentationStore.alice, body: "lunch at noon?", at: base),
            TestMessage.reaction("$r1", to: "$message", key: "🎉", in: Self.room, from: PresentationStore.bob, at: base + 1_000),
            TestMessage.reaction("$r2", to: "$message", key: "🔥", in: Self.room, from: PresentationStore.me, at: base + 2_000),
            TestMessage.reaction("$r3", to: "$message", key: "🎉", in: Self.room, from: PresentationStore.me, at: base + 3_000),
            TestMessage.reaction("$r4", to: "$message", key: "🎉", in: Self.room, from: Self.carol, at: base + 4_000),
            TestMessage.reaction("$r5", to: "$message", key: "🎉", in: Self.room, from: Self.dan, at: base + 5_000),
            TestMessage.reaction("$r6", to: "$message", key: "🎉", in: Self.room, from: PresentationStore.alice, at: base + 6_000),
            TestMessage.redaction("$removal", of: "$r6", in: Self.room, at: base + 7_000),
        ])
        let reading = ReactionsListReading(room: Self.room, account: PresentationStore.me, readers: store.readers)

        // Act
        let list = await reading.reactions(of: try EventId("$message"))
        let missing = await reading.reactions(of: try EventId("$not-stored"))
        await store.release()

        // Assert
        guard case .groups(let groups) = list else {
            Issue.record("the list could not be read: \(list)")
            return
        }
        #expect(groups.map(\.key) == ["🎉", "🔥"])
        #expect(groups.first?.people.map(\.user) == [PresentationStore.bob, PresentationStore.me, Self.carol])
        #expect(groups.first?.people.map(\.isAccount) == [false, true, false])
        #expect(groups.first?.people.map(\.time.milliseconds) == [base + 1_000, base + 3_000, base + 4_000])
        #expect(groups.first?.people.last?.label == .userId(Self.carol))
        #expect(groups.last?.people.map(\.user) == [PresentationStore.me])
        #expect(missing == .unknown)
    }
}
