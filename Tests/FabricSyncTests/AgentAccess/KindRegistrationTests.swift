import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
@testable import FabricWork
import Testing

/// The agent-access registrations of DC's room kinds (agent access 4.2, 6.3, CR-W12-53 (10)): every value declares the
/// class the command acts in, never the calling tool's, and every value has its preview, with Fabric's line for each
/// value whose class needs a step, and its kind's waits, each ending by itself.
@Suite(.scratchDirectory)
struct KindRegistrationTests {
    /// Every registered value's class: `MembershipCommand`'s own values `membership` and its invite, kick, ban and unban
    /// `moderation`; `SetStateCommand` by state type; sends, read markers and new direct chats `converse`; the history
    /// fill `read`; the withdrawal and the send's cancel `.cancellation`; and every value of a kind registered
    /// `.localOnly` (the history fill, the only one) is `read`.
    @Test func everyPayloadValueDeclaresItsClass() throws {
        // Arrange
        let room = try RoomId("!room:fabric.test")
        let person = try UserId("@bob:fabric.test")
        let via = [try ServerName("fabric.test")]
        let memberships: [MembershipAction] = [.join(via: via), .leave, .knock(via: via), .forget, .invite(person), .kick(person), .ban(person), .unban(person)]
        let states = try ["m.room.name", "m.room.topic", "m.room.avatar", "m.room.power_levels", "m.room.join_rules", "m.room.history_visibility",
            "m.room.server_acl", "m.room.encryption", "m.room.tombstone"].map { try EventType($0) }
        let send = SendRoomEventCommand(room: room, transaction: .generate(), eventType: try EventType("m.room.message"), content: JSONObject())
        let mark = MarkReadCommand(
            room: room, event: try EventId("$event"), thread: .unthreaded, receipt: .read, evidence: ReadEvidence(userAction: .agentAccess(try ClientKey(bytes: Array(repeating: 1, count: 16)))))
        let fill = FillHistoryCommand(room: room, before: try GapID(1), limit: try HistoryFillLimit(30))

        // Act
        let membershipClasses = memberships.map { MembershipCommand(room: room, action: $0).actionClass }
        let stateClasses = states.map { SetStateCommand(room: room, eventType: $0, stateKey: StateKey(""), content: JSONObject()).actionClass }
        let others = [
            send.actionClass, mark.actionClass, OpenDMCommand(user: person).actionClass, CancelOutgoingCommand(room: room, item: .generate()).actionClass,
            WithdrawCommand(target: CommandID.random()).actionClass, fill.actionClass,
        ]
        let submissions: [KindSubmission] = [
            KindSubmission(rule: SendRoomEventCommand.submission, classes: [send.actionClass]),
            KindSubmission(rule: MembershipCommand.submission, classes: membershipClasses),
            KindSubmission(rule: SetStateCommand.submission, classes: stateClasses),
            KindSubmission(rule: MarkReadCommand.submission, classes: [mark.actionClass]),
            KindSubmission(rule: OpenDMCommand.submission, classes: [OpenDMCommand(user: person).actionClass]),
            KindSubmission(rule: CancelOutgoingCommand.submission, classes: [CancelOutgoingCommand(room: room, item: .generate()).actionClass]),
            KindSubmission(rule: WithdrawCommand.submission, classes: [WithdrawCommand(target: CommandID.random()).actionClass]),
            KindSubmission(rule: FillHistoryCommand.submission, classes: [fill.actionClass]),
        ]
        let localOnly = submissions.filter { $0.rule == .localOnly }

        // Assert
        #expect(
            membershipClasses == [.is(.membership), .is(.membership), .is(.membership), .is(.membership), .is(.moderation), .is(.moderation), .is(.moderation), .is(.moderation)])
        #expect(stateClasses == [.is(.roomSettings), .is(.roomSettings), .is(.roomSettings)] + Array(repeating: .is(.moderation), count: 6))
        #expect(others == [.is(.converse), .is(.converse), .is(.converse), .cancellation, .cancellation, .is(.read)])
        #expect(localOnly.count == 1)
        #expect(localOnly.allSatisfy { kind in kind.classes.allSatisfy { $0 == .is(.read) } })
    }

    /// Every value has a preview naming the conversation or the person; each targeted membership value names its person
    /// and carries Fabric's line, own values carry none; a moderation state change carries a line; every kind is
    /// registered once and each of its waits names what ends it. (Each value's status and success:
    /// `AgentOperationStatusTests.everyRegisteredValueHasStatusSuccessAndPreview`.)
    @Test func everyRegisteredValueHasItsPreviewWaitsAndReasons() throws {
        // Arrange
        let room = try RoomId("!room:fabric.test")
        let person = try UserId("@bob:fabric.test")
        let via = [try ServerName("fabric.test")]
        let targeted: [MembershipAction] = [.invite(person), .kick(person), .ban(person), .unban(person)]
        let own: [MembershipAction] = [.join(via: via), .leave, .knock(via: via), .forget]

        // Act
        let kinds = try RegisteredKinds(RoomKindRegistrations.all + [KindRegistration(WithdrawCommand.self, intentKinds: [])])
        let targetedPreviews = targeted.map { MembershipCommand(room: room, action: $0).preview }
        let ownPreviews = own.map { MembershipCommand(room: room, action: $0).preview }
        let powerLevels = SetStateCommand(room: room, eventType: try EventType("m.room.power_levels"), stateKey: StateKey(""), content: JSONObject()).preview
        let topic = SetStateCommand(room: room, eventType: try EventType("m.room.topic"), stateKey: StateKey(""), content: JSONObject()).preview
        let waits = SendRoomEventCommand.waits + MembershipCommand.waits + SetStateCommand.waits + MarkReadCommand.waits + OpenDMCommand.waits + FillHistoryCommand.waits + JoinAddressCommand.waits
        let fill = FillHistoryCommand(room: room, before: try GapID(1), limit: try HistoryFillLimit(30)).preview
        let address = JoinAddressCommand(address: try RoomAlias("#plans:elsewhere.test"), via: []).preview

        // Assert
        #expect(
            kinds.commandKinds
                == [
                    SendRoomEventCommand.kind, MembershipCommand.kind, SetStateCommand.kind, MarkReadCommand.kind, OpenDMCommand.kind, CancelOutgoingCommand.kind,
                    FillHistoryCommand.kind, WithdrawCommand.kind, JoinAddressCommand.kind,
                ])
        #expect(targetedPreviews.allSatisfy { $0.rows.contains(PreviewRow(label: "Person", value: .person(person))) })
        #expect(
            targetedPreviews.map(\.stepLine) == [
                .line("This invites someone to a conversation."), .line("This removes someone from a conversation."), .line("This bans someone from a conversation."),
                .line("This lets a banned person join a conversation again."),
            ])
        #expect(ownPreviews.allSatisfy { $0.stepLine == .none && $0.rows.first == PreviewRow(label: "Conversation", value: .conversation(room)) })
        #expect(powerLevels.stepLine != .none)
        #expect(topic.stepLine == .none)
        #expect(waits.allSatisfy { !$0.bound.isEmpty })
        #expect(
            MembershipCommand.failureReasons.map(\.code) == ["not_permitted", "person_not_in_conversation", "first_message_not_sent", "invitation_gone", "first_message_withheld"])
        #expect(SendRoomEventCommand.cancelRule == .command(CancelOutgoingCommand.kind))
        // A join by address shows the address only as the command's own content, and says it was not looked up.
        #expect(address.rows == [PreviewRow(label: "Address", value: .messageContent), PreviewRow(label: "Change", value: .fabric("Join"))])
        #expect(address.stepLine == .line("Fabric has not looked this address up: the server finds the conversation it names when you allow the join."))
        #expect(JoinAddressCommand.failureReasons.map(\.code) == ["not_permitted", "address_not_found"])
        #expect(OpenDMCommand.failureReasons.map(\.code) == ["not_permitted", "first_message_not_sent", "person_not_found"])
        #expect(fill == CommandPreview(rows: [PreviewRow(label: "Conversation", value: .conversation(room)), PreviewRow(label: "Change", value: .fabric("Load older messages"))], stepLine: .none))
    }

    /// A kept agent command with no intent of its ID ever deleted reads a success only for the kinds whose import is
    /// their effect (a read marker with nothing to publish, a send's cancel, a withdrawal naming its target); every
    /// membership value, every state change and a history fill always make an intent of the command's ID, so with none
    /// they name nothing, as do a new direct chat (its kind keeps its rows) and a send whose event the store does not
    /// hold.
    @Test func keptPayloadWithNoIntentReadsASuccessOnlyWhereTheImportIsTheEffect() async throws {
        // Arrange
        let fixture = try SchemaFixture.fresh()
        let writer = try await fixture.writer()
        let readers = try fixture.readers()
        let kinds = try RegisteredKinds(RoomKindRegistrations.all + [KindRegistration(WithdrawCommand.self, intentKinds: [])])
        let room = try RoomId("!room:fabric.test")
        let person = try UserId("@bob:fabric.test")
        let via = [try ServerName("fabric.test")]
        let event = try EventId("$marked")
        let withdrawn = CommandID.random()
        let actions: [MembershipAction] = [.join(via: via), .leave, .knock(via: via), .forget, .invite(person), .kick(person), .ban(person), .unban(person)]
        let topic = SetStateCommand(room: room, eventType: try EventType("m.room.topic"), stateKey: StateKey(""), content: JSONObject())
        let mark = MarkReadCommand(
            room: room, event: event, thread: .unthreaded, receipt: .read,
            evidence: ReadEvidence(userAction: .agentAccess(try ClientKey(bytes: Array(repeating: 1, count: 16)))))
        var kept: [KeptCommand] = actions.map { KeptCommand(MembershipCommand(room: room, action: $0)) }
        kept += [
            KeptCommand(topic), KeptCommand(mark), KeptCommand(CancelOutgoingCommand(room: room, item: .generate())), KeptCommand(OpenDMCommand(user: person)),
            KeptCommand(SendRoomEventCommand(room: room, transaction: .generate(), eventType: try EventType("m.room.message"), content: JSONObject())),
            KeptCommand(WithdrawCommand(target: withdrawn)),
            KeptCommand(FillHistoryCommand(room: room, before: try GapID(1), limit: try HistoryFillLimit(30))),
        ]
        let records = kept
        _ = try await SchemaFixture.write(writer) { txn throws(StoreFailure) in
            for record in records {
                try AgentCommands.record(record.id, kind: InboxCommandKind(record.kind.rawValue), payload: record.payload, origin: AgentSide.origin, in: &txn)
            }
        }

        // Act
        let statuses = try await readers.read { snapshot throws(StoreFailure) in
            try records.map { record throws(StoreFailure) in try kinds.storedStatus(of: record.id, kind: record.kind, in: snapshot) }
        }.value

        // Assert
        #expect(
            statuses
                == Array(repeating: OperationLookup.unknown, count: actions.count) + [
                    .unknown, .found(.succeeded(RegisteredSuccess(kind: MarkReadCommand.kind, success: RoomEventSuccess(room: room, event: event)))),
                    .found(.succeeded(RegisteredSuccess(kind: CancelOutgoingCommand.kind, success: RoomSuccess(room: room)))), .unknown, .unknown,
                    .found(.succeeded(RegisteredSuccess(kind: WithdrawCommand.kind, success: WithdrawCommand.Success(target: withdrawn)))), .unknown,
                ])
    }
}

/// A command whose payload the importer kept, with its ID and kind.
private struct KeptCommand: Sendable {
    /// The command.
    let id = CommandID.random()
    /// Its kind.
    let kind: CommandKindID
    /// Its payload.
    let payload: JSONValue

    /// The command of `payload`.
    init<Payload: CommandPayload>(_ payload: Payload) {
        kind = Payload.kind
        self.payload = payload.jsonValue()
    }
}

/// A registered kind's submission rule with the classes of its values.
private struct KindSubmission: Sendable {
    /// Which contexts may submit it.
    let rule: SubmissionRule
    /// The classes of its values.
    let classes: [PayloadActionClass]
}
