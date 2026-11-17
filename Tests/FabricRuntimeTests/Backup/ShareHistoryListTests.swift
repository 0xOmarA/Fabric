import FabricAPI
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricWork
import Foundation
import Synchronization
import Testing

/// A history share takes the invitee's devices from the tracker's one query loop (EI 1.14, 1.30 step 5; the W8.3
/// repair A53): it never queries or applies a device list itself, so an older answer of its own can never overwrite a
/// newer list (spec "Tracking the device list for a user"), and a device that appears while the share is in progress
/// receives the bundle.
@Suite(.scratchDirectory)
struct ShareHistoryListTests {
    /// The invitee.
    static let bob = try! UserId("@bob:fabric.test")
    /// The room shared.
    static let room = try! RoomId("!history:fabric.test")

    /// After the upload, the share marks bob's list dirty and, while the loop has not answered, hands the wait to a copy
    /// of itself that depends on the loop with `mustAttemptFirst`, without any request of its own. Bob adds a laptop
    /// while the share waits; once the loop's answer lists it, the copy queues the bundle notice to bob's cross-signed
    /// phone and laptop, and to no device bob did not cross-sign.
    @Test func shareHistoryUsesTheTrackerLoopsList() async throws {
        // Arrange
        let server = RecordingServer()
        let unit = try await CoreUnitStore.make(sender: server)
        let share = try ShareRig.kind(unit: unit, sender: server)
        let identity = try UnitCrossSigning.create(for: Self.bob)
        let phone = try identity.deviceKeys(try DeviceId("PHONE"), secrets: try OlmAccountSecrets.generate(), crossSigned: true)
        let laptop = try identity.deviceKeys(try DeviceId("LAPTOP"), secrets: try OlmAccountSecrets.generate(), crossSigned: true)
        let rogue = try identity.deviceKeys(try DeviceId("ROGUE"), secrets: try OlmAccountSecrets.generate(), crossSigned: false)
        let tracker = DeviceTracker(creator: unit.creator)
        try await unit.write { txn throws(StoreFailure) in
            try identity.install([phone], in: &txn)
            _ = try tracker.track([Self.bob], in: &txn)
            try ShareRig.answer(Self.bob, in: &txn)
        }
        let built = try ShareRig.builtPayload(room: Self.room, invitee: Self.bob)
        let mxc = try ShareRig.mxc()

        // Act
        let uploaded = try await unit.write { txn throws(StoreFailure) in
            try ShareRig.next(try share.record(.upload, .uploaded(mxc), built, in: &txn))
        }
        let waited = try await unit.write { txn throws(StoreFailure) in
            ShareRig.outcome(try share.runLocal(.query, uploaded, in: &txn))
        }
        let copies = try await ShareRig.copies(in: unit)
        try await unit.write { txn throws(StoreFailure) in
            _ = try tracker.markDirty([Self.bob], in: &txn)
            try identity.install([phone, laptop, rogue], in: &txn)
            try ShareRig.answer(Self.bob, in: &txn)
        }
        let notified = try await unit.write { txn throws(StoreFailure) in
            ShareRig.outcome(try share.runLocal(.prepare, uploaded, in: &txn))
        }
        let followed = try await unit.write { txn throws(StoreFailure) in
            ShareRig.outcome(try share.runLocal(.query, uploaded, in: &txn))
        }

        // Assert
        #expect(share.placement(of: .query) == .local(.ordinary))
        #expect(server.endpoints.isEmpty)
        #expect(waited == .succeeded)
        #expect(copies.count == 1)
        #expect(copies.first?.dependencyKind == 2)
        #expect(copies.first?.dependsOnTheLoop == true)
        #expect(notified == .next(.query))
        #expect(followed == .succeeded)
        #expect(try await ShareRig.noticeRecipients(in: unit) == [try DeviceId("LAPTOP"), try DeviceId("PHONE")])
    }
}

/// The share kind under test and the reads of its effects.
private enum ShareRig {
    /// A `ShareHistoryKind` over `unit`'s store whose creator's registry holds it and the unit's E2EE core kinds.
    static func kind(unit: CoreUnitStore, sender: any RequestSender) throws -> ShareHistoryKind {
        let readers = try unit.bound.fixture.readers()
        let staging = AccountFolder(["staging"], in: try TestScratch.newFolder(named: "account"))
        var kinds = unit.kinds
        try kinds.register(make(unit: unit, sender: sender, readers: readers, staging: staging, creator: IntentCreator(kinds: unit.kinds)))
        return make(unit: unit, sender: sender, readers: readers, staging: staging, creator: IntentCreator(kinds: kinds))
    }

    /// One kind creating through `creator`.
    private static func make(unit: CoreUnitStore, sender: any RequestSender, readers: ReaderPool, staging: AccountFolder, creator: IntentCreator)
        -> ShareHistoryKind
    {
        ShareHistoryKind(
            device: unit.own, sender: sender, facts: NoRoomFacts(), staging: staging, readers: readers,
            decryption: DecryptionService(device: unit.own, creator: creator, sources: .detached), creator: creator)
    }

    /// Records the loop's answer for `user` at its current generation, as `DeviceQueryApplication` does for a fresh list.
    static func answer(_ user: UserId, in txn: inout WriteTransaction) throws(StoreFailure) {
        let nid = try txn.intern(user)
        guard case .found(let record) = try TrackedUserStore.user(nid, in: txn) else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "not tracked"))
        }
        _ = try TrackedUserStore.recordQueried(PendingQuery(nid: nid, user: user, generation: record.generation), validation: .never, in: &txn)
    }

    /// A share of `room` with `invitee` whose bundle is built and waits for its upload.
    static func builtPayload(room: RoomId, invitee: UserId) throws -> ShareHistoryPayload {
        let value: JSONValue = [
            "room": room.jsonValue(), "invitee": invitee.jsonValue(), "stage": "built",
            "ciphertext": .string(Base64.encode([1, 2, 3])),
            "encryption": [
                "k": .string(Base64.encode(Array(repeating: 7, count: 32))), "iv": .string(Base64.encode(Array(repeating: 0, count: 16))),
                "sha256": .string(Base64.encode(Array(repeating: 9, count: 32))),
            ],
            "keys": 1, "withheld": 0,
        ]
        return try ShareHistoryPayload(json: try JSONDocument.parse(value.encoded()).root)
    }

    /// Where the bundle was uploaded.
    static func mxc() throws -> MxcUri {
        try MxcUri("mxc://fabric.test/bundle")
    }

    /// The payload of a `next` result.
    static func next(_ result: StepResult<ShareHistoryStep, ShareHistoryPayload>) throws(StoreFailure) -> ShareHistoryPayload {
        guard case .next(_, let payload) = result else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the step did not continue"))
        }
        return payload
    }

    /// What a step result did, as the case compares it.
    static func outcome(_ result: StepResult<ShareHistoryStep, ShareHistoryPayload>) -> ShareStepOutcome {
        switch result {
        case .next(let step, _): .next(step)
        case .succeeded: .succeeded
        case .nextAfter, .awaitObservation, .park, .failed: .other
        }
    }

    /// The copies of the share waiting for the loop, with their one dependency.
    static func copies(in unit: CoreUnitStore) async throws -> [WaitingCopy] {
        try await unit.read { txn throws(StoreFailure) in try txn.query(ShareCopyQuery.waiting, NoBindings()) }
    }

    /// The devices every queued `m.room_key_bundle` notice goes to, in ID order.
    static func noticeRecipients(in unit: CoreUnitStore) async throws -> [DeviceId] {
        try await unit.read { txn throws(StoreFailure) in
            var devices: [DeviceId] = []
            for bytes in try txn.query(ShareIntentQuery.toDevice, NoBindings()) {
                guard let id = try? IntentID(bytes: bytes), case .found(let payload) = try IntentRecords.payload(of: id, as: SendToDeviceKind.self, in: txn),
                    case .encrypted(let type, _, let recipients) = payload.message, type.rawValue == ShareHistoryKind.bundleType
                else {
                    continue
                }
                devices += recipients.map(\.device)
            }
            return devices.sorted { $0.rawValue < $1.rawValue }
        }
    }
}

/// What one step of the share did.
private enum ShareStepOutcome: Sendable, Equatable {
    /// Went on to this step.
    case next(ShareHistoryStep)
    /// Finished.
    case succeeded
    /// Anything else.
    case other
}

/// A copy of the share waiting for the query loop.
private struct WaitingCopy: Sendable, Equatable, SQLRowDecodable {
    /// `intent_dependency.kind` of its dependency.
    let dependencyKind: Int64
    /// Whether the intent it depends on is the query loop.
    let dependsOnTheLoop: Bool

    /// Decodes `kind, is_loop`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        dependencyKind = try row.int64(0)
        dependsOnTheLoop = try row.int64(1) == 1
    }
}

/// The share copies' dependencies.
private enum ShareCopyQuery: StoreQuery {
    /// Every live share with a dependency.
    case waiting

    /// None.
    typealias Bindings = NoBindings
    /// One copy.
    typealias Row = WaitingCopy

    /// The SQL.
    var sql: StaticString {
        """
        SELECT d.kind, (SELECT t.kind = 'e2ee.queryKeys' FROM intent AS t WHERE t.intent_id = d.depends_on)
        FROM intent AS i JOIN intent_dependency AS d ON d.intent_id = i.intent_id
        WHERE i.kind = 'e2ee.shareHistory' ORDER BY i.intent_id
        """
    }

    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}

/// The to-device intents.
private enum ShareIntentQuery: StoreQuery {
    /// Every `e2ee.sendToDevice` intent.
    case toDevice

    /// None.
    typealias Bindings = NoBindings
    /// The intent ID's bytes.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT intent_id FROM intent WHERE kind = 'e2ee.sendToDevice' ORDER BY intent_id" }

    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}

/// A homeserver that records every request and answers none.
private final class RecordingServer: RequestSender, Sendable {
    /// The endpoints asked for, by type name.
    private let asked = Mutex<[String]>([])

    /// The endpoints asked for so far.
    var endpoints: [String] {
        asked.withLock { $0 }
    }

    /// Records and refuses.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        asked.withLock { $0.append(String(describing: E.self)) }
        throw .cancelled
    }

    /// Records and refuses.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        asked.withLock { $0.append(String(describing: E.self)) }
        throw .cancelled
    }
}

/// Room facts no step of the cases reads.
private struct NoRoomFacts: RoomFactsSource {
    /// Unknown.
    func encryption(of room: RoomId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> RoomEncryptionFact {
        .unknown
    }

    /// Unknown.
    func encryption(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> RoomEncryptionFact {
        .unknown
    }

    /// Unknown.
    func recipients(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Knowledge<ShareRecipients> {
        .unknown(.notYetLoaded)
    }

    /// Unknown.
    func historyVisibility(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Knowledge<HistoryVisibility> {
        .unknown(.notYetLoaded)
    }

    /// Unknown.
    func ownMembership(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Knowledge<OwnRoomMembership> {
        .unknown(.notYetLoaded)
    }

    /// No refresh: these fixed facts never leave a room waiting for one.
    func pendingStateRefresh(of room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> IntentID? {
        nil
    }
}
