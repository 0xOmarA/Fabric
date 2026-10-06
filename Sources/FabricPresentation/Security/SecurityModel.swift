internal import FabricCore
package import FabricE2EE
package import FabricStore
internal import FabricJSON
internal import FabricProtocol
internal import FabricSync
internal import Observation

/// The security pane and the identity banner (ES 1.8.11; EI 5.2 "UI models"): this device's identity state as EI's
/// trust graph evaluates it, whether recovery is set up, and the open verification flows, read in one snapshot and
/// rebuilt on trust, backup and account-data commits.
///
/// Nothing here decides trust: `TrustReader` and `VerificationFlowReader` answer, and the model only shows their
/// answers. Secret storage counts as configured when the default-key pointer names a key whose description is
/// stored; before the first sync batch it is `notLoaded`, so no prompt appears while data is missing (EI 1.28).
///
/// ```swift
/// let security = SecurityModel(device: own, reader: pool, feed: feed, scheduler: scheduler)
/// if case .loaded(let overview) = security.content, case .identityChanged = overview.identity { showBanner() }
/// ```
package final class SecurityModel: Observable {
    /// The live query.
    private let query: LiveQuery<SecurityDefinition>
    /// Observation bookkeeping.
    private let registrar = ObservationRegistrar()
    /// What the pane shows.
    private var storedContent = SecurityContent.loading

    /// The security overview of `device`'s account.
    package init(device: OwnDevice, reader: any SnapshotReading, feed: ChangeFeed, scheduler: any FrameScheduling) {
        query = LiveQuery(
            definition: SecurityDefinition(device: device), parameters: SecurityParameters(), reader: reader, feed: feed, scheduler: scheduler)
        query.start { [weak self] application in
            self?.applied(application)
        }
    }

    /// What the pane shows.
    package var content: SecurityContent {
        registrar.access(self, keyPath: \.content)
        return storedContent
    }

    /// The query's counts (tests and diagnostics).
    package var statistics: LiveQueryStatistics {
        query.statistics
    }

    /// Takes one application.
    private func applied(_ application: QueryApplication<SecurityOverview>) {
        let next: SecurityContent =
            switch (application, storedContent) {
            case (.output(let overview, _), _): .loaded(overview)
            case (.failure(let failure), .loaded(let overview)), (.failure(let failure), .failedKeeping(let overview, _)):
                .failedKeeping(overview, failure)
            case (.failure(let failure), .loading), (.failure(let failure), .failed): .failed(failure)
            }
        registrar.withMutation(of: self, keyPath: \.content) {
            storedContent = next
        }
    }
}

/// The security overview's live query.
nonisolated package struct SecurityDefinition: LiveQueryDefinition {
    /// This device.
    package let device: OwnDevice

    /// A definition for `device`.
    package init(device: OwnDevice) {
        self.device = device
    }

    /// Trust and verification, backup and secret storage, and the account data the pointers live in.
    package var interest: Set<InputKind> {
        [.trust, .keyBackup, .accountData]
    }

    /// Any change of those concerns the overview.
    package func touches(_ changes: DirtySet, parameters: SecurityParameters) -> Bool {
        ChangeMatch.touches(changes, kinds: interest)
    }

    /// The identity state, the recovery state and the flows, in one snapshot.
    package func read(_ parameters: SecurityParameters, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> SecurityOverview {
        let recovery = try Self.secretStorage(in: snapshot)
        return SecurityOverview(
            identity: try TrustReader(device: device).ownIdentity(secretStorage: recovery, in: snapshot), recovery: recovery,
            flows: try VerificationFlowReader(device: device).flows(in: snapshot))
    }

    /// The overview as read; there is nothing to diff.
    package func build(_ page: SecurityOverview, parameters: SecurityParameters, prior: Prior<SecurityOverview>) -> SecurityOverview {
        page
    }

    /// Whether secret storage is configured: `notLoaded` until the skeleton committed and the stream carries a token
    /// (account data arrives with it), `configured` when the default-key pointer names a stored key description.
    private static func secretStorage(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> SecretStorageState {
        guard case .stored(let position) = try snapshot.streamPosition(), case .streaming = position.phase else {
            return .notLoaded
        }
        guard let pointer = try snapshot.query(GlobalAccountDataQuery.ofType, "m.secret_storage.default_key").first,
            let document = try? JSONDocument.parse(pointer), let content = try? DefaultKeyContent(json: document.root),
            try snapshot.query(GlobalAccountDataQuery.ofType, "m.secret_storage.key." + content.key).first != nil
        else {
            return .loaded(.notConfigured)
        }
        return .loaded(.configured)
    }
}

/// The overview takes no parameters.
nonisolated package struct SecurityParameters: Sendable, Equatable {
    /// The only parameters.
    package init() {}
}

/// What the security pane shows.
nonisolated package struct SecurityOverview: Sendable, Equatable {
    /// This device's identity state (EI 1.23).
    package let identity: OwnIdentityState
    /// Whether recovery is set up.
    package let recovery: SecretStorageState
    /// The open and recent verification flows.
    package let flows: [FlowSummary]
}

/// What the security pane shows.
package enum SecurityContent {
    /// The first read has not finished.
    case loading
    /// The overview.
    case loaded(SecurityOverview)
    /// The last read failed; the overview before stays shown.
    case failedKeeping(SecurityOverview, StoreFailure)
    /// The first read failed.
    case failed(StoreFailure)
}

/// One global account-data document's content by type (`account_data` primary key).
nonisolated enum GlobalAccountDataQuery: StoreQuery {
    /// By type.
    case ofType

    /// The type.
    typealias Bindings = String
    /// The content bytes.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT content FROM account_data WHERE scope = 1 AND room_nid = -1 AND type = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per security-pane update.
    var heat: StatementHeat { .ordinary }
}
