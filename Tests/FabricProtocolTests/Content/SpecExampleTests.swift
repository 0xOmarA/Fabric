import FabricCore
import FabricJSON
import FabricProtocol
import Foundation
import Testing

extension FabricProtocolSuite {
    /// Every example of the specification's event schemas through Fabric's content model, and Fabric's
    /// encoding of them through the specification's own JSON schemas.
    @Suite struct SpecExampleTests {
        /// The type of an example event, or `nil` when the example has no usable `type`.
        private func eventType(of example: SpecExample) -> EventType? {
            try? EventType(example.type)
        }

        /// Decodes the content of an example with the model.
        private func decoded(_ example: SpecExample) throws -> Decoded<EventContent> {
            let type = try #require(eventType(of: example), "example \(example.name) has no type")
            let view = try Support.parse(String(decoding: example.content.encoded(), as: UTF8.self))
            return EventContent.decode(type: type, from: view)
        }

        /// Every example event of the specification decodes into its typed content and encodes back to the
        /// same members, so no member of any spec example is lost or invented.
        @Test func everySpecExampleDecodesAndReencodesEqual() throws {
            // Arrange
            let examples = try SpecExample.all()

            // Act
            let results = try examples.map { example -> ExampleResult in
                switch try decoded(example) {
                case .valid(let content, _):
                    let original = Support.normalised(example.content)
                    let again = Support.normalised(content.jsonValue())
                    return ExampleResult(name: example.name, outcome: again == original ? .equal : .changed)
                case .unrecognized:
                    return ExampleResult(name: example.name, outcome: .unrecognized)
                case .malformed(_, let error):
                    return ExampleResult(name: example.name, outcome: .malformed("\(error)"))
                }
            }

            // Assert
            #expect(examples.count >= 80, "only \(examples.count) examples were found")
            let failures = results.filter { $0.outcome != .equal }
            #expect(failures.isEmpty, "\(failures.map { "\($0.name): \($0.outcome)" })")
        }

        /// Fabric's encoding of every example's content, placed back into the example's event, validates
        /// against the example's JSON schema in the specification checkout, judged by the Python
        /// `jsonschema` counterpart; the same counterpart refuses events with a required member removed or
        /// a member of the wrong type, so a passing run shows it can fail.
        @Test func contentValidatesAgainstSpecSchema() throws {
            // Arrange
            let examples = try SpecExample.all()
            let encoded = try examples.map { example -> SchemaCase in
                guard case .valid(let content, _) = try decoded(example) else {
                    return SchemaCase(name: example.name, schema: example.schema, event: example.event, expectation: .valid)
                }
                return SchemaCase(
                    name: example.name, schema: example.schema, event: example.replacingContent(with: content.jsonValue()),
                    expectation: .valid)
            }
            let controls = try Self.negativeControls(from: examples)

            // Act
            let verdicts = try SchemaOracle.verdicts(for: encoded + controls)

            // Assert
            let wrong = verdicts.filter { !$0.agreesWithExpectation }
            #expect(wrong.isEmpty, "\(wrong.map { "\($0.name): \($0.errors.joined(separator: "; "))" })")
            #expect(verdicts.count == encoded.count + controls.count)
            #expect(controls.count == 3)
        }

        /// Fabric-built contents, not derived from any example, validate against the specification's
        /// schemas too.
        @Test func builtContentValidatesAgainstSpecSchema() throws {
            // Arrange
            let userId = try UserId("@alice:example.org")
            let eventId = try EventId("$root:example.org")
            let roomId = try RoomId("!room:example.org")
            let mxc = try MxcUri("mxc://example.org/abc123")
            let text = RoomMessageContent(
                body: "hi @bob", kind: .text(TextMessage(formatted: FormattedBody(body: "<b>hi</b>"))),
                relatesTo: RelatesToContent(
                    relationType: .thread, eventId: eventId, inReplyTo: InReplyTo(eventId: eventId), isFallingBack: true),
                mentions: MentionsContent(userIds: [userId], room: false))
            let image = RoomMessageContent(
                body: "cat.png",
                kind: .image(
                    MediaMessage(
                        url: mxc, filename: "cat.png",
                        info: MediaInfo(
                            size: .valid(try PixelSize(width: 640, height: 480)),
                            byteCount: .valid(try ByteCount(1234)), mimeType: .hint(try MIMEType("image/png"))))))
            let reaction = ReactionContent(
                relatesTo: RelatesToContent(relationType: .annotation, eventId: eventId, key: "\u{1F44D}"))
            let invite = CallInviteContent(
                identity: CallIdentity(callId: try CallID("call1"), partyId: "party1"),
                offer: SessionDescription(type: .offer, sdp: "v=0"), lifetime: 60_000, invitee: userId)
            let name = RoomNameContent(name: "Room")
            let encryption = RoomEncryptionContent(algorithm: .megolmV1, rotationPeriodMs: 604_800_000)
            let tombstone = TombstoneContent(body: "moved", replacementRoom: roomId)
            let cases: [SchemaCase] = [
                SchemaCase(builder: text.jsonValue(), type: "m.room.message", schema: "m.room.message$m.text.yaml"),
                SchemaCase(builder: image.jsonValue(), type: "m.room.message", schema: "m.room.message$m.image.yaml"),
                SchemaCase(builder: reaction.jsonValue(), type: "m.reaction", schema: "m.reaction.yaml"),
                SchemaCase(builder: invite.jsonValue(), type: "m.call.invite", schema: "m.call.invite.yaml"),
                SchemaCase(builder: name.jsonValue(), type: "m.room.name", schema: "m.room.name.yaml", stateKey: ""),
                SchemaCase(builder: encryption.jsonValue(), type: "m.room.encryption", schema: "m.room.encryption.yaml", stateKey: ""),
                SchemaCase(builder: tombstone.jsonValue(), type: "m.room.tombstone", schema: "m.room.tombstone.yaml", stateKey: ""),
            ]

            // Act
            let verdicts = try SchemaOracle.verdicts(for: cases)

            // Assert
            #expect(verdicts.count == 7)
            let wrong = verdicts.filter { !$0.agreesWithExpectation }
            #expect(wrong.isEmpty, "\(wrong.map { "\($0.name): \($0.errors.joined(separator: "; "))" })")
        }

        /// Events the counterpart must refuse: a required member removed, and a member of the wrong type.
        private static func negativeControls(from examples: [SpecExample]) throws -> [SchemaCase] {
            func example(_ name: String) throws -> SpecExample {
                try #require(examples.first { $0.name == name }, "missing example \(name)")
            }
            let name = try example("m.room.name.yaml")
            let message = try example("m.room.message$m.text.yaml")
            let member = try example("m.room.member.yaml")
            return [
                SchemaCase(
                    name: "control: m.room.name without name", schema: name.schema,
                    event: name.replacingContent(with: .object(JSONObject())), expectation: .invalid),
                SchemaCase(
                    name: "control: m.room.message with numeric body", schema: message.schema,
                    event: message.replacingContent(with: ["msgtype": "m.text", "body": 5]), expectation: .invalid),
                SchemaCase(
                    name: "control: m.room.member with unknown membership", schema: member.schema,
                    event: member.replacingContent(with: ["membership": "visiting"]), expectation: .invalid),
            ]
        }
    }
}

/// What decoding and re-encoding one example gave.
private struct ExampleResult: Sendable {
    /// The example's file name.
    let name: String
    /// What happened.
    let outcome: Outcome

    /// The result of decoding one example and encoding it again.
    enum Outcome: Sendable, Equatable {
        /// Decoded and encoded back to the same members.
        case equal
        /// Decoded, but the encoding differs from the original.
        case changed
        /// The type is not modelled.
        case unrecognized
        /// A required member is missing or has the wrong type.
        case malformed(String)
    }
}
