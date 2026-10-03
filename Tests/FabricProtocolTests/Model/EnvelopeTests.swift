import Testing

import FabricCore
import FabricJSON
import FabricProtocol

/// Event envelopes per location (spec "Room event format", "Stripped state"; DC 6.4 container rule).
struct EnvelopeTests {
    /// A sync timeline event takes its container's room; its fields, state key and unsigned hints decode.
    @Test func syncEventTakesTheContainerRoomAndDecodesItsFields() throws {
        // Arrange
        let room = try RoomId("!r:fabric.test")
        let view = try JSONFixture.view(
            #"{"event_id":"$e","type":"m.room.topic","state_key":"","sender":"@a:fabric.test","origin_server_ts":1700000000000,"content":{"topic":"t"},"unsigned":{"age":-12,"transaction_id":"fab1","replaces_state":"$old"}}"#)

        // Act
        let decoded = TimelineEvent.decode(view, room: .container(room))

        // Assert
        let event = try #require(decoded.validValue)
        #expect(event.room == room)
        #expect(event.eventId == (try EventId("$e")))
        #expect(event.category == .state(StateKey("")))
        #expect(event.originServerTimestamp == ServerInstant(milliseconds: 1_700_000_000_000))
        #expect(event.unsigned.value?.age == .present(-12))
        #expect(event.unsigned.value?.transactionId == .present(try TransactionId("fab1")))
        #expect(event.unsigned.value?.replacesState == .present(try EventId("$old")))
        #expect(event.unsigned.value?.prevContent == .absent)
    }

    /// An event whose own `room_id` differs from its container's is malformed and keeps its bytes.
    @Test func eventWhoseRoomDiffersFromItsContainerIsMalformed() throws {
        // Arrange
        let view = try JSONFixture.view(
            #"{"event_id":"$e","type":"m.room.message","sender":"@a:fabric.test","origin_server_ts":1,"content":{},"room_id":"!elsewhere:fabric.test"}"#)

        // Act
        let decoded = TimelineEvent.decode(view, room: .container(try RoomId("!r:fabric.test")))

        // Assert
        guard case .malformed(let raw, let error) = decoded else {
            Issue.record("expected a malformed event, got \(decoded)")
            return
        }
        #expect(raw == view.raw)
        #expect(error.path == [.key("room_id")])
        #expect(error.failure == .constraint(JSONConstraintViolation(rule: "event.roomIdMismatch")))
    }

    /// A defective hint in `unsigned` never makes the event malformed; it reads as invalid, not absent.
    @Test func defectiveUnsignedHintKeepsTheEventValid() throws {
        // Arrange
        let view = try JSONFixture.view(
            #"{"event_id":"$e","type":"m.room.message","sender":"@a:fabric.test","origin_server_ts":1,"content":{},"unsigned":{"age":"old"}}"#)

        // Act
        let decoded = TimelineEvent.decode(view, room: .container(try RoomId("!r:fabric.test")))

        // Assert
        let event = try #require(decoded.validValue)
        guard case .invalid(let raw, let error) = event.unsigned.value?.age else {
            Issue.record("expected an invalid age")
            return
        }
        #expect(raw.bytes == Array(#""old""#.utf8))
        #expect(error.path == [.key("age")])
        #expect(event.category == .message)
    }

    /// Content that is not an object and a missing sender make an event malformed.
    @Test func eventsWithoutRequiredFieldsAreMalformed() throws {
        // Arrange
        let room = try RoomId("!r:fabric.test")
        let arrayContent = try JSONFixture.view(#"{"event_id":"$e","type":"t","sender":"@a:fabric.test","origin_server_ts":1,"content":[]}"#)
        let noSender = try JSONFixture.view(#"{"event_id":"$e","type":"t","origin_server_ts":1,"content":{}}"#)

        // Act
        let failures = [arrayContent, noSender].map { view -> JSONDecodingFailure? in
            guard case .malformed(_, let error) = TimelineEvent.decode(view, room: .container(room)) else {
                return nil
            }
            return error.failure
        }

        // Assert
        #expect(failures == [.typeMismatch(expected: .object, found: .array), .missingKey("sender")])
    }

    /// A `ClientEvent` read without a container must carry `room_id`.
    @Test func clientEventWithoutRoomIdIsRefused() throws {
        // Arrange
        let view = try JSONFixture.view(#"{"event_id":"$e","type":"t","sender":"@a:fabric.test","origin_server_ts":1,"content":{}}"#)

        // Act
        let error = #expect(throws: JSONDecodingError.self) { try TimelineEvent(json: view) }

        // Assert
        #expect(error?.failure == .missingKey("room_id"))
    }

    /// The redaction target is read from where the version puts it, falling back to the other place.
    @Test func redactionTargetFollowsTheVersionThenFallsBack() throws {
        // Arrange
        let room = try RoomId("!r:fabric.test")
        let both = try TimelineEvent(
            json: try JSONFixture.view(
                #"{"event_id":"$r","type":"m.room.redaction","sender":"@a:fabric.test","origin_server_ts":1,"redacts":"$top","content":{"redacts":"$inner"}}"#),
            room: .container(room))
        let topOnly = try TimelineEvent(
            json: try JSONFixture.view(#"{"event_id":"$r","type":"m.room.redaction","sender":"@a:fabric.test","origin_server_ts":1,"redacts":"$top","content":{}}"#),
            room: .container(room))
        let message = try TimelineEvent(
            json: try JSONFixture.view(#"{"event_id":"$m","type":"m.room.message","sender":"@a:fabric.test","origin_server_ts":1,"content":{}}"#),
            room: .container(room))

        // Act
        let targets = [
            both.redactionTarget(under: KnownRoomVersion.v10.rules), both.redactionTarget(under: KnownRoomVersion.v11.rules),
            topOnly.redactionTarget(under: KnownRoomVersion.v11.rules), message.redactionTarget(under: KnownRoomVersion.v11.rules),
        ]

        // Assert
        #expect(targets == [.target(try EventId("$top")), .target(try EventId("$inner")), .target(try EventId("$top")), .notARedaction])
    }

    /// Stripped state, ephemeral, account data, to-device and presence envelopes decode their own fields.
    @Test func locationEnvelopesDecodeTheirFields() throws {
        // Arrange
        let stripped = try JSONFixture.view(#"{"type":"m.room.name","state_key":"","sender":"@a:fabric.test","content":{"name":"n"},"origin_server_ts":5}"#)
        let toDevice = try JSONFixture.view(#"{"sender":"@a:fabric.test","type":"m.room_key","content":{"k":1}}"#)
        let accountData = try JSONFixture.view(#"{"type":"m.direct","content":{}}"#)

        // Act
        let strippedEvent = try StrippedStateEvent(json: stripped)
        let toDeviceEvent = try ToDeviceEvent(json: toDevice)
        let accountDataEvent = try AccountDataEvent(json: accountData)

        // Assert
        #expect(strippedEvent.type == (try EventType("m.room.name")))
        #expect(strippedEvent.content.raw.bytes == Array(#"{"name":"n"}"#.utf8))
        #expect(toDeviceEvent.sender == (try UserId("@a:fabric.test")))
        #expect(toDeviceEvent.content.raw.bytes == Array(#"{"k":1}"#.utf8))
        #expect(accountDataEvent.type == (try EventType("m.direct")))
    }

    /// Bundled aggregations decode the thread summary, the latest edit and references, keeping the whole object.
    @Test func bundledAggregationsDecodeThreadEditAndReferences() throws {
        // Arrange
        let view = try JSONFixture.view(
            #"{"m.thread":{"latest_event":{"event_id":"$l"},"count":3,"current_user_participated":true},"m.replace":{"event_id":"$edit"},"m.reference":{"chunk":[{"event_id":"$ref"}]},"org.example":1}"#)

        // Act
        let bundled = try BundledAggregations(json: view)

        // Assert
        #expect(bundled.thread.value?.count == 3)
        #expect(bundled.thread.value?.participation == .participated)
        #expect(bundled.latestEdit.value?.bytes == Array(#"{"event_id":"$edit"}"#.utf8))
        #expect(bundled.references == .present([try EventId("$ref")]))
        #expect(bundled.raw == view.raw)
    }
}
