import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// DC 10.3's latest-event table (C87): every row drives the real projections through a fresh store and reads
/// the summary the list shows. Weaker oracle: the expected previews come from the spec's rules as DC 10.3
/// states them (the third-party preview check is the sync preview test of W6.1).
@Suite(.scratchDirectory)
struct LatestEventRulesTests {
    /// Each row of the table yields the latest item and preview DC 10.3 prescribes, recomputed in the
    /// transaction that changes the input (an edit, a redaction, a decryption, an outgoing item) without any
    /// later message.
    @Test(arguments: LatestEventCase.allCases)
    func latestEventRules(_ row: LatestEventCase) async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let room = RoomID.make("latest")
        try await fixture.join(room, state: try RoomEvents.baseRoom(in: room))

        // Act
        try await row.drive(fixture, room: room)
        let summary = try await fixture.summary(room)
        let audit = try await fixture.audit([room])

        // Assert
        #expect(summary?.latest == row.expectedLatest, "\(row)")
        #expect(summary?.preview == row.expectedPreview, "\(row)")
        #expect(audit.isEmpty, "\(row): \(audit)")
    }
}

/// One row of DC 10.3's table.
enum LatestEventCase: String, CaseIterable, Sendable, CustomStringConvertible {
    /// An edited candidate shows its effective content.
    case candidateEdited
    /// A redacted candidate yields to the previous candidate.
    case candidateRedacted
    /// An undecryptable candidate shows the encrypted state.
    case candidateUndecryptable
    /// The same candidate after its key arrives shows its text.
    case candidateDecryptedLater
    /// A candidate that decrypts to a hidden type yields to the previous candidate.
    case candidateDecryptsToHiddenType
    /// An outgoing message newer than every placed candidate is the latest item.
    case outgoingNewerThanPlaced
    /// Reactions, edits, state events and thread replies newer than the candidate are ignored.
    case hiddenAndStateEventsIgnored
    /// The user's own membership change is a candidate without text.
    case ownMembershipChange
    /// The user's own profile change (`join` after `join`) is not a membership change and is ignored.
    case ownProfileChangeIgnored

    /// The row's name.
    var description: String { rawValue }

    /// Drives the row's events into `room`.
    func drive(_ fixture: SummaryFixture, room: RoomId) async throws {
        let bob = SummaryFixture.bob
        switch self {
        case .candidateEdited:
            try await fixture.deliver([.message("a", "hello", sender: bob)], in: room)
            try await fixture.deliver([.edit("a2", of: "a", "hello edited", sender: bob, timestamp: 2_000)], in: room)
        case .candidateRedacted:
            try await fixture.deliver([.message("a", "first", sender: bob), .message("b", "second", sender: bob)], in: room)
            try await fixture.deliver([.redaction("r", of: "b", sender: bob)], in: room)
        case .candidateUndecryptable:
            try await fixture.deliver([.message("a", "plain", sender: bob), Self.encrypted("e")], in: room)
        case .candidateDecryptedLater:
            try await fixture.deliver([.message("a", "plain", sender: bob), Self.encrypted("e")], in: room)
            try await fixture.decrypt(EventID.make("e"), in: room, type: "m.room.message", content: ["msgtype": "m.text", "body": "secret"])
        case .candidateDecryptsToHiddenType:
            try await fixture.deliver([.message("a", "plain", sender: bob), Self.encrypted("e")], in: room)
            try await fixture.decrypt(
                EventID.make("e"), in: room, type: "m.reaction",
                content: ["m.relates_to": ["rel_type": "m.annotation", "event_id": "$a", "key": "👍"]])
        case .outgoingNewerThanPlaced:
            try await fixture.deliver([.message("a", "placed", sender: bob)], in: room)
            try await fixture.queue("t1", kind: .message, content: ["msgtype": "m.text", "body": "on its way"], phase: 4, in: room)
        case .hiddenAndStateEventsIgnored:
            try await fixture.deliver([.message("a", "visible", sender: bob)], in: room)
            try await fixture.deliver(
                [
                    .reaction("re", to: "a", key: "👍", sender: bob), .edit("ed", of: "a", "visible", sender: bob, timestamp: 2_000),
                    TestEvent("topic", type: "m.room.topic", sender: bob, stateKey: "", content: ["topic": "new"]),
                    .threadReply("tr", root: "a", "in a thread", sender: bob),
                ], in: room)
        case .ownMembershipChange:
            try await fixture.deliver([.message("a", "before", sender: bob)], in: room)
            try await fixture.deliver(
                [
                    TestEvent(
                        "leave", type: "m.room.member", sender: SummaryFixture.me, stateKey: SummaryFixture.me.rawValue,
                        content: ["membership": "leave"], unsigned: ["prev_content": ["membership": "join"]])
                ], in: room)
        case .ownProfileChangeIgnored:
            try await fixture.deliver([.message("a", "before", sender: bob)], in: room)
            try await fixture.deliver(
                [
                    TestEvent(
                        "rename", type: "m.room.member", sender: SummaryFixture.me, stateKey: SummaryFixture.me.rawValue,
                        content: ["membership": "join", "displayname": "Me again"],
                        unsigned: ["prev_content": ["membership": "join", "displayname": "Me"]])
                ], in: room)
        }
    }

    /// The latest item the row must show.
    var expectedLatest: LatestItemRecord {
        switch self {
        case .candidateEdited, .candidateRedacted, .candidateDecryptsToHiddenType, .hiddenAndStateEventsIgnored, .ownProfileChangeIgnored:
            .event(EventID.make("a"))
        case .candidateUndecryptable, .candidateDecryptedLater: .event(EventID.make("e"))
        case .outgoingNewerThanPlaced: .outgoing(Self.transaction)
        case .ownMembershipChange: .event(EventID.make("leave"))
        }
    }

    /// The preview the row must show.
    var expectedPreview: SummaryPreview {
        switch self {
        case .candidateEdited: .text(UserText("hello edited"))
        case .candidateRedacted: .text(UserText("first"))
        case .candidateUndecryptable: .undecryptable
        case .candidateDecryptedLater: .text(UserText("secret"))
        case .candidateDecryptsToHiddenType: .text(UserText("plain"))
        case .outgoingNewerThanPlaced: .text(UserText("on its way"))
        case .hiddenAndStateEventsIgnored: .text(UserText("visible"))
        case .ownMembershipChange: .none
        case .ownProfileChangeIgnored: .text(UserText("before"))
        }
    }

    /// The outgoing item's transaction ID.
    private static var transaction: TransactionId {
        guard let id = try? TransactionId("t1") else {
            preconditionFailure("t1 is a valid transaction ID")
        }
        return id
    }

    /// A Megolm event no key decrypts yet.
    static func encrypted(_ id: String, timestamp: Int64 = 1_500) -> TestEvent {
        TestEvent(
            id, type: "m.room.encrypted", sender: SummaryFixture.bob, timestamp: timestamp,
            content: ["algorithm": "m.megolm.v1.aes-sha2", "ciphertext": "AwgAEhA", "session_id": "session", "sender_key": "key", "device_id": "DEV"])
    }
}
