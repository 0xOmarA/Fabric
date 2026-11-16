import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricStore
import FabricTestScratchTesting
import FabricWork
import Testing

/// Released payloads of the E2EE core's intent kinds decode in this build through the registry's versioned
/// decoder (backbone 4.2, attack R3-INTEGRITY-10): a row the other role's build wrote still runs here.
@Suite(.scratchDirectory)
struct CoreIntentFixtureTests {
    /// One released payload.
    struct Fixture: Sendable, CustomTestStringConvertible {
        /// The kind.
        let kind: IntentKindID
        /// The JSON text as version 1 writes it.
        let json: String

        /// The kind's name.
        var testDescription: String { kind.rawValue }
    }

    /// Version 1 payloads of every kind, frozen at release.
    static let released: [Fixture] = [
        Fixture(kind: UploadKeysKind.id, json: #"{"purpose":"replenish","fallback":"rotate","stage":"planned"}"#),
        Fixture(
            kind: UploadKeysKind.id,
            json: #"{"purpose":"confirm","fallback":"asNeeded","stage":"frozen","batch":"AAAAAAAAAAAAAAAAAAAAAA","body":{},"w":3}"#),
        Fixture(kind: QueryKeysKind.id, json: #"{"phase":"query","users":[{"nid":4,"user":"@b:x.test","gen":2}]}"#),
        Fixture(kind: QueryKeysKind.id, json: #"{"phase":"changes","from":"s1","to":"s2"}"#),
        Fixture(
            kind: ClaimKeysKind.id,
            json: #"{"devices":[{"user":"@b:x.test","device":"D","curve":"\#(Self.key)","ed":"\#(Self.key)"}]}"#),
        Fixture(
            kind: SendToDeviceKind.id,
            json: #"{"batch":"000102030405060708090a0b0c0d0e0f","trace":"000102030405060708090a0b0c0d0e0f","message":{"kind":"plain","type":"m.room_key_request","messages":[{"user":"@b:x.test","device":"*","content":{}}]},"stage":"frozen","frozen":{"type":"m.room_key_request","txn":"fabT","body":{"messages":{}}}}"#
        ),
        Fixture(kind: RepairChannelKind.id, json: #"{"peer":"\#(Self.key)","user":"@b:x.test","stage":"resolve"}"#),
    ]

    /// A valid Curve25519 and Ed25519 public key in unpadded Base64 (the base point's encoding).
    private static let key = "CQAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"

    /// Each released payload decodes at version 1 into the value it encodes back to.
    @Test(arguments: released)
    func releasedPayloadDecodesAtVersionOne(_ fixture: Fixture) async throws {
        // Arrange
        let kinds = try Self.registry(readers: try await CryptoStore.fresh().readers())

        // Act
        let decoded = kinds.decodeFixture(kind: fixture.kind, version: try PayloadVersion(1), payload: Array(fixture.json.utf8))

        // Assert
        guard case .decoded(let payload) = decoded else {
            Issue.record("fixture \(fixture.kind) did not decode: \(decoded)")
            return
        }
        #expect(payload.jsonValue() == (try JSONDocument.parse(Array(fixture.json.utf8)).root.value()))
    }

    /// The registry of the five kinds, the to-device kind reading trust through `readers`.
    private static func registry(readers: ReaderPool) throws -> IntentKindRegistry {
        let own = OwnDevice(user: try UserId("@a:x.test"), device: try DeviceId("A"), account: try AccountKey("00000000000000000000000000000000"))
        let sender = UnreachableServer()
        let custody = OpenCustody()
        var kinds = IntentKindRegistry()
        try kinds.register(UploadKeysKind(device: own, sender: sender, custody: custody))
        try kinds.register(QueryKeysKind(device: own, sender: sender))
        try kinds.register(ClaimKeysKind(device: own, sender: sender, custody: custody))
        try kinds.register(SendToDeviceKind(device: own, sender: sender, custody: custody, readers: readers))
        try kinds.register(
            RepairChannelKind(device: own, sender: sender, custody: custody, tracker: DeviceTracker(creator: IntentCreator(kinds: kinds))))
        return kinds
    }
}
