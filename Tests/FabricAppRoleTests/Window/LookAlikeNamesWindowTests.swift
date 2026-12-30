import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Look-alike names in the composed window (hostile-input A8, the lead's rule of 2026-11-23) over a table of hostile
/// names: in a room where Alice and impostors whose names look like hers all write, every sender line names them alone
/// with what tells them apart dimmed beside the name, the member list too, which draws no invisible or directional
/// character. Two distinct direct contacts with the same name also need an unambiguous destination.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct LookAlikeNamesWindowTests {
    /// The impostors: each name looks like "Alice", with what the window must draw of it.
    static let impostors: [(user: String, name: String, drawn: String)] = [
        ("@zwsp:evil.test", "Alice\u{200B}", "Alice"),
        ("@cyrillic:evil.test", "\u{0410}lice", "\u{0410}lice"),
        ("@override:evil.test", "\u{202E}Alice", "Alice"),
        ("@joiner:evil.test", "Al\u{2060}ice", "Alice"),
        ("@capital:evil.test", "AIice", "AIice"),
    ]

    /// Alice and every impostor (from another server) send one message to Room 0: each sender line names them alone,
    /// with what tells them apart dimmed beside the name (the user ID of a name drawn exactly as Alice's, Alice's too;
    /// the server of a name only alike), and the member list names them the same way, with nothing invisible drawn
    /// (before 2026-11-24 its read named no account, so an outside look-alike's server was missing there).
    @Test func everyLookAlikeSenderShowsTheirUserID() async throws {
        let room = try RoomId("!room0:fabric.test")
        let users = try Self.impostors.map { try UserId($0.user) }
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await scene.join([SceneRoom(room: room, name: "Room 0", others: users)], in: account.key)
            try await scene.name(AppScene.alice, "Alice", in: room, of: account.key)
            for (index, impostor) in Self.impostors.enumerated() {
                try await scene.name(users[index], impostor.name, in: room, of: account.key)
            }
            var messages = [SceneMessage.text("$alice:fabric.test", in: room, body: "from alice", at: 1_700_000_500_000)]
            for (index, user) in users.enumerated() {
                var message = SceneMessage.text("$m\(index):fabric.test", in: room, body: "from \(index)", at: 1_700_000_600_000 + Int64(index) * 60_000)
                message.sender = user
                messages.append(message)
            }
            try await scene.sync(messages, in: account.key)
        }
        await open.waitUntilOwned()
        try await open.showRoomWithRows(room)
        await open.scene.settle { open.window.timeline.displayed.count >= Self.impostors.count + 1 }
        let timeline = open.window.timeline
        timeline.table.layoutSubtreeIfNeeded()

        let events = ["$alice:fabric.test"] + Self.impostors.indices.map { "$m\($0):fabric.test" }
        let senderLines = try events.map { id -> String? in
            guard let lines = SearchNavigationTests.rowView(of: try EventId(id), in: timeline)?.drawnLines,
                let name = lines.first(where: { $0.style == .sender })?.text
            else {
                return nil
            }
            let aside = lines.first { $0.style == .secondary && ($0.text.hasPrefix("@") || $0.text.hasSuffix(".test")) }?.text
            return name + (aside.map { " [\($0)]" } ?? "")
        }
        open.window.openConversationDetails(tab: .members)
        await open.scene.settle { open.window.details.feed?.shown?.groups.flatMap(\.members).contains { $0.id == users[users.count - 1] } == true }
        let members: [DetailsMember] = open.window.details.feed?.shown?.groups.flatMap(\.members) ?? []
        let listed = members.map { ($0.id.rawValue, $0.name + ($0.aside.map { " [\($0)]" } ?? "")) }
        await open.close()

        let expected = ["Alice [@alice:fabric.test]"] + Self.impostors.map { $0.drawn == "Alice" ? "Alice [\($0.user)]" : "\($0.drawn) [evil.test]" }
        #expect(senderLines == expected)
        for (user, shown) in zip(["@alice:fabric.test"] + Self.impostors.map(\.user), expected) {
            #expect(listed.first { $0.0 == user }?.1 == shown, "\(user): \(listed)")
        }
        #expect(listed.allSatisfy { $0.1.unicodeScalars.allSatisfy { !$0.properties.isBidiControl && !$0.properties.isDefaultIgnorableCodePoint } })
    }

    /// Direct chats are listed and headed by the other person's name alone (owner's report of 2026-11-23, `PersonName`):
    /// a chat with someone from another server named like Alice, who shares Room 0 with the account (build 60 listed
    /// "Alice (@zwsp:evil.test)"; now "Alice" with "evil.test" dimmed after it); a chat whose room holds a second member of the same name (build 60 named both with their
    /// IDs); a chat with someone named like nobody; and a chat whose person's profile arrives after the list is drawn,
    /// whose row follows it without being selected.
    @Test func aDirectChatIsNamedByThePersonsNameAlone() async throws {
        let impostor = try UserId("@zwsp:evil.test")
        let stranger = try UserId("@zed:elsewhere.test")
        let twin = try UserId("@yan:elsewhere.test")
        let twinOld = try UserId("@yan-old:elsewhere.test")
        let late = try UserId("@xia:elsewhere.test")
        let posing = try RoomId("!posing:fabric.test")
        let plain = try RoomId("!plain:fabric.test")
        let twins = try RoomId("!twins:fabric.test")
        let lateRoom = try RoomId("!late:fabric.test")
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await scene.name(AppScene.alice, "Alice", in: try RoomId("!room0:fabric.test"), of: account.key)
            for (room, people) in [(posing, [impostor]), (plain, [stranger]), (twins, [twin, twinOld]), (lateRoom, [late])] {
                var unnamed = SceneState(type: "m.room.name", content: #"{"name":""}"#)
                unnamed.stateKey = ""
                var aliceLeft = SceneState(type: "m.room.member", content: #"{"membership":"leave"}"#)
                aliceLeft.stateKey = AppScene.alice.rawValue
                var named = [unnamed, aliceLeft]
                if room == twins {
                    for person in people {
                        var member = SceneState(type: "m.room.member", content: #"{"membership":"join","displayname":"Yan"}"#)
                        member.sender = person
                        member.stateKey = person.rawValue
                        named.append(member)
                    }
                }
                try await scene.join([SceneRoom(room: room, name: "", others: people, state: named)], in: account.key)
            }
            try await scene.name(impostor, "Alice\u{200B}", in: posing, of: account.key)
            try await scene.name(stranger, "Zed", in: plain, of: account.key)
            try await scene.syncGlobalAccountData(
                type: "m.direct",
                content: #"{"\#(impostor.rawValue)":["\#(posing.rawValue)"],"\#(stranger.rawValue)":["\#(plain.rawValue)"],"\#(twin.rawValue)":["\#(twins.rawValue)"],"\#(late.rawValue)":["\#(lateRoom.rawValue)"]}"#,
                in: account.key)
        }
        await open.waitUntilOwned()
        let list = open.session.list
        let title = { (room: RoomId) in
            list.displayed.first { $0.id == room }.map { Self.plain(RoomListText.title($0.title, locale: Locale(identifier: "en_US_POSIX"))) }
        }
        await open.scene.settle { [posing, plain, twins, lateRoom].allSatisfy { title($0) != nil } }
        let before = title(lateRoom)

        let named =
            #"{"event_id":"$late-named:fabric.test","type":"m.room.member","state_key":"\#(late.rawValue)","sender":"\#(late.rawValue)","origin_server_ts":1700000600000,"content":{"membership":"join","displayname":"Xia"}}"#
        open.scene.transport.answer(
            .get, RoomLinksCompositionTests.syncPath, status: 200,
            body: #"{"next_batch":"late1","rooms":{"join":{"\#(lateRoom.rawValue)":{"timeline":{"events":[\#(named)],"limited":false}}}}}"#)
        await open.scene.settle { title(lateRoom) == "Xia" }
        let titles = [posing, plain, twins, lateRoom].map(title)
        let asides = [posing, plain, twins, lateRoom].map { room in list.displayed.first { $0.id == room }?.peerAside?.rawValue }
        var headers: [String?] = []
        for room in [posing, twins] {
            try await open.showHeader(of: room)
            headers.append(open.window.header.content.map { Self.plain($0.name) })
        }
        await open.close()

        #expect(before == late.rawValue)
        #expect(titles == ["Alice", "Zed", "Yan and Yan", "Xia"])
        #expect(asides == ["evil.test", nil, nil, nil])
        #expect(headers == ["Alice", "Yan and Yan"])
    }

    @Test func twoRoomsWithTheSameNameKeepTheirAddressesThroughSelection() async throws {
        let printRoom = try RoomId("!print:fabric.test")
        let webRoom = try RoomId("!digital:fabric.test")
        let choices = [(printRoom, "#editorial-print"), (webRoom, "#editorial-digital")]
        let open = try await OpenWindow.launch(rooms: 0) { scene, account in
            for (room, alias) in choices {
                let address = SceneState(type: "m.room.canonical_alias", content: #"{"alias":"\#(alias):fabric.test"}"#)
                try await scene.join([SceneRoom(room: room, name: "Editorial", state: [address])], in: account.key)
            }
        }
        await open.waitUntilOwned()
        let list = open.session.list
        await open.scene.settle { list.displayed.count == 2 }
        for (room, alias) in choices {
            let item = try #require(list.displayed.first { $0.id == room })
            #expect(RoomListText.accessibilityLabel(of: item, locale: .current).contains(alias + ":fabric.test"))
            #expect(SidebarFind.matching(list.displayed, query: alias, locale: .current).map(\.id) == [room])
            try await open.showHeader(of: room)
            let header = try #require(open.window.header.content)
            #expect(header.name.contains("Editorial") && header.name.contains(alias))
        }
        let shared = "#editorial:fabric.test"
        let labels = RoomListItem.distinguishingAddresses([(printRoom, shared), (webRoom, shared)])
        #expect(labels[printRoom] == printRoom.rawValue && labels[webRoom] == webRoom.rawValue)
        await open.close()
    }

    @Test func opaqueRoomLabelsKeepTheDifferenceWhenTheirEndsMatch() throws {
        let first = try RoomId("!long-opaque-prefix-first-same-tail")
        let second = try RoomId("!long-opaque-prefix-second-same-tail")
        let labels = RoomListItem.addressLabels([first: first.rawValue, second: second.rawValue], own: AppScene.me)
        let left = try #require(labels[first])
        let right = try #require(labels[second])
        #expect(left.full == first.rawValue && right.full == second.rawValue)
        #expect(left.text != right.text)
        #expect(left.text.count < 10 && right.text.count < 10)

        let header = ConversationHeaderView()
        header.frame = CGRect(x: 0, y: 0, width: 412, height: ConversationHeaderView.height)
        func show(_ name: String) {
            header.show(ConversationHeaderContent(
                name: name, kind: .privateRoom, star: .absent, notEncrypted: false, members: nil, alerts: .absent,
                tabs: .messagesOnly, details: .none, find: false, addressLabel: left))
            header.layoutSubtreeIfNeeded()
        }
        show("Editorial")
        let short = header.nameFrame.frame.width
        let title = "Editorial planning and production for the spring collection"
        show(title)
        #expect(header.nameFrame.frame.width > short)
        #expect(header.accessibilityValue() as? String == title + " · " + first.rawValue)
    }

    @Test func twoDirectContactsWithOneNameKeepTheirIdentityThroughSelection() async throws {
        let first = try RoomId("!alex-pricing:fabric.test")
        let second = try RoomId("!alex-sales:fabric.test")
        let pricing = try UserId("@pricing:fabric.test")
        let sales = try UserId("@sales:fabric.test")
        let open = try await OpenWindow.launch(rooms: 0) { scene, account in
            var leave = SceneState(type: "m.room.member", content: #"{"membership":"leave"}"#)
            leave.stateKey = AppScene.alice.rawValue
            for (room, user) in [(first, pricing), (second, sales)] {
                try await scene.join([SceneRoom(room: room, name: "", others: [user], state: [leave])], in: account.key)
                try await scene.name(user, "Alex Murphy", in: room, of: account.key)
            }
            // A second server has an @sales. A short handle is ambiguous
            // even when only one of those people has an existing direct chat.
            let other = try UserId("@sales:another.test")
            let team = try RoomId("!team:fabric.test")
            try await scene.join([SceneRoom(room: team, name: "Team", others: [other])], in: account.key)
            try await scene.name(other, "Cam Reed", in: team, of: account.key)
            try await scene.syncGlobalAccountData(type: "m.direct", content: """
                {"\(pricing.rawValue)":["\(first.rawValue)"],"\(sales.rawValue)":["\(second.rawValue)"]}
                """, in: account.key)
        }
        await open.waitUntilOwned()
        let list = open.session.list
        await open.scene.settle { list.displayed.count == 3 }
        for (room, user) in [(first, pricing), (second, sales)] {
            let item = try #require(list.displayed.first { $0.id == room })
            #expect(RoomListText.accessibilityLabel(of: item, locale: .current).contains(user.rawValue))
            #expect(SidebarFind.matching(list.displayed, query: user.rawValue, locale: .current).map(\.id) == [room])
            try await open.showHeader(of: room)
            let header = try #require(open.window.header.content)
            #expect(header.name.contains("Alex Murphy"))
            #expect(header.name.contains(user.rawValue.prefix { $0 != ":" }))
        }
        // A fast Return and one after the directory responds should both leave
        // the reply unaddressed until the person chooses a specific chat.
        let shell = try #require(open.window.window as? ShellWindow)
        let field = open.window.searchField
        for ready in [true, false] {
            try #require(shell.shortcuts.perform("navigation.switcher"))
            let editor = try #require(field.field.currentEditor() as? NSTextView)
            editor.insertText("Alex Murphy", replacementRange: editor.selectedRange())
            if ready { await field.settled() }
            field.driver.confirm()
            if ready {
                await field.settled()
                await open.scene.settled {}
                #expect(field.driver.jumpsToConversations)
                #expect(field.driver.panel.rowViews.count == 2)
            }
            editor.insertText("Are you in?", replacementRange: editor.selectedRange())
            await field.settled()
            await open.scene.settled {}
            let panel = field.driver.panel
            #expect(field.driver.jumpsToConversations)
            #expect(field.field.stringValue == "Are you in?")
            #expect(panel.selection == .none)
            #expect(panel.rowViews.map { $0.accessibilityLabel() } == ["Alex Murphy, @pricing:fabric.test", "Alex Murphy, @sales:fabric.test"])
            field.driver.confirm()
            #expect(open.session.shownRoom == second && open.window.search?.isOpen == false)
            editor.selectAll(nil)
            editor.deleteBackward(nil)
            _ = field.driver.escape()
        }
        try #require(shell.shortcuts.perform("navigation.switcher"))
        let editor = try #require(field.field.currentEditor() as? NSTextView)
        editor.insertText("@sales", replacementRange: editor.selectedRange())
        await field.settled()
        #expect(field.driver.panel.content.rows.first == .query("@sales"))
        editor.selectAll(nil)
        editor.insertText("@pric", replacementRange: editor.selectedRange())
        await field.settled()
        #expect(field.driver.panel.content.rows.first == .query("@pric"))
        editor.insertText("ing", replacementRange: editor.selectedRange())
        field.driver.confirm()
        editor.insertText("Ready to order?", replacementRange: editor.selectedRange())
        await field.settled()
        await open.commandsSettled()
        await open.scene.settled {}
        #expect(open.session.shownRoom == first)
        #expect(open.window.pane.composer?.textView.string == "Ready to order?")
        #expect(open.window.search?.isOpen == false)
        await open.close()
    }

    /// `text` without the bidirectional isolates the strings put round names.
    static func plain(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { !(0x2066...0x2069).contains($0.value) }))
    }
}
