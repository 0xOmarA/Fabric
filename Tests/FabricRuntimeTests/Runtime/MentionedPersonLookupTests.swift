import FabricAPI
import FabricCore
import FabricSync
import FabricTestScratchTesting
import FabricTestServer
import Testing

/// The lookup stays on the account's homeserver. A remote user may be read by room state, which requires no
/// federation lookup. Even a queued profile lookup can only ask for a local user.
@Suite(.scratchDirectory)
struct MentionedPersonLookupTests {
    /// The room.
    static let room = try! RoomId("!budget:example.org")

    /// Dave, of another server, is looked up: the one request is the room's member state for him on the account's own
    /// server, and his refusal (not a member) is the answer kept; no profile is asked for.
    @Test func aPersonOfAnotherServerIsAskedForByTheirMemberStateOnTheOwnServerOnly() async throws {
        let dave = try UserId("@dave:other.example")
        let sender = MissingMember()
        let kind = ResolveSendersKind(sender: sender, account: CompactionStore.account)
        let payload = ResolveSendersPayload(room: Self.room, progress: .sender(SenderFetchPlan(user: dave, issuedAt: try CommitSeq(1))))

        let response = try await kind.runRemote(.fetchSender, payload, trace: .random())

        let targets = await sender.targets
        #expect(targets.count == 1)
        #expect(targets.allSatisfy { $0.contains("/rooms/") && $0.contains("/state/m.room.member/") })
        #expect(!targets.contains { $0.contains("/profile") })
        guard case .notMember = response else {
            Issue.record("the refusal is not kept as not a member: \(response)")
            return
        }
    }

    @Test func profileLookupRefusesARemoteUserEvenIfQueued() async throws {
        let remote = try UserId("@remote:other.example")
        let server = try ServerName("example.org")
        let sender = MissingMember()
        let kind = ResolveSendersKind(sender: sender, account: CompactionStore.account, ownServer: server)

        let response = try await kind.runRemote(.fetchProfile, ResolveSendersPayload(room: Self.room, progress: .localProfile(remote)), trace: .random())

        #expect(await sender.targets.isEmpty)
        guard case .localProfile(nil) = response else {
            Issue.record("a remote user returned a local profile")
            return
        }
    }
}

private actor MissingMember: SingleAttemptRequestSender {
    private(set) var targets: [String] = []

    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        targets.append(endpoint.target)
        throw .rejected(.unrecognized, status: 404)
    }
}
