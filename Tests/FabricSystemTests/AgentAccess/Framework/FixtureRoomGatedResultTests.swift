import FabricAgentAccessFixtures
import FabricCore
import FabricJSON
import FabricMCP
import Testing

/// `fixture_room_gated`'s outcome (agent access 7.9): one case per outcome kind, so an event exists only where the call
/// set one. A gate that held encodes as `{gate}` and the state `send_state` set as `{gate: "send_state", event_id}`,
/// each matching exactly one branch of the schema; the decoder refuses an `event_id` beside any other gate and reads
/// every encoded value back as itself. No rig: the type is a pure value, so each case runs in microseconds.
@Suite struct FixtureRoomGatedResultTests {
    /// A state event the fixture could have set.
    private static func event() throws -> EventId {
        try EventId("$fixture-state:fixture.test")
    }

    /// The value `text` decodes to.
    private static func decoded(_ text: String) throws -> FixtureRoomGatedResult {
        try FixtureRoomGatedResult(schemaJSON: try JSONDocument.parse(Array(text.utf8)).root)
    }

    /// The fault decoding `text` throws, or `nil` when it decodes.
    private static func fault(decoding text: String) throws -> SchemaFault? {
        let root = try JSONDocument.parse(Array(text.utf8)).root
        do {
            _ = try FixtureRoomGatedResult(schemaJSON: root)
            return nil
        } catch {
            return error
        }
    }

    /// The member `key` of an object value, `nil` when absent or for anything else.
    private static func member(_ value: JSONValue?, _ key: String) -> JSONValue? {
        guard case .object(let object)? = value else {
            return nil
        }
        return object[JSONKey(key)]
    }

    /// The member names of an object, in order; empty for anything else.
    private static func keys(_ value: JSONValue?) -> [String] {
        guard case .object(let object)? = value else {
            return []
        }
        return object.members.map(\.key.rawValue)
    }

    /// The strings of an array, in order; empty for anything else.
    private static func strings(_ value: JSONValue?) -> [String] {
        guard case .array(let elements)? = value else {
            return []
        }
        return elements.compactMap { element in
            guard case .string(let text) = element else {
                return nil
            }
            return text
        }
    }

    /// Every gate that held encodes as `{gate}` alone, the set state as `{gate: "send_state", event_id}`, and each reads
    /// back as the value it was; the schema has one closed branch per kind whose required members are exactly what that
    /// kind encodes, so a value of either kind matches its own branch and not the other.
    @Test func eachKindEncodesToItsOwnBranchAndReadsBack() throws {
        // Arrange
        let held = FixtureRoomGate.allCases.map(FixtureRoomGatedResult.held)
        let set = FixtureRoomGatedResult.stateSet(try Self.event())

        // Act
        let heldEncoded = held.map { $0.schemaJSON() }
        let setEncoded = set.schemaJSON()
        let readBack = try (heldEncoded + [setEncoded]).map { try FixtureRoomGatedResult(schemaJSON: try JSONDocument.parse($0.encoded()).root) }
        guard case .object(let schema) = FixtureRoomGatedResult.schema.value, case .array(let branches)? = schema["oneOf"] else {
            Issue.record("the outcome's schema is not one branch per kind: \(FixtureRoomGatedResult.schema.value)")
            return
        }

        // Assert
        #expect(heldEncoded.allSatisfy { Self.keys($0) == ["gate"] })
        #expect(heldEncoded.map { Self.member($0, "gate") } == FixtureRoomGate.allCases.map { .string($0.rawValue) })
        #expect(setEncoded == ["gate": "send_state", "event_id": "$fixture-state:fixture.test"])
        #expect(readBack == held + [set])
        #expect(branches.count == 2)
        #expect(branches.map { Self.strings(Self.member($0, "required")) } == [["gate"], ["gate", "event_id"]])
        #expect(branches.map { Self.keys(Self.member($0, "properties")) } == [["gate"], ["gate", "event_id"]])
        #expect(branches.allSatisfy { Self.member($0, "additionalProperties") == false })
        #expect(Self.member(Self.member(Self.member(branches.last, "properties"), "gate"), "const") == "send_state")
    }

    /// An `event_id` beside a gate that sets nothing is a member that branch does not declare, so no decoded value holds
    /// an event the call did not set; `send_state` without one is a gate that held, a value without a gate is missing
    /// it, and a member neither branch declares is refused.
    @Test func eventBesideAGateThatSetsNothingIsRefused() throws {
        // Arrange
        let event = #""$fixture-state:fixture.test""#

        // Act
        let beside = try FixtureRoomGate.allCases.filter { $0 != .sendState }.map {
            try Self.fault(decoding: #"{"gate":"\#($0.rawValue)","event_id":\#(event)}"#)
        }
        let heldState = try Self.decoded(#"{"gate":"send_state"}"#)
        let setState = try Self.decoded(#"{"gate":"send_state","event_id":\#(event)}"#)
        let noGate = try Self.fault(decoding: #"{"event_id":\#(event)}"#)
        let extra = try Self.fault(decoding: #"{"gate":"send_state","event_id":\#(event),"note":1}"#)

        // Assert
        #expect(beside == Array(repeating: SchemaFault.unknown(JSONPointer.root.appending(.member("event_id"))), count: FixtureRoomGate.allCases.count - 1))
        #expect(heldState == .held(.sendState))
        #expect(setState == .stateSet(try Self.event()))
        #expect(noGate == .missing(JSONPointer.root.appending(.member("gate"))))
        #expect(extra == .unknown(JSONPointer.root.appending(.member("note"))))
    }
}
