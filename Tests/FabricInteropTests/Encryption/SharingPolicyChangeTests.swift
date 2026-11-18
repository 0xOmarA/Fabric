import FabricCore
import FabricE2EE
import FabricProtocol
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Testing

/// The sharing-policy setting as the account runtime composes it (EI 1.18, owner decision 15, the W6.2 repair A44): the
/// encryption service reads `OwnerAssembly.sharingPolicy`, and `setSharingPolicy` goes through the account's inbox and
/// the handlers `OwnerAssembly.registerTrustCommands` registers. Bob publishes no cross-signing identity, as nio does,
/// and his phone has an Olm session, so only the policy decides whether it gets the room key.
@Suite(.scratchDirectory)
struct SharingPolicyChangeTests {
    /// The room every case sends in.
    static let room = try! RoomId("!policy:fabric.test")
    /// A second room.
    static let other = try! RoomId("!other:fabric.test")
    /// The recipient.
    static let bob = try! UserId("@bob:fabric.test")
    /// Bob's only device.
    static let phone = try! DeviceId("BOBPHONE")

    /// An account that never chose a policy applies the spec's default: the key is withheld from a device its owner did
    /// not cross-sign, with `m.unverified`, and the send's outcome names that device.
    @Test func theAccountDefaultWithholdsKeysFromDevicesTheirOwnerDidNotCrossSign() async throws {
        // Arrange
        let unit = try await Self.unit()

        // Act
        let preparation = try await unit.prepare(Self.room, send: IntentID.random())

        // Assert
        guard case .ready(let session, _, let outcome) = preparation else {
            Issue.record("the preparation was not ready: \(preparation)")
            return
        }
        #expect(outcome == .withheldFrom([WithheldDevice(user: Self.bob, target: .device(Self.phone), code: .unverified)]))
        #expect(try await PolicyShares.row(of: Self.phone, in: session, unit: unit) == PolicyShareRow(state: 4, fromIndex: 0, code: "m.unverified"))
    }

    /// Loosening the account's policy with `setSharingPolicy` applies at the next send, in the same session: the device
    /// withheld under the default gets its share from the first index it was refused (one message was sent before), so it
    /// reads the earlier message too (EI 1.18's catch-up).
    @Test func looseningThePolicySharesFromTheFirstIndexRefused() async throws {
        // Arrange
        let unit = try await Self.unit()
        let inbox = try await PolicyInbox.open(unit)
        let first = try await unit.preparedSession(Self.room, send: IntentID.random())
        _ = try await unit.encrypt(try .text("before"), in: Self.room, with: first)

        // Act
        try await inbox.set(.account(.crossSignedOrIdentityless))
        let preparation = try await unit.prepare(Self.room, send: IntentID.random())

        // Assert
        guard case .ready(let session, _, let outcome) = preparation else {
            Issue.record("the preparation was not ready: \(preparation)")
            return
        }
        #expect(session == first)
        #expect(outcome == .allDevices)
        #expect(try await PolicyShares.row(of: Self.phone, in: session, unit: unit) == PolicyShareRow(state: 2, fromIndex: 0, code: nil))
    }

    /// Tightening the account's policy rotates a session whose key a device that no longer qualifies may hold: the next
    /// send uses a new session, withheld from that device with `m.unverified`.
    @Test func tighteningThePolicyRotatesTheSession() async throws {
        // Arrange
        let unit = try await Self.unit()
        let inbox = try await PolicyInbox.open(unit)
        try await inbox.set(.account(.crossSignedOrIdentityless))
        let first = try await unit.preparedSession(Self.room, send: IntentID.random())
        let shared = try await PolicyShares.row(of: Self.phone, in: first, unit: unit)

        // Act
        try await inbox.set(.account(.crossSignedOnly))
        let preparation = try await unit.prepare(Self.room, send: IntentID.random())

        // Assert
        guard case .ready(let second, _, let outcome) = preparation else {
            Issue.record("the preparation was not ready: \(preparation)")
            return
        }
        #expect(shared == PolicyShareRow(state: 2, fromIndex: 0, code: nil))
        #expect(second != first)
        #expect(outcome == .withheldFrom([WithheldDevice(user: Self.bob, target: .device(Self.phone), code: .unverified)]))
        #expect(try await PolicyShares.row(of: Self.phone, in: second, unit: unit) == PolicyShareRow(state: 4, fromIndex: 0, code: "m.unverified"))
    }

    /// A room's override beats the account's choice in that room only, and clearing it (the details' "Use Default")
    /// returns the room to the account's choice, which rotates away from the device the override let in.
    @Test func roomOverrideBeatsTheAccountSetting() async throws {
        // Arrange
        let unit = try await Self.unit()
        unit.facts.set(room: Self.other, encryption: .encrypted(.megolm, downgrade: .none), joined: [unit.user, Self.bob])
        let inbox = try await PolicyInbox.open(unit)
        try await inbox.set(.account(.crossSignedOnly))

        // Act
        try await inbox.set(.roomOverride(Self.room, .crossSignedOrIdentityless))
        let overridden = try await unit.prepare(Self.room, send: IntentID.random())
        let elsewhere = try await unit.prepare(Self.other, send: IntentID.random())
        try await inbox.set(.clearRoomOverride(Self.room))
        let cleared = try await unit.prepare(Self.room, send: IntentID.random())

        // Assert
        let withheld = PolicyOutcome.withheldFrom([WithheldDevice(user: Self.bob, target: .device(Self.phone), code: .unverified)])
        guard case .ready(let first, _, let overriddenOutcome) = overridden, case .ready(_, _, let elsewhereOutcome) = elsewhere,
            case .ready(let after, _, let clearedOutcome) = cleared
        else {
            Issue.record("a preparation was not ready: \(overridden), \(elsewhere), \(cleared)")
            return
        }
        #expect(overriddenOutcome == .allDevices)
        #expect(elsewhereOutcome == withheld)
        #expect(clearedOutcome == withheld)
        #expect(after != first)
    }

    /// A unit whose encryption applies the production policy source, with bob joined to `room` and his phone listed
    /// with an Olm session and a fresh list.
    private static func unit() async throws -> EncryptionUnit {
        let unit = try await EncryptionUnit.create(room: room, members: [bob], policy: OwnerAssembly.sharingPolicy)
        try await unit.addDeviceWithSession(phone, of: bob)
        try await unit.markListsFresh([bob])
        return unit
    }
}

/// The account's inbox beside the unit's store, imported through the production trust handlers.
private struct PolicyInbox {
    /// Submits as the app does.
    let submitter: InboxCommandSubmitter
    /// Imports as the owner does.
    let importer: CommandImporter

    /// The inbox of `unit`'s store.
    static func open(_ unit: EncryptionUnit) async throws -> PolicyInbox {
        var handlers = CommandHandlerRegistry()
        try OwnerAssembly.registerTrustCommands(into: &handlers, release: BlockedSendRelease(context: unit.context, kinds: unit.core.kinds))
        let inbox = try await InboxWriter.open(unit.core.writer.store.paths, profile: ConnectionProfile(.app), sealing: CoreSealingKey(), modules: .inbox)
        let submitter = InboxCommandSubmitter(
            inbox: inbox, account: unit.core.writer.store.account, role: .app, signals: SilentSignals(), localImports: ImportTrigger())
        return PolicyInbox(submitter: submitter, importer: CommandImporter(inbox: inbox, writer: unit.core.writer, handlers: handlers, time: ManualTimeSource().timeSource))
    }

    /// Submits `setSharingPolicy` with `change` and imports it.
    func set(_ change: SharingPolicyChange) async throws {
        _ = try await submitter.submit(try Command(SharingPolicyCommand(change), lane: .independent, origin: .ui))
        let report = try await importer.importPending()
        guard report.imported.count == 1 else {
            throw PolicyInboxError.notImported(report)
        }
    }
}

/// Why a policy command did not apply.
private enum PolicyInboxError: Error {
    /// The import did not take exactly the one command.
    case notImported(ImportReport)
}

/// Process signals nobody listens to.
private struct SilentSignals: ProcessSignals {
    /// Drops the signal.
    func post(_ signal: ProcessSignal) {}

    /// No signals arrive.
    func incoming() -> TrackedStream<ProcessSignal> {
        .ended()
    }
}

/// One share row as the cases compare it.
private struct PolicyShareRow: Sendable, Equatable, SQLRowDecodable {
    /// `key_share.state` (1 pending, 2 encrypted, 3 sent, 4 withheld, 5 withheldRetrying).
    let state: Int64
    /// The first index the device may read.
    let fromIndex: Int64
    /// The withheld code, for withheld rows.
    let code: String?

    /// A row from its parts.
    init(state: Int64, fromIndex: Int64, code: String?) {
        self.state = state
        self.fromIndex = fromIndex
        self.code = code
    }

    /// Decodes `state, from_index, withheld_code`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        state = try row.int64(0)
        fromIndex = try row.int64(1)
        code = try row.optionalText(2)
    }
}

/// Reads of the policy cases' sessions.
private enum PolicyShares {
    /// The share row of `device` in `session`.
    static func row(of device: DeviceId, in session: OutboundSessionRef, unit: EncryptionUnit) async throws -> PolicyShareRow? {
        try await unit.core.read { txn throws(StoreFailure) in
            try txn.query(PolicyShareQuery.byDevice, Parameters(session.sessionId.rawValue, device.rawValue)).first
        }
    }
}

/// Reads one device's share of one session.
private enum PolicyShareQuery: StoreQuery {
    /// By session and device.
    case byDevice

    /// The session ID and the device ID.
    typealias Bindings = Parameters<String, String>
    /// The row.
    typealias Row = PolicyShareRow

    /// The SQL.
    var sql: StaticString { "SELECT state, from_index, withheld_code FROM key_share WHERE session_id = ? AND device_id = ?" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
