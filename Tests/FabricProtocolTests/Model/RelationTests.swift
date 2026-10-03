import Testing

import FabricCore
import FabricJSON
import FabricProtocol

/// The relations model (spec "Forming relationships between events", "Threading"; DC 8).
struct RelationTests {
    /// Annotations, edits, references and thread replies decode into their typed relations, with the
    /// thread's reply fallback and the rich-reply target.
    @Test func knownRelationKindsDecodeIntoTypedRelations() throws {
        // Arrange
        let annotation = try EventContentView(try JSONFixture.view(#"{"m.relates_to":{"rel_type":"m.annotation","event_id":"$t","key":"👍"}}"#))
        let edit = try EventContentView(try JSONFixture.view(#"{"m.relates_to":{"rel_type":"m.replace","event_id":"$t"},"m.new_content":{}}"#))
        let thread = try EventContentView(
            try JSONFixture.view(#"{"m.relates_to":{"rel_type":"m.thread","event_id":"$root","is_falling_back":true,"m.in_reply_to":{"event_id":"$prev"}}}"#))
        let reply = try EventContentView(try JSONFixture.view(#"{"m.relates_to":{"m.in_reply_to":{"event_id":"$q"}}}"#))

        // Act
        let read = [annotation, edit, thread, reply].map { RelatesTo.read(from: $0).value }

        // Assert
        #expect(read[0]?.relation == .annotation(target: try EventId("$t"), key: "👍"))
        #expect(read[1]?.relation == .replace(target: try EventId("$t")))
        #expect(read[2]?.relation == .thread(root: try EventId("$root"), fallback: .fallingBack))
        #expect(read[2]?.inReplyTo == .present(try EventId("$prev")))
        #expect(read[3]?.relation == nil)
        #expect(read[3]?.inReplyTo == .present(try EventId("$q")))
    }

    /// A relation missing a required property is invalid as a whole and ignored (spec); absence is absent.
    @Test func relationMissingARequiredPropertyIsInvalid() throws {
        // Arrange
        let noKey = try EventContentView(try JSONFixture.view(#"{"m.relates_to":{"rel_type":"m.annotation","event_id":"$t"}}"#))
        let noTarget = try EventContentView(try JSONFixture.view(#"{"m.relates_to":{"rel_type":"m.reference"}}"#))
        let none = try EventContentView(try JSONFixture.view(#"{"body":"x"}"#))

        // Act
        let read = [noKey, noTarget, none].map { RelatesTo.read(from: $0) }

        // Assert
        guard case .invalid(_, let keyError) = read[0], case .invalid(_, let targetError) = read[1] else {
            Issue.record("expected invalid relations, got \(read)")
            return
        }
        #expect(keyError.failure == .missingKey("key"))
        #expect(targetError.failure == .missingKey("event_id"))
        #expect(read[2] == .absent)
    }

    /// A relation Fabric creates encodes the spec's shape, and a thread reply's omitted fallback stays omitted.
    @Test func createdRelationsEncodeTheSpecShape() throws {
        // Arrange
        let edit = RelatesTo(relation: .replace(target: try EventId("$t")), inReplyTo: nil)
        let threadReply = RelatesTo(relation: .thread(root: try EventId("$root"), fallback: .notFallingBack(.omitted)), inReplyTo: try EventId("$q"))

        // Act
        let encoded = [try JSONFixture.canonical(edit.jsonValue()), try JSONFixture.canonical(threadReply.jsonValue())]

        // Assert
        #expect(
            encoded == [
                #"{"event_id":"$t","rel_type":"m.replace"}"#, #"{"event_id":"$root","m.in_reply_to":{"event_id":"$q"},"rel_type":"m.thread"}"#,
            ])
    }
}
