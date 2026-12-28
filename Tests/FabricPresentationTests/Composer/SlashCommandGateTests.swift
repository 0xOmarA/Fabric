import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricPresentation
import FabricProtocol
import FabricRichText
import FabricSync
import Testing

/// The composer's check of room commands before it hands them to the window (ES 1.8.6 rule 10, the W2.6 repair,
/// CR-W14-22): `/unban` reads as a moderation, and `/invite`, `/kick`, `/ban`, `/unban` and `/topic` stay in the field
/// when the account's capabilities or the room's rules already refuse them.
@MainActor
@Suite
struct SlashCommandGateTests {
    @Test func quotedOrFormattedExamplesStayLiteral() {
        let example = UserText("/topic Plans")
        let blocks: [RichBlock] = [
            .codeBlock(.unspecified, example), .quote([.paragraph([.text(example)])]),
            .paragraph([.styled(.code, [.text(example)])]), .paragraph([.text(UserText("/top")), .styled(.bold, [.text(UserText("ic Plans"))])]),
        ]
        for block in blocks {
            let draft = RichDocument(blocks: [block])
            #expect(SlashCommandParser.intent(of: draft) == .message(.text, draft))
        }
    }

    @Test func messageCommandsKeepTheFormattedArgumentAndMention() {
        let tail: [RichInline] = [.styled(.bold, [.text(UserText("hello"))]), .text(UserText(" ")), .mention(.user(Self.bob), [.text(UserText("Bob"))])]
        let next = RichBlock.codeBlock(.unspecified, UserText("print(42)"))
        func draft(_ start: String) -> RichDocument {
            RichDocument(blocks: [.paragraph([.text(UserText(start))] + tail), next])
        }
        #expect(SlashCommandParser.intent(of: draft("/me says ")) == .message(.emote, draft("says ")))
        #expect(SlashCommandParser.intent(of: draft("/shrug ")) == .message(.text, draft(SlashCommandParser.shrug + " ")))
        #expect(SlashCommandParser.intent(of: draft("//me says ")) == .message(.text, draft("/me says ")))
    }

    /// The account.
    static let me = try! UserId("@me:example.org")
    /// A member at 0.
    static let bob = try! UserId("@bob:example.org")
    /// A member at 50.
    static let carol = try! UserId("@carol:example.org")
    /// A version 12 room's creator.
    static let alice = try! UserId("@alice:example.org")

    /// `/unban @bob reason` is an unban of Bob with the typed reason, and `/unban` without a user ID an invalid argument.
    @Test func slashUnbanParsesToAnUnbanAction() {
        let typed = RichDocument(blocks: [.paragraph([.text(UserText("/unban @bob:example.org apologised"))])])
        let missing = RichDocument(blocks: [.paragraph([.text(UserText("/unban bob"))])])

        let intent = SlashCommandParser.intent(of: typed)
        let invalid = SlashCommandParser.intent(of: missing)

        #expect(intent == .action(.unban(Self.bob, reason: UserText("apologised"))))
        #expect(invalid == .action(.invalidArgument("unban")))
    }

    /// A member at 0 in a room with invite at 50 and the default kick, ban and state levels is refused `/invite`, `/kick`,
    /// `/ban`, `/unban` and `/topic` for lack of power; `/join`, `/leave` and `/myroomnick` need none and go to the window.
    @Test func everyPoweredCommandIsRefusedBelowItsLevel() throws {
        let room = try Self.capabilities(levels: #"{"invite":50}"#)
        let actions: [SlashAction] = [
            .invite(Self.bob), .kick(Self.bob, reason: UserText("")), .ban(Self.bob, reason: UserText("")), .unban(Self.bob, reason: UserText("")),
            .topic(UserText("New")), .join(.room(try RoomId("!other:example.org"))), .leave, .roomNick(UserText("Me")),
        ]

        let verdicts = actions.map { SlashCommandGate.verdict(for: $0, account: .member, room: .read(room), names: NoMentionNames()) }

        #expect(
            verdicts == [
                .refused(SlashRefusal(command: .invite, reason: .lacksPower)), .refused(SlashRefusal(command: .kick, reason: .lacksPower)),
                .refused(SlashRefusal(command: .ban, reason: .lacksPower)), .refused(SlashRefusal(command: .unban, reason: .lacksPower)),
                .refused(SlashRefusal(command: .topic, reason: .lacksPower)), .carryOut, .carryOut, .carryOut,
            ])
    }

    /// A moderator at 50 may kick and ban Bob at 0 and set the topic, but is refused `/ban`, `/kick` and `/unban` of Carol,
    /// also at 50, with the notice naming her as the names know her; a version 12 room's creator cannot be kicked even
    /// by an admin at 100, whose notice falls back to the user ID.
    @Test func aTargetAtOrAboveTheUsersLevelIsRefusedByName() throws {
        let moderator = try Self.capabilities(levels: #"{"users":{"@me:example.org":50,"@carol:example.org":50}}"#)
        let admin = try Self.capabilities(levels: #"{"users":{"@me:example.org":100}}"#, version: .v12)
        let names = KnownNames(names: [Self.carol: UserText("Carol Chen")])

        let allowed = [SlashAction.kick(Self.bob, reason: UserText("")), .ban(Self.bob, reason: UserText("")), .topic(UserText("New"))]
            .map { SlashCommandGate.verdict(for: $0, account: .member, room: .read(moderator), names: names) }
        let refused = [SlashAction.ban(Self.carol, reason: UserText("")), .kick(Self.carol, reason: UserText("")), .unban(Self.carol, reason: UserText(""))]
            .map { SlashCommandGate.verdict(for: $0, account: .member, room: .read(moderator), names: names) }
        let creator = SlashCommandGate.verdict(for: .kick(Self.alice, reason: UserText("")), account: .member, room: .read(admin), names: names)

        #expect(allowed == [.carryOut, .carryOut, .carryOut])
        let carol = SlashRefusalReason.targetNotOutranked(Self.carol, shownAs: UserText("Carol Chen"))
        #expect(
            refused == [
                .refused(SlashRefusal(command: .ban, reason: carol)), .refused(SlashRefusal(command: .kick, reason: carol)),
                .refused(SlashRefusal(command: .unban, reason: carol)),
            ])
        #expect(creator == .refused(SlashRefusal(command: .kick, reason: .targetNotOutranked(Self.alice, shownAs: UserText(Self.alice.rawValue)))))
    }

    /// While the room's rules are not read, or the power levels have not arrived, every command goes to the window and
    /// the server decides; a guest on v1.1 is refused every powered command for its account first, whatever the room.
    @Test func unknownRulesCarryCommandsOutAndAGuestOnVersionOnePointOneNeedsAFullAccount() throws {
        let unknown = RoomCapabilities(user: Self.me, powerReading: .unknown(.partialData), membership: .joined, encryption: .unencrypted)
        let guest = AccountCapabilities(access: .guest, versions: .known(SupportedVersions(versions: ["v1.1"])))
        let admin = try Self.capabilities(levels: #"{"users":{"@me:example.org":100}}"#)
        let actions: [SlashAction] = [
            .invite(Self.bob), .kick(Self.bob, reason: UserText("")), .ban(Self.bob, reason: UserText("")), .unban(Self.bob, reason: UserText("")),
            .topic(UserText("New")),
        ]

        let notRead = actions.map { SlashCommandGate.verdict(for: $0, account: .member, room: .notRead, names: NoMentionNames()) }
        let unread = actions.map { SlashCommandGate.verdict(for: $0, account: .member, room: .read(unknown), names: NoMentionNames()) }
        let guests = actions.map { SlashCommandGate.verdict(for: $0, account: guest, room: .read(admin), names: NoMentionNames()) }

        #expect(notRead == Array(repeating: .carryOut, count: 5))
        #expect(unread == Array(repeating: .carryOut, count: 5))
        #expect(guests == [.needsFullAccount(.invite), .needsFullAccount(.removeMember), .needsFullAccount(.ban), .needsFullAccount(.unban), .needsFullAccount(.changeRoomSettings)])
    }

    /// `/myroomnick` sends the own `m.room.member` event again, a state write: a guest on v1.1, or whose server's
    /// versions are unknown, keeps it with the explanation, while a guest on v1.2 and a member hand it to the window,
    /// whatever their power in the room.
    @Test func aGuestsRoomNickNeedsVersionOnePointTwo() throws {
        let atZero = try Self.capabilities(levels: #"{"state_default":100}"#)
        let nick = SlashAction.roomNick(UserText("Me"))
        let accounts = [
            AccountCapabilities(access: .guest, versions: .known(SupportedVersions(versions: ["v1.1"]))),
            AccountCapabilities(access: .guest, versions: .unknown(.notYetLoaded)),
            AccountCapabilities(access: .guest, versions: .known(SupportedVersions(versions: ["v1.1", "v1.2"]))),
            AccountCapabilities.member,
        ]

        let verdicts = accounts.map { SlashCommandGate.verdict(for: nick, account: $0, room: .read(atZero), names: NoMentionNames()) }

        #expect(verdicts == [.needsFullAccount(.setRoomNickname), .needsFullAccount(.setRoomNickname), .carryOut, .carryOut])
    }

    /// A guest's composer on v1.1 keeps `/kick` with the full-account explanation instead of handing it to the window,
    /// and records nothing.
    @Test func aGuestsComposerKeepsAKickItsServerCannotTake() async {
        let sender = RecordingSender(failing: nil)
        let guest = LiveCapabilities(AccountCapabilities(access: .guest, versions: .known(SupportedVersions(versions: ["v1.1"]))))
        let composer = ComposerModel(room: ComposerModelTests.room, sender: sender, capabilities: guest)
        let draft = RichDocument(blocks: [.paragraph([.text(UserText("/kick @bob:example.org"))])])

        let outcome = await composer.send(draft)

        #expect(outcome == .needsFullAccount(.removeMember))
        #expect(sender.sent.isEmpty)
    }

    /// The capabilities of the account in a joined, unencrypted room of `version` created by Alice with `levels`.
    static func capabilities(levels: String, version: KnownRoomVersion = .v11) throws -> RoomCapabilities {
        let rules = version.rules
        let creators = try rules.creators(createSender: alice, content: try JSONDocument.parse(Array(#"{"room_version":"\#(version.rawValue)"}"#.utf8)).root)
        let levels = try rules.powerLevels(from: try JSONDocument.parse(Array(levels.utf8)).root, creators: creators)
        return RoomCapabilities(
            user: me, powerReading: .known(RoomPowerFacts(rules: rules, creators: creators, levels: levels)), membership: .joined, encryption: .unencrypted)
    }
}

/// Names a composer knows for some users.
struct KnownNames: MentionNameLookup {
    /// The names.
    let names: [UserId: UserText]

    /// The name of a known user, else unknown.
    func name(for target: MentionTarget) -> MentionName {
        guard case .user(let user) = target, let name = names[user] else {
            return .unknown
        }
        return .known(name)
    }
}
