import FabricAPI
import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// The lookup of a mentioned person the store knows nothing of asks only the account's own homeserver, and only for
/// the person's member state in the room (owner report R14; the lead's rule of 2026-11-18): a person of another server
/// is never asked for by profile, which would have the account's server ask theirs because someone looked at a message.
@Suite(.scratchDirectory)
struct MentionedPersonLookupTests {
    /// The room.
    static let room = try! RoomId("!budget:example.org")

    /// Dave, of another server, is looked up: the one request is the room's member state for him on the account's own
    /// server, and his refusal (not a member) is the answer kept; no profile is asked for.
    @Test func aPersonOfAnotherServerIsAskedForByTheirMemberStateOnTheOwnServerOnly() async throws {
        // Arrange
        let dave = try UserId("@dave:other.example")
        let sender = AnsweringSearchSender(answer: .failure(.rejected(.unrecognized, status: 404)), receivedAt: ManualTimeSource().timeSource.continuousNow)
        let kind = ResolveSendersKind(sender: sender, account: CompactionStore.account)
        let payload = ResolveSendersPayload(room: Self.room, progress: .sender(SenderFetchPlan(user: dave, issuedAt: try CommitSeq(1))))

        // Act
        let response = try await kind.runRemote(.fetchSender, payload, trace: .random())

        // Assert
        #expect(sender.targets.count == 1)
        #expect(sender.targets.allSatisfy { $0.contains("/rooms/") && $0.contains("/state/m.room.member/") })
        #expect(!sender.targets.contains { $0.contains("/profile") })
        guard case .notMember = response else {
            Issue.record("the refusal is not kept as not a member: \(response)")
            return
        }
    }
}
