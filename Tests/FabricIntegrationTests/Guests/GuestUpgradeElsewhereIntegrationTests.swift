import FabricAPI
import FabricAccount
import FabricCore
import FabricE2EE
import FabricJSON
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// An upgrade the server answered for another user or another device (EI 1.36 step 3; DC 9.10 "carryHeld"), through the
/// proxy's `upgrade_answer` emulation over tuwunel (weaker oracle: tuwunel cannot upgrade a guest, EI T7).
@Suite(.serialized, .scratchDirectory, .reservedServerSlots(1), .timeLimit(.minutes(10)))
struct GuestUpgradeElsewhereIntegrationTests {
    /// Answered for another user, the answer is added as a separate account and the guest is unchanged. Answered for
    /// another device, a new account becomes `active` in the compare-and-set that retires the guest `replacedAtUpgrade`,
    /// so the registry never ends with two ownable rows of the user; W12.5's salvage reads the retired guest store, so
    /// nio's message in an encrypted room, whose session only the guest's device received, decrypts in the new store,
    /// the pin of a person the guest verified by SAS before the upgrade (the EI verification driver, whose MAC covers
    /// its master key) is `verified` in the new store too, and `retired_salvage` records the guest store `done`. `carryHeld` publishes the guest's held read position once,
    /// at the newest position: the proxy swallows the first receipt request it sends (`black_hole`) and the app is
    /// stopped while that request hangs (a kill during the publication); after the relaunch the receipt is sent again,
    /// and only that one reaches tuwunel, which accepts it, while `carried_from` records the guest store once and the
    /// carry does not run again.
    @Test func upgradeAnsweredForAnotherUserOrDeviceIsNotAppliedInPlace() async throws {
        try await GuestScenario.with(InstanceVariant(suite: "guests", guests: .allowedWithOperator)) { scenario in
            // Arrange
            let member = try await scenario.instance.registerUser(prefix: "host")
            let operator_ = try await scenario.instance.admin()
            let nio = try await NioPeer.start(account: member, homeserver: scenario.instance.baseURL)
            let first = try await GuestRun.start(scenario)
            let second = try await first.another()
            let room = try await GuestRooms.joinOne(second, member: member)
            let encrypted = try await GuestGates.encryptedRoom(as: member, in: scenario)
            try await GuestRooms.join(encrypted, run: second)
            try await GuestRooms.waitForRooms([encrypted], of: second)
            try await nio.syncOnce()
            try await nio.syncOnce()
            let secret = try await nio.sendText("only for the guest's device", to: encrypted)
            _ = try await GuestSalvage.waitForDecryption(secret, readers: try scenario.readers(of: second.account))
            let newest = try await GuestRooms.send("read me", in: room, as: member, scenario: scenario)
            try await GuestPositions.waitUntilPlaced([newest], of: second)
            try await GuestPositions.markRead(newest, in: room, run: second)
            _ = try await GuestPositions.waitForOutbox(count: 1, of: second)
            let pinned = try await GuestPins.verifiedByGuest(second)
            let responder = UpgradeResponder(token: scenario.instance.registrationToken)

            // Act
            try await scenario.proxy.emulateGuestUpgrade(.anotherUser, oldToken: .kept, operator: operator_, registrationToken: scenario.instance.registrationToken)
            let separate = await first.upgrade.attempt(first.account, password: Passphrase("chosen-pw"), responder: responder)
            let firstAfter = try await first.current()
            try await scenario.proxy.emulateGuestUpgrade(.anotherDevice, oldToken: .kept, operator: operator_, registrationToken: scenario.instance.registrationToken)
            let swallowed = try await scenario.proxy.addRule(ProxyMatch(method: .post, path: "/receipt/m\\.read/"), .blackHole, times: 1)
            let mark = try await scenario.proxy.logMark()
            let moved = await second.upgrade.attempt(second.account, password: Passphrase("chosen-pw"), responder: responder)
            let hanging = try await GuestElsewhere.waitForReceiptAttempt(since: mark, in: scenario)
            let rows = try await scenario.registry.accounts()
            let replacing = rows.first { $0.replaces == .replacing(second.account) }
            let created = try #require(replacing?.key)
            await first.stop()
            try await scenario.proxy.removeRule(swallowed)
            let relaunched = try await GuestRun.relaunch(first)
            let receipts = try await GuestElsewhere.receiptsOncePublished(since: mark, by: created, in: scenario)
            let decrypted = try await GuestSalvage.waitForDecryption(secret, readers: try scenario.readers(of: created))
            let carried = try await GuestElsewhere.carried(in: created, scenario: scenario)
            let salvagedPin = try await GuestPins.waitForPin(of: pinned.user, state: 2, readers: try scenario.readers(of: created))
            let salvage = try await GuestElsewhere.salvageStates(in: created, scenario: scenario)
            await relaunched.stop()
            await nio.stop()
            await pinned.driver.nio.stop()

            // Assert
            #expect(Self.isSeparate(separate), "\(separate)")
            #expect(firstAfter.access == .guest)
            #expect(firstAfter.stage == .active)
            #expect(Self.isNewDevice(moved), "\(moved)")
            #expect(replacing?.stage == .active)
            #expect(replacing?.access == .member)
            #expect(replacing?.deviceId != second.row.deviceId)
            #expect(rows.first { $0.key == second.account }?.stage == .retired(.replacedAtUpgrade))
            #expect(rows.filter { $0.userId == second.row.userId && Self.isOwnable($0) }.count == 1)
            #expect(hanging.status == nil)
            let path = "/_matrix/client/v3/rooms/\(room.rawValue)/receipt/m.read/\(newest.rawValue)"
            #expect(receipts.compactMap { $0.path.removingPercentEncoding } == [path, path])
            #expect(receipts.compactMap(\.status) == [200])
            #expect(decrypted == "only for the guest's device")
            #expect(pinned.guestPin == 2)
            #expect(salvagedPin == 2)
            #expect(carried == [second.account.rawValue])
            #expect(salvage == ["\(second.account.rawValue) done"], "\(salvage)")
        }
    }

    /// Whether `outcome` added a separate account.
    private static func isSeparate(_ outcome: GuestUpgradeOutcome) -> Bool {
        if case .separateAccount = outcome {
            return true
        }
        return false
    }

    /// Whether `outcome` moved the account onto a new device.
    private static func isNewDevice(_ outcome: GuestUpgradeOutcome) -> Bool {
        if case .upgradedOnNewDevice = outcome {
            return true
        }
        return false
    }

    /// Whether `row` can be owned.
    private static func isOwnable(_ row: RegisteredAccount) -> Bool {
        switch row.stage {
        case .active, .softLoggedOut: true
        case .creating, .loggingOut, .retired, .unknown: false
        }
    }
}

/// The steps of the other-device scenario.
enum GuestElsewhere {
    /// Waits until a receipt request reached the proxy after `mark` (the swallowed one never ends).
    static func waitForReceiptAttempt(since mark: Int, in scenario: GuestScenario) async throws -> ProxyLogEntry {
        let proxy = scenario.proxy
        return try await eventuallyFinds("the carried receipt was sent", timeout: .seconds(90)) {
            try await proxy.log(since: mark).first { $0.method == "POST" && $0.path.contains("/receipt/") }
        }
    }

    /// Every receipt request after `mark`, read once one was answered 200 and `account`'s store holds no unfinished
    /// marker publication (so a second publication would already be in the log).
    static func receiptsOncePublished(since mark: Int, by account: AccountKey, in scenario: GuestScenario) async throws -> [ProxyLogEntry] {
        let proxy = scenario.proxy
        _ = try await eventuallyFinds("the carried receipt was answered", timeout: .seconds(90)) {
            try await proxy.log(since: mark).first { $0.method == "POST" && $0.path.contains("/receipt/") && $0.status == 200 }
        }
        let readers = try scenario.readers(of: account)
        _ = try await eventuallyFinds("the new store's marker publication ended", timeout: .seconds(60)) {
            let open = try await readers.read { snapshot throws(StoreFailure) in try snapshot.query(PublicationProbe.open, NoBindings()) }.value
            return open.first == 0 ? true : nil
        }
        return try await proxy.log(since: mark).filter { $0.method == "POST" && $0.path.contains("/receipt/") }
    }

    /// The account keys `carried_from` records in `account`'s store.
    static func carried(in account: AccountKey, scenario: GuestScenario) async throws -> [String] {
        let readers = try scenario.readers(of: account)
        return try await readers.read { snapshot throws(StoreFailure) in try snapshot.query(ElsewhereProbe.carried, NoBindings()) }.value
    }

    /// The `retired_salvage` rows of `account`'s store as `key state`, once every one is `done` or after 60 s.
    static func salvageStates(in account: AccountKey, scenario: GuestScenario) async throws -> [String] {
        let readers = try scenario.readers(of: account)
        return try await eventuallyFinds("the salvage finished", timeout: .seconds(60)) {
            let rows = try await readers.read { snapshot throws(StoreFailure) in try snapshot.query(ElsewhereProbe.salvage, NoBindings()) }.value
            return !rows.isEmpty && rows.allSatisfy { $0.hasSuffix(" done") } ? rows : nil
        }
    }
}

/// The new store's carry and salvage records.
private enum ElsewhereProbe: StoreQuery {
    /// `carried_from`'s keys.
    case carried
    /// `retired_salvage` as `key state`.
    case salvage

    /// No parameters.
    typealias Bindings = NoBindings
    /// One row.
    typealias Row = String

    /// The SQL; salvage state 2 is `done`.
    var sql: StaticString {
        switch self {
        case .carried: "SELECT account_key FROM carried_from ORDER BY account_key"
        case .salvage: "SELECT source_key || ' ' || CASE state WHEN 2 THEN 'done' ELSE CAST(state AS TEXT) END FROM retired_salvage ORDER BY source_key"
        }
    }
    /// `carried_from` is `sync`'s, `retired_salvage` `e2ee`'s.
    var module: SchemaModuleID {
        switch self {
        case .carried: .sync
        case .salvage: .e2ee
        }
    }
}

/// The new store's unfinished marker publications.
private enum PublicationProbe: StoreQuery {
    /// Their number.
    case open

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL: states 4 to 6 have ended.
    var sql: StaticString { "SELECT COUNT(*) FROM intent WHERE kind = 'sync.publishMarker' AND state NOT IN (4, 5, 6)" }
    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}

/// A person the guest verified by SAS.
struct GuestPinned: Sendable {
    /// The person.
    let user: UserId
    /// Their verification driver.
    let driver: VerifyDriver
    /// The guest store's pin state of them after the verification.
    let guestPin: Int64
}

/// The guest verifies another person by SAS (EI 1.24, 1.36), through its production `e2ee.verification` commands, with
/// the EI verification driver (`ext_ei_verify.py`) as that person: the driver publishes a cross-signing identity,
/// shares a room with the guest, requests verification of the guest's device by to-device message, starts SAS and sends
/// a MAC covering its device key and its master key, so the guest's pin of the person becomes `verified`.
enum GuestPins {
    /// Runs the verification with a new person; the person, their driver and the guest's pin state.
    static func verifiedByGuest(_ run: GuestRun) async throws -> GuestPinned {
        let scenario = run.scenario
        let person = try await scenario.instance.registerUser(prefix: "pinned")
        let nio = try await NioPeer.start(
            account: person, homeserver: scenario.instance.baseURL,
            extensions: [HarnessEnvironment.current.peersDirectory.appending(path: "EI", directoryHint: .isDirectory)])
        let driver = VerifyDriver(nio: nio)
        let identity = try await driver.identity()
        let room = try await GuestGates.encryptedRoom(as: person, in: scenario)
        try await GuestRooms.join(room, run: run)
        let readers = try scenario.readers(of: run.account)
        _ = try await waitForPin(of: person.userID, state: 1, readers: readers)
        let txn = "guest-verifies-\(UUID().uuidString.prefix(8))"
        let flow = try FlowID(txn)
        let guest = [run.row.userId.rawValue, run.row.deviceId.rawValue]
        try await driver.send(
            "m.key.verification.request", to: run.row.userId, device: run.row.deviceId,
            content: [
                "transaction_id": .string(txn), "from_device": .string(person.deviceID.rawValue), "methods": ["m.sas.v1"],
                "timestamp": .number(JSONNumber(try await serverMilliseconds(in: room, as: person, scenario: scenario))),
            ])
        _ = try await waitForPhase(of: flow, in: run) { if case .requested = $0 { true } else { false } }
        try await act(.accept, on: flow, run: run)
        _ = try await driver.await("m.key.verification.ready", flow: txn)
        let driverKey = try await driver.sasCreate(txn)
        let start: JSONValue = [
            "transaction_id": .string(txn), "from_device": .string(person.deviceID.rawValue), "method": "m.sas.v1",
            "key_agreement_protocols": ["curve25519-hkdf-sha256"], "hashes": ["sha256"], "message_authentication_codes": ["hkdf-hmac-sha256.v2"],
            "short_authentication_string": ["decimal", "emoji"],
        ]
        try await driver.send("m.key.verification.start", to: run.row.userId, device: run.row.deviceId, content: start)
        let accept = try JSONDocument.parse(try await driver.await("m.key.verification.accept", flow: txn).encoded()).root
        try await driver.send(
            "m.key.verification.key", to: run.row.userId, device: run.row.deviceId, content: ["transaction_id": .string(txn), "key": .string(driverKey)])
        let guestKey = try JSONDocument.parse(try await driver.await("m.key.verification.key", flow: txn).encoded()).root.decode(String.self, at: "key")
        guard try await driver.sasCheckCommitment(key: guestKey, start: start, commitment: try accept.decode(String.self, at: "commitment")) else {
            throw GuestPinError.commitment
        }
        try await driver.sasEstablish(txn, key: guestKey)
        _ = try await waitForPhase(of: flow, in: run) { if case .sasComparing = $0 { true } else { false } }
        try await act(.confirmSas, on: flow, run: run)
        _ = try await driver.await("m.key.verification.mac", flow: txn)
        let mac = try await driver.sasMac(
            txn, sender: [person.userID.rawValue, person.deviceID.rawValue], receiver: guest,
            keys: [MacEntry(id: "ed25519:\(person.deviceID.rawValue)", value: identity.deviceKey), MacEntry(id: "ed25519:\(identity.master)", value: identity.master)])
        try await driver.send("m.key.verification.mac", to: run.row.userId, device: run.row.deviceId, content: mac)
        _ = try await waitForPhase(of: flow, in: run) { if case .done = $0 { true } else { false } }
        return GuestPinned(user: person.userID, driver: driver, guestPin: try await waitForPin(of: person.userID, state: 2, readers: readers))
    }

    /// Waits until the store `readers` read pins `user` in `state` (1 pinned, 2 verified); the state.
    static func waitForPin(of user: UserId, state: Int64, readers: ReaderPool) async throws -> Int64 {
        try await eventuallyFinds("the pin of \(user.rawValue) is \(state)", timeout: .seconds(90)) {
            let found = try await readers.read { snapshot throws(StoreFailure) in try snapshot.query(PinProbe.state, user.rawValue) }.value.first
            return found == state ? found : nil
        }
    }

    /// The homeserver's time now, read as the `origin_server_ts` of a message `person` sends into `room`.
    private static func serverMilliseconds(in room: RoomId, as person: TestAccount, scenario: GuestScenario) async throws -> Int64 {
        let event = try await GuestRooms.send("now", in: room, as: person, scenario: scenario)
        return try await scenario.instance.request(
            RawAdminRequest(
                method: .get, path: "/_matrix/client/v3/rooms/\(GuestRooms.encoded(room.rawValue))/event/\(GuestRooms.encoded(event.rawValue))"),
            as: person
        ).requiring(status: 200..<300, path: "event").document().root.decode(Int64.self, at: "origin_server_ts")
    }

    /// Applies `action` to `flow` through the guest owner's production command.
    private static func act(_ action: VerificationAction, on flow: FlowID, run: GuestRun) async throws {
        let owner = try await run.scenario.owner(of: run.account, in: run.runtime)
        _ = try await owner.submitter.submit(try Command(VerificationCommand.act(flow, action), lane: .independent, origin: .ui))
    }

    /// Waits until the guest's flow `id` is in a phase `matches` accepts.
    private static func waitForPhase(of id: FlowID, in run: GuestRun, _ matches: @escaping @Sendable (VerificationPhase) -> Bool) async throws -> FlowSummary {
        let readers = try run.scenario.readers(of: run.account)
        let reader = VerificationFlowReader(device: OwnDevice(user: run.row.userId, device: run.row.deviceId, account: run.account))
        return try await eventuallyFinds("the guest's flow \(id.rawValue) moves on", timeout: .seconds(60)) {
            try await readers.read { snapshot throws(StoreFailure) in try reader.flow(id, in: snapshot) }.value.flatMap { matches($0.phase) ? $0 : nil }
        }
    }
}

/// Why the guest's verification could not go on.
enum GuestPinError: Error {
    /// The guest's commitment does not match its key.
    case commitment
}

/// A user's pin state.
private enum PinProbe: StoreQuery {
    /// By user ID.
    case state

    /// The user ID.
    typealias Bindings = String
    /// `identity_pin.state`.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        "SELECT p.state FROM identity_pin AS p JOIN user_ref AS u ON u.user_nid = p.user_nid WHERE u.user_id = ?1"
    }
    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
