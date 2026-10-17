package import FabricCore
package import FabricStore
internal import os

/// Tells `AccountDeparture` whether this device's session still exists, and wakes it when the session ends (EI 1.34
/// "Account departure"): once a session-ending operation's request is out, the token it carried dies with its success,
/// so the engine may never record that success (the owner yields, or the coordinator retires the store first), and the
/// registry's stage is then the only evidence that the server ended the session. The stage does not say who ended it:
/// another device or an administrator removing this one looks the same, so the departure counts it only when the
/// runner reports that a request that can take effect may have left.
package protocol SessionWatch: Sendable {
    /// Where `account`'s session stands now.
    func session(of account: AccountKey) async -> DeviceSessionStanding
    /// Returns once `account`'s session ended, reading now and after every later registry change; nil when the calling
    /// task is cancelled first.
    func sessionEnd(of account: AccountKey) async -> DeviceSessionEnd?
}

/// Whether this device's session exists on the server, as the account registry shows it.
package enum DeviceSessionStanding: Sendable, Equatable {
    /// The session exists: the account is `active`, or `softLoggedOut`, which the user signs back into on the same
    /// device. A registry that cannot be read ends no session either.
    case exists
    /// The session ended this way.
    case ended(DeviceSessionEnd)
}

/// How an account's session ended.
package enum DeviceSessionEnd: Sendable, Equatable {
    /// The store was retired for this reason; `deviceRevoked` when the server destroyed the device.
    case retired(RetirementReason)
    /// The account entered the logout journal.
    case loggingOut
    /// The registry no longer names the account: its logout journal finished.
    case removed
    /// The row holds a stage in which no session runs: still being created, or a stage a newer build wrote.
    case notSignedIn(AccountStage)

    /// Whether this end is the one a session-ending operation produces on this Mac: the server destroyed the device,
    /// or the account is already in the logout journal the departure enters. Either may have another cause, so it is
    /// the departure only after a request that can take effect may have left.
    var isDeparture: Bool {
        switch self {
        case .retired(.deviceRevoked), .loggingOut: true
        case .retired, .removed, .notSignedIn: false
        }
    }
}

/// The session watch of the process: the account registry, read again at every `accountsChanged` (each registry
/// transition posts one, in this process through the loopback and from the other process through the platform).
///
/// ```swift
/// let watch = RegistrySessionWatch(registry: environment.registry, signals: environment.signals)
/// let departure = AccountDeparture(account: key, runner: operations, journal: process.journal, session: watch)
/// ```
package struct RegistrySessionWatch: SessionWatch {
    /// The account registry.
    private let registry: AccountRegistry
    /// The process's signals, whose `accountsChanged` wakes a wait.
    private let signals: any ProcessSignals

    /// A watch over `registry`, woken by `signals`.
    package init(registry: AccountRegistry, signals: any ProcessSignals) {
        self.registry = registry
        self.signals = signals
    }

    /// The registry row's stage as a session; a registry that cannot be read signs no one out.
    package func session(of account: AccountKey) async -> DeviceSessionStanding {
        let lookup: RegistryLookup
        do throws(RegistryFailure) {
            lookup = try await registry.account(account)
        } catch {
            Log.identity.error("session watch: registry unreadable: \(String(describing: error), privacy: .public)")
            return .exists
        }
        switch lookup {
        case .confirmedAbsent: return .ended(.removed)
        case .found(let row): return Self.session(at: row.stage)
        }
    }

    /// Subscribes to the signals first, then reads, so a transition between the read and the wait is never missed.
    package func sessionEnd(of account: AccountKey) async -> DeviceSessionEnd? {
        var changes = signals.incoming().makeAsyncIterator()
        while !Task.isCancelled {
            if case .ended(let end) = await session(of: account) {
                return end
            }
            var signal = await changes.next()
            while let received = signal, received != .accountsChanged {
                signal = await changes.next()
            }
            guard signal != nil else {
                return nil
            }
        }
        return nil
    }

    /// The session of an account at `stage`.
    static func session(at stage: AccountStage) -> DeviceSessionStanding {
        switch stage {
        case .active, .softLoggedOut: .exists
        case .retired(let reason): .ended(.retired(reason))
        case .loggingOut: .ended(.loggingOut)
        case .creating, .unknown: .ended(.notSignedIn(stage))
        }
    }
}
