package import FabricCore
package import FabricRuntime
package import FabricStore

/// Where an account's owner runs, if this process owns the account (backbone 3.3: the app owns every account while it
/// runs and is able to): the window's operations that EI, PN and DC run only in the owner (identity operations, device
/// management, key export and import, the space hierarchy's cache, the ledger's notification preferences) reach it
/// here, and answer that the account is not available now while another process owns it.
///
/// A write goes through the owner's fenced writer with a commit context of the process's attention facts at this
/// instant, as the owner's own command import does (EI 1.34; the test host's control lines do the same).
///
/// ```swift
/// guard let runtime = await owner.runtime() else { return .failed(.storage) }
/// let id = try await owner.write { txn throws(StoreFailure) in try operations.start(prepared, in: &txn) }
/// ```
nonisolated package struct OwnerAccess: Sendable {
    /// The account.
    private let account: AccountKey
    /// The process's ownership coordinator.
    private let coordinator: OwnershipCoordinator
    /// The process's attention facts, for the commit context of a write.
    private let attention: AttentionSource
    /// The process's clocks.
    private let time: TimeSource

    /// Access to `account`'s owner through `coordinator`, writing with `attention`'s facts on `time`'s clock.
    package init(account: AccountKey, coordinator: OwnershipCoordinator, attention: AttentionSource, time: TimeSource) {
        self.account = account
        self.coordinator = coordinator
        self.attention = attention
        self.time = time
    }

    /// The account's runtime while this process owns it.
    package func runtime() async -> AccountRuntime? {
        await coordinator.runtime(of: account)
    }

    /// Runs `body` in one transaction of the owner's writer and returns its value; `notOwned` when this process does
    /// not own the account now.
    package func write<Value: Sendable>(
        _ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Value
    ) async throws(OwnerWriteFailure) -> Value {
        guard let runtime = await runtime() else {
            throw .notOwned
        }
        do {
            return try await runtime.writer.write(.commandImport(TraceID.random()), context: attention.context(receivedAt: time.continuousNow), body)
                .value
        } catch {
            throw .store(error)
        }
    }
}

/// Why a write in the owner did not happen.
nonisolated package enum OwnerWriteFailure: Error, Sendable, Equatable {
    /// Another process owns the account now (or nobody does yet).
    case notOwned
    /// The owner's transaction failed.
    case store(StoreFailure)
}
