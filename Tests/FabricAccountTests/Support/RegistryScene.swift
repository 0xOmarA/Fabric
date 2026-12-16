import FabricAPI
import FabricAccount
import FabricCore
import FabricStore
import FabricTestScratch
import FabricTestStore
import FabricTestTime
import Foundation

/// One `registry.sqlite`, opened once, with the fixtures' account `active` and the registry's transitions posted to
/// this process's subscribers as the production loopback does: the starting point of the tests whose subject reads and
/// writes only the registry (the departure's hand-off to the journal, entering the journal, retirement and salvage).
///
/// No account store exists. The app's and the agent's registries and the pending-logout rows share the one open
/// database. The journal is the production `RegistryJournalRunner`; the parts that only its later steps use (the
/// custodian, the planner, the lease provider, the notification removal and the coordinator) are built over a
/// `KeychainFixture` and recording doubles, and nothing in these tests reaches them.
struct RegistryScene {
    /// The data root; it holds only `registry.sqlite`.
    let paths: FabricPaths
    /// The account, `active` as login leaves it.
    let account: AccountKey
    /// The open registry database.
    let database: SharedDatabase
    /// The registry, written as the app.
    let registry: AccountRegistry
    /// The loopback signals every registry of the scene posts to.
    let signals: BroadcastSignals
    /// The custodian's part, without a store.
    let secrets: KeychainFixture

    /// A scene whose account is `active`.
    static func make() async throws -> RegistryScene {
        let secrets = try KeychainFixture.make()
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "registry"))
        let signals = BroadcastSignals()
        let database = try await SharedDatabase.open(
            paths.registry, kind: .registry, modules: try SchemaModuleSet.registry, profile: .host
        ).database
        let registry = AccountRegistry(database: database, writer: .app, signals: signals)
        try await ActiveAccount.register(secrets.account, in: registry)
        return RegistryScene(
            paths: paths, account: secrets.account, database: database, registry: registry, signals: signals, secrets: secrets)
    }

    /// The registry of the same database written as the agent.
    var agentRegistry: AccountRegistry {
        AccountRegistry(database: database, writer: .agent, signals: signals)
    }

    /// The user's confirmation of the account's logout.
    var consent: DestructiveConsent {
        DestructiveConsent(confirming: .account(account))
    }

    /// The production journal over `registry` (the app's by default) and the scene's database.
    func journal(registry other: AccountRegistry? = nil) -> RegistryJournalRunner {
        let custody = StoreCustody(
            custodian: secrets.custodian, host: HostIdentityDouble(), bindings: StoreBindingReader(profile: .host), root: paths)
        let events = JournalEvents()
        let leases = RecordingLeases(events: events)
        return RegistryJournalRunner(
            parts: JournalParts(
                registry: other ?? registry, logouts: PendingServerLogouts(database: database), custodian: secrets.custodian,
                planner: StoreServerLogoutPlanner(custody: custody, custodian: secrets.custodian, paths: paths, profile: .host),
                leases: leases,
                notifications: RecordingNotifications(
                    events: events, leases: leases, directory: paths.account(account).directory, end: .completed),
                sender: ScriptedSender(), signals: signals, paths: paths, time: ManualTimeSource().timeSource, jitter: .none))
    }

    /// The departure of the account through `runner`, with the production session watch and journal.
    func departure(runner: any DepartureRunner) -> AccountDeparture {
        departure(runner: runner, session: RegistrySessionWatch(registry: registry, signals: signals))
    }

    /// The departure of the account through `runner`, watching the session through `session`, with the production
    /// journal, timing on `time`.
    func departure(runner: any DepartureRunner, session: any SessionWatch, time: TimeSource = ManualTimeSource().timeSource) -> AccountDeparture {
        AccountDeparture(account: account, runner: runner, journal: journal(), session: session, time: time)
    }

    /// The account's registry row.
    func row() async throws -> RegisteredAccount {
        guard case .found(let row) = try await registry.account(account) else {
            throw FixtureError.registrySetup
        }
        return row
    }

    /// The account's registry stage.
    func stage() async throws -> AccountStage {
        try await row().stage
    }
}
