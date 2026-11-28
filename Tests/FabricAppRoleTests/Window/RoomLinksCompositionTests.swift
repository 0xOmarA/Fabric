import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricStrings
import FabricPresentation
import FabricRichText
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTextLayout
import FabricUI
import Foundation
import FabricTestTime
import Testing

/// Links through the production window (ES 1.8.2, spec appendices "URIs" and "Routing"): Copy Link writes the one
/// permalink writer's encoded link with the room's `via` servers; every room and event link, clicked, activated as a pill
/// or opened from outside Fabric, goes through the one membership-aware path that asks before joining and joins through
/// the link's `via`; `action=chat` reuses or offers a direct chat.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RoomLinksCompositionTests {
    /// A version 3 event ID holds `/`: Copy Link encodes it, so the pasted link reads back as the whole event of the room,
    /// routed through the room's server.
    @Test func copyLinkPercentEncodesASlashInAV3EventId() async throws {
        // Arrange
        let event = try EventId("$acR1l0raoZnm60CBwAVgqbZqoO/mYU81xysh1u7XcJk")
        let room = try RoomId("!room0:fabric.test")
        let open = try await OpenWindow.launch(rooms: 1, extra: [SceneMessage.text(event.rawValue, in: room, body: "a v3 event", at: 1_700_000_100_000)])
        try await open.showRoomWithRows(room)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("fabric-test-\(UUID().uuidString)"))
        open.window.pane.pasteboard = pasteboard
        let row = try #require(open.window.timeline.displayed.first { Self.isMessage($0, event) })

        // Act
        open.window.pane.perform(.copyLink, on: row, in: open.timelineKey)
        await open.scene.settle { pasteboard.string(forType: .string) != nil }
        let pasted = pasteboard.string(forType: .string) ?? ""
        pasteboard.releaseGlobally()
        await open.close()

        // Assert
        let afterSigil = pasted.split(separator: "$", maxSplits: 1).dropFirst().first.map(String.init) ?? ""
        #expect(pasted.contains("%2F"))
        #expect(!afterSigil.contains("/"))
        #expect(MentionTarget.fromLink(pasted) == .event(.id(room), event, via: [try ServerName("fabric.test")]))
    }

    /// A room whose ID names no server (a version 12 room) is linked with `via`: the server of its PL100 member first,
    /// then the most populous ones, at most three, in the appendix's order.
    @Test func copyLinkCarriesViaForARoomWithoutAnAlias() async throws {
        // Arrange
        let room = try RoomId("!OpaqueVersion12RoomIdentifier")
        let message = "$opaque-message:fabric.test"
        let messageEvent = try EventId(message)
        let members = try ["@admin:a.example", "@b1:b.example", "@b2:b.example", "@b3:b.example"].map { try UserId($0) }
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            let levels = SceneState(type: "m.room.power_levels", content: #"{"users":{"@admin:a.example":100}}"#)
            try await scene.join([SceneRoom(room: room, name: "Opaque", others: members, state: [levels])], in: account.key)
            try await scene.sync([SceneMessage.text(message, in: room, body: "hello", at: 1_700_000_100_000)], in: account.key)
        }
        try await open.showRoomWithRows(room)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("fabric-test-\(UUID().uuidString)"))
        open.window.pane.pasteboard = pasteboard
        let row = try #require(open.window.timeline.displayed.first { Self.isMessage($0, messageEvent) })

        // Act
        open.window.pane.perform(.copyLink, on: row, in: open.timelineKey)
        await open.scene.settle { pasteboard.string(forType: .string) != nil }
        let pasted = pasteboard.string(forType: .string) ?? ""
        pasteboard.releaseGlobally()
        await open.close()

        // Assert
        #expect(pasted == "https://matrix.to/#/!OpaqueVersion12RoomIdentifier/$opaque-message:fabric.test?via=a.example&via=b.example&via=fabric.test")
    }

    /// A link to a room the account is not in, by matrix.to and by `matrix:` URI, opens the room's preview with no
    /// question (DESIGN.md 3.15.4) and joins nothing; the preview's Join queues the join, sent to `POST /join/{roomId}`
    /// with the link's server as `via` (the server advertises v1.15, `JoinRouting`) and applied to the store once the
    /// server answered, and the window shows the room. The process runs on the scene's clock, which the test never
    /// advances, so no sync, retry or backoff runs on its own.
    @Test func unjoinedRoomLinkOpensItsPreviewThenJoinsThroughItsViaAndShowsTheRoom() async throws {
        // Arrange
        let room = try RoomId("!elsewhere:a.example")
        let joinPath = "/_matrix/client/v3/join/!elsewhere:a.example"
        let clock = ManualTimeSource()
        let open = try await OpenWindow.launch(rooms: 1, time: clock, syncJitter: .none) { scene, account in
            scene.transport.answer(.post, joinPath, status: 200, body: #"{"room_id":"!elsewhere:a.example"}"#)
            scene.transport.answer(
                .get, "/_matrix/client/v1/room_summary/!elsewhere:a.example", status: 200,
                body: #"{"room_id":"!elsewhere:a.example","name":"Elsewhere","num_joined_members":4,"world_readable":false,"guest_can_join":false,"join_rule":"public"}"#)
            try await scene.recordFacts(versions: ["v1.15"], of: account.key)
        }
        await open.waitUntilOwned()
        open.window.pane.navigate(DestinationParser.resolve("https://matrix.to/#/!elsewhere:a.example?via=b.example", in: open.account.key))
        await open.scene.settle { open.window.statistics.linkLookUpQuestions == 1 && Self.preview(in: open)?.actionButton.isHidden == false }
        let intentsAfterPreview = try await open.scene.intentKinds(of: open.account.key)
        let joinsAfterPreview = open.scene.transport.count(.post, joinPath)
        open.window.pane.navigate(DestinationParser.resolve("matrix:roomid/elsewhere:a.example?via=b.example", in: open.account.key))
        await open.scene.settle {
            open.window.statistics.linkLookUpQuestions == 2 && open.scene.transport.count(.get, "/_matrix/client/v1/room_summary/!elsewhere:a.example") == 2
                && Self.preview(in: open)?.actionButton.isHidden == false
        }
        let preview = Self.preview(in: open)
        let agreed = LinkMark(open)

        // Act
        preview?.actionButton.performClick(nil)
        await open.scene.settle { open.session.shownRoom == room || open.scene.prompts.informations.count > agreed.notices }
        let shown = open.session.shownRoom
        let joins = open.scene.transport.requests(.post, joinPath)
        await open.close()

        // Assert
        #expect(open.scene.prompts.confirmations.map(\.message) == Array(repeating: "This link points to a conversation on b.example that you are not in. Look it up?", count: 2))
        #expect(preview?.shownLines.first == "Elsewhere")
        #expect(!intentsAfterPreview.contains("sync.membership"))
        #expect(joinsAfterPreview == 0)
        #expect(joins.map { $0.query.filter { $0.name == "via" }.map(\.value) } == [["b.example"]])
        #expect(shown == room)
        #expect(open.scene.milestones.milestones.dropFirst(agreed.milestones).contains(.navigated(.room(open.account.key, room))))
    }

    /// The preview's Join keeps the preview and its room while the server has not answered (DESIGN.md 3.21.1): the
    /// footer shows Joining… in place of a usable Join, and the window shows neither another conversation nor a notice.
    @Test func previewJoinKeepsThePreviewWhileTheServerHasNotAnswered() async throws {
        // Arrange
        let open = try await Self.previewOfElsewhere(joinAnswer: nil)
        let preview = Self.preview(in: open)
        let mark = LinkMark(open)

        // Act
        preview?.actionButton.performClick(nil)
        await open.scene.settle { open.scene.transport.count(.post, Self.elsewhereJoin) == 1 }
        let shownPreview = Self.preview(in: open)
        let attempt = preview?.attempt
        let usable = preview?.actionButton.isEnabled
        let shown = open.session.shownRoom
        await open.close()

        // Assert
        #expect(shownPreview === preview)
        #expect(attempt == .joining)
        #expect(usable == false)
        #expect(shown != (try RoomId("!elsewhere:a.example")))
        #expect(open.scene.prompts.informations.count == mark.notices)
    }

    /// A join the room's rules refuse is said under the attempted Join in the same preview (DESIGN.md 3.21.2), with no
    /// Try Again, since the same request would be refused again, and no notice over another conversation.
    @Test func previewJoinRefusalStaysInThePreviewWithoutTryAgain() async throws {
        // Arrange
        let open = try await Self.previewOfElsewhere(joinAnswer: (403, #"{"errcode":"M_FORBIDDEN","error":"You are not invited to this room."}"#))
        let preview = Self.preview(in: open)
        let mark = LinkMark(open)

        // Act
        preview?.actionButton.performClick(nil)
        await open.scene.settle {
            if case .refused? = preview?.attempt { true } else { open.scene.prompts.informations.count > mark.notices }
        }
        let shownPreview = Self.preview(in: open)
        let attempt = preview?.attempt
        let retry = preview?.actionButton.isHidden == false
        await open.close()

        // Assert
        #expect(shownPreview === preview)
        #expect(attempt == .refused(RoomAdminCopy.failure(.connection(.refused(.forbidden))), retry: false))
        #expect(!retry)
        #expect(open.scene.prompts.informations.count == mark.notices)
    }

    /// A join the server refuses because the account reached a limit (`M_USER_LIMIT_EXCEEDED`) says so under the
    /// attempted Join, naming the account's server, with no Try Again, which would be refused again (DESIGN 3.21.3;
    /// C-303: a general refusal with Try Again). Fails if the general sentence or "your server" shows or Try Again is
    /// offered.
    @Test func previewJoinRefusedForAnAccountLimitNamesTheServerWithoutTryAgain() async throws {
        // Arrange
        let open = try await Self.previewOfElsewhere(joinAnswer: (403, #"{"errcode":"M_USER_LIMIT_EXCEEDED","error":"Too many rooms.","can_upgrade":false}"#))
        let preview = Self.preview(in: open)

        // Act
        preview?.actionButton.performClick(nil)
        await open.scene.settle {
            if case .refused? = preview?.attempt { true } else { false }
        }
        let attempt = preview?.attempt
        let retry = preview?.actionButton.isHidden == false
        let server = open.account.userId.server.rawValue
        await open.close()

        // Assert
        #expect(attempt == .refused("You've reached a limit on \(server).", retry: false), "\(String(describing: attempt))")
        #expect(!retry)
    }

    /// A join refused for an account limit the server says can be raised (`can_upgrade: true`) adds "This limit can be
    /// raised." under Join: the queued join keeps the limit's facts with its refusal (DESIGN 3.21.3; C-303). Fails if the
    /// second sentence is missing.
    @Test func previewJoinRefusedForARaisableLimitSaysItCanBeRaised() async throws {
        // Arrange
        let open = try await Self.previewOfElsewhere(joinAnswer: (403, #"{"errcode":"M_USER_LIMIT_EXCEEDED","error":"Too many rooms.","can_upgrade":true}"#))
        let preview = Self.preview(in: open)

        // Act
        preview?.actionButton.performClick(nil)
        await open.scene.settle {
            if case .refused? = preview?.attempt { true } else { false }
        }
        let attempt = preview?.attempt
        let server = open.account.userId.server.rawValue
        await open.close()

        // Assert
        #expect(attempt == .refused("You've reached a limit on \(server). This limit can be raised.", retry: false), "\(String(describing: attempt))")
    }

    /// A join refused for an account limit with an http(s) page offers Learn More under Join, which opens that page,
    /// and no Try Again (DESIGN 3.21.3; C-303). Fails if Learn More is missing, opens another page, or Try Again shows.
    @Test func previewJoinRefusedForALimitWithAPageOffersLearnMore() async throws {
        // Arrange
        let open = try await Self.previewOfElsewhere(
            joinAnswer: (403, Self.limitWithPageAnswer))
        let preview = Self.preview(in: open)
        var opened: [URL] = []
        preview?.openPage = { opened.append($0) }

        // Act
        preview?.actionButton.performClick(nil)
        await open.scene.settle {
            switch preview?.attempt {
            case .refused?, .refusedForLimit?: true
            default: false
            }
        }
        let learnMore = preview.map { Self.buttons(in: $0.view) }?.first { $0.title == FormsCopy.learnMore }
        learnMore?.performClick(nil)
        let retry = preview?.actionButton.isHidden == false
        await open.close()

        // Assert
        #expect(learnMore != nil && opened == [URL(string: "https://a.example/limits")!], "\(opened)")
        #expect(!retry)
    }

    /// A join refused for an account limit with its page.
    static let limitWithPageAnswer = #"{"errcode":"M_USER_LIMIT_EXCEEDED","error":"Too many rooms.","can_upgrade":false,"info_uri":"https://a.example/limits"}"#

    /// The join path of the previewed room.
    static let elsewhereJoin = "/_matrix/client/v3/join/!elsewhere:a.example"

    /// A window showing the preview of `!elsewhere:a.example`, its Join offered, whose server answers the join with
    /// `joinAnswer` (status and body), or holds it unanswered when nil. The scene's clock is never advanced.
    static func previewOfElsewhere(joinAnswer: (Int, String)?) async throws -> OpenWindow {
        let open = try await OpenWindow.launch(rooms: 1, time: ManualTimeSource(), syncJitter: .none) { scene, account in
            if let (status, body) = joinAnswer {
                scene.transport.answer(.post, Self.elsewhereJoin, status: status, body: body)
                // After a refusal the app reads the account's membership back before it says so: not a member.
                scene.transport.answer(
                    .get, "/_matrix/client/v3/rooms/!elsewhere:a.example/state/m.room.member/\(account.userId.rawValue)", status: 404,
                    body: #"{"errcode":"M_NOT_FOUND","error":"not a member"}"#)
            }
            scene.transport.answer(
                .get, "/_matrix/client/v1/room_summary/!elsewhere:a.example", status: 200,
                body: #"{"room_id":"!elsewhere:a.example","name":"Elsewhere","num_joined_members":4,"world_readable":false,"guest_can_join":false,"join_rule":"public"}"#)
            try await scene.recordFacts(versions: ["v1.15"], of: account.key)
        }
        await open.waitUntilOwned()
        open.scene.prompts.confirmation = .confirmed
        open.window.pane.navigate(DestinationParser.resolve("https://matrix.to/#/!elsewhere:a.example?via=a.example", in: open.account.key))
        await open.scene.settle { Self.preview(in: open)?.actionButton.isHidden == false }
        return open
    }

    /// A permalink to an event of a room the account is not in keeps its `via`: the question comes first, the join it
    /// queues is sent through the link's servers in the link's order (as `via`, the server advertising v1.12), and once the store records the join the window
    /// shows the room's timeline anchored on the linked event rather than at its live end. On the scene's clock, never
    /// advanced, the wait ends when the window's join ended, either way.
    @Test func unjoinedEventLinkJoinsThroughItsViaAndOpensAroundTheEvent() async throws {
        // Arrange
        let room = try RoomId("!elsewhere:a.example")
        let event = try EventId("$ev:a.example")
        let joinPath = "/_matrix/client/v3/join/!elsewhere:a.example"
        let clock = ManualTimeSource()
        let open = try await OpenWindow.launch(rooms: 1, time: clock, syncJitter: .none) { scene, account in
            scene.transport.answer(.post, joinPath, status: 200, body: #"{"room_id":"!elsewhere:a.example"}"#)
            try await scene.recordFacts(versions: ["v1.12"], of: account.key)
        }
        await open.waitUntilOwned()
        open.scene.prompts.confirmation = .confirmed
        let mark = LinkMark(open)

        // Act
        open.window.pane.navigate(DestinationParser.resolve("https://matrix.to/#/!elsewhere:a.example/$ev:a.example?via=c.example&via=b.example", in: open.account.key))
        await Self.settleJoin(open, of: room, since: mark)
        let shown = open.session.shownRoom
        let anchor = Self.shownAnchor(open)
        let answers = open.window.statistics.linkJoinAnswers
        let joins = open.scene.transport.requests(.post, joinPath)
        await open.close()

        // Assert
        #expect(open.scene.prompts.confirmations.map(\.confirmTitle) == [AppCopy.joinConfirm])
        #expect(answers == [.agreed(.joined)])
        #expect(joins.map { $0.query.filter { $0.name == "via" }.map(\.value) } == [["c.example", "b.example"]])
        #expect(shown == room)
        #expect(anchor == .around(event))
        #expect(open.scene.milestones.milestones.dropFirst(mark.milestones).contains(.navigated(.event(open.account.key, room, event))))
    }

    /// A link to a joined room opens it without a question, and a permalink into it opens around its event.
    @Test func roomIdLinkToJoinedRoomOpensWithoutQuestion() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 1)
        let event = try EventId("$m1-0:fabric.test")

        let first = LinkMark(open)

        // Act
        open.window.pane.navigate(DestinationParser.resolve("matrix:roomid/room1:fabric.test?via=fabric.test", in: open.account.key))
        await Self.settle(open, since: first, expecting: .room(open.account.key, open.rooms[1])) { open.session.shownRoom == open.rooms[1] }
        let shownByRoomLink = open.session.shownRoom
        let second = LinkMark(open)
        open.window.pane.navigate(DestinationParser.resolve("https://matrix.to/#/!room1:fabric.test/$m1-0:fabric.test?via=fabric.test", in: open.account.key))
        await Self.settle(open, since: second, expecting: .event(open.account.key, open.rooms[1], event)) {
            open.scene.milestones.milestones.contains(.eventShown(room: open.rooms[1], event: event))
        }
        await open.close()

        // Assert
        #expect(shownByRoomLink == open.rooms[1])
        #expect(open.scene.milestones.milestones.contains(.navigated(.event(open.account.key, open.rooms[1], event))))
        #expect(open.scene.prompts.confirmations.isEmpty)
    }

    /// An `action=join` link to a room the account is invited to shows the invite and asks 'Join "Invited"?' over it
    /// (DESIGN 3.15.5), naming the room by its name; Cancel joins nothing.
    @Test func invitedRoomLinkShowsTheInviteWithoutJoining() async throws {
        // Arrange
        let invited = try RoomId("!invited:fabric.test")
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await scene.invite(to: invited, name: "Invited", in: account.key)
        }

        let mark = LinkMark(open)
        open.scene.prompts.confirmation = .cancelled

        // Act
        open.window.pane.navigate(DestinationParser.resolve("matrix:roomid/invited:fabric.test?via=fabric.test&action=join", in: open.account.key))
        await Self.settle(open, since: mark, expecting: .room(open.account.key, invited)) { open.session.shownRoom == invited }
        let shown = open.session.shownRoom
        let intents = try await open.scene.intentKinds(of: open.account.key)
        await open.close()

        // Assert
        #expect(shown == invited)
        #expect(open.scene.prompts.confirmations.map(\.message) == [L10n.joinLinkTitle(room: UserText("Invited"))])
        #expect(!intents.contains("sync.membership"))
    }

    /// Pill regions of a message open what they name (`mentions.md`: "navigate the user to the appropriate user or room
    /// information"): a user's profile, a room by alias once the server resolved it, an event of a joined room, and the
    /// preview of a room ID with `via` the account is not in, with no question (DESIGN.md 3.15.4).
    @Test func mentionPillActivationNavigates() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 1)
        open.scene.transport.answer(
            .get, "/_matrix/client/v3/directory/room/#plans:fabric.test", status: 200, body: #"{"room_id":"!room1:fabric.test","servers":["fabric.test"]}"#)
        try await open.showRoomWithRows(open.rooms[0])
        let key = open.timelineKey
        let event = try EventId("$m0-0:fabric.test")
        open.scene.prompts.confirmation = .cancelled

        // Act
        let profileMark = LinkMark(open)
        open.window.pane.open(.mention(.user(AppScene.alice)), in: key)
        await Self.settle(open, since: profileMark, expecting: .profile(open.account.key, AppScene.alice)) {
            open.window.inspector.content == .profile(AppScene.alice)
        }
        let aliasMark = LinkMark(open)
        open.window.pane.open(.mention(.room(.alias(try RoomAlias("#plans:fabric.test")), via: [])), in: key)
        await Self.settle(open, since: aliasMark, expecting: .room(open.account.key, open.rooms[1])) { open.session.shownRoom == open.rooms[1] }
        let shownByAlias = open.session.shownRoom
        let eventMark = LinkMark(open)
        open.window.pane.open(.mention(.event(.id(open.rooms[0]), event, via: [try ServerName("fabric.test")])), in: key)
        await Self.settle(open, since: eventMark, expecting: .event(open.account.key, open.rooms[0], event)) {
            open.scene.milestones.milestones.contains(.eventShown(room: open.rooms[0], event: event))
        }
        open.scene.prompts.answers[JoinLinkCompositionTests.lookUp] = .confirmed
        open.window.pane.open(.mention(.room(.id(try RoomId("!elsewhere:a.example")), via: [try ServerName("b.example")])), in: key)
        await open.scene.settle { Self.preview(in: open) != nil }
        let previewed = Self.preview(in: open) != nil
        await open.close()

        // Assert
        #expect(open.scene.milestones.milestones.contains(.navigated(.profile(open.account.key, AppScene.alice))))
        #expect(shownByAlias == open.rooms[1])
        #expect(open.scene.milestones.milestones.contains(.navigated(.event(open.account.key, open.rooms[0], event))))
        #expect(open.scene.prompts.confirmations.map(\.message) == [JoinLinkCompositionTests.lookUp], "an alias on the account's own server asks nothing")
        #expect(previewed)
    }

    /// The room preview the window shows in its conversation card, if any.
    static func preview(in open: OpenWindow) -> RoomPreviewPageController? {
        open.window.roomPreviewPage
    }

    /// `matrix:u/…?action=chat` with nobody to reuse opens New Message with that person in "To:" as a draft: nothing is
    /// queued and nothing is asked, since the chat is created only by the first message.
    @Test func chatActionOpensTheDraftAndQueuesNothing() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let carol = try UserId("@carol:fabric.test")
        let link = DestinationParser.resolve("matrix:u/carol:fabric.test?action=chat", in: open.account.key)

        // Act
        open.window.pane.navigate(link)
        await open.scene.settle { open.window.newMessage?.pane.people == [carol] && open.window.pane.newConversationComposer != nil }
        let intents = try await open.scene.intentKinds(of: open.account.key)
        await open.close()

        // Assert
        #expect(open.window.inspector.content != .profile(carol))
        #expect(!intents.contains("sync.openDM"))
        #expect(open.scene.prompts.confirmations.isEmpty)
    }

    /// `matrix:u/…?action=chat` with a direct chat already shared with that user (listed in `m.direct`, the two of them
    /// its only members) reuses it, as the spec appendix asks of clients with a form of canonical DMs: the window shows
    /// that room at once, asks nothing and starts no new chat.
    @Test func chatActionReusesTheExistingDirectChatWithoutAsking() async throws {
        // Arrange
        let carol = try UserId("@carol:fabric.test")
        let direct = try RoomId("!carol-direct:fabric.test")
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in
            scene.transport.answer(.get, Self.syncPath, status: 200, body: Self.directChatResponse(direct, with: carol))
        }
        await open.scene.settle { open.session.listModel.content.items.contains { $0.id == direct && $0.directness == .direct } }
        open.scene.prompts.confirmation = .confirmed
        let mark = LinkMark(open)

        // Act
        open.window.pane.navigate(DestinationParser.resolve("matrix:u/carol:fabric.test?action=chat", in: open.account.key))
        await Self.settle(open, since: mark, expecting: .room(open.account.key, direct)) { open.session.shownRoom == direct }
        let shown = open.session.shownRoom
        let intents = try await open.scene.intentKinds(of: open.account.key)
        await open.close()

        // Assert
        #expect(shown == direct)
        #expect(open.scene.prompts.confirmations.isEmpty)
        #expect(open.scene.milestones.milestones.dropFirst(mark.milestones).contains(.navigated(.room(open.account.key, direct))))
        #expect(!intents.contains("sync.openDM"))
    }

    /// A pill of a message whose `matrix:` URI asked for `action=chat` carries the intent when activated: with nobody to
    /// reuse it opens the New Message draft with that person, rather than the profile a plain user pill opens, and queues
    /// nothing.
    @Test func chatPillActivationOpensTheDraft() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        try await open.showRoomWithRows(open.rooms[0])
        let carol = try UserId("@carol:fabric.test")

        // Act
        open.window.pane.open(.mention(.user(carol), action: .chat), in: open.timelineKey)
        await open.scene.settle { open.window.newMessage?.pane.people == [carol] }
        let intents = try await open.scene.intentKinds(of: open.account.key)
        await open.close()

        // Assert
        #expect(open.window.inspector.content != .profile(carol))
        #expect(!intents.contains("sync.openDM"))
        #expect(open.scene.prompts.confirmations.isEmpty)
    }

    /// A `matrix:` URI handed to `application(_:open:)` reaches the production window for the shown account: a user URI
    /// opens the profile.
    @Test func externalMatrixUriNavigatesTheProductionWindow() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let openedBefore = open.composition.queue.statistics.opened

        // Act
        await open.composition.queue.open(urls: open.composition.takeSignInCallbacks(["matrix:u/alice:fabric.test"]))
        let openedByURL = open.composition.queue.statistics.opened - openedBefore
        await open.scene.settle { openedByURL == 0 || open.window.inspector.content == .profile(AppScene.alice) }
        await open.close()

        // Assert
        #expect(openedByURL == 1)
        #expect(open.scene.milestones.milestones.contains(.navigated(.profile(open.account.key, AppScene.alice))))
        #expect(open.composition.queue.statistics.refusedURLs == 0)
    }

    /// No press of a link ends without a word (DESIGN 3.0): a `matrix:` URI Fabric cannot read, opened from another app,
    /// says so on the production window, which comes forward to say it, and opens nothing.
    @Test func anUnreadableMatrixUriFromOutsideIsSaidOnTheWindow() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let navigationsBefore = open.window.statistics.navigations

        // Act
        await open.composition.queue.open(urls: open.composition.takeSignInCallbacks(["matrix:x/not-a-thing"]))
        await open.scene.settle { !open.scene.prompts.informations.isEmpty }
        let said = open.scene.prompts.informations
        let on = open.scene.prompts.informedWindows
        let navigations = open.window.statistics.navigations - navigationsBefore
        await open.close()

        // Assert
        #expect(said == [AppCopy.linkRefused(.unreadable)])
        #expect(on == [open.window.window.map(ObjectIdentifier.init)])
        #expect(navigations == 0)
        #expect(open.composition.queue.statistics.refusedURLs == 1)
    }

    /// A link in the details that Fabric cannot open (a topic's `ftp:` link) says so on the details sheet it was pressed
    /// in, not behind it on the window.
    @Test func anUnopenableLinkInTheDetailsIsSaidOnTheDetailsSheet() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let window = open.window
        try await open.show(open.rooms[0])
        await open.scene.settle { window.headerFacts != nil }
        window.perform(.toggleInspector)
        await open.commandsSettled()
        let sheet = try #require(window.details.sheet)
        let sheetWindow = try #require(window.details.sheetWindow)

        // Act
        sheet.handle(.openLink("ftp://files.example.org/notes.txt"))
        await open.commandsSettled()
        let said = open.scene.prompts.informations
        let on = open.scene.prompts.informedWindows
        let opened = window.statistics.externalLinksOpened
        await open.close()

        // Assert
        #expect(said == [AppCopy.linkRefused(.unreadable)])
        #expect(on == [ObjectIdentifier(sheetWindow)])
        #expect(opened == 0)
    }

    /// A link to a room the account is not in reads as not joined with its `via`, and the production preview model the
    /// account composes (`AccountSurface.makeRoomPreview()`) shows the room from its summary: on a server advertising
    /// v1.14 with `im.nheko.summary`, through MSC3266's unstable path with the link's `via`, never the stable path.
    @Test func unjoinedLinkOpensAComposedPreviewThroughTheSummaryGate() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()
        let room = try RoomId("!elsewhere:a.example")
        let via = [try ServerName("b.example")]
        let unstablePath = "/_matrix/client/unstable/im.nheko.summary/summary/!elsewhere:a.example"
        let stablePath = "/_matrix/client/v1/room_summary/!elsewhere:a.example"
        open.scene.transport.answer(.get, "/_matrix/client/versions", status: 200, body: #"{"versions":["v1.14"],"unstable_features":{"im.nheko.summary":true}}"#)
        let summary = #"{"room_id":"!elsewhere:a.example","name":"Elsewhere","num_joined_members":4,"world_readable":false,"guest_can_join":false,"join_rule":"public"}"#
        open.scene.transport.answer(.get, unstablePath, status: 200, body: summary)
        open.scene.transport.answer(.get, stablePath, status: 200, body: summary)

        // Act
        let state = await open.session.surface.links.state(of: RoomLink(room: .room(room), event: nil, via: via, intent: .open))
        let preview = open.session.surface.makeRoomPreview()
        if case .notJoined(let target, let servers) = state {
            preview.open(.room(target), via: servers)
        }
        await open.scene.settle { Self.hasSettled(preview.state) }
        let shown: UnjoinedRoomPreview? = if case .showing(let shown) = preview.state { shown } else { nil }
        let unstable = open.scene.transport.requests(.get, unstablePath)
        let stableCount = open.scene.transport.count(.get, stablePath)
        await open.close()

        // Assert
        #expect(state == .notJoined(room, via: via))
        #expect(shown?.summary.name == UserText("Elsewhere"))
        #expect(shown?.action == .join)
        #expect(unstable.map { $0.query.filter { $0.name == "via" }.map(\.value) } == [["b.example"]])
        #expect(stableCount == 0)
    }

    /// A link to a room by its address whose lookup the server then refuses keeps the address the person used under the
    /// preview's title, never the room ID the address resolved to, and offers no Try Again for the refusal (C-299: the
    /// failed preview of #refused-room showed '!eHAhp…' as its only identity). Fails if the page names the room by its ID,
    /// leaves the address out, or offers Try Again.
    @Test func aRefusedPreviewOfAnAddressKeepsTheAddress() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await scene.recordFacts(versions: ["v1.15"], of: account.key)
            scene.transport.answer(.get, "/_matrix/client/versions", status: 200, body: #"{"versions":["v1.15"]}"#)
        }
        await open.waitUntilOwned()
        let transport = open.scene.transport
        transport.answer(.get, "/_matrix/client/v3/directory/room/#refused:a.example", status: 200,
                         body: #"{"room_id":"!refusedroom:a.example","servers":["a.example"]}"#)
        let refusal = #"{"errcode":"M_FORBIDDEN","error":"You may not preview this room."}"#
        transport.answer(.get, "/_matrix/client/v1/room_summary/!refusedroom:a.example", status: 403, body: refusal)
        transport.answer(.get, "/_matrix/client/unstable/im.nheko.summary/summary/!refusedroom:a.example", status: 403, body: refusal)

        // Act
        await open.composition.queue.open(urls: open.composition.takeSignInCallbacks(["matrix:r/refused:a.example"]))
        await open.scene.settle {
            guard let page = open.window.roomPreviewPage else { return false }
            if case .failed = page.model.state { return true }
            return false
        }
        let page = try #require(open.window.roomPreviewPage)
        open.window.window?.layoutIfNeeded()
        let lines = page.shownLines
        let retry = FirstClickTests.views(of: FormButton.self, in: page.view).contains { $0.title == FormsCopy.tryAgain }
        await open.close()

        // Assert
        #expect(lines.contains("#refused:a.example"), "\(lines)")
        #expect(!lines.contains { $0.contains("!refusedroom") }, "\(lines)")
        #expect(!retry)
    }

    /// The path of every `/sync` request, as the wire sees it.
    static let syncPath = "/_matrix/client/v3/sync"

    /// A `/sync` answer that lists `room` in `m.direct` as the direct chat with `user`, the room's only members the
    /// account's user and `user`.
    static func directChatResponse(_ room: RoomId, with user: UserId) -> String {
        let create =
            #"{"event_id":"$direct-create:fabric.test","type":"m.room.create","state_key":"","sender":"\#(AppScene.me.rawValue)","origin_server_ts":1700000500000,"content":{"creator":"\#(AppScene.me.rawValue)","room_version":"10"}}"#
        let me =
            #"{"event_id":"$direct-me:fabric.test","type":"m.room.member","state_key":"\#(AppScene.me.rawValue)","sender":"\#(AppScene.me.rawValue)","origin_server_ts":1700000500001,"content":{"membership":"join"}}"#
        let other =
            #"{"event_id":"$direct-other:fabric.test","type":"m.room.member","state_key":"\#(user.rawValue)","sender":"\#(user.rawValue)","origin_server_ts":1700000500002,"content":{"membership":"join"}}"#
        let direct = #"{"type":"m.direct","content":{"\#(user.rawValue)":["\#(room.rawValue)"]}}"#
        return #"{"next_batch":"s1","account_data":{"events":[\#(direct)]},"rooms":{"join":{"\#(room.rawValue)":{"state":{"events":[\#(create),\#(me),\#(other)]},"timeline":{"events":[],"limited":false}}}}}"#
    }

    /// Runs the window's frames until `done` holds, or until the window answered the link some other way since `mark`:
    /// a question, a notice, or a navigation other than `expected`. A link the window mishandles then fails the test's
    /// assertions instead of leaving it waiting for an outcome that never comes; a question ends the wait even when it is
    /// the expected answer, which the test then checks.
    static func settle(_ open: OpenWindow, since mark: LinkMark, expecting expected: NavigationRecord?, until done: () -> Bool) async {
        await open.scene.settle {
            done() || open.scene.prompts.confirmations.count > mark.questions || open.scene.prompts.informations.count > mark.notices
                || open.scene.milestones.milestones.dropFirst(mark.milestones).contains { milestone in
                    guard case .navigated(let record) = milestone else {
                        return false
                    }
                    return record != expected
                }
        }
    }

    /// Runs the window's frames until the window answered a link to `room`, which it is not in, activated since `mark`:
    /// the join question's answer ended (declined at once, or agreed and the join it started ended, whether it showed
    /// the room or not), a notice was given, another question was asked, or the window opened `room` without a join.
    /// The wait ends on the join's own end rather than on the room being shown, so a join that ends without showing the
    /// room fails the test's assertions instead of leaving it waiting.
    static func settleJoin(_ open: OpenWindow, of room: RoomId, since mark: LinkMark) async {
        await open.scene.settle {
            open.window.statistics.linkJoinAnswers.count > mark.answers || open.scene.prompts.informations.count > mark.notices
                || open.scene.prompts.confirmations.dropFirst(mark.questions).contains { $0.confirmTitle != AppCopy.joinConfirm }
                || open.scene.milestones.milestones.dropFirst(mark.milestones).contains { milestone in
                    guard case .navigated(let record) = milestone else {
                        return false
                    }
                    return opens(record, room)
                }
        }
    }

    /// Whether `record` is a navigation to `room` or to one of its events.
    static func opens(_ record: NavigationRecord, _ room: RoomId) -> Bool {
        switch record {
        case .room(_, let shown), .event(_, let shown, _): shown == room
        case .settings, .profile, .lastState: false
        }
    }

    /// The anchor of the timeline the window shows; `nil` when it shows no room.
    static func shownAnchor(_ open: OpenWindow) -> TimelineAnchor? {
        guard case .room(_, let model, _) = open.session.shown else {
            return nil
        }
        return model.anchor
    }

    /// Whether a preview has finished loading, either way.
    static func hasSettled(_ state: RoomPreviewState) -> Bool {
        switch state {
        case .showing, .failed: true
        case .idle, .loading: false
        }
    }

    /// Whether `item` is the message `event`.
    static func isMessage(_ item: TimelineItem, _ event: EventId) -> Bool {
        guard case .message(let message) = item.content else {
            return false
        }
        return message.header.event == event
    }
}

/// How far the window had got when a link was activated: its milestones, questions, notices and ended join questions
/// so far.
@MainActor
struct LinkMark {
    /// The milestones recorded.
    let milestones: Int
    /// The questions asked.
    let questions: Int
    /// The notices given.
    let notices: Int
    /// The join questions whose answer ended (`MainWindowStatistics.linkJoinAnswers`).
    let answers: Int

    /// The window's progress now.
    init(_ open: OpenWindow) {
        milestones = open.scene.milestones.milestones.count
        questions = open.scene.prompts.confirmations.count
        notices = open.scene.prompts.informations.count
        answers = open.window.statistics.linkJoinAnswers.count
    }
}

extension RoomLinksCompositionTests {
    /// Every button under `view`.
    static func buttons(in view: NSView) -> [NSButton] {
        ((view as? NSButton).map { [$0] } ?? []) + view.subviews.flatMap { buttons(in: $0) }
    }
}
