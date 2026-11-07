package import FabricCore
package import FabricStore
package import FabricSync
internal import os

/// Whether an account's arrival journal is written (agent access 8.2), read by the account's owner from the registry's
/// `agent_access` module: recording while agent access is on and a grant row names the account. The module is opened at
/// the first read, so a process that never owns an account opens nothing, and an account read while the module cannot
/// be opened or read records nothing (an account without a grant pays nothing per sync, AA-B1).
///
/// ```swift
/// let presence = RegistryGrantPresence(paths: paths, profile: role.connectionProfile)
/// context.arrivals.recording.set(await presence.journal(for: account))
/// ```
package actor RegistryGrantPresence: AgentGrantPresence {
    /// The data root.
    private let paths: FabricPaths
    /// The process's connection sizes.
    private let profile: ConnectionProfile
    /// The module, once opened.
    private var registry: AgentAccessRegistry?

    /// A presence over the registry under `paths`, opened with `profile`'s sizes when first read.
    package init(paths: FabricPaths, profile: ConnectionProfile) {
        self.paths = paths
        self.profile = profile
    }

    /// Recording while agent access is on and a grant row names `account`; off otherwise, and while the module cannot
    /// be read.
    package func journal(for account: AccountKey) async -> ArrivalRecordingState {
        do {
            return try await opened().arrivalRecording(for: account)
        } catch {
            Log.agentAccess.error("the agent-access module could not be read for the arrival journal: \(String(describing: error), privacy: .public)")
            return .off
        }
    }

    /// The module, opened at the first read.
    private func opened() async throws(StoreFailure) -> AgentAccessRegistry {
        if let registry {
            return registry
        }
        let opened = try await AgentAccessRegistry.open(paths, profile: profile)
        registry = opened
        return opened
    }
}

extension AgentAccessRegistry {
    /// Whether `account`'s arrival journal is written (agent access 8.2): recording while agent access is on and a grant
    /// row names the account, off otherwise. Only the row's presence counts, not its verification, so a forged row can
    /// only switch the journal on, which grants nothing. `AgentAccessGrants` and `RegistryGrantPresence` both answer
    /// with it.
    package func arrivalRecording(for account: AccountKey) async throws(StoreFailure) -> ArrivalRecordingState {
        guard try await accessPreference() == .on, try await hasGrantRows(for: account) else {
            return .off
        }
        return .recording
    }
}
