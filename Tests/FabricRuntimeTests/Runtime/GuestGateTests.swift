import FabricAPI
import FabricAccount
import FabricCore
import FabricE2EE
@testable import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// A guest's identity gate (EI 1.7, 1.36): confirmed from local evidence while it is a guest, run once against the
/// server's rollback marker after the upgrade. A guest owned by the production app runtime (`GuestWorld`) on a Mac whose
/// boot session the test changes (`RebootableHost`); the model upgrades it in place keeping its token (EI T7). Every
/// read follows a settle; the clock moves only past the bounds of the guest's encrypted send.
@Suite(.scratchDirectory)
struct GuestGateTests {
    /// A guest that sent an encrypted message is relaunched after the Mac's boot session changed: its acquisition
    /// records the new boot session, marks every outbound session retiring, moves the key counter to the next epoch and
    /// confirms the gate from local evidence, with no `account_data` read or write and every request on the spec's guest
    /// list for v1.19. After the in-place upgrade the
    /// marker is written exactly once (200) and the gate is confirmed on `serverMarker`; a relaunch in the same boot
    /// session sends no `account_data` request.
    @Test func aGuestsGateConfirmsFromLocalEvidenceAcrossARebootAndTheMemberGateWritesTheMarkerOnce() async throws {
        // Arrange
        let host = RebootableHost()
        let world = try await GuestWorld.make(role: .app, versions: ["v1.1", "v1.2", "v1.19"], upgrade: .inPlace(.kept), host: host)
        let first = try await world.launch()
        let chat = try await GuestGateSteps.encryptedChat(of: world, launch: first)
        try await GuestEncryptionSteps.shareWithIdentitylessUsers(in: chat)
        try await GuestEncryptionSteps.send("before the reboot", in: chat.rooms[0], of: chat)
        let before = try await GuestGateReading.read(first)
        await first.quit()
        host.reboot()
        let rebootStart = world.server.exchanges.count

        // Act
        let rebooted = try await world.launch()
        let afterReboot = try await GuestGateReading.read(rebooted)
        let rebootLaunch = world.guestRequests(from: rebootStart)
        let rebootRequests = GuestGateSteps.accountData(in: rebootLaunch)
        let upgradeStart = world.server.exchanges.count
        let outcome = await rebooted.upgrade(answering: .registrationToken("model-registration-token"))
        let afterUpgrade = try await GuestGateReading.read(rebooted)
        let upgradeWrites = GuestGateSteps.markerWrites(of: world, from: upgradeStart)
        await rebooted.quit()
        let sameBootStart = world.server.exchanges.count
        let relaunched = try await world.launch()
        let sameBoot = GuestGateSteps.accountData(in: world.guestRequests(from: sameBootStart))
        await relaunched.quit()
        world.server.shutDown()
        let rebootUnlisted = try GuestRequestJudge.unlisted(rebootLaunch, advertising: SpecVersion(major: 1, minor: 19))

        // Assert
        #expect(before.gate == GuestGateReading.confirmed && before.basis == GuestUpgradeTests.localEvidence)
        #expect(!before.outbound.isEmpty)
        #expect(afterReboot.bootSession != before.bootSession)
        #expect(afterReboot.bootSession == host.currentHex)
        #expect(afterReboot.outbound.count == before.outbound.count)
        #expect(afterReboot.outbound.allSatisfy { $0 == GuestGateReading.retiring }, "\(afterReboot.outbound)")
        #expect(afterReboot.keyCounter == ((before.keyCounter >> 32) + 1) << 32)
        #expect(afterReboot.gate == GuestGateReading.confirmed && afterReboot.basis == GuestUpgradeTests.localEvidence)
        #expect(rebootRequests == [])
        #expect(rebootUnlisted == [])
        #expect(outcome == .upgraded)
        #expect(afterUpgrade.gate == GuestGateReading.confirmed && afterUpgrade.basis == GuestUpgradeTests.serverMarker)
        #expect(upgradeWrites == [200], "\(upgradeWrites)")
        #expect(sameBoot == [])
    }

    /// The member owner's first marker write after the upgrade loses its connection and the runtime stops before any
    /// retry: the gate stays pending on `localEvidence`. The next acquisition repeats the confirmation: it writes the
    /// marker once (200) and records `serverMarker`.
    @Test func aMemberGateWhoseMarkerWriteNeverEndedIsConfirmedByTheNextAcquisition() async throws {
        // Arrange
        let world = try await GuestWorld.make(role: .app, versions: ["v1.1", "v1.2", "v1.19"], upgrade: .inPlace(.kept))
        let first = try await world.launch()
        world.server.enqueue(.fault(.connectionLost), for: GuestGateSteps.marker(of: world))
        let outcome = await first.upgrade(answering: .registrationToken("model-registration-token"))
        let stopped = try await GuestGateReading.read(first)
        await first.quit()
        let start = world.server.exchanges.count

        // Act
        let again = try await world.launch()
        let resumed = try await GuestGateReading.read(again)
        let writes = GuestGateSteps.markerWrites(of: world, from: start)
        await again.quit()
        world.server.shutDown()

        // Assert
        #expect(outcome == .upgraded)
        #expect(stopped.gate == GuestGateReading.pending && stopped.basis == GuestUpgradeTests.localEvidence, "\(stopped)")
        #expect(resumed.gate == GuestGateReading.confirmed && resumed.basis == GuestUpgradeTests.serverMarker)
        #expect(writes == [200], "\(writes)")
    }
}

extension GuestGateTests {
    /// While the account is a guest its owner sends no `account_data` request (the rollback marker is a member's, EI
    /// 1.7); the in-place upgrade's member owner writes the marker exactly once (200). After the Mac's boot session
    /// changed, an agent-role runtime acquires the account on the same data root: its gate is checked against the
    /// server's marker with exactly one `GET` of it, answered 200, and no `PUT`, and the gate is confirmed on
    /// `serverMarker` with the new boot session recorded.
    @Test func afterAnInPlaceUpgradeAnAgentInANewBootSessionReadsTheServersMarkerOnceAndWritesNone() async throws {
        // Arrange
        let host = RebootableHost()
        let world = try await GuestWorld.make(role: .app, versions: ["v1.1", "v1.2", "v1.19"], upgrade: .inPlace(.kept), host: host)
        let app = try await world.launch()
        let upgradeStart = world.server.exchanges.count
        let asGuest = GuestGateSteps.accountData(in: world.server.exchanges.prefix(upgradeStart).map(\.request).filter(world.isGuestDevice))
        let outcome = await app.upgrade(answering: .registrationToken("model-registration-token"))
        let upgradeWrites = GuestGateSteps.markerWrites(of: world, from: upgradeStart)
        await app.quit()
        host.reboot()
        let agentStart = world.server.exchanges.count

        // Act
        let agent = try await GuestGateSteps.launchAgent(of: world, host: host)
        let reading = try await GuestGateReading.read(agent)
        let agentMarker = GuestGateSteps.markerExchanges(of: world, from: agentStart)
        await agent.quit()
        world.server.shutDown()

        // Assert
        #expect(asGuest == [])
        #expect(outcome == .upgraded)
        #expect(upgradeWrites == [200], "\(upgradeWrites)")
        #expect(agentMarker == [GuestMarkerExchange(method: .get, status: 200)], "\(agentMarker)")
        #expect(reading.gate == GuestGateReading.confirmed && reading.basis == GuestUpgradeTests.serverMarker, "\(reading)")
        #expect(reading.bootSession == host.currentHex)
    }
}

/// One request of the guest's device to its rollback marker and the status it was answered with.
struct GuestMarkerExchange: Sendable, Equatable {
    /// `GET` or `PUT`.
    let method: HTTPMethod
    /// The answer's status; nil for a request the server never answered.
    let status: Int?
}

/// A Mac whose boot session changes when the test reboots it.
final class RebootableHost: HostIdentitySource {
    /// The current boot session's bytes.
    private let session = Mutex<[UInt8]>(Array(repeating: 0x53, count: 16))

    /// A fixed host UUID.
    func hostUUID() throws(HostIdentityError) -> HostUUID {
        try HostUUID(bytes: Array(repeating: 0x35, count: 16))
    }

    /// The current boot session.
    func bootSession() throws(HostIdentityError) -> BootSessionUUID {
        try BootSessionUUID(bytes: session.withLock { $0 })
    }

    /// Starts a new boot session.
    func reboot() {
        session.withLock { bytes in bytes = bytes.map { $0 &+ 1 } }
    }

    /// The current boot session in upper-case hex, as SQLite's `hex()` prints it.
    var currentHex: String {
        let digits = Array("0123456789ABCDEF")
        return session.withLock { bytes in String(bytes.flatMap { [digits[Int($0 >> 4)], digits[Int($0 & 0x0F)]] }) }
    }
}

/// What a guest store shows of its gate and its outbound crypto.
struct GuestGateReading: Sendable, Equatable {
    /// `identity_binding.gate` of a gate still to be confirmed.
    static let pending: Int64 = 1
    /// `identity_binding.gate` of a confirmed gate.
    static let confirmed: Int64 = 2
    /// `outbound_megolm.retirement` of a session retiring.
    static let retiring: Int64 = 2

    /// `identity_binding.boot_session` in hex.
    let bootSession: String
    /// `identity_binding.gate`.
    let gate: Int64
    /// `identity_binding.gate_basis`.
    let basis: Int64
    /// `olm_account.next_key_counter`.
    let keyCounter: Int64
    /// `outbound_megolm.retirement` of each room's session.
    let outbound: [Int64]

    /// What `launch`'s owner's store shows.
    static func read(_ launch: GuestLaunch) async throws -> GuestGateReading {
        try await launch.owner().readers.read { snapshot throws(StoreFailure) in
            GuestGateReading(
                bootSession: try snapshot.query(GuestBootProbe.session, NoBindings()).first ?? "",
                gate: try snapshot.query(GuestGateProbe.gate, NoBindings()).first ?? 0,
                basis: try snapshot.query(GuestGateProbe.basis, NoBindings()).first ?? 0,
                keyCounter: try snapshot.query(GuestOutboundProbe.counter, NoBindings()).first ?? 0,
                outbound: try snapshot.query(GuestOutboundProbe.retirement, NoBindings()))
        }.value
    }
}

/// The steps of the gate tests.
enum GuestGateSteps {
    /// Bob, with keys up, makes an encrypted room the guest joins; the chat over `launch`.
    static func encryptedChat(of world: GuestWorld, launch: GuestLaunch) async throws -> GuestChat {
        let bobAccount = try world.model.registerUser("bob")
        let bob = try InProcessPeer(connection: world.server, account: bobAccount)
        try await bob.uploadKeys()
        let room = try await bob.createRoom(inviting: [world.guest.userId], encrypted: true)
        await world.settle()
        try await launch.join(room)
        _ = try await bob.sync()
        return GuestChat(world: world, launch: launch, bob: bob, bobAccount: bobAccount, rooms: [room])
    }

    /// The guest's rollback-marker writes.
    static func marker(of world: GuestWorld) -> RequestPattern {
        let unreserved = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let user = world.guest.userId.rawValue.addingPercentEncoding(withAllowedCharacters: unreserved) ?? world.guest.userId.rawValue
        return RequestPattern(.put, pathPrefix: "/_matrix/client/v3/user/\(user)/account_data/app.fabric.rollback_marker.")
    }

    /// The paths of `requests` that read or write account data.
    static func accountData(in requests: [ServerRequest]) -> [String] {
        requests.filter { $0.path.contains("/account_data/") }.map { "\($0.method.rawValue) \($0.path)" }
    }

    /// Starts an agent-role runtime on `world`'s data root, Keychain and server, on a Mac whose boot session `host` gives,
    /// and returns once it owns the guest's account and settled, as a launch of the agent process does.
    static func launchAgent(of world: GuestWorld, host: any HostIdentitySource) async throws -> GuestLaunch {
        let unit = try await RuntimeUnit.make(
            role: .agent, time: world.time.timeSource, sender: world.server.sender(time: world.time.timeSource), root: .at(world.unit.paths.root),
            keychain: .shared(world.unit.keychain, world.unit.namespace), syncJitter: .none, host: host)
        let runtime = try unit.processRuntime()
        let recorder = OwnershipRecorder(runtime.coordinator, account: world.key)
        let running = unit.environment.time.activity.root("test.agent") { await runtime.run() }
        await recorder.waitForOwning()
        await world.settle()
        return GuestLaunch(world: world, runtime: runtime, running: running, recorder: recorder)
    }

    /// Each request of the guest's device to its rollback marker from exchange `start` on, with its answer's status.
    static func markerExchanges(of world: GuestWorld, from start: Int) -> [GuestMarkerExchange] {
        world.server.exchanges.dropFirst(start).filter { exchange in
            exchange.request.path.contains("/account_data/app.fabric.rollback_marker.") && world.isGuestDevice(exchange.request)
        }.map { exchange in
            GuestMarkerExchange(method: exchange.request.method, status: answeredStatus(of: exchange.disposition))
        }
    }

    /// The answer status of each marker write of the guest's device from exchange `start` on; nil for one the server
    /// never answered.
    static func markerWrites(of world: GuestWorld, from start: Int) -> [Int?] {
        world.server.exchanges.dropFirst(start).filter { exchange in
            exchange.request.method == .put && exchange.request.path.contains("/account_data/app.fabric.rollback_marker.") && world.isGuestDevice(exchange.request)
        }.map { exchange in answeredStatus(of: exchange.disposition) }
    }

    /// The status `disposition` answered with; nil when the server never answered.
    private static func answeredStatus(of disposition: ExchangeDisposition) -> Int? {
        if case .answered(let status, _) = disposition {
            return status
        }
        return nil
    }
}

/// A store's boot session.
private enum GuestBootProbe: StoreQuery {
    /// `identity_binding.boot_session` in hex.
    case session

    /// No parameters.
    typealias Bindings = NoBindings
    /// The hex.
    typealias Row = String

    /// The SQL.
    var sql: StaticString { "SELECT hex(boot_session) FROM identity_binding WHERE id = 1" }
    /// `account`.
    var module: SchemaModuleID { .account }
}

/// A store's gate.
private enum GuestGateProbe: StoreQuery {
    /// `identity_binding.gate`.
    case gate
    /// `identity_binding.gate_basis`.
    case basis

    /// No parameters.
    typealias Bindings = NoBindings
    /// The code.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .gate: "SELECT gate FROM identity_binding WHERE id = 1"
        case .basis: "SELECT gate_basis FROM identity_binding WHERE id = 1"
        }
    }
    /// `account`.
    var module: SchemaModuleID { .account }
}

/// A store's outbound crypto.
private enum GuestOutboundProbe: StoreQuery {
    /// `olm_account.next_key_counter`.
    case counter
    /// `outbound_megolm.retirement`, by room.
    case retirement

    /// No parameters.
    typealias Bindings = NoBindings
    /// The value.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .counter: "SELECT next_key_counter FROM olm_account WHERE id = 1"
        case .retirement: "SELECT retirement FROM outbound_megolm ORDER BY room_nid"
        }
    }
    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
