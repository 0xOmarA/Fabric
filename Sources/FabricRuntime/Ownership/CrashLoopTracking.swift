package import FabricCore
package import FabricNotify
package import FabricStore
internal import FabricSync
internal import os

/// The agent's crash-loop count of one account (PN 1.10.2, backbone 6.4; attack R3-PERFORMANCE-08): the one
/// persisted count across process deaths. A process that dies on every attempt at one large catch-up never commits,
/// so nothing in memory can notice the loop, and launchd restarts it every 10 s; the agent therefore counts, in
/// `agent.sqlite`, its ownerships per account that ended by the process dying at one sync position and build before
/// a final segment committed. Right after each acquisition, once the owner's components are built and before the
/// first request, it records the store's current `SyncPositionDigest` and its build; the first committed final
/// segment of the ownership, and any orderly release, clears the count. A start that fails in the process is not
/// recorded at all: the process did not die, and the ownership coordinator retries it on the backoff (CR-W13-163).
/// Three deaths in a row raise `catchUpKeepsFailing`, and the account is not acquired again until the position or the
/// build changes.
///
/// The app keeps no count (`notTracked`): it is the user's process, and a crash there is the user's to see.
///
/// ```swift
/// let tracking = CrashLoopTracking.agent(store: agentStore, build: build)
/// if try await tracking.isBlocked(key, readers: readers) { state = .observing(.blocked(.catchUpKeepsFailing)) }
/// ```
package enum CrashLoopTracking: Sendable {
    /// No count (the app and the host's app role).
    case notTracked
    /// The agent's count in `agent.sqlite`, for this build.
    case agent(store: AgentStatusStore, build: BuildStamp)

    /// Whether the account must not be acquired: three ownerships of this build died at the store's current position.
    package func isBlocked(_ account: AccountKey, readers: ReaderPool) async -> CrashLoopStanding {
        guard case .agent(let store, let build) = self else {
            return .clear
        }
        guard case .counting(let count) = (try? await store.catchUpRecord(of: account)) ?? .none, count.starts >= AgentStatusStore.crashLoopLimit,
            count.build == build, case .digest(let current) = await Self.position(readers: readers), current.bytes == count.position
        else {
            return .clear
        }
        return .blocked
    }

    /// Records the start of an ownership: its owner is built, and its first request is next.
    func ownershipStarted(_ account: AccountKey, readers: ReaderPool) async throws(AccountStartFailure) {
        guard case .agent(let store, let build) = self, case .digest(let position) = await Self.position(readers: readers) else {
            return
        }
        do {
            let starts = try await store.recordOwnershipStart(account, position: position, build: build)
            Log.ownership.notice("agent ownership \(starts, privacy: .public) at this sync position")
        } catch {
            Log.ownership.error("the crash-loop count could not be written: \(String(describing: error), privacy: .public)")
        }
    }

    /// Clears the count: the ownership committed a final segment.
    func finalSegmentCommitted(_ account: AccountKey) async {
        await clear(account)
    }

    /// Clears the count: the ownership ended in order (a yield of any reason, the `SIGTERM` stop).
    func orderlyRelease(_ account: AccountKey) async {
        await clear(account)
    }

    /// Clears the account's count.
    private func clear(_ account: AccountKey) async {
        guard case .agent(let store, _) = self else {
            return
        }
        do {
            try await store.clearCatchUp(account)
        } catch {
            Log.ownership.error("the crash-loop count could not be cleared: \(String(describing: error), privacy: .public)")
        }
    }

    /// The store's current position digest.
    private static func position(readers: ReaderPool) async -> PositionRead {
        do {
            return try await readers.read { snapshot throws(StoreFailure) -> PositionRead in
                guard let digest = try? snapshot.streamPosition().planned.digest() else {
                    return .unreadable
                }
                return .digest(digest)
            }.value
        } catch {
            return .unreadable
        }
    }
}

/// Whether the crash-loop count blocks an account.
package enum CrashLoopStanding: Sendable, Equatable {
    /// It may be acquired.
    case clear
    /// Three ownerships of this build died at this position: `catchUpKeepsFailing`.
    case blocked
}

/// The store's position digest, as read.
private enum PositionRead: Sendable {
    /// The digest.
    case digest(SyncPositionDigest)
    /// The store could not be read.
    case unreadable
}
