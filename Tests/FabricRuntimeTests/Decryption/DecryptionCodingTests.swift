import FabricCore
import FabricCrypto
@testable import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricWork
import Testing

/// The stored forms of the decryption service (EI 1.5): every undecryptable reason and every provenance reads
/// back as the value written, and an unknown code is corruption, never a default.
struct DecryptionCodingTests {
    /// Every reason, each payload case included.
    static let reasons: [UndecryptableReason] = [
        .keyNotYetReceived, .sentBeforeThisDevice, .sentBeforeJoin, .withheld(.unverified), .withheld(.unknown("org.example.code")),
        .awaitingBackup, .backupCopyUnusable(.sessionMismatch), .ratchetedPastIndex(firstKnown: MessageIndex(70_000)),
        .olmChannelBroken, .duplicateIndex, .invalid(.roomMismatch), .unsupportedAlgorithm(.unknown("m.megolm.v2.aes-sha2")),
        .unknown,
    ]

    /// A reason written as `reason` and `reason_detail` reads back as itself.
    @Test(arguments: reasons) func everyReasonReadsBackAsWritten(_ reason: UndecryptableReason) throws {
        // Arrange
        let stored = StoredReason(reason)

        // Act
        let read = try StoredReason(code: stored.code, detail: stored.detail).reason()

        // Assert
        #expect(read == reason)
    }

    /// A reason code no build wrote is a corrupt row, not a default reason.
    @Test func unknownReasonCodeIsCorruptRow() {
        // Arrange
        let stored = StoredReason(code: 99, detail: nil)

        // Act
        let read = Result { () throws(StoreFailure) in try stored.reason() }

        // Assert
        guard case .failure(.corruptRow(let location)) = read else {
            Issue.record("an unknown code read as \(read)")
            return
        }
        #expect(location.column == "undecryptable.reason")
    }

    /// `ratchetedPastIndex` stores its index big-endian, so blob order is index order for the waiting lookup.
    @Test func ratchetedIndexDetailSortsLikeTheIndex() {
        // Arrange
        let indexes: [UInt32] = [3, 256, 65_536, 1]

        // Act
        let details = indexes.map { StoredReason.indexBytes(MessageIndex($0)) }

        // Assert
        #expect(details.sorted { $0.lexicographicallyPrecedes($1) } == indexes.sorted().map { StoredReason.indexBytes(MessageIndex($0)) })
    }

    /// Every provenance written as kind and payload reads back as itself.
    @Test func everyProvenanceReadsBackAsWritten() throws {
        // Arrange
        let curve = try Curve25519PrivateKey.generate().publicKey
        let ed = try Ed25519PrivateKey.generate().publicKey
        let device = SenderEvidence.device(try DeviceId("PHONE"), curve25519: curve, ed25519: ed)
        let provenances: [SessionProvenance] = [
            .direct(device), .direct(.pendingDevice(curve25519: curve, claimedEd25519: ed)), .ownOutbound, .forwarded(by: device),
            .historyBundle(inviter: try UserId("@carol:fabric.test")), .backup(try BackupVersion("12")), .imported(.keyExport),
            .imported(.retiredStore),
        ]

        // Act
        let read = try provenances.map { try SessionProvenance(stored: $0.stored) }

        // Assert
        #expect(read == provenances)
        #expect(read.map(\.kind) == [.direct, .direct, .ownOutbound, .forwarded, .historyBundle, .backup, .imported, .imported])
    }

    /// A key request's payload survives its JSON form in both stages.
    @Test func requestKeyPayloadReadsBackInBothStages() throws {
        // Arrange
        let session = try MegolmSessionId("c2Vzc2lvbg")
        let room = try RoomId("!room:fabric.test")
        let frozen = FrozenToDevice(
            eventType: try EventType("m.room_key_request"), transaction: TransactionId.generate(),
            body: ["messages": [:]], output: .noOutboundOutput)
        let payloads = [
            RequestKeyPayload(session: session, room: room, requestID: "r1", stage: .planned),
            RequestKeyPayload(session: session, room: room, requestID: "r1", stage: .frozen(frozen)),
        ]

        // Act
        let read = try payloads.map { try RequestKeyPayload(json: try JSONDocument.parse($0.jsonValue().encoded()).root) }

        // Assert
        #expect(read.map { $0.jsonValue() } == payloads.map { $0.jsonValue() })
        #expect(read.map(\.stage) == [.planned, .frozen(frozen)])
    }
}
