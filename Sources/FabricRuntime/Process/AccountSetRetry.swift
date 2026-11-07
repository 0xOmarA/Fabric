package import FabricAccount
package import FabricCore
internal import FabricStore

/// Reads the registry's account set for the process runtime and each account's row for its ownership coordinator:
/// `registry.sqlite` itself in every composition root (`AccountRegistry`), and a test's source that can fail on
/// demand, so the runtime's handling of a failed read is checked through the production composition (C15, CR-W9-17,
/// CR-W13-163).
package protocol AccountSetSource: Sendable {
    /// Every account in display order.
    func accounts() async throws(RegistryFailure) -> [RegisteredAccount]
    /// One account's row: the coordinator's stage check before the lease and under it (PN 1.3.2).
    func account(_ key: AccountKey) async throws(RegistryFailure) -> RegistryLookup
}

/// The registry is the production source of the account set.
extension AccountRegistry: AccountSetSource {}

/// Where a process runtime reads its account set from.
package enum AccountSetReading: Sendable {
    /// The environment's `registry` (every composition root).
    case fromRegistry
    /// This source (tests that make the read fail).
    case through(any AccountSetSource)
}

/// When the process runtime reads the account set again.
package enum AccountSetWake: Sendable, Equatable {
    /// At the next `accountsChanged`, safety pass or quit.
    case onChange
    /// At the next change, or after this backoff, whichever comes first.
    case onChangeOrAfter(Duration)
}

/// Decides when a failed read of the account set is retried (backbone 5.2: a registry `busy` or `io` is
/// `storageTransient` and retried after a backoff; C15: a transient error is never left standing as a fact).
///
/// The delay is backbone 4.6's, from `RetryPolicy.decide` with the `mustSucceed` profile (cap 300 s, never gives up)
/// and the number of reads that failed in a row; a read that succeeds resets the count. A failure that no wait
/// resolves (`corrupt` and `schemaTooNew` under the registry's `salvageReadOnly` policy, a local fault) schedules no
/// retry of its own: the next `accountsChanged` or safety pass reads again.
///
/// ```swift
/// let wake = retry.wake(after: read, jitter: .random())
/// ```
package struct AccountSetRetry: Sendable {
    /// The reads that failed since the last one that succeeded.
    private var failures = FailedReads.none

    /// A retry with no failed read yet.
    package init() {}

    /// When to read again after `read`; `jitter` scales a backoff delay (backbone 4.6).
    package mutating func wake(after read: AccountSetRead, jitter: Jitter) -> AccountSetWake {
        guard case .unreadable(let failure) = read else {
            failures = .none
            return .onChange
        }
        let attempt: RetryAttempt =
            switch failures {
            case .none: .first
            case .failed(let last): last.next
            }
        failures = .failed(attempt)
        let decision = RetryPolicy.decide(
            Self.failureClass(of: failure), profile: .mustSucceed, attempt: attempt, idempotency: .idempotent, jitter: jitter)
        switch decision {
        case .retry(let delay), .verifyThenRetry(let delay):
            return .onChangeOrAfter(delay)
        case .waitForConnectivity, .waitForCredentials, .park, .interpretRejection, .abandonOwnership, .failAsLocalFault, .giveUp:
            return .onChange
        }
    }

    /// The failure class of a failed read: a store failure's class under the registry's `salvageReadOnly` policy
    /// (backbone 2.4, 5.2); every other registry failure is a write-path refusal a read cannot produce, a local fault.
    private static func failureClass(of failure: RegistryFailure) -> FailureClass {
        guard case .store(let store) = failure else {
            return .localFault
        }
        return store.failureClass(under: .salvageReadOnly)
    }
}

/// The failed reads in a row.
private enum FailedReads: Sendable {
    /// The last read succeeded, or none ran yet.
    case none
    /// The reads up to this attempt failed.
    case failed(RetryAttempt)
}
