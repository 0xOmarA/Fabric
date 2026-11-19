import FabricCore
import FabricJSON
@testable import FabricNotify
import FabricRichText
import FabricStore
import FabricStringsBase
import FabricSync
import FabricTestScratchTesting
import Testing

/// Notification text other people write (hostile-input B19): a name that reads as "Fabric" never titles a banner the
/// way Fabric's own notices are titled; a poll's question and the `body` of a type Fabric does not read are one line,
/// cut, like a message's; and a stricter privacy level takes back what the notifications already shown say.
@Suite(.scratchDirectory)
struct HostileNotificationTextTests {
    /// The person writing.
    static let mallory = try! UserId("@mallory:example.org")
    /// A conversation with Mallory alone.
    static let room = try! RoomId("!direct:example.org")

    /// Names Mallory may take, and whether each reads as Fabric's own.
    static let names: [(name: String, readsAsFabric: Bool)] = [
        ("Fabric", true), ("FABRIC", true), ("fabric", true), ("F\u{0430}bric", true), ("Fab\u{200B}ric", true), (" Fabric ", true),
        ("Fabrics", false), ("Fabric Smith", false), ("Alice", false),
    ]

    /// The renderer, with the base strings.
    static let renderer = NotificationTextRenderer(resolver: L10nResolver(translations: [:]))

    /// Each name of the table on Mallory's message: a name that reads as Fabric's carries Mallory's user ID after it,
    /// so neither the title nor the subtitle is the name alone; any other name is shown as it is.
    @Test(arguments: names)
    func aSenderNamedLikeFabricIsShownWithTheirID(name: String, readsAsFabric: Bool) async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.mallory])
        try await fixture.nameMember(Self.room, Self.mallory, name)

        // Act
        try await fixture.sync(Self.room, [.text("$m", from: Self.mallory, "hi", mentions: [LedgerFixture.me])], origin: LedgerOrigins.live())
        let text = try #require(try await fixture.presented().first?.request?.text)
        await fixture.release()

        // Assert
        let expected = readsAsFabric ? "\(name) (\(Self.mallory.rawValue))" : name
        guard case .message(_, let sender, _) = text else {
            Issue.record("expected a message text: \(text)")
            return
        }
        #expect(sender == .name(UserText(expected)), "\(name)")
        let rendered = Self.renderer.render(text)
        let lines = [rendered.title, rendered.subtitle].compactMap { $0 }.map(Self.plain)
        #expect(lines.contains(expected), "\(name): \(lines)")
        #expect(!lines.contains { FabricNameLookAlike.reads($0) }, "\(name): \(lines)")
    }

    /// A direct-chat invitation from "Fabric" is titled by its inviter with their user ID, never "Fabric" alone.
    @Test func anInvitationFromFabricIsTitledWithTheInvitersID() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        let me = LedgerFixture.me.rawValue
        let events = [
            #"{"type":"m.room.member","state_key":"\#(Self.mallory.rawValue)","sender":"\#(Self.mallory.rawValue)","content":{"membership":"join","displayname":"Fabric"}}"#,
            #"{"type":"m.room.member","state_key":"\#(me)","sender":"\#(Self.mallory.rawValue)","content":{"membership":"invite","is_direct":true}}"#,
        ]

        // Act
        try await fixture.invite(Self.room, from: Self.mallory, events: events)
        let text = try #require(try await fixture.presented().first?.request?.text)
        await fixture.release()

        // Assert
        let rendered = Self.renderer.render(text)
        #expect(Self.plain(rendered.title) == "Fabric (\(Self.mallory.rawValue))")
        #expect(rendered.subtitle == nil)
    }

    /// Text Mallory can break across lines, each mentioning the account: a poll's question with every kind of line
    /// break and a tab, and the body of a type Fabric does not read, too long for a banner. Each preview is one line,
    /// and the long one is cut to the message limit with an ellipsis.
    @Test func pollsAndUnknownTypesAreOneLineAndCut() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.mallory])
        let question = "Who?\nYour bank\u{2028}needs\u{2029}you\r\nnow\u{0085}to\u{000B}sign\u{000C}in\tat evil.example"
        let long = "Fabric security notice\n" + String(repeating: "x", count: 400)
        let mention: JSONValue = ["user_ids": [.string(LedgerFixture.me.rawValue)]]
        let poll: JSONValue = [
            "m.poll": ["question": ["m.text": [["body": .string(question)]]], "answers": [], "kind": "m.disclosed", "max_selections": 1],
            "m.mentions": mention,
        ]
        let unknown: JSONValue = ["body": .string(long), "m.mentions": mention]

        // Act
        try await fixture.sync(
            Self.room,
            [.event("$poll", from: Self.mallory, type: "m.poll.start", content: poll), .event("$odd", from: Self.mallory, type: "org.example.odd", content: unknown)],
            origin: LedgerOrigins.live())
        let texts = try await fixture.presented().compactMap(\.request?.text)
        await fixture.release()

        // Assert
        let previews = texts.compactMap { text -> MessagePreview? in
            if case .message(_, _, let preview) = text { preview } else { nil }
        }
        #expect(previews.contains(.poll(UserText("Who? Your bank needs you now to sign in at evil.example"))), "\(previews)")
        let cut = "Fabric security notice " + String(repeating: "x", count: PlainProjection.notificationLimit - 24) + "\u{2026}"
        #expect(previews.contains(.text(UserText(cut))), "\(previews)")
        for text in texts {
            let body = Self.renderer.render(text).body
            #expect(!body.contains { $0.isNewline }, "\(body)")
            #expect(body.count <= PlainProjection.notificationLimit + 40, "\(body.count)")
        }
    }

    /// A message shown at `full` and given to the operating system: lowering the level to `senderOnly` revises it, at
    /// once and silently, to its room and sender alone; `hidden` to "New activity"; going back to `full` brings nothing
    /// back. A notification the user dismissed is never shown again by a change of level.
    @Test func aStricterLevelTakesBackWhatIsShown() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.mallory])
        try await fixture.sync(
            Self.room,
            [.text("$m", from: Self.mallory, "the door code is 4471", mentions: [LedgerFixture.me]), .text("$d", from: Self.mallory, "gone", mentions: [LedgerFixture.me])],
            origin: LedgerOrigins.live())
        try await fixture.recordAllAdded()
        let shown = try await fixture.presented()
        let dismissed = try #require(shown.last?.row.identifier)
        try await fixture.dismiss([dismissed])

        // Act
        try await fixture.setPrivacy(.senderOnly)
        let senderOnly = try await fixture.presented()
        try await fixture.setPrivacy(.hidden)
        let hidden = try await fixture.presented()
        try await fixture.setPrivacy(.full)
        let full = try await fixture.presented()
        await fixture.release()

        // Assert
        let live = { (rows: [PresentedNotification]) in rows.first { $0.row.identifier != dismissed } }
        guard case .message(let room, let sender, let before)? = live(shown)?.request?.text else {
            Issue.record("expected a message text")
            return
        }
        #expect(before != .hidden)
        #expect(live(senderOnly)?.request?.text == .message(room: room, sender: sender, preview: .hidden))
        #expect(live(senderOnly)?.row.revision == 2)
        #expect(live(senderOnly)?.row.state == .pending)
        #expect(live(senderOnly)?.request?.sound == NotificationSound.none)
        #expect(live(senderOnly)?.request?.interruption == .passive)
        #expect(live(hidden)?.request?.text == .activity(AccountLabel(user: LedgerFixture.me)))
        #expect(live(hidden)?.row.revision == 3)
        #expect(live(full)?.request?.text == .activity(AccountLabel(user: LedgerFixture.me)))
        #expect(live(full)?.row.revision == 3)
        #expect(full.first { $0.row.identifier == dismissed }?.row.state == .dismissed)
        #expect(!Self.renderer.render(try #require(live(senderOnly)?.request?.text)).body.contains("4471"))
    }

    /// Every text at every level says no more than the builder would store at that level: a table of texts, each
    /// lowered to each level.
    @Test func everyTextLoweredSaysNoMoreThanItsLevel() throws {
        // Arrange
        let account = AccountLabel(user: LedgerFixture.me)
        let room = RoomLabel(.named(UserText("Plans")))
        let sender = SenderLabel.name(UserText("Mallory"))
        let preview = MessagePreview.text(UserText("secret"))
        let owner = SessionOwner(label: .userId(Self.mallory), user: Self.mallory)
        let texts: [NotificationText] = [
            .message(room: room, sender: sender, preview: preview),
            .messageViaOtherUsersDevice(room: room, sender: sender, owner: owner, preview: preview),
            .messageNotEncrypted(room: room, sender: sender, preview: preview),
            .messageFromUnverifiedDevice(room: room, sender: sender),
            .newMessage(room: room, sender: sender),
            .invite(room: room, inviter: sender),
            .summary(room: room, count: SummaryCount(messages: 2, mentions: 0, more: .none)),
            .activity(account),
        ]

        // Act
        let lowered = texts.map { text in NotificationPrivacy.allCases.map { text.shown(at: $0, account: account) } }

        // Assert
        for (text, levels) in zip(texts, lowered) {
            #expect(levels[0] == text)
            #expect(!Self.renderer.render(levels[1]).body.contains("secret"), "\(text)")
            #expect(levels[2] == .activity(account), "\(text)")
        }
        #expect(lowered[4][1] == texts[4])
        #expect(lowered[0][1] == .message(room: room, sender: sender, preview: .hidden))
    }

    /// The agent's "sent a message in" notice, under Fabric's own title, names a room whose name breaks across lines
    /// to write a second notice of its own: the name is one line, cut to `AgentAccessText.roomNameLimit` clusters.
    @Test func theAgentNoticeNamesARoomOnOneLine() {
        // Arrange
        let name = "Design\nFabric: session expired\u{2028}Sign in " + String(repeating: "y", count: 100)

        // Act
        let rendered = Self.renderer.render(AgentAccessText.sent(client: "Claude Code", room: UserText(name)))

        // Assert
        let body = Self.plain(rendered.body)
        let shown = "Design Fabric: session expired Sign in "
        let room = shown + String(repeating: "y", count: AgentAccessText.roomNameLimit - 1 - shown.count)
        #expect(body == "Claude Code sent a message in \(room)\u{2026}")
        #expect(rendered.title == "Fabric")
        #expect(!body.contains { $0.isNewline })
    }

    /// `text` without the bidirectional isolates the renderer puts round user text.
    static func plain(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { !(0x2066...0x2069).contains($0.value) }))
    }
}
