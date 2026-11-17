import FabricCore
import FabricE2EE
import FabricJSON
import FabricStore
import FabricTestScratchTesting
import FabricWork
import Testing

/// The body `e2ee.sendToDevice` freezes for plaintext messages (EI 1.15): `{"messages": {user: {device:
/// content}}}` with users in the order they first appear and each user's devices in the order given.
@Suite(.scratchDirectory)
struct PlaintextToDeviceTests {
    /// Messages for two users, interleaved, freeze into one entry per user in first-seen order, each holding
    /// its devices in the order given, and a repeated device keeps its place with the later content.
    @Test func interleavedUsersGroupInFirstSeenOrderWithTheirDevicesInOrder() async throws {
        // Arrange
        let unit = try await CoreUnitStore.make()
        let kind = SendToDeviceKind(device: unit.own, sender: UnreachableServer(), custody: OpenCustody(), readers: try unit.bound.fixture.readers())
        let bob = try UserId("@bob:x.test")
        let carol = try UserId("@carol:x.test")
        let payload = SendToDevicePayload(
            batch: IntentID.random(), trace: TraceID.random(),
            message: .plaintext(
                type: try EventType("m.room_key_request"),
                messages: [
                    PlaintextToDevice(user: carol, target: .device(try DeviceId("C1")), content: ["n": 1]),
                    PlaintextToDevice(user: bob, target: .allDevices, content: ["n": 2]),
                    PlaintextToDevice(user: carol, target: .device(try DeviceId("C2")), content: ["n": 3]),
                    PlaintextToDevice(user: carol, target: .device(try DeviceId("C1")), content: ["n": 4]),
                ]),
            stage: .planned)

        // Act
        let result = try await unit.write { txn throws(StoreFailure) in try kind.runLocal(.freeze, payload, in: &txn) }

        // Assert
        guard case .next(.send, let next) = result, case .frozen(let frozen) = next.stage else {
            Issue.record("the plaintext request did not freeze: \(result)")
            return
        }
        let expected: JSONValue = [
            "messages": [
                "@carol:x.test": ["C1": ["n": 4], "C2": ["n": 3]],
                "@bob:x.test": ["*": ["n": 2]],
            ]
        ]
        #expect(frozen.body == expected)
        #expect(frozen.eventType == (try EventType("m.room_key_request")))
        #expect(frozen.output == .noOutboundOutput)
    }
}
