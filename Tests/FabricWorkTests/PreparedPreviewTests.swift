import FabricCore
import FabricJSON
@testable import FabricWork
import Testing

/// `RegisteredKinds.preview(ofPrepared:payload:)` (agent access 4.7): a step's sheet draws the prepared command through
/// its kind's own preview before anything is imported, so the preview comes from the payload as prepared, and a kind
/// not registered or a payload that is not the kind's has none to draw.
@Suite struct PreparedPreviewTests {
    /// A prepared test send's preview is the payload's own: its conversation and its message.
    @Test func preparedPreviewIsThePayloadsOwnPreview() throws {
        // Arrange
        let registered = try RegisteredKinds([KindRegistration(SendCommand.self, intentKinds: [SendKind.id])])
        let send = SendCommand(room: try TestRooms.s(), body: "hello", txnId: .generate())
        let payload = try JSONDocument.parse(send.jsonValue().encoded())

        // Act
        let preview = registered.preview(ofPrepared: SendCommand.kind, payload: payload.root)

        // Assert
        #expect(preview == .preview(send.preview))
    }

    /// A kind the composition did not register, and a payload that does not decode as the kind's, read `unavailable`.
    @Test func preparedPreviewOfAnUnknownKindOrAForeignPayloadIsUnavailable() throws {
        // Arrange
        let registered = try RegisteredKinds([KindRegistration(SendCommand.self, intentKinds: [SendKind.id])])
        let send = try JSONDocument.parse(SendCommand(room: try TestRooms.s(), body: "hello", txnId: .generate()).jsonValue().encoded())
        let foreign = try JSONDocument.parse(JSONValue.object(["unrelated": true]).encoded())

        // Act
        let unknown = registered.preview(ofPrepared: CommandKindID("test.unregistered"), payload: send.root)
        let undecodable = registered.preview(ofPrepared: SendCommand.kind, payload: foreign.root)

        // Assert
        #expect([unknown, undecodable] == [.unavailable, .unavailable])
    }
}
