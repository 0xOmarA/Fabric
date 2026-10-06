import FabricCore
import FabricE2EE
import FabricJSON
import FabricStore
import FabricWork
import Testing

/// Released payloads of `e2ee.confirmIdentity` decode in this build through the registry's versioned decoder
/// (backbone 4.2, attack R3-INTEGRITY-10), so a confirmation the other role's build left half done resumes here.
struct ConfirmIdentityFixtureTests {
    /// Version 1 payloads of every stage, frozen at release.
    static let released: [String] = [
        #"{"stage":"unfetched","rounds":0}"#,
        #"{"stage":"fetched","latest":null,"rounds":0}"#,
        #"{"stage":"fetched","latest":{"store_id":"00112233445566778899aabbccddeeff","watermark":4,"v":1,"x":[1]},"rounds":2}"#,
        #"{"stage":"frozen","write":{"store_id":"00112233445566778899aabbccddeeff","watermark":9,"v":1},"store":"00112233445566778899aabbccddeeff","w":9,"rounds":1}"#,
        #"{"stage":"retiring","reason":"serverAhead"}"#,
        #"{"stage":"retiring","reason":"storeIdentityConflict"}"#,
    ]

    /// Each released payload decodes at version 1 into the value it encodes back to.
    @Test(arguments: released)
    func releasedPayloadDecodesAtVersionOne(_ json: String) throws {
        // Arrange
        var kinds = IntentKindRegistry()
        try kinds.register(ConfirmIdentityKind(marker: MemoryMarkerDocument(device: try DeviceId("A")), retirements: RecordingRetirements()))

        // Act
        let decoded = kinds.decodeFixture(kind: ConfirmIdentityKind.id, version: try PayloadVersion(1), payload: Array(json.utf8))

        // Assert
        guard case .decoded(let payload) = decoded else {
            Issue.record("fixture did not decode: \(decoded)")
            return
        }
        #expect(payload.jsonValue() == (try JSONDocument.parse(Array(json.utf8)).root.value()))
    }

    /// A frozen payload whose store is not 32 lowercase hexadecimal digits, or whose round count is beyond DC
    /// 13.2's five, is refused rather than resumed with a store identity this build never writes.
    @Test(arguments: [
        #"{"stage":"frozen","write":{},"store":"00112233445566778899AABBCCDDEEFF","w":9,"rounds":0}"#,
        #"{"stage":"frozen","write":{},"store":"0011","w":9,"rounds":0}"#,
        #"{"stage":"unfetched","rounds":6}"#,
    ])
    func malformedPayloadIsRefused(_ json: String) throws {
        // Arrange
        var kinds = IntentKindRegistry()
        try kinds.register(ConfirmIdentityKind(marker: MemoryMarkerDocument(device: try DeviceId("A")), retirements: RecordingRetirements()))

        // Act
        let decoded = kinds.decodeFixture(kind: ConfirmIdentityKind.id, version: try PayloadVersion(1), payload: Array(json.utf8))

        // Assert
        guard case .malformed = decoded else {
            Issue.record("expected a refusal, got \(decoded)")
            return
        }
    }
}
