import FabricCore
import FabricJSON
import FabricSync
import Testing

@testable import FabricPresentation

/// An echo's placement read back from the `m.relates_to` its message was sent with (DESIGN 3.12.3), so Send as File
/// sends the file to the same place: the main timeline, a new thread message, a reply in a thread, or a reply in the
/// main timeline.
struct EchoPlacementTests {
    /// Every placement `MessageRelation` writes reads back as itself; a reply to a thread's root is that thread's plain
    /// message, as it was sent.
    @Test func placementReadsBackFromTheRelationItWasSentWith() throws {
        // Arrange
        let root = try EventId("$root:fabric.test")
        let target = try EventId("$target:fabric.test")
        let latest = try EventId("$latest:fabric.test")
        let placements: [MessagePlacement] = [.main, .thread(root: root), .reply(to: target, .thread(root: root)), .reply(to: target, .main)]
        let base: JSONObject = ["msgtype": "m.text", "body": "hello"]

        // Act
        let read = placements.map { MessagePlacement.of(outgoing: $0.relation(fallback: .latest(latest)).applied(to: base)) }
        let rootReply = MessagePlacement.of(outgoing: MessagePlacement.reply(to: root, .thread(root: root)).relation(fallback: .latest(latest)).applied(to: base))

        // Assert
        #expect(read == placements)
        #expect(rootReply == .thread(root: root))
    }
}
