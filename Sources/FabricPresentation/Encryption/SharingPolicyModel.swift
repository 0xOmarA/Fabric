package import FabricCore
package import FabricE2EE
package import FabricStore
internal import Observation

/// The sharing-policy setting, live (EI 1.18; DESIGN 3.24.6's "Send message keys to:" in Settings and 3.13's
/// per-conversation override, W14.9 and W14.8): the account's choice, or the account's choice with one room's
/// override, as `SharingPolicyStore` holds them. The views change the setting with `SharingPolicyCommand`; this model
/// shows the result in the commit that writes it (the writes mark `trust` at the account or the room).
///
/// Before the first read the value is `notRead`, and a failed read keeps what is shown.
///
/// ```swift
/// let policy = SharingPolicyModel(scope: .room(room), reader: pool, feed: feed, scheduler: scheduler)
/// if case .room(let settings) = policy.current, case .inheritsAccount = settings.room { menu.check(.useDefault) }
/// ```
package final class SharingPolicyModel: Observable {
    /// The live query.
    private let query: LiveQuery<SharingPolicyDefinition>
    /// Observation bookkeeping.
    private let registrar = ObservationRegistrar()
    /// The value shown.
    private var stored = SharingPolicyReading.notRead

    /// The setting of `scope`.
    package init(scope: SharingPolicyScope, reader: any SnapshotReading, feed: ChangeFeed, scheduler: any FrameScheduling) {
        query = LiveQuery(definition: SharingPolicyDefinition(), parameters: scope, reader: reader, feed: feed, scheduler: scheduler)
        query.start { [weak self] application in
            self?.applied(application)
        }
    }

    /// The value now.
    package var current: SharingPolicyReading {
        registrar.access(self, keyPath: \.current)
        return stored
    }

    /// The query's counts (tests and diagnostics).
    package var statistics: LiveQueryStatistics {
        query.statistics
    }

    /// Takes one application: a changed value is published; an equal one or a failed read notifies no observer.
    private func applied(_ application: QueryApplication<SharingPolicyReading>) {
        guard case .output(let value, _) = application, value != stored else {
            return
        }
        registrar.withMutation(of: self, keyPath: \.current) {
            stored = value
        }
    }
}

/// Which setting a `SharingPolicyModel` follows.
nonisolated package enum SharingPolicyScope: Sendable, Equatable {
    /// The account's choice (Settings).
    case account
    /// The account's choice with one room's override (the room's encryption page).
    case room(RoomId)
}

/// What a `SharingPolicyModel` shows.
nonisolated package enum SharingPolicyReading: Sendable, Equatable {
    /// Not read yet.
    case notRead
    /// The account's choice.
    case account(AccountSharingPolicy)
    /// The account's choice with the room's override.
    case room(SharingPolicySettings)
}

/// The setting's live query: trust changes at the account, or inside the room.
nonisolated package struct SharingPolicyDefinition: LiveQueryDefinition {
    /// The setting's writes mark `trust`.
    package var interest: Set<InputKind> {
        [.trust]
    }

    /// An account-scope mark concerns every scope; a room's mark concerns only that room's override, and a device list's
    /// mark (at a user's scope) concerns neither.
    package func touches(_ changes: DirtySet, parameters: SharingPolicyScope) -> Bool {
        switch parameters {
        case .account: ChangeMatch.touchesAccount(changes, kinds: interest)
        case .room(let room): ChangeMatch.touches(changes, kinds: interest, room: room)
        }
    }

    /// The setting in one snapshot.
    package func read(_ parameters: SharingPolicyScope, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> SharingPolicyReading {
        switch parameters {
        case .account: .account(try SharingPolicyStore.account(in: snapshot))
        case .room(let room): .room(try SharingPolicyStore.settings(of: room, in: snapshot))
        }
    }

    /// The setting as read.
    package func build(_ page: SharingPolicyReading, parameters: SharingPolicyScope, prior: Prior<SharingPolicyReading>) -> SharingPolicyReading {
        page
    }
}
