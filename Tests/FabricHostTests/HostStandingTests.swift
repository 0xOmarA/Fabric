import FabricAccount
import FabricAPI
import FabricCore
@testable import FabricHostKit
import FabricNotify
import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestStore
import FabricTestTime
import Foundation
import Testing

/// The agent host's standing (PN 1.2.4 as the host models it, PN-S56; agent access 2.3, 2.4, AA-T13): the stampless
/// table its source reads from the stores, the host's own row (delivery on with no account runs, so `provision` can sign
/// one in), and the `setAccessDemand` line's demand reaching the plan the runtime starts under.
@Suite(.scratchDirectory)
struct HostStandingTests {
    /// Every combination of background delivery, agent access and the account set reads `AgentStanding`'s stampless row,
    /// except delivery on with no account, which a host reads as `wanted`.
    @Test func hostSourceReadsTheStamplessTable() async throws {
        // Arrange
        var rows: [HostStandingRow] = []
        for delivery in [BackgroundDeliveryPreference.on, .off] {
            for access in [AgentAccessPreference.on, .off] {
                for accounts in [AccountPresence.none, .some] {
                    rows.append(HostStandingRow(delivery: delivery, access: access, accounts: accounts))
                }
            }
        }

        // Act
        var read: [StandingRead] = []
        for row in rows {
            let stores = try await HostStores.make()
            try await stores.write(row)
            read.append(await HostStandingSource(preferences: stores.preferences, registry: stores.registry).read())
        }

        // Assert
        #expect(
            read == [
                .read(.wanted), .read(.wanted), .read(.wanted), .read(.wanted),
                .read(.serving(.noAccounts)), .read(.serving(.onDemand)), .read(.dormant(.userTurnedOff)), .read(.dormant(.userTurnedOff)),
            ])
    }

    /// With delivery off, agent access on and an account signed in, the host waits idle while nothing is demanded and
    /// starts under `own(.only([account]), .silent)` once the `setAccessDemand` line names the account.
    @Test func setAccessDemandStartsTheHostOnTheDemandedAccount() async throws {
        // Arrange
        let stores = try await HostStores.make()
        let account = try await stores.write(HostStandingRow(delivery: .off, access: .on, accounts: .some))
        let demand = HostDemand()
        let standing = HostStanding(
            preferences: stores.preferences, registry: stores.registry, platform: HostSignals(root: stores.paths, process: .current, yieldRequests: .handled, channel: .relay(HostOutput())),
            demand: demand, time: ManualTimeSource().timeSource, output: HostOutput())
        let idle = await standing.serving.apply(.reread)
        let waiting = Task { await standing.waitUntilServing(quit: WakeSignal()) }

        // Act
        demand.set([account])
        let started = await waiting.value

        // Assert
        #expect(idle == .changed(.idle(.noDemand)))
        #expect(started == .started(OwnershipPlan(scope: .only([account]), posting: .silent)))
    }
}

/// One combination of the stores the host's standing reads.
struct HostStandingRow: Sendable {
    /// Background delivery.
    let delivery: BackgroundDeliveryPreference
    /// Agent access.
    let access: AgentAccessPreference
    /// Whether an ownable account exists.
    let accounts: AccountPresence
}

/// A scratch root's registry and device preferences.
struct HostStores: Sendable {
    /// The root.
    let paths: FabricPaths
    /// `registry.sqlite`'s accounts.
    let registry: AccountRegistry
    /// Its device preferences.
    let preferences: DevicePreferences

    /// Stores of a new root.
    static func make() async throws -> HostStores {
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "host-standing"))
        let registry = try await AccountRegistry.open(
            paths, writer: .app, profile: .host, signals: LocalOnlySignals(), modules: try SchemaModuleSet.registryWithDevicePreference)
        let preferences = try await DevicePreferences.open(paths, profile: .host, signals: LocalOnlySignals())
        return HostStores(paths: paths, registry: registry, preferences: preferences)
    }

    /// Writes `row`'s preferences and, when it has accounts, one active account, whose key it returns.
    @discardableResult
    func write(_ row: HostStandingRow) async throws -> AccountKey {
        try await preferences.setBackgroundDelivery(row.delivery)
        try await preferences.setAgentAccess(row.access)
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        guard case .some = row.accounts else {
            return account
        }
        let created = try await registry.create(
            NewRegistration(
                key: account, userId: try UserId("@alice:fabric.test"), deviceId: try DeviceId("HOSTSTANDING"),
                homeserver: try HomeserverURL(validating: "https://host.invalid")))
        guard case .applied(let creating) = try await registry.transition(account, from: created.sequence, to: .creating(.creatingStore)),
            case .applied = try await registry.transition(account, from: creating.sequence, to: .active)
        else {
            throw HostStoresError.registry
        }
        return account
    }
}

/// Why the stores could not be set up.
enum HostStoresError: Error {
    /// A registry transition was refused.
    case registry
}
