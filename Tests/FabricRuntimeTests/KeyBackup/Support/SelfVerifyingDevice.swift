import FabricCore
import FabricCrypto
@testable import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestTime
import FabricWork

/// A new device of `@alice:fabric.test` that verifies itself with her trusted device `OLDDEV` through EI's production
/// verification service (EI 1.24), over a store that has never read the server's backup version (EI 1.27): its Olm
/// account, Alice's published identity with `OLDDEV` cross-signed, and the service with the to-device outbox.
/// The tests read the queued to-device messages without sending them.
struct SelfVerifyingDevice {
    /// The trusted device.
    static let trustedDevice = try! DeviceId("OLDDEV")
    /// The homeserver's time the flow starts at.
    static let start = ServerInstant(milliseconds: 1_700_000_000_000)

    /// The store, its kinds and this device.
    let core: CoreUnitStore
    /// Alice's identity.
    let identity: UnitCrossSigning
    /// The service under test.
    let service: VerificationService

    /// A fresh device with its Olm account, Alice's identity published and `OLDDEV` listed and cross-signed.
    static func make() async throws -> SelfVerifyingDevice {
        let core = try await CoreUnitStore.make()
        let own = core.own
        let identity = try UnitCrossSigning.create(for: own.user)
        let trusted = try identity.deviceKeys(trustedDevice, secrets: try OlmAccountSecrets.generate(), crossSigned: true)
        let keys = KeyMaintenance(creator: core.creator)
        try await core.write { txn throws(StoreFailure) in
            _ = try keys.createAccount(for: own, in: &txn)
            try identity.install([trusted], in: &txn)
        }
        let time = ManualTimeSource()
        let clock = ObservedHomeserverClock(continuous: time.continuous)
        clock.observe(start)
        let release = BlockedSendRelease(
            context: EncryptionContext(
                device: own, facts: DataCoreRoomFacts(account: own.user), policy: FixedSharingPolicy(.crossSignedOrIdentityless), homeserverClock: clock,
                time: time.timeSource),
            kinds: core.kinds)
        let service = VerificationService(device: own, creator: core.creator, clock: clock, room: UnavailableRoomTransport(), release: release)
        return SelfVerifyingDevice(core: core, identity: identity, service: service)
    }

    /// Verifies this device with `OLDDEV` by QR (spec "QR codes" mode 0x01): this device asks `OLDDEV`, which answers ready
    /// showing a code, and this device scans the code `OLDDEV` shows (the master key, then this device's key), which
    /// verifies the master key. Returns the flow.
    func verifyByScanningTheTrustedDevicesCode() async throws -> FlowID {
        let id = try FlowID("selfverification")
        let service = service
        let own = core.own
        _ = try await core.write { txn throws(StoreFailure) in try service.start(.ownDevice(Self.trustedDevice), id: id, in: &txn) }
        let ready: JSONValue = [
            "from_device": .string(Self.trustedDevice.rawValue), "methods": ["m.qr_code.show.v1", "m.reciprocate.v1"], "transaction_id": .string(id.rawValue),
        ]
        try await core.write { txn throws(StoreFailure) in try service.receive(toDevice: .ready, sender: own.user, content: ready, in: &txn) }
        let code = try await shownCode(flow: id)
        _ = try await core.write { txn throws(StoreFailure) in try service.perform(.scanQR(code), on: id, in: &txn) }
        return id
    }

    /// The `m.secret.request`s this device queued for `OLDDEV`, by secret name: their request IDs.
    func secretRequestsToTheTrustedDevice() async throws -> [String: String] {
        try await core.read { snapshot throws(StoreFailure) -> [String: String] in
            var requests: [String: String] = [:]
            for row in try snapshot.query(QueuedIntents.ofKind, SendToDeviceKind.id.rawValue) {
                guard case .found(let payload) = try IntentRecords.payload(of: row.id, as: SendToDeviceKind.self, in: snapshot),
                    case .plaintext(let type, let messages) = payload.message, type.rawValue == "m.secret.request"
                else {
                    continue
                }
                for message in messages where message.target == .device(Self.trustedDevice) {
                    guard case .object(let content) = message.content, content["action"] == .string("request"), case .string(let name)? = content["name"],
                        case .string(let requestId)? = content["request_id"]
                    else {
                        continue
                    }
                    requests[name] = requestId
                }
            }
            return requests
        }
    }

    /// The flow's phase.
    func phase(_ id: FlowID) async throws -> VerificationPhase? {
        let reader = VerificationFlowReader(device: core.own)
        return try await core.read { snapshot throws(StoreFailure) in try reader.flow(id, in: snapshot) }?.phase
    }

    /// The code `OLDDEV` shows in mode 0x01, byte by byte from the spec's "QR code format": `MATRIX`, version `0x02`, the
    /// mode, the flow ID with its big-endian two-byte length, the master key, this device's key, the shared secret.
    private func shownCode(flow id: FlowID) async throws -> [UInt8] {
        let ownKey = try await core.read { snapshot throws(StoreFailure) -> Ed25519PublicKey? in
            guard case .found(let account) = try OlmAccountStore.account(in: snapshot) else {
                return nil
            }
            return account.secrets.signingKey.publicKey
        }
        guard let ownKey else {
            throw SelfVerifyingDeviceError.noOlmAccount
        }
        let flow = Array(id.rawValue.utf8)
        let length = [UInt8(truncatingIfNeeded: flow.count >> 8), UInt8(truncatingIfNeeded: flow.count)]
        let secret: [UInt8] = [0x51, 0x52, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58]
        return Array("MATRIX".utf8) + [0x02, 0x01] + length + flow + identity.master.publicKey.bytes + ownKey.bytes + secret
    }
}

/// Why the device could not act.
enum SelfVerifyingDeviceError: Error {
    /// The store holds no Olm account.
    case noOlmAccount
}

/// The intents of one kind, oldest first.
private enum QueuedIntents: StoreQuery {
    /// By kind.
    case ofKind

    /// The kind's ID.
    typealias Bindings = String
    /// One ID.
    typealias Row = QueuedIntentID

    /// The SQL.
    var sql: StaticString { "SELECT intent_id FROM intent WHERE kind = ? ORDER BY created_commit, rowid" }

    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}

/// One intent ID row.
private struct QueuedIntentID: Sendable, SQLRowDecodable {
    /// The ID.
    let id: IntentID

    /// Decodes `intent_id`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        do {
            id = try IntentID(bytes: try row.blob(0))
        } catch {
            throw row.failure(0, .outOfRange)
        }
    }
}
