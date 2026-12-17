import FabricCore
import FabricJSON
@testable import FabricRuntime
import FabricStore
import FabricWork
import Testing

/// `FabricStep` and the sealed step body's values (agent access 4.7, AA-T20's step leg): a template's placeholders are
/// slot kinds only, so another person's value can never be a slot; every slot a template names needs its value; the
/// step and the body round-trip through JSON as the agent stores them and the app reads them.
struct FabricStepTests {
    /// A placeholder that is not a slot kind (a person, a room, a name) is refused, as is an unclosed one.
    @Test(arguments: ["{client} wants to write to {person}.", "{client} wants to join {room}.", "{client} wants {name}.", "{client wants this.", "a } b"])
    func templateWithAPlaceholderThatIsNotASlotIsRefused(text: String) {
        let make = { () throws(StepTemplateFault) -> StepTemplate in try StepTemplate(text: text) }

        let refused: StepTemplateFault?
        do {
            _ = try make()
            refused = nil
        } catch {
            refused = error
        }

        #expect(refused == .notASlot || refused == .unclosedPlaceholder)
    }

    /// A template naming a slot the step gives no value for, or two values of one slot kind, is refused.
    @Test func everyNamedSlotNeedsExactlyOneValue() throws {
        let template = try StepTemplate("{client} wants to send a message ({count} words).")

        let missing = Self.fault { () throws(StepTemplateFault) in
            try FabricStep(kind: StepKindName("test"), template: template, slots: [.client], rows: [], preparedCommand: .hidden, confirm: .allow, confirmStyle: .standard)
        }
        let duplicate = Self.fault { () throws(StepTemplateFault) in
            try FabricStep(
                kind: StepKindName("test"), template: template, slots: [.client, .count(1), .count(2)], rows: [], preparedCommand: .hidden,
                confirm: .allow, confirmStyle: .standard)
        }

        #expect(missing == .missingSlot(.count))
        #expect(duplicate == .duplicateSlot)
    }

    /// A step's labelled rows carry other people's identifiers and names as data, and the step and a body round-trip
    /// through JSON unchanged; showing the prepared command keeps everything else.
    @Test func stepAndBodyRoundTripThroughJSON() throws {
        let step = try FabricStep(
            kind: StepKindName("first_contact"), template: StepTemplate("{client} wants to start a conversation for {account} ({count} words)."),
            slots: [.client, .account, .count(12)],
            rows: [StepRow(label: .person, value: .user(try UserId("@carol:example.org"))), StepRow(label: .conversation, value: .data("notes {person}"))],
            preparedCommand: .hidden, confirm: .send, confirmStyle: .standard)
        let origin = AgentAccessOrigin(client: ClientKey(sha256Digest: Array(repeating: 7, count: 32)), tool: try CommandTag("message_person"),
            arguments: try ArgumentDigest(bytes: Array(repeating: 3, count: 32)))
        let body = StepBody(
            step: step,
            action: StepSubmission(
                    command: StepCommand(
                        id: CommandID.random(), kind: CommandKindID("sync.openDM"), payloadVersion: try PayloadVersion(2),
                        lane: .serial(.room(try RoomId("!x:example.org"))), origin: origin, payload: ["user": "@carol:example.org"]),
                    actionClass: .converse, room: try RoomId("!x:example.org")), activationTokenHash: Array(repeating: 5, count: 32))

        let decodedStep = try FabricStep(json: try JSONDocument.parse(step.jsonValue().encoded()).root)
        let decodedBody = try StepBody(json: try JSONDocument.parse(body.jsonValue().encoded()).root)
        let shown = step.showingPreparedCommand

        #expect(decodedStep == step)
        #expect(decodedBody == body)
        guard case .object(var stored) = body.action.jsonValue() else {
            Issue.record("Missing stored submission")
            return
        }
        #expect(stored["submitter"] == "agent")
        stored["submitter"] = "app"
        let unsupported = try JSONDocument.parse(JSONValue.object(stored).encoded())
        #expect(throws: JSONDecodingError.self) { try StepSubmission(json: unsupported.root) }
        #expect(shown.preparedCommand == .shown)
        #expect(shown.rows == step.rows && shown.slots == step.slots && shown.template == step.template)
    }

    /// The fault `make` throws, or `nil`.
    private static func fault(_ make: () throws(StepTemplateFault) -> FabricStep) -> StepTemplateFault? {
        do {
            _ = try make()
            return nil
        } catch {
            return error
        }
    }
}
