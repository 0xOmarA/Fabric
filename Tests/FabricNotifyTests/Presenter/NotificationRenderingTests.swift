import FabricCore
@testable import FabricNotify
import FabricRichText
import FabricStore
import FabricStringsBase
import FabricSync
import FabricVoIP
import Testing

/// PN-T9: every notification text and health text renders a non-empty title and body in every locale, a broken
/// translation falls back to the base string, user content is only ever an argument, and the privacy table's titles
/// hold (PN 1.7.10, 1.8.6; C98, C104).
struct NotificationRenderingTests {
    /// A group room's label.
    static let lounge = RoomLabel(.named(UserText("Lounge")))
    /// A two-member room's label.
    static let direct = RoomLabel(.heroes([UserText("Bob")], others: 0))
    /// A sender.
    static let bob = SenderLabel.name(UserText("Bob"))
    /// A sender whose name is not known yet.
    static let carol = SenderLabel.userId(try! UserId("@carol:example.org"))
    /// The account.
    static let me = AccountLabel(user: try! UserId("@me:example.org"))
    /// The owner of another user's session that carried a message (a bridge).
    static let bridge = SessionOwner(label: .name(UserText("Bridge Bot")), user: try! UserId("@bridge:example.org"))

    /// One text of each case and shape.
    static let texts: [NotificationText] = [
        .message(room: lounge, sender: bob, preview: .text(UserText("hello %1$@ %@ %%"))),
        .message(room: direct, sender: carol, preview: .emote(UserText("waves"))),
        .message(room: RoomLabel(.heroes([UserText("A"), UserText("B")], others: 2)), sender: bob, preview: .media(.image)),
        .message(room: RoomLabel(.empty(formerMembers: [UserText("Z")])), sender: bob, preview: .media(.video)),
        .message(room: RoomLabel(.invitedBy(UserText("Dan"))), sender: bob, preview: .media(.audio)),
        .message(room: RoomLabel(.roomId(try! RoomId("!r:example.org"))), sender: bob, preview: .media(.sticker)),
        .message(room: RoomLabel(.alias(try! RoomAlias("#lounge:example.org"))), sender: bob, preview: .media(.location)),
        .message(room: lounge, sender: bob, preview: .file(SafeFileName(received: "docs/../report.pdf")!)),
        .message(room: lounge, sender: bob, preview: .poll(UserText("Lunch?"))),
        .message(room: lounge, sender: bob, preview: .hidden),
        .messageViaOtherUsersDevice(room: lounge, sender: bob, owner: bridge, preview: .text(UserText("hello"))),
        .messageViaOtherUsersDevice(room: direct, sender: carol, owner: bridge, preview: .hidden), .messageFromUnverifiedDevice(room: lounge, sender: bob),
        .newMessage(room: lounge, sender: bob), .invite(room: lounge, inviter: carol),
        .incomingCall(room: direct, caller: bob, media: .voice), .incomingCall(room: direct, caller: bob, media: .video),
        .callWaiting(room: direct, caller: bob, media: .voice), .missedCall(room: direct, caller: carol, media: .voice),
        .missedCall(room: direct, caller: bob, media: .video), .unsupportedCall(room: lounge, caller: bob),
        .summary(room: lounge, count: SummaryCount(messages: 12, mentions: 2, more: .unfilledGap)), .activity(me),
        .verificationRequest(account: me, requester: .ownDevice(try! DeviceId("PHONE")), supportedMethod: true),
        .verificationRequest(account: me, requester: .user(carol), supportedMethod: true),
        .verificationRequest(account: me, requester: .ownDevice(try! DeviceId("PHONE")), supportedMethod: false),
        .verificationRequest(account: me, requester: .user(carol), supportedMethod: false),
        .responseNotSent(room: lounge, reason: .interactiveAuthRequired), .responseNotSent(room: lounge, reason: .guestsNotAllowed),
        .quarantinedActivity(room: lounge),
    ]

    /// One health text of each case.
    static let healthTexts: [HealthText] = [.agentPaused, .accountPaused(me)]

    /// Translation tables of every kind a shipped locale can be: none (the base language), every key translated with
    /// its placeholders, every key broken by a stray specifier, and every key blank.
    static func tables() -> [String: [String: String]] {
        var translated: [String: String] = [:]
        var broken: [String: String] = [:]
        var blank: [String: String] = [:]
        for key in L10nKey.allCases {
            translated[key.rawValue] = key.base.segments.map { segment in
                switch segment {
                case .literal(let text): "⟦\(text)⟧"
                case .placeholder(let slot): slot.kind == .text ? "%\(slot.position.rawValue)$@" : "%\(slot.position.rawValue)$d"
                }
            }.joined() + "⟦x⟧"
            broken[key.rawValue] = "%s broken"
            blank[key.rawValue] = "   "
        }
        return ["base": [:], "translated": translated, "broken": broken, "blank": blank]
    }

    /// A message from another user's session puts the warning naming the owner's user ID, which no display name can
    /// imitate, above the preview, and alone when the preview is hidden; a message from an unverified device is the
    /// sentence alone (PN 1.7.10, CR-W7-22).
    @Test func bridgedMessageRendersTheWarningLine() {
        // Arrange
        let renderer = NotificationTextRenderer(resolver: L10nResolver(translations: [:]))
        let isolated = "\u{2068}@bridge:example.org\u{2069}"

        // Act
        let full = renderer.render(.messageViaOtherUsersDevice(room: Self.lounge, sender: Self.bob, owner: Self.bridge, preview: .text(UserText("hello"))))
        let senderOnly = renderer.render(.messageViaOtherUsersDevice(room: Self.lounge, sender: Self.bob, owner: Self.bridge, preview: .hidden))
        let unverified = renderer.render(.messageFromUnverifiedDevice(room: Self.lounge, sender: Self.bob))
        let plain = renderer.render(.message(room: Self.lounge, sender: Self.bob, preview: .text(UserText("hello"))))

        // Assert
        #expect(full.body == "Unconfirmed sender, via \(isolated)\n\u{2068}hello\u{2069}")
        #expect(senderOnly.body == "Unconfirmed sender, via \(isolated)")
        #expect(unverified.body == "\u{2068}Bob\u{2069} sent a message from an unverified device")
        #expect(full.title == plain.title)
        #expect(full.subtitle == plain.subtitle)
        #expect(plain.body == "\u{2068}hello\u{2069}")
    }

    /// A guest's Accept the server refused because the room does not allow guests says so in the room's notification
    /// (PN 1.3.7, ES 1.4.7); every other reason keeps the reply's sentence.
    @Test func aGuestsRefusedAcceptIsWordedInItsNotSentNotification() {
        // Arrange
        let renderer = NotificationTextRenderer(resolver: L10nResolver(translations: [:]))

        // Act
        let guest = renderer.render(.responseNotSent(room: Self.lounge, reason: .guestsNotAllowed))
        let reply = renderer.render(.responseNotSent(room: Self.lounge, reason: .failed))

        // Assert
        #expect(guest.body == "This room doesn't allow guests.")
        #expect(guest.title == reply.title)
        #expect(reply.body == "Your reply was not sent. Open Fabric to send it again.")
    }

    /// A verification request whose methods hold none Fabric offers posts in the Ignore-only category with the band's
    /// sentence of [S14] as its body, the name isolated in FSI and PDI like any sender label, at every privacy level but
    /// `hidden`, where it keeps the category (so its placeholder stays "Verification request") and the body is "New
    /// activity"; a request with a supported method keeps the Verify and Ignore category and its own body (DESIGN 3.27.3).
    @Test func requestWithoutSupportedMethodNotifiesWithIgnoreOnly() throws {
        // Arrange
        let renderer = NotificationTextRenderer(resolver: L10nResolver(translations: [:]))
        let words = ProjectionVocabulary(spoiler: "spoiler", hiddenSpoiler: "spoiler, hidden", quote: "quote", codeBlock: "code block", listItem: "list item")
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let builders = NotificationPrivacy.allCases.map { privacy in
            NotificationContentBuilder(account: account, user: Self.me.user, storeTag: try! StoreTag("a1b2c3d4"), privacy: privacy, vocabulary: words)
        }
        let ava = SenderLabel.name(UserText("Ava Chen"))
        let unsupported = NotificationText.verificationRequest(account: Self.me, requester: .user(ava), supportedMethod: false)
        let ownUnsupported = NotificationText.verificationRequest(account: Self.me, requester: .ownDevice(try DeviceId("PHONE")), supportedMethod: false)
        let supported = NotificationText.verificationRequest(account: Self.me, requester: .user(ava), supportedMethod: true)

        // Act
        let posted = try builders.map { builder in
            (builder.privacy, try builder.alert(key: .verificationFlow("t1"), generation: 1, roomNid: nil, text: unsupported))
        }
        let own = try builders[0].alert(key: .verificationFlow("t2"), generation: 1, roomNid: nil, text: ownUnsupported)
        let plain = try builders[0].alert(key: .verificationFlow("t3"), generation: 1, roomNid: nil, text: supported)

        // Assert
        for (privacy, request) in posted {
            #expect(request.category == .verificationRequestUnsupported, "\(privacy)")
            let body = renderer.render(request.text).body
            switch privacy {
            case .full, .senderOnly: #expect(body == "\u{2068}Ava Chen\u{2069} wants to verify, but their device doesn't offer a method Fabric supports.")
            case .hidden: #expect(body == "New activity")
            }
        }
        #expect(own.category == .verificationRequestUnsupported)
        #expect(renderer.render(own.text).body == "Another of your devices wants to verify, but it doesn't offer a method Fabric supports.")
        #expect(plain.category == .verificationRequest)
        #expect(renderer.render(plain.text).body == "\u{2068}Ava Chen\u{2069} wants to verify")
    }

    /// Every case renders a non-empty title and body under every table; broken and blank tables render exactly the
    /// base strings, and the translated table is used.
    @Test func everyNotificationTextRendersInEveryLocale() {
        // Arrange
        let renderers = Self.tables().mapValues { NotificationTextRenderer(resolver: L10nResolver(translations: $0)) }
        let base = NotificationTextRenderer(resolver: L10nResolver(translations: [:]))

        // Act
        let rendered = renderers.mapValues { renderer in
            Self.texts.map(renderer.render) + Self.healthTexts.map(renderer.render)
        }
        let baseline = Self.texts.map(base.render) + Self.healthTexts.map(base.render)

        // Assert
        for (locale, contents) in rendered {
            #expect(contents.allSatisfy { !$0.title.isEmpty && !$0.body.isEmpty }, "\(locale)")
        }
        #expect(rendered["broken"] == baseline)
        #expect(rendered["blank"] == baseline)
        #expect(rendered["translated"]?[12].body.contains("⟦") == true)
        #expect(rendered["translated"]?[12].body != baseline[12].body)
    }

    /// The privacy table's titles: a group room titles with the room and subtitles with the sender, a two-member
    /// room titles with the sender, texts naming no room title "Fabric", and user text arrives isolated and intact.
    @Test func titlesFollowTheRoomShapeAndUserTextIsAnArgument() {
        // Arrange
        let renderer = NotificationTextRenderer(resolver: L10nResolver(translations: [:]))

        // Act
        let group = renderer.render(Self.texts[0])
        let direct = renderer.render(Self.texts[1])
        let activity = renderer.render(.activity(Self.me))
        let health = renderer.render(.accountPaused(Self.me))

        // Assert
        #expect(group.title == "\u{2068}Lounge\u{2069}")
        #expect(group.subtitle == "\u{2068}Bob\u{2069}")
        #expect(group.body == "\u{2068}hello %1$@ %@ %%\u{2069}")
        #expect(direct.title == "\u{2068}@carol:example.org\u{2069}")
        #expect(direct.subtitle == nil)
        #expect(direct.body == "* \u{2068}@carol:example.org\u{2069} \u{2068}waves\u{2069}")
        #expect(activity.title == "Fabric")
        #expect(activity.body == "New activity")
        #expect(health.title == "Fabric")
        #expect(health.body == "Fabric can't deliver new messages for \u{2068}@me:example.org\u{2069}. Open Fabric to fix this.")
    }

    /// The system summary keeps the mention subtotal and incomplete history independent, and honours private previews.
    @Test(arguments: NotificationPrivacy.allCases)
    func catchUpShowsMentionsAndUnfilledHistoryAtVisiblePrivacy(_ privacy: NotificationPrivacy) throws {
        // Arrange
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let roomNid = try RoomNid(7)
        let words = ProjectionVocabulary(spoiler: "spoiler", hiddenSpoiler: "spoiler, hidden", quote: "quote", codeBlock: "code block", listItem: "list item")
        let builder = NotificationContentBuilder(account: account, user: Self.me.user, storeTag: try StoreTag("a1b2c3d4"), privacy: privacy, vocabulary: words)
        let renderer = NotificationTextRenderer(resolver: L10nResolver(translations: [:]))
        let counts = [
            SummaryCount(messages: 8, mentions: 3, more: .unfilledGap),
            SummaryCount(messages: 8, mentions: 1, more: .none),
            SummaryCount(messages: 8, mentions: 0, more: .unfilledGap),
            SummaryCount(messages: 8, mentions: 0, more: .none),
        ]

        // Act
        let requests = try counts.map { try builder.summary(room: Self.lounge, roomNid: roomNid, generation: 1, count: $0) }
        let rendered = requests.map { renderer.render($0.text) }

        // Assert
        #expect(requests.allSatisfy { $0.sound == .none && $0.interruption == .passive })
        switch privacy {
        case .hidden:
            #expect(rendered.allSatisfy { $0.title == "Fabric" && $0.subtitle == nil && $0.body == "New activity" })
        case .full, .senderOnly:
            let headline = "New messages in \u{2068}Lounge\u{2069}: 8"
            #expect(rendered.allSatisfy { $0.title == "\u{2068}Lounge\u{2069}" && $0.subtitle == nil })
            #expect(rendered.map(\.body) == [
                headline + ", including 3 mentions\nMore messages", headline + ", including 1 mention",
                headline + "\nMore messages", headline,
            ])
        }
    }

    /// Account qualifiers distinguish otherwise identical message subtitles at either visible privacy level.
    @Test(arguments: NotificationPrivacy.allCases)
    func messageSubtitlesIdentifyTheAccountWhileHiddenPreviewsStayGeneric(_ privacy: NotificationPrivacy) throws {
        // Arrange
        let renderer = NotificationTextRenderer(resolver: L10nResolver(translations: [:]))
        let other = try UserId("@other:example.org")
        let group = NotificationText.message(room: Self.lounge, sender: Self.bob, preview: .text(UserText("A note")))
        let direct = NotificationText.newMessage(room: Self.direct, sender: Self.bob)

        // Act
        let groupText = group.shown(at: privacy, account: Self.me)
        let directText = direct.shown(at: privacy, account: Self.me)
        let first = renderer.render(groupText, accountForSubtitle: Self.me.user)
        let second = renderer.render(groupText, accountForSubtitle: other)
        let directNotice = renderer.render(directText, accountForSubtitle: Self.me.user)
        let single = renderer.render(groupText)

        // Assert
        #expect(first.body == single.body && first.title == single.title)
        switch privacy {
        case .hidden:
            #expect(first == second && second == directNotice)
            #expect(first.title == "Fabric" && first.subtitle == nil && first.body == "New activity")
        case .full, .senderOnly:
            #expect(first.subtitle == "\u{2068}Bob\u{2069} · \u{2068}@me:example.org\u{2069}")
            #expect(second.subtitle == "\u{2068}Bob\u{2069} · \u{2068}@other:example.org\u{2069}")
            #expect(directNotice.title == "\u{2068}Bob\u{2069}" && directNotice.subtitle == "\u{2068}@me:example.org\u{2069}")
            #expect(single.subtitle == "\u{2068}Bob\u{2069}" && renderer.render(directText).subtitle == nil)
            #expect(first.body == (privacy == .full ? "\u{2068}A note\u{2069}" : "New message"))
        }
    }
}
