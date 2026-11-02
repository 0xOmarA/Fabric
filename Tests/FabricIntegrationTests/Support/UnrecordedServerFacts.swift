import FabricAPI
import FabricAccount
import FabricCore

/// The stored server facts of an account whose store has no `server_facts` row (the harnesses' stores carry no `edge`
/// module): the account operations read `/auth_metadata`, `/capabilities` and `/versions` from the server before their
/// first request, as an owner does before `ServerFactsLoop` first recorded them.
struct UnrecordedServerFacts: StoredServerFactsSource {
    /// Nothing recorded.
    func storedPolicy() async -> AccountManagementPolicy {
        .unknown
    }
}

/// Stored server facts that say what the test needs, whatever the server would answer.
struct FixedPolicyFacts: StoredServerFactsSource {
    /// The policy.
    let policy: AccountManagementPolicy

    /// Facts giving `policy`.
    init(_ policy: AccountManagementPolicy) {
        self.policy = policy
    }

    /// The fixed policy.
    func storedPolicy() async -> AccountManagementPolicy {
        policy
    }
}

/// Policies the integration tests state.
extension AccountManagementPolicy {
    /// A legacy v1.16 server that lists no account capability: every account action is native, so an operation's
    /// request leaves without the policy reading anything from the server.
    static let legacy = AccountManagementPolicy(
        versions: .known(SupportedVersions(versions: ["v1.16"])), capabilities: .known(ServerCapabilities()), authMetadata: .confirmedAbsent)

    /// A legacy v1.16 server whose `m.account_moderation` grants locking and suspending.
    static let moderating = AccountManagementPolicy(
        versions: .known(SupportedVersions(versions: ["v1.16"])),
        capabilities: .known(ServerCapabilities(accountModeration: AccountModerationCapability(suspend: true, lock: true))), authMetadata: .confirmedAbsent)
}
