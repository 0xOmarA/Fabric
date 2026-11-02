import FabricAPI
import FabricAccount
import FabricCore

/// Stored server facts that never change, for driving the account-management policy and the operations without a
/// store's `server_facts` row.
struct FixedServerFacts: StoredServerFactsSource {
    /// The policy the store "holds".
    let policy: AccountManagementPolicy

    /// The store holds `policy`.
    init(_ policy: AccountManagementPolicy) {
        self.policy = policy
    }

    /// The fixed policy.
    func storedPolicy() async -> AccountManagementPolicy {
        policy
    }

    /// A legacy v1.16 server that lists no account capability: every account action is native and every profile field
    /// editable, so the operations behave as they did before the policy existed.
    static let legacyServer = FixedServerFacts(ServerFactsExamples.policy())

    /// A store that never recorded facts.
    static let neverRecorded = FixedServerFacts(.unknown)
}

/// Server facts the policy tests are built from.
enum ServerFactsExamples {
    /// `/versions` advertising `versions`.
    static func versions(_ versions: [String]) -> Knowledge<SupportedVersions> {
        .known(SupportedVersions(versions: versions))
    }

    /// An OAuth server's metadata with its account page at `page` listing `actions`.
    static func oauth(page: String?, actions: [AccountManagementAction]? = nil) throws -> Knowledge<AuthServerMetadata> {
        .known(
            AuthServerMetadata(
                issuer: "https://auth.example.org/", authorizationEndpoint: try EndpointURL("https://auth.example.org/authorize"),
                tokenEndpoint: try EndpointURL("https://auth.example.org/token"), accountManagementURI: page,
                accountManagementActionsSupported: actions))
    }

    /// The policy of a server advertising `versions` with `capabilities`, legacy (no `/auth_metadata`) unless `metadata`
    /// says otherwise.
    static func policy(
        versions: [String] = ["v1.1", "v1.16"], capabilities: ServerCapabilities = ServerCapabilities(),
        metadata: Knowledge<AuthServerMetadata> = .confirmedAbsent
    ) -> AccountManagementPolicy {
        AccountManagementPolicy(versions: Self.versions(versions), capabilities: .known(capabilities), authMetadata: metadata)
    }
}
