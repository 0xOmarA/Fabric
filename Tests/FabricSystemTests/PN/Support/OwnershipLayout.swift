import FabricCore
import FabricTestHarness
import Foundation
import Testing

/// Which role posts and which withdraws in PN-S10 (PN 1.8.5: a handover transfers nothing; the new owner's
/// reconciler starts from the same rows and the same delivered list).
enum OwnershipLayout: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// Only an app host runs.
    case appOnly
    /// Only an agent host runs.
    case agentOnly
    /// The agent posts; an app then launches and owns, and withdraws.
    case agentPostsAppWithdraws
    /// The app posts with an agent standing by; the app quits, the agent owns and withdraws.
    case appPostsAgentWithdraws

    /// The name in test results.
    var testDescription: String {
        rawValue
    }

    /// The presenter label expected on the withdrawals.
    var withdrawingRole: String {
        switch self {
        case .appOnly, .agentPostsAppWithdraws: "app"
        case .agentOnly, .appPostsAgentWithdraws: "agent"
        }
    }

    /// The presenter label expected on the posts.
    var postingRole: String {
        switch self {
        case .appOnly, .appPostsAgentWithdraws: "app"
        case .agentOnly, .agentPostsAppWithdraws: "agent"
        }
    }

    /// Starts the hosts the layout posts with and signs a user in; returns the account and the posting host.
    func start(_ scenario: SystemScenario) async throws -> LayoutHosts {
        switch self {
        case .appOnly:
            let app = try await scenario.launch(.app)
            return LayoutHosts(account: try await scenario.signedIn("layout", through: app), posting: app, standby: nil)
        case .agentOnly, .agentPostsAppWithdraws:
            let agent = try await scenario.launch(.agent)
            return LayoutHosts(account: try await scenario.signedIn("layout", through: agent), posting: agent, standby: nil)
        case .appPostsAgentWithdraws:
            let agent = try await scenario.launch(.agent)
            let app = try await scenario.launch(.app)
            return LayoutHosts(account: try await scenario.signedIn("layout", through: app), posting: app, standby: agent)
        }
    }

    /// Moves ownership to the withdrawing role once the posts are in; returns the host that owns afterwards.
    func handOver(_ hosts: LayoutHosts, in scenario: SystemScenario) async throws -> SystemHost {
        switch self {
        case .appOnly, .agentOnly:
            return hosts.posting
        case .agentPostsAppWithdraws:
            let app = try await scenario.launch(.app)
            try await app.waitForOwning(hosts.account.key)
            return app
        case .appPostsAgentWithdraws:
            guard let agent = hosts.standby else {
                throw HarnessFailure.malformed(what: "the layout", reason: "no agent stands by")
            }
            let before = agent.ownership(of: hosts.account.key).compactMap(\.generation).last
            try await hosts.posting.quit()
            try await agent.waitForOwning(hosts.account.key, after: before)
            return agent
        }
    }
}

/// The hosts of a layout.
struct LayoutHosts: Sendable {
    /// The account.
    let account: SystemAccount
    /// The host that owns while the posts arrive.
    let posting: SystemHost
    /// An agent standing by, when the layout has one.
    let standby: SystemHost?
}
