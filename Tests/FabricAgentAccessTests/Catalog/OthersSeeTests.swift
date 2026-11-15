import FabricAPI
import FabricAccount
@testable import FabricAgentAccess
import FabricCore
import FabricJSON
import FabricMCP
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Testing

/// What other people see of each tool (owner's rule: a program asks before it does what other people see): every tool's
/// published description states exactly the effects its commands may have, read against each tool's own list; the table
/// of effects names what each production command does; and a tool whose prepared command has an effect it does not
/// declare is refused before anything is stored or submitted, so a description cannot say less than the code does.
@Suite(.scratchDirectory)
struct OthersSeeTests {
    /// Each production tool with the effects it declares and the asks it makes.
    static let tools: [(name: String, effects: Set<VisibleEffect>, asks: Set<AskKind>)] = [
        (CancelOperation.name.rawValue, CancelOperation.othersSee, CancelOperation.asksAbout),
        (GetConversation.name.rawValue, GetConversation.othersSee, GetConversation.asksAbout),
        (GetMyProfile.name.rawValue, GetMyProfile.othersSee, GetMyProfile.asksAbout),
        (GetOperation.name.rawValue, GetOperation.othersSee, GetOperation.asksAbout),
        (JoinConversation.name.rawValue, JoinConversation.othersSee, JoinConversation.asksAbout),
        (ListAccounts.name.rawValue, ListAccounts.othersSee, ListAccounts.asksAbout),
        (ListConversations.name.rawValue, ListConversations.othersSee, ListConversations.asksAbout),
        (MessagePerson.name.rawValue, MessagePerson.othersSee, MessagePerson.asksAbout),
        (ReadMessages.name.rawValue, ReadMessages.othersSee, ReadMessages.asksAbout),
        (RenameConversation.name.rawValue, RenameConversation.othersSee, RenameConversation.asksAbout),
        (RespondToInvite.name.rawValue, RespondToInvite.othersSee, RespondToInvite.asksAbout),
        (SearchPeople.name.rawValue, SearchPeople.othersSee, SearchPeople.asksAbout),
        (SearchPublicRooms.name.rawValue, SearchPublicRooms.othersSee, SearchPublicRooms.asksAbout),
        (SendMessage.name.rawValue, SendMessage.othersSee, SendMessage.asksAbout),
        (SetDisplayName.name.rawValue, SetDisplayName.othersSee, SetDisplayName.asksAbout),
        (WaitForEvents.name.rawValue, WaitForEvents.othersSee, WaitForEvents.asksAbout),
    ]

    /// Every tool the production catalog lists is in `tools`, and every published description holds the sentence of each
    /// effect its tool declares and no other effect's, "nothing" exactly when it declares none, and the asking sentence
    /// exactly when it asks; the write tools declare what the owner's rule names.
    @Test func everyDescriptionStatesExactlyWhatOthersSee() throws {
        // Arrange
        let catalog = try AccessCatalog.production()
        let published = Dictionary(uniqueKeysWithValues: catalog.tools.map { ($0.descriptor.name.rawValue, $0.descriptor.description) })

        // Act
        var wrong: [String] = []
        for tool in Self.tools {
            guard let text = published[tool.name] else {
                wrong.append("\(tool.name) is not published")
                continue
            }
            for effect in VisibleEffect.allCases where text.contains(effect.sentence) != tool.effects.contains(effect) {
                wrong.append("\(tool.name): \(effect.rawValue) \(tool.effects.contains(effect) ? "missing" : "stated but not declared")")
            }
            if text.contains(OthersSee.nothing) != tool.effects.isEmpty {
                wrong.append("\(tool.name): the nothing sentence")
            }
            if text.contains(OthersSee.asking) != !tool.asks.isEmpty {
                wrong.append("\(tool.name): the asking sentence")
            }
        }

        // Assert
        #expect(Set(published.keys) == Set(Self.tools.map(\.name)))
        #expect(wrong.isEmpty, "\(wrong)")
        #expect(MessagePerson.othersSee == [.sendsMessage, .createsConversation, .invitesPerson, .acceptsInvitation])
        #expect(MessagePerson.asksAbout == [.newPeople, .creating, .invitations])
        #expect(JoinConversation.othersSee == [.joinsConversation, .acceptsInvitation])
        #expect(RespondToInvite.othersSee == [.acceptsInvitation, .declinesInvitation])
        #expect(RenameConversation.asksAbout == [.renaming])
        #expect(SetDisplayName.asksAbout == [.displayName])
        #expect(!(published["message_person"] ?? "").contains("only opened"))
    }

    /// No effect's sentence holds another's, so a description's holding one says that effect alone.
    @Test func effectSentencesAreDistinct() {
        // Arrange
        let sentences = VisibleEffect.allCases.map(\.sentence) + [OthersSee.nothing, OthersSee.asking]

        // Act
        let overlapping = sentences.enumerated().flatMap { index, sentence in
            sentences.enumerated().filter { $0.offset != index && $0.element.contains(sentence) }.map { "\($0.element) holds \(sentence)" }
        }

        // Assert
        #expect(overlapping.isEmpty, "\(overlapping)")
    }

    /// The table names what each production command does that others see: a join of an invited room accepts the
    /// invitation, a leave that answers one declines it, a first message is a message, a new direct chat invites, a name
    /// state event renames, a display-name edit changes the display name, a withdrawal shows nothing.
    @Test func effectsOfEachProductionCommand() throws {
        // Arrange
        let room = try RoomId("!room:example.org")
        let carol = try UserId("@carol:example.org")
        let first = FirstMessage(content: ["msgtype": "m.text", "body": "hi"], confinement: .anyRoom)

        // Act
        let join = OthersSee.effects(of: MembershipCommand(room: room, action: .join(via: []), answersInvitation: false))
        let accept = OthersSee.effects(of: MembershipCommand(room: room, action: .join(via: []), answersInvitation: true))
        let acceptWithMessage = OthersSee.effects(of: MembershipCommand(room: room, action: .join(via: []), firstMessage: first, answersInvitation: true))
        let decline = OthersSee.effects(of: MembershipCommand(room: room, action: .leave, answersInvitation: true))
        let open = OthersSee.effects(of: OpenDMCommand(user: carol, firstMessage: nil))
        let openWithMessage = OthersSee.effects(of: OpenDMCommand(user: carol, firstMessage: first))
        let rename = OthersSee.effects(of: SetStateCommand(room: room, eventType: try EventType("m.room.name"), stateKey: StateKey(""), content: ["name": "New"]))
        let topic = OthersSee.effects(of: SetStateCommand(room: room, eventType: try EventType("m.room.topic"), stateKey: StateKey(""), content: ["topic": "t"]))
        let name = OthersSee.effects(of: AccountOperationCommand(GuestNameEdit.operation(UserText("Ava"))))

        // Assert
        #expect(join == [.joinsConversation])
        #expect(accept == [.acceptsInvitation])
        #expect(acceptWithMessage == [.acceptsInvitation, .sendsMessage])
        #expect(decline == [.declinesInvitation])
        #expect(open == [.createsConversation, .invitesPerson])
        #expect(openWithMessage == [.createsConversation, .invitesPerson, .sendsMessage])
        #expect(rename == [.renamesConversation])
        #expect(topic == [.changesConversationSettings])
        #expect(name == [.changesDisplayName])
    }

    /// A tool that prepares a join while declaring that nobody sees anything is refused `internal_fault` and nothing is
    /// submitted; the same plan from a tool that declares the join is submitted.
    @Test func undeclaredEffectIsRefusedBeforeAnythingIsSubmitted() async throws {
        // Arrange
        let world = CommandWorld()
        let grant = AccessWorld.grant(AccessWorld.alice, key: AccessWorld.aliceKey, scope: .readAndSend)
        let client = try #require(ApprovedClient(key: AccessWorld.client, grants: [grant], name: "Test Client", stepURLs: .refusesCustomSchemes))
        let server = world.server(
            try AccessCatalog.production().adding(
                try AccessCatalog {
                    JoinProbe<SilentJoin>.self
                    JoinProbe<DeclaredJoin>.self
                }), standings: ["approved": .approved(client)], facts: FixedFacts(accounts: [:], rooms: [:]))

        // Act
        let silent = await server.callTool(try AccessWorld.call("silent_join", #"{"label":"a","wait_seconds":0}"#), for: AccessWorld.peer())
        let afterSilent = world.alice.submitted.count
        let declared = await server.callTool(try AccessWorld.call("declared_join", #"{"label":"a","wait_seconds":0}"#), for: AccessWorld.peer())

        // Assert
        #expect(silent.errorCode == "internal_fault")
        #expect(afterSilent == 0)
        #expect(declared.errorCode == nil)
        #expect(world.alice.submitted.count == 1)
        await world.finish()
    }
}

/// Names a join probe and says what it declares.
protocol JoinProbeMarker: Sendable {
    /// The wire name.
    static var name: ToolName { get }
    /// What it declares others see.
    static var othersSee: Set<VisibleEffect> { get }
}

/// Declares nothing.
enum SilentJoin: JoinProbeMarker {
    static let name: ToolName = "silent_join"
    static let othersSee: Set<VisibleEffect> = []
}

/// Declares the join.
enum DeclaredJoin: JoinProbeMarker {
    static let name: ToolName = "declared_join"
    static let othersSee: Set<VisibleEffect> = [.joinsConversation]
}

/// A tool that joins the world's room, declaring what its marker says.
enum JoinProbe<Marker: JoinProbeMarker>: CommandTool {
    /// Arguments.
    struct Input: ToolInput {
        /// The account.
        let account: AccountRef?
        /// A label.
        let label: NameText
        /// The shape.
        static var shape: ObjectShape<Input> {
            ObjectShape(Input.init(account:label:), .account(\.account), Field("label", \.label, doc: "A label.", rule: .length(1...16)))
        }
    }

    typealias Outcome = ProbeOutcome

    static var name: ToolName { Marker.name }
    static var title: StaticString { "Join Probe" }
    static var description: ToolDescription { "Joins the test room, for the framework tests." }
    static var scope: ScopeRule<Input> { .readAndSend }
    static var actionClass: ActionClass { .membership }
    static var effect: ToolEffect { .command(.reachesState) }
    static var othersSee: Set<VisibleEffect> { Marker.othersSee }

    /// The join.
    static func plan(_ input: Input, _ context: CommandContext) async throws(ToolError) -> CommandPlan<ProbeOutcome> {
        let room = VisibleRoom(resolvedByGrant: AccessWorld.room)
        return .submit(try context.drafts.prepare(MembershipCommand(room: AccessWorld.room, action: .join(via: []), answersInvitation: false), in: room))
    }

    /// Never reached in these tests.
    static func outcome(of operation: FinishedOperation, _ context: OutcomeContext) async throws(ToolError) -> ProbeOutcome {
        throw .internalFault(FaultReference.logged("the join probe's outcome is not read"))
    }
}
