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

    /// The relations index's reading is derived from the content view's: over relations of every kind, valid
    /// and malformed, an accepted relation has exactly the content view's `rel_type`, `event_id` and reply
    /// target and encodes the same bytes, and a refused one is refused only for a property its relation needs
    /// that the content view could not read.
    @Test(arguments: [
        #"{"rel_type":"m.annotation","event_id":"$t","key":"k"}"#,
        #"{"rel_type":"m.annotation","event_id":"$t"}"#,
        #"{"rel_type":"m.annotation","event_id":"$t","key":5}"#,
        #"{"rel_type":"m.replace","event_id":"$t","key":"kept","is_falling_back":"x"}"#,
        #"{"rel_type":"m.reference","event_id":7}"#,
        #"{"rel_type":"m.thread","event_id":"$root","is_falling_back":"yes"}"#,
        #"{"rel_type":"m.thread","event_id":"$root","is_falling_back":false,"m.in_reply_to":{"event_id":"$q","org.example":1}}"#,
        #"{"rel_type":null,"event_id":"$t"}"#,
        #"{"rel_type":5,"event_id":"$t"}"#,
        #"{"rel_type":"org.example.relation","event_id":"$t","org.example.key":["a"]}"#,
        #"{"m.in_reply_to":{"event_id":"$q"}}"#,
        #"{"m.in_reply_to":"$q"}"#,
        #"{}"#,
    ])
    func indexAndContentViewReadTheSameRelation(_ text: String) throws {
        // Arrange
        let json = try JSONFixture.view(text)
        let contentView = try RelatesToContent(json: json)

        // Act
        let indexed = Result { () throws(JSONDecodingError) in try RelatesTo(json: json) }

        // Assert
        switch indexed {
        case .success(let relatesTo):
            #expect(relatesTo.content == contentView)
            #expect(relatesTo.relation?.type == contentView.relationType)
            #expect(relatesTo.relation?.target == contentView.eventId)
            #expect(relatesTo.inReplyTo.value == contentView.inReplyTo?.eventId)
            #expect(try JSONFixture.canonical(relatesTo.jsonValue()) == JSONFixture.canonical(contentView.jsonValue()))
        case .failure(let error):
            let key = try #require(error.path.first.flatMap(Self.memberKey))
            #expect((["rel_type", "event_id", "key", "is_falling_back"] as [JSONKey]).contains(key))
            #expect(contentView.extensions[key] != nil || json[key] == nil)
        }
    }

    /// Members the relation does not use, inside `m.relates_to` and inside `m.in_reply_to`, survive a decode
    /// and re-encode unchanged.
    @Test func unusedRelationMembersReencodeVerbatim() throws {
        // Arrange
        let text = #"{"rel_type":"m.replace","event_id":"$t","key":"kept","m.in_reply_to":{"event_id":"$q","org.example":[1]}}"#

        // Act
        let relatesTo = try RelatesTo(json: try JSONFixture.view(text))

        // Assert
        #expect(relatesTo.relation == .replace(target: try EventId("$t")))
        #expect(relatesTo.inReplyTo == .present(try EventId("$q")))
        #expect(try JSONFixture.canonical(relatesTo.jsonValue()) == JSONFixture.canonical(text))
    }

    /// The key of an object member path component.
    private static func memberKey(_ component: JSONPathComponent) -> JSONKey? {
        guard case .key(let key) = component else {
            return nil
        }
        return key
    }
}
