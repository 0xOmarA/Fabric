import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricStore
import FabricWork
import Testing

/// The persisted payloads of this package's intent kinds survive their JSON form unchanged, so a step resumed
/// by the other role after a handover sees exactly what was committed (backbone 4.2, 4.3).
struct CorePayloadTests {
    /// Decodes `value`'s JSON form back into `T`.
    private static func roundTrip<T: IntentPayload>(_ value: T) throws -> T {
        try T(json: try JSONDocument.parse(value.jsonValue().encoded()).root)
    }

    /// Every stage of every payload decodes to the value it was encoded from.
    @Test func everyPayloadStageRoundTripsThroughItsJSONForm() throws {
        // Arrange
        let bob = try UserId("@bob:fabric.test")
        let recipient = ToDeviceRecipient(
            user: bob, device: try DeviceId("BOBDEVICE"), curve25519: try Curve25519PrivateKey.generate().publicKey,
            ed25519: try Ed25519PrivateKey.generate().publicKey)
        let frozen = FrozenToDevice(
            eventType: try EventType("m.room.encrypted"), transaction: TransactionId.generate(), body: ["messages": [:]],
            output: .committed(CustodyWatermark(7)))
        let uploads = [
            UploadKeysPayload(purpose: .replenish(.asNeeded), stage: .planned),
            UploadKeysPayload(purpose: .replenish(.rotate), stage: .planned),
            UploadKeysPayload(
                purpose: .confirmCount, stage: .frozen(FrozenUpload(batch: IntentID.random(), body: [:], output: .noOutboundOutput))),
            UploadKeysPayload(
                purpose: .replenish(.asNeeded),
                stage: .frozen(FrozenUpload(batch: IntentID.random(), body: ["one_time_keys": [:]], output: .committed(CustodyWatermark(3))))),
        ]
        let sends = [
            SendToDevicePayload(
                batch: IntentID.random(), trace: TraceID.random(),
                message: .encrypted(type: try EventType("m.room_key"), content: ["a": 1], recipients: [recipient]), stage: .planned),
            SendToDevicePayload(
                batch: IntentID.random(), trace: TraceID.random(),
                message: .plaintext(
                    type: try EventType("m.room_key_request"),
                    messages: [
                        PlaintextToDevice(user: bob, target: .allDevices, content: ["b": 2]),
                        PlaintextToDevice(user: bob, target: .device(recipient.device), content: ["c": 3]),
                    ]),
                stage: .frozen(frozen)),
        ]
        let repairs = [
            RepairChannelPayload(peer: recipient.curve25519, user: bob, stage: .resolve),
            RepairChannelPayload(peer: recipient.curve25519, user: bob, stage: .claim(recipient)),
            RepairChannelPayload(peer: recipient.curve25519, user: bob, stage: .claimed(recipient, recipient.curve25519)),
            RepairChannelPayload(peer: recipient.curve25519, user: bob, stage: .frozen(recipient, frozen)),
        ]
        let claims = [ClaimKeysPayload(devices: [recipient]), ClaimKeysPayload(devices: [recipient], round: 3)]
        let queries = [
            QueryKeysPayload(phase: .idle),
            QueryKeysPayload(phase: .changesSince(from: try SyncToken("s1"), to: try SyncToken("s2"))),
            QueryKeysPayload(phase: .querying([PendingQuery(nid: try UserNid(4), user: bob, generation: try DirtyGeneration(2))])),
        ]

        // Act
        let decodedUploads = try uploads.map(Self.roundTrip)
        let decodedSends = try sends.map(Self.roundTrip)
        let decodedRepairs = try repairs.map(Self.roundTrip)
        let decodedClaims = try claims.map(Self.roundTrip)
        let decodedQueries = try queries.map(Self.roundTrip)

        // Assert
        #expect(decodedUploads == uploads)
        #expect(decodedSends == sends)
        #expect(decodedRepairs == repairs)
        #expect(decodedClaims == claims)
        #expect(decodedQueries == queries)
    }

    /// A payload naming a stage or phase this build does not know is refused, never read as a default.
    @Test func unknownStagesAreRefused() throws {
        // Arrange
        let texts = [
            #"{"purpose":"replenish","fallback":"asNeeded","stage":"sent"}"#, #"{"phase":"waiting"}"#,
            #"{"peer":"AAAA","user":"@b:x","stage":"resolve"}"#,
        ]

        // Act
        let upload = Result { try UploadKeysPayload(json: try JSONDocument.parse(Array(texts[0].utf8)).root) }
        let query = Result { try QueryKeysPayload(json: try JSONDocument.parse(Array(texts[1].utf8)).root) }
        let repair = Result { try RepairChannelPayload(json: try JSONDocument.parse(Array(texts[2].utf8)).root) }

        // Assert
        #expect(throws: JSONDecodingError.self) { try upload.get() }
        #expect(throws: JSONDecodingError.self) { try query.get() }
        #expect(throws: JSONDecodingError.self) { try repair.get() }
    }
}
