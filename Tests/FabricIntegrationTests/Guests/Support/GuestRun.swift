import FabricAPI
import FabricAccount
import FabricCore
import FabricRuntime
import FabricStore
import FabricTestHarness
import Foundation
import Synchronization

/// A guest signed in through the production sign-in sheet and owned by a running production `ProcessRuntime`: the
/// starting point of the upgrade and removal tests.
struct GuestRun: Sendable {
    /// The scenario.
    let scenario: GuestScenario
    /// The runtime that owns the guest.
    let runtime: ProcessRuntime
    /// The runtime's task.
    let running: Task<Void, Never>
    /// The guest's account.
    let account: AccountKey
    /// Its registry row at creation.
    let row: RegisteredAccount
    /// Every ownership change of the run, in order.
    let changes: OwnershipLog
    /// The guest's access token as the proxy logs it, read once the runtime owned the guest.
    let tokenText: String

    /// Starts the runtime, signs a guest in and waits until the runtime owns it and its first `/sync` was answered.
    static func start(_ scenario: GuestScenario, name: String = "") async throws -> GuestRun {
        let runtime = try scenario.processRuntime()
        let changes = OwnershipLog(runtime.coordinator.stateChanges())
        let running = Task { await runtime.run() }
        return try await signIn(scenario, runtime: runtime, running: running, changes: changes, name: name)
    }

    /// Another guest signed in and owned by the same runtime.
    func another(name: String = "") async throws -> GuestRun {
        try await Self.signIn(scenario, runtime: runtime, running: running, changes: changes, name: name)
    }

    /// Signs a guest in through the sheet and waits until `runtime` owns it and its first `/sync` was answered.
    private static func signIn(
        _ scenario: GuestScenario, runtime: ProcessRuntime, running: Task<Void, Never>, changes: OwnershipLog, name: String
    ) async throws -> GuestRun {
        let signIn = try await scenario.continueAsGuest(name: name)
        guard let account = signIn.account else {
            await runtime.quit(.terminating)
            await running.value
            throw GuestRunError.notSignedIn(String(describing: signIn.end))
        }
        let row = try await scenario.row(of: account)
        _ = try await scenario.owner(of: account, in: runtime)
        guard case .token(let token, _, _) = await scenario.environment.credentials.current(for: account) else {
            throw GuestRunError.notSignedIn("no readable token")
        }
        let run = GuestRun(
            scenario: scenario, runtime: runtime, running: running, account: account, row: row, changes: changes,
            tokenText: token.revealForAuthorizationHeader())
        try await run.waitForSync()
        return run
    }

    /// The server timeout of the sync engine's long poll, `RequestTiming.pollTimeout` (FabricSync keeps it internal), so
    /// the sync waits here follow the poll cycle the guest is actually in.
    static let pollTimeout = Duration.seconds(30)

    /// How long `waitForSync(after:)` waits: two long polls, each given its whole first-byte deadline. A guest without
    /// rooms has every long poll held for the full server timeout, and the wait counts only a `/sync` that reached the
    /// proxy at or after its mark, so a mark taken just after a poll began must outlast the rest of that poll and the
    /// whole next one; a bound of two server timeouts would leave pass or fail to milliseconds at that phase.
    static let syncWait = TimeoutProfile.longPoll(serverTimeout: pollTimeout, attempt: 0).firstByteDeadline * 2

    /// The path of `/sync`.
    static let syncPath = "/_matrix/client/v3/sync"

    /// Waits until a `/sync` of this guest that reached the proxy at or after log position `mark` was answered 200, and
    /// returns it: the account keeps syncing, with its token accepted, after whatever came before the mark. A poll that
    /// was already in flight at the mark never counts, since the server checked its token and the engine planned it
    /// before; the bound `syncWait` covers the next poll wherever in its cycle the mark fell. Only the guest's own token
    /// counts, so another account of the same runtime cannot stand in for it.
    @discardableResult
    func waitForSync(after mark: Int = 0) async throws -> ProxyLogEntry {
        let proxy = scenario.proxy
        let token = tokenText
        return try await eventuallyFinds("an answered /sync", timeout: Self.syncWait) {
            try await proxy.log(since: mark).first {
                $0.path == Self.syncPath && $0.accessToken == token && $0.status == 200 && $0.progress == .finished
            }
        }
    }

    /// The production upgrade of the process.
    var upgrade: GuestUpgrade {
        runtime.guestUpgrade(authenticator: NoBrowser())
    }

    /// The guest's registry row now.
    func current() async throws -> RegisteredAccount {
        try await scenario.row(of: account)
    }

    /// The guest's store as its readers show it.
    func store() async throws -> GuestStoreState {
        let readers = try scenario.readers(of: account)
        return try await readers.read { snapshot throws(StoreFailure) in
            GuestStoreState(
                journal: try GuestUpgradeRecord.read(in: snapshot),
                tokenAccess: try snapshot.query(GuestStateQuery.tokenAccess, NoBindings()).first ?? 0,
                gateBasis: try snapshot.query(GuestStateQuery.gateBasis, NoBindings()).first ?? 0)
        }.value
    }

    /// Stops the runtime.
    func stop() async {
        await runtime.quit(.terminating)
        await running.value
    }
}

/// What a guest store shows of its access and its upgrade.
struct GuestStoreState: Sendable, Equatable {
    /// The upgrade journal.
    let journal: GuestUpgradeLookup
    /// `credentials.access`.
    let tokenAccess: Int64
    /// `identity_binding.gate_basis`.
    let gateBasis: Int64
}

/// Answers the upgrade's UIA stages: the registration token, or a cancellation.
struct UpgradeResponder: UIAResponder {
    /// The registration token to give, `nil` to cancel every stage.
    let token: String?

    /// The answer of `request`.
    func respond(to request: UIAStageRequest) async -> UIAAnswer {
        guard let token else {
            return .cancel
        }
        return .registrationToken(token)
    }
}

/// Every ownership change a runtime published.
final class OwnershipLog: Sendable {
    /// The changes so far.
    private let entries = ChangeStorage()
    /// The reading task.
    private let reader: Task<Void, Never>

    /// A log reading `changes`.
    init(_ changes: TrackedStream<OwnershipChange>) {
        let entries = entries
        reader = Task {
            for await change in changes {
                entries.changes.withLock { $0.append(change) }
            }
        }
    }

    /// Ends the reading.
    deinit {
        reader.cancel()
    }

    /// The states `account` went through.
    func states(of account: AccountKey) -> [OwnershipState] {
        entries.changes.withLock { entries in entries.filter { $0.account == account }.map(\.state) }
    }
}

/// The changes a log keeps, shared with its reading task.
private final class ChangeStorage: Sendable {
    /// The changes so far.
    let changes = Mutex<[OwnershipChange]>([])
}

/// Why a run could not start.
enum GuestRunError: Error {
    /// The sheet ended elsewhere.
    case notSignedIn(String)
}

/// Columns of a guest store's account module.
private enum GuestStateQuery: StoreQuery {
    /// `credentials.access`.
    case tokenAccess
    /// `identity_binding.gate_basis`.
    case gateBasis

    /// No parameters.
    typealias Bindings = NoBindings
    /// The code.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .tokenAccess: "SELECT access FROM credentials WHERE id = 1"
        case .gateBasis: "SELECT gate_basis FROM identity_binding WHERE id = 1"
        }
    }

    /// `account`.
    var module: SchemaModuleID { .account }
}
