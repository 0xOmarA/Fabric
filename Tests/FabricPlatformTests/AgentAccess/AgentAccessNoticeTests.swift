import FabricAccount
import FabricCore
import FabricNotify
import FabricPlatform
import FabricRuntime
import FabricStore
import FabricStringsBase
import Testing

/// Agent access's notices as the presenter adds them (agent access 2.7, 4.4 step 3, 4.7; PN 1.7.10; CR-W14-29): each
/// under its own `fab1.a.` identifier and category with no actions, worded by the account's privacy level where it
/// names an account, its click carrying the sheet's URL with the notice's token.
struct AgentAccessNoticeTests {
    /// The base strings.
    private static let renderer = NotificationTextRenderer(resolver: L10nResolver(translations: [:]))
    /// A client key.
    private static let client = ClientKey(sha256Digest: Array(repeating: 7, count: 32))
    /// An account.
    private static let account = try! AccountKey("0123456789abcdef0123456789abcdef")
    /// A token.
    private static let token = try! ActivationToken(bytes: Array(repeating: 0xA5, count: 16))

    /// A signed client's request is titled with its measured name and names the request code; its click carries the
    /// code and the token.
    @Test func requestNoticeNamesTheMeasuredClientAndCode() throws {
        // Arrange
        let notice = AgentAccessNotice.request(AccessRequestNotice(client: Self.client, requester: .named("Claude Code"), code: RequestCode("K7Q-42F")!, token: Self.token))

        // Act
        let request = try #require(PresenterAgentAccessNotices.request(for: notice, privacy: .hidden, renderer: Self.renderer))

        // Assert
        #expect(request.identifier.rawValue == "fab1.a.request." + Self.client.hex)
        #expect(request.category == .agentRequest)
        #expect(request.content.title.contains("Claude Code"))
        #expect(request.content.title.contains("wants to use Fabric"))
        #expect(request.content.body.contains("K7Q-42F"))
        #expect(request.activation.destination == .agentAccess(.request(code: ActivationRequestCode("K7Q-42F")!, token: ActivationBytes(bytes: Self.token.bytes)!)))
    }

    /// An unsigned program's request never uses a name it chose: Fabric's own title, its path as the subtitle.
    @Test func unsignedRequestShowsFabricsWordingAndThePath() throws {
        // Arrange
        let notice = AgentAccessNotice.request(
            AccessRequestNotice(client: Self.client, requester: .unsigned(path: "/Users/me/bin/Claude Code"), code: RequestCode("K7Q-42F")!, token: Self.token))

        // Act
        let request = try #require(PresenterAgentAccessNotices.request(for: notice, privacy: .full, renderer: Self.renderer))

        // Assert
        #expect(request.content.title == "An unsigned program wants to use Fabric")
        #expect(request.content.subtitle == "/Users/me/bin/Claude Code")
    }

    /// The step, attention and send notices are worded in full at `full` and say only "Fabric", "New activity" at
    /// `hidden`; each has its own category and identifier.
    @Test(arguments: [NotificationPrivacy.full, .hidden])
    func accountNoticesFollowThePrivacyLevel(privacy: NotificationPrivacy) throws {
        // Arrange
        let step = try StepID(bytes: Array(repeating: 1, count: 16))
        let notices: [AgentAccessNotice] = [
            .step(AccessStepNotice(step: step, account: Self.account, client: "Claude Code", token: Self.token)),
            .attention(AccessAttentionNotice(account: Self.account, command: try CommandID(bytes: Array(repeating: 2, count: 16)), reason: "uia", client: "Claude Code")),
            .sent(AccessSentNotice(account: Self.account, client: Self.client, clientName: "Claude Code", room: try RoomNid(9), roomName: UserText("Design"))),
        ]

        // Act
        let requests = notices.compactMap { PresenterAgentAccessNotices.request(for: $0, privacy: privacy, renderer: Self.renderer) }

        // Assert
        #expect(requests.map(\.category) == [.agentStep, .agentAttention, .agentSent])
        #expect(requests.map { $0.identifier.rawValue.hasPrefix("fab1.a.") } == [true, true, true])
        switch privacy {
        case .hidden:
            #expect(requests.allSatisfy { $0.content.title == "Fabric" && $0.content.body == "New activity" })
        case .full, .senderOnly:
            #expect(requests[0].content.title.contains("Claude Code"))
            #expect(requests[1].content.body.contains("needs you in Fabric"))
            #expect(requests[2].content.body.contains("sent a message in"))
            #expect(requests[2].content.body.contains("Design"))
        }
    }

    /// None of the four categories has an action, so nothing an agent asked for is allowed from a banner, and their
    /// identifiers are the `fab1.a.` names.
    @Test func agentAccessCategoriesHaveNoActions() {
        // Arrange
        let categories: [NotificationCategory] = [.agentRequest, .agentStep, .agentAttention, .agentSent]

        // Act
        let actions = categories.map { NotificationCategoryTable.actions(of: $0) }
        let names: [String] = categories.map { category in category.rawValue }

        // Assert
        #expect(actions.allSatisfy { $0.isEmpty })
        #expect(names == ["fab1.a.request", "fab1.a.step", "fab1.a.attention", "fab1.a.sent"])
    }

    /// A posted notice reaches the presenter with the account's privacy level applied.
    @Test func postedNoticeReachesThePresenter() async throws {
        // Arrange
        let presenter = AddedNotices()
        let notices = PresenterAgentAccessNotices(presenter: presenter, renderer: Self.renderer) { _ in .hidden }
        let step = try StepID(bytes: Array(repeating: 1, count: 16))

        // Act
        await notices.post(.step(AccessStepNotice(step: step, account: Self.account, client: "Claude Code", token: Self.token)))
        let added = await presenter.added

        // Assert
        #expect(added.map(\.category) == [.agentStep])
        #expect(added.first?.content.body == "New activity")
    }
}

/// A presenter that keeps what it was asked to add.
private actor AddedNotices: NotificationPresenter {
    /// The requests added, in order.
    private(set) var added: [PresenterRequest] = []

    /// Authorised.
    func authorization() async -> PresenterAuthorization { .authorized }

    /// Granted.
    func requestAuthorization() async -> AuthorizationRequestOutcome { .granted }

    /// Nothing delivered.
    func delivered() async throws(PresenterFailure) -> [DeliveredNotification] { [] }

    /// Keeps `request`.
    func add(_ request: PresenterRequest) async throws(PresenterFailure) {
        added.append(request)
    }

    /// Removes nothing.
    func remove(_ identifiers: [NotificationIdentifier]) async {}
}
