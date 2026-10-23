import FabricAPI
import FabricAccount
import FabricCore
import FabricE2EE
import FabricJSON
import FabricRuntime
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Synchronization
import Testing

/// A guest's identity gate (EI 1.7, 1.36): confirmed from local evidence while it is a guest, run once against the server
/// marker after the upgrade.
@Suite(.serialized, .scratchDirectory, .reservedServerSlots(1), .timeLimit(.minutes(10)))
struct GuestGateIntegrationTests {
    /// A guest that sent an encrypted message is relaunched after the Mac's boot session changed: its acquisition
    /// records the new boot session, marks every outbound session retiring, jumps the key counter to the next epoch and
    /// confirms the gate from local evidence, all visible at the owner's first sync, with no marker request (no
    /// `account_data` read or write with its token). After the in-place upgrade (`upgrade_emulation(old_token: .kept)`,
    /// weaker oracle, EI T7) the marker is written exactly once and the store's `gate_basis` reads `serverMarker`; a
    /// relaunch in the same boot session sends no marker request. A second guest whose marker write the proxy swallows
    /// after its upgrade (`black_hole`: never forwarded, never answered), and whose runtime stops then (the kill before
    /// the confirmation), stays `pending` on `localEvidence`; its next acquisition repeats the confirmation, which writes
    /// the marker and records `serverMarker`.
    @Test func guestGateConfirmsLocallyAndTheMemberGateRunsOnceAfterUpgrade() async throws {
        let host = RebootableHost()
        try await GuestScenario.with(InstanceVariant(suite: "guests", guests: .allowedWithOperator), host: host) { scenario in
            // Arrange
            let member = try await scenario.instance.registerUser(prefix: "host")
            let operator_ = try await scenario.instance.admin()
            let first = try await GuestRun.start(scenario)
            let room = try await GuestGates.encryptedRoom(as: member, in: scenario)
            try await GuestRooms.join(room, run: first)
            try await GuestRooms.waitForRooms([room], of: first)
            try await GuestGates.sendEncrypted("before the reboot", in: room, run: first)
            let before = try await GuestGates.state(of: first)
            await first.stop()
            host.reboot()
            let rebootMark = try await scenario.proxy.logMark()
            let token = scenario.instance.registrationToken
            try await scenario.proxy.emulateGuestUpgrade(.inPlace, oldToken: .kept, operator: operator_, registrationToken: token)

            // Act
            let rebooted = try await GuestRun.relaunch(first)
            let afterReboot = try await GuestGates.state(of: rebooted)
            let rebootLog = try await GuestGates.markerRequests(since: rebootMark, run: rebooted)
            let upgradeMark = try await scenario.proxy.logMark()
            let upgraded = await rebooted.upgrade.attempt(rebooted.account, password: Passphrase("chosen-pw"), responder: UpgradeResponder(token: token))
            let afterUpgrade = try await GuestGates.waitForBasis(.serverMarker, of: rebooted)
            let upgradeWrites = try await GuestGates.markerRequests(since: upgradeMark, run: rebooted).filter { $0.method == "PUT" }
            let second = try await rebooted.another()
            let held = try await scenario.proxy.addRule(
                ProxyMatch(method: .put, path: GuestGates.markerPath, token: second.tokenText), .blackHole)
            let secondMark = try await scenario.proxy.logMark()
            let secondUpgraded = await second.upgrade.attempt(second.account, password: Passphrase("chosen-pw"), responder: UpgradeResponder(token: token))
            _ = try await GuestGates.waitForMarkerWrite(since: secondMark, run: second, finished: false)
            let killed = try await GuestGates.state(of: second)
            await second.stop()
            try await scenario.proxy.removeRule(held)
            let sameBootMark = try await scenario.proxy.logMark()
            let relaunched = try await GuestRun.relaunch(rebooted)
            let resumed = try await GuestGates.waitForBasis(.serverMarker, of: second)
            try await relaunched.waitForSync(after: try await scenario.proxy.logMark())
            let sameBoot = try await GuestGates.markerRequests(since: sameBootMark, run: relaunched)
            let resumedWrites = try await GuestGates.markerRequests(since: sameBootMark, run: second).filter { $0.method == "PUT" }
            await relaunched.stop()

            // Assert
            #expect(before.gate == 2 && before.basis == GateBasis.localEvidence.rawValue)
            #expect(!before.outbound.isEmpty)
            #expect(afterReboot.bootSession != before.bootSession)
            #expect(afterReboot.bootSession == host.currentHex)
            #expect(afterReboot.outbound.count == before.outbound.count)
            #expect(afterReboot.outbound.allSatisfy { $0 == 2 }, "\(afterReboot.outbound)")
            #expect(afterReboot.keyCounter == ((before.keyCounter >> 32) + 1) << 32)
            #expect(afterReboot.gate == 2 && afterReboot.basis == GateBasis.localEvidence.rawValue)
            #expect(rebootLog.isEmpty, "\(rebootLog.map(\.path))")
            #expect(upgraded == .upgraded)
            #expect(afterUpgrade.gate == 2)
            #expect(upgradeWrites.map(\.status) == [200])
            #expect(secondUpgraded == .upgraded)
            #expect(killed.gate == 1 && killed.basis == GateBasis.localEvidence.rawValue)
            #expect(sameBoot.isEmpty, "\(sameBoot.map(\.path))")
            #expect(resumed.gate == 2)
            #expect(resumedWrites.map(\.status) == [200])
        }
    }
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

    /// The current boot session as `hex()` prints it.
    var currentHex: String {
        let digits = Array("0123456789ABCDEF")
        return session.withLock { bytes in String(bytes.flatMap { [digits[Int($0 >> 4)], digits[Int($0 & 0x0F)]] }) }
    }
}

/// What a guest store shows of its gate and its outbound crypto.
struct GateReading: Sendable, Equatable {
    /// `identity_binding.boot_session` in hex.
    let bootSession: String
    /// `identity_binding.gate`: 1 pending, 2 confirmed.
    let gate: Int64
    /// `identity_binding.gate_basis`.
    let basis: Int64
    /// `olm_account.next_key_counter`.
    let keyCounter: Int64
    /// Each outbound session's `retirement`.
    let outbound: [Int64]
}

/// The steps of the gate scenario.
enum GuestGates {
    /// The path of this device's rollback marker (`app.fabric.rollback_marker.<device>`), as a proxy match.
    static let markerPath = "^/_matrix/client/v3/user/[^/]+/account_data/app\\.fabric\\.rollback_marker\\.[^/]+$"

    /// An encrypted room that allows guests, created by `member`.
    static func encryptedRoom(as member: TestAccount, in scenario: GuestScenario) async throws -> RoomId {
        let body: JSONValue = [
            "preset": "public_chat",
            "initial_state": [
                ["type": "m.room.guest_access", "state_key": "", "content": ["guest_access": "can_join"]],
                ["type": "m.room.encryption", "state_key": "", "content": ["algorithm": "m.megolm.v1.aes-sha2"]],
            ],
        ]
        let text = try await scenario.instance.request(RawAdminRequest(method: .post, path: "/_matrix/client/v3/createRoom", body: body), as: member)
            .requiring(status: 200..<300, path: "createRoom").document().root.decode(String.self, at: "room_id")
        return try RoomId(text)
    }

    /// Sends `body` through the guest's production send and waits until its encrypted `PUT /send` was answered.
    static func sendEncrypted(_ body: String, in room: RoomId, run: GuestRun) async throws {
        let mark = try await run.scenario.proxy.logMark()
        try await GuestPositions.submit(try RecentEmojiRuntimeTests.text(body, in: room), lane: room, run: run)
        let proxy = run.scenario.proxy
        _ = try await eventuallyFinds("the guest's encrypted message was sent", timeout: .seconds(60)) {
            try await proxy.log(since: mark).first {
                $0.method == "PUT" && $0.path.contains("/send/m.room.encrypted/") && $0.status == 200
            }
        }
    }

    /// The guest store's gate and outbound crypto.
    static func state(of run: GuestRun) async throws -> GateReading {
        let readers = try run.scenario.readers(of: run.account)
        return try await readers.read { snapshot throws(StoreFailure) in
            GateReading(
                bootSession: try snapshot.query(GateProbe.bootSession, NoBindings()).first ?? "",
                gate: try snapshot.query(GateCodeProbe.gate, NoBindings()).first ?? 0,
                basis: try snapshot.query(GateCodeProbe.basis, NoBindings()).first ?? 0,
                keyCounter: try snapshot.query(OutboundProbe.counter, NoBindings()).first ?? 0,
                outbound: try snapshot.query(OutboundProbe.retirement, NoBindings()))
        }.value
    }

    /// Waits until the guest store's gate basis is `basis` and the gate confirmed.
    static func waitForBasis(_ basis: GateBasis, of run: GuestRun) async throws -> GateReading {
        try await eventuallyFinds("the gate is confirmed on \(basis)", timeout: .seconds(60)) {
            let reading = try await state(of: run)
            return reading.basis == basis.rawValue && reading.gate == 2 ? reading : nil
        }
    }

    /// Waits until a marker write with the guest's token reached the proxy after `mark` (answered, or swallowed).
    static func waitForMarkerWrite(since mark: Int, run: GuestRun, finished: Bool) async throws -> ProxyLogEntry {
        let proxy = run.scenario.proxy
        let token = run.tokenText
        return try await eventuallyFinds("the marker write reached the proxy", timeout: .seconds(60)) {
            try await proxy.log(since: mark).first { entry in
                entry.method == "PUT" && entry.accessToken == token && isMarker(entry) && (!finished || entry.progress == .finished)
            }
        }
    }

    /// The marker requests (and any other `account_data` request) with the guest's token after `mark`.
    static func markerRequests(since mark: Int, run: GuestRun) async throws -> [ProxyLogEntry] {
        try await run.scenario.proxy.log(since: mark).filter { $0.accessToken == run.tokenText && $0.path.contains("/account_data/") }
    }

    /// Whether a logged request is a rollback-marker request.
    private static func isMarker(_ entry: ProxyLogEntry) -> Bool {
        (entry.path.removingPercentEncoding ?? entry.path).contains("/account_data/app.fabric.rollback_marker.")
    }
}

/// `identity_binding`'s boot session.
private enum GateProbe: StoreQuery {
    /// In hex.
    case bootSession

    /// No parameters.
    typealias Bindings = NoBindings
    /// The hex text.
    typealias Row = String

    /// The SQL.
    var sql: StaticString { "SELECT hex(boot_session) FROM identity_binding WHERE id = 1" }
    /// `account`.
    var module: SchemaModuleID { .account }
}

/// `identity_binding`'s gate codes.
private enum GateCodeProbe: StoreQuery {
    /// `gate`.
    case gate
    /// `gate_basis`.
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

/// The Olm account's counter and the outbound sessions' retirement.
private enum OutboundProbe: StoreQuery {
    /// `olm_account.next_key_counter`.
    case counter
    /// Every `outbound_megolm.retirement`.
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
