package import FabricAgentAccess
package import FabricCore
package import FabricMCP

/// `fixture_tally {}` (agent access 7, 7.9, 4.10): reads the test-only account-wide model `FixtureRoomTally` through
/// `AccountReads.read`, so the seam's account-wide read path, with the grant's room filter applied inside the model's
/// read, runs end to end before a real tool reads a model. It reads conversations, so its effect is `reads` and the
/// fixture listing holds a read-only, open-world tool whose derived hints AA-G1 checks (5.7).
enum FixtureTally: QueryTool {
    /// The account.
    struct Input: ToolInput {
        /// The account; optional with one granted account.
        let account: AccountRef?

        /// The shape.
        static let shape = ObjectShape(Input.init(account:), .account(\.account))
    }

    /// The rooms the grant shows with their unread messages.
    struct Output: ToolOutput {
        /// The rooms, in the room list's order.
        let conversations: [FixtureTalliedRoom]

        /// The shape.
        static let shape = ObjectShape(
            Output.init(conversations:), Field("conversations", \.conversations, doc: "Each conversation the account can see, with its unread messages."))
    }

    /// The wire name.
    static let name: ToolName = "fixture_tally"
    /// The title.
    static let title: StaticString = "Fixture Tally"
    /// What the model reads.
    static let description: ToolDescription = "Test fixture: counts the unread messages of each conversation the account can see."
    /// Read Only.
    static let scope = ScopeRule<Input>.read
    /// Reads conversations.
    static let effect = ToolEffect.reads

    /// The model's rooms for the resolved account.
    static func run(_ input: Input, _ context: QueryContext) async throws(ToolError) -> Output {
        let tally = try await context.account().read(FixtureRoomTally.self)
        do {
            return Output(conversations: try await tally.rooms())
        } catch {
            throw ToolError(store: error)
        }
    }
}

/// One room of `fixture_tally`'s answer.
package struct FixtureTalliedRoom: ToolOutput, Hashable {
    /// The room.
    package let conversation: RoomId
    /// Its room-total unread messages, absent until Fabric has counted them.
    package let unread: Int64?

    /// A room and its count.
    package init(conversation: RoomId, unread: Int64?) {
        self.conversation = conversation
        self.unread = unread
    }

    /// The shape.
    package static let shape = ObjectShape(
        FixtureTalliedRoom.init(conversation:unread:), Field("conversation", \.conversation, doc: "The conversation."),
        Field("unread", \.unread, doc: "Its unread messages, absent until Fabric has counted them."))
}
