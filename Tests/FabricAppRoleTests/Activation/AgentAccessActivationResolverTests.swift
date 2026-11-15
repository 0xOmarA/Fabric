import FabricAppRole
import FabricCore
import FabricE2EE
import FabricNotify
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricSync
import Testing

/// Where the app opens an agent-access notice's URL (agent access 4.4, 4.7; CR-W14-29): a request, a step and an operation
/// notice each open Settings > Agents, the pane that shows agent access and its apps, and never the last state, since
/// the click must show the user where to act. A request's notice names its request, which the pane selects.
struct AgentAccessActivationResolverTests {
    /// Each of the three agent-access URLs resolves to Settings > Agents without reading the store; the request's URL
    /// carries its request code.
    @Test func agentAccessUrlsOpenTheAgentAccessPane() async throws {
        // Arrange
        let resolver = StoreActivationResolver(lookups: NoDestinations())
        let token = try #require(ActivationBytes(bytes: Array(repeating: 0x5A, count: 16)))
        let urls = [
            ActivationURL(.agentAccess(.request(code: try #require(ActivationRequestCode("K7Q-42F")), token: token))),
            ActivationURL(.agentAccess(.step(step: token, token: token))),
            ActivationURL(.agentAccess(.operation(account: try AccountKey("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"), command: CommandID.random()))),
        ]

        // Act
        var resolved: [ResolvedActivation] = []
        for url in urls {
            resolved.append(await resolver.destination(of: url))
        }

        // Assert
        #expect(resolved == [
            .destination(.settings(.agents(request: RequestCode("K7Q-42F")))), .destination(.settings(.agents(request: nil))),
            .destination(.settings(.agents(request: nil))),
        ])
    }

    /// A verification notice of one account opens Privacy & Security for that account, not for whichever account
    /// Settings chose last (DESIGN.md 3.24, "Rows that belong to one account").
    @Test func verificationNoticeOpensPrivacyForItsAccount() async throws {
        // Arrange
        let resolver = StoreActivationResolver(lookups: NoDestinations())
        let ben = try AccountKey("bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")
        let url = ActivationURL(.notification(NotificationDestination(account: ben, target: .verification(AlertKeyDigest(of: .verificationFlow("flow"))))))

        // Act
        let resolved = await resolver.destination(of: url)

        // Assert
        #expect(resolved == .destination(.settings(.privacyAndSecurity, account: ben)))
    }
}

/// A store that resolves nothing: an agent-access URL needs none of it.
private struct NoDestinations: DestinationResolving {
    /// Nothing.
    func room(_ nid: RoomNid, of account: AccountKey) async -> Resolved<RoomId> { .unresolvable }
    /// Nothing.
    func event(_ nid: EventNid, of account: AccountKey) async -> Resolved<EventId> { .unresolvable }
    /// Public receipts (`m.read`).
    func receiptKind(of account: AccountKey) async -> OwnReceiptKind? { .read }
    /// Nothing.
    func call(invite nid: EventNid, of account: AccountKey) async -> Resolved<RingingCall> { .unresolvable }
    /// Nothing.
    func verificationFlow(_ digest: AlertKeyDigest, of account: AccountKey) async -> Resolved<FlowID> { .unresolvable }
}
