import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricProtocol
import FabricRuntime
import FabricSearch
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// The conversation header's people and the menus that name them in the production window (DESIGN.md 3.3.4, 3.7.1,
/// 3.7.2, 3.29.3): Conversation Details… only opens, as the title does; a one-to-one conversation shows the person's
/// picture, presence and status message; the facepile names its faces and counts the requests to join; Find in
/// Conversation's scope ends with its conversation; the profile menu claims no presence it has not read and its Show When
/// I'm Online sends what the Settings checkbox sends.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct WindowHeaderPeopleTests {
    /// The direct chat of the scenes: room 1 is listed in `m.direct` as the chat with Alice.
    static let direct = #"{"@alice:fabric.test":["!room1:fabric.test"]}"#

    /// The header's ⋯ Conversation Details… opens and never closes, as the title does: over the details sheet a facepile
    /// click opened on its Members tab it leaves the sheet open on that tab; in a one-to-one conversation it opens the
    /// person's profile panel, as ⌥⌘I (View › Show Details) does; over an invitation it and Find in Conversation are
    /// hidden, the title's action opens nothing and ⌥⌘I is not offered and opens nothing either (3.7.1 item 4).
    @Test func headerConversationDetailsOnlyOpens() async throws {
        // Arrange
        let invite = try RoomId("!invite:fabric.test")
        let open = try await OpenWindow.launch(rooms: 2, crowdedIn: [0]) { scene, account in
            try await scene.syncGlobalAccountData(type: "m.direct", content: Self.direct, in: account.key)
            try await scene.invite(to: invite, name: "Invite", in: account.key)
        }
        let window = open.window
        func details() throws -> NSMenuItem {
            try #require(window.headerMenu()?.items.first { ["Room details", "Conversation details"].contains($0.title) })
        }
        func choose(_ item: NSMenuItem) throws {
            _ = NSApplication.shared.sendAction(try #require(item.action), to: item.target, from: item)
        }
        try await open.showHeader(of: open.rooms[0])

        // Act
        window.header.facepileButton.performClick(nil)
        await open.commandsSettled()
        let membersOpen = (form: window.details.form, tab: window.details.sheet?.selectedTab)
        let sheet = window.details.sheet
        try choose(try details())
        await open.commandsSettled()
        let overMembers = (form: window.details.form, tab: window.details.sheet?.selectedTab, same: window.details.sheet === sheet)
        window.perform(.toggleInspector)
        try await open.showHeader(of: open.rooms[1])
        try choose(try details())
        await open.commandsSettled()
        let direct = (form: window.details.form, inspector: window.inspector.content, shown: window.split.isRightCardShown)
        window.perform(.toggleInspector)
        window.perform(.toggleInspector)
        await open.commandsSettled()
        let directByKey = (form: window.details.form, inspector: window.inspector.content)
        window.perform(.toggleInspector)
        try await open.show(invite, expecting: .invited)
        let keyOverInvite = window.canPerform(.toggleInspector)
        window.perform(.toggleInspector)
        await open.commandsSettled()
        let afterKey = (form: window.details.form, inspector: window.inspector.content)
        let inviteMenu = try #require(window.headerMenu())
        let shownOverInvite = inviteMenu.items.filter { !$0.isHidden && !$0.isSeparatorItem }.flatMap { [$0] + ($0.submenu?.items ?? []) }.map(\.title)
        window.openConversationDetails(nil)
        await open.commandsSettled()
        let afterInvite = window.details.form
        await open.close()

        // Assert
        #expect(membersOpen.form == .sheet)
        #expect(membersOpen.tab == .members)
        #expect(overMembers.form == .sheet)
        #expect(overMembers.tab == .members)
        #expect(overMembers.same)
        #expect(direct.form == .panel)
        #expect(direct.inspector == .profile(AppScene.alice))
        #expect(direct.shown)
        #expect(directByKey.form == .panel)
        #expect(directByKey.inspector == .profile(AppScene.alice))
        #expect(!keyOverInvite)
        #expect(afterKey.form == DetailsForm.none)
        #expect(afterKey.inspector != .roomInfo(invite))
        #expect(!shownOverInvite.contains("Room details") && !shownOverInvite.contains("Conversation details"))
        #expect(!shownOverInvite.contains("Find in conversation"))
        #expect(shownOverInvite.contains("Copy link"))
        #expect(afterInvite == DetailsForm.none)
    }

    /// A one-to-one conversation's header shows no topic, as Slack's DM header: not Alice's status message, however
    /// her presence reports set and clear it, and never the room's own topic; her presence dot follows her presence
    /// (3.7.1 items 2 and 6). The facepile is absent and the kind is her avatar named by her member event.
    @Test func dmHeaderShowsNoStatusMessage() async throws {
        // Arrange
        let topic = SceneState(type: "m.room.topic", content: #"{"topic":"The room's own topic"}"#)
        let open = try await OpenWindow.launch(rooms: 2, state: [1: [topic]]) { scene, account in
            try await scene.syncGlobalAccountData(type: "m.direct", content: Self.direct, in: account.key)
            try await scene.name(AppScene.alice, "Alice Liddell", in: try RoomId("!room1:fabric.test"), of: account.key)
        }
        await open.waitUntilOwned()
        let window = open.window
        try await open.showHeader(of: open.rooms[1])
        let before = window.header.content

        // Act
        open.scene.transport.answer(.get, Self.syncPath, status: 200, body: Self.presence("p1", #"{"presence":"online","status_msg":"In a meeting"}"#))
        await open.scene.settle { window.header.content?.kindPresence == .online }
        let set = window.header.content
        window.header.layoutSubtreeIfNeeded()
        let shownTexts = Self.labels(in: window.header).filter { !$0.isHidden }.map(\.stringValue)
        open.scene.transport.answer(.get, Self.syncPath, status: 200, body: Self.presence("p2", #"{"presence":"unavailable"}"#))
        await open.scene.settle { window.header.content?.kindPresence == .away }
        let cleared = window.header.content
        await open.close()

        // Assert
        #expect(before?.kind == .person(.defaultAvatar(userID: AppScene.alice)))
        #expect(before?.topic == nil)
        #expect(before?.kindPresence == nil)
        #expect(before?.members == nil)
        #expect(set?.topic == nil)
        #expect(set?.kindPresence == .online)
        #expect(!shownTexts.contains("In a meeting"))
        #expect(!shownTexts.contains("The room's own topic"))
        #expect(cleared?.topic == nil)
        #expect(cleared?.kindPresence == .away)
    }

    /// Every text field under `view`, depth first.
    static func labels(in view: NSView) -> [NSTextField] {
        view.subviews.flatMap { ([$0 as? NSTextField].compactMap(\.self)) + labels(in: $0) }
    }

    /// Showing a one-to-one conversation asks the server once for the person's presence (`presence.md`, C29), so an old
    /// report does not stay: sync reported Alice online a second before her conversation was shown; the server now
    /// holds her away, and the header shows that.
    @Test func dmHeaderReadsThePersonsPresenceWhenShown() async throws {
        // Arrange
        let clock = ManualTimeSource()
        let open = try await OpenWindow.launch(rooms: 2, time: clock, syncJitter: .none) { scene, account in
            try await scene.syncGlobalAccountData(type: "m.direct", content: Self.direct, in: account.key)
        }
        await open.waitUntilOwned()
        let window = open.window
        let relay = open.session.surface.ephemeral
        open.scene.transport.answer(.get, Self.syncPath, status: 200, body: Self.presence("p1", #"{"presence":"online"}"#))
        await open.scene.settle { relay.snapshot().presence[AppScene.alice]?.state == "online" }
        await clock.advance(by: .seconds(1))
        open.scene.transport.answer(
            .get, pathPrefix: Self.presenceReads, status: 200, body: #"{"presence":"unavailable","status_msg":"Back at two"}"#)

        // Act
        try await open.showHeader(of: open.rooms[1])
        await open.scene.settle { window.header.content?.kindPresence == .away }
        let shown = window.header.content
        let reads = open.scene.transport.paths(.get, prefix: Self.aliceReads)
        await open.close()

        // Assert
        #expect(shown?.kindPresence == .away)
        #expect(reads.count == 1)
    }

    /// While a one-to-one conversation stays shown, the header asks the server again once the person's latest report
    /// is five minutes old, so an "online" sync never updates does not stay (`presence.md`, C29): the read on showing
    /// says Alice is online; four minutes later nothing more is asked; at five the server, now holding her away, is
    /// asked once more and the header follows. A sync report at six minutes pushes the next read back to eleven.
    @Test func dmHeaderReadsAgainWhenThePresenceReportAges() async throws {
        // Arrange
        let clock = ManualTimeSource()
        let open = try await OpenWindow.launch(rooms: 2, time: clock, syncJitter: .none) { scene, account in
            try await scene.syncGlobalAccountData(type: "m.direct", content: Self.direct, in: account.key)
        }
        await open.waitUntilOwned()
        let window = open.window
        let transport = open.scene.transport
        transport.answer(.get, pathPrefix: Self.presenceReads, status: 200, body: #"{"presence":"online"}"#)
        try await open.showHeader(of: open.rooms[1])
        await open.scene.settle { window.header.content?.kindPresence == .online }
        let shown = transport.paths(.get, prefix: Self.aliceReads).count

        // Act
        await clock.advance(by: .seconds(240))
        let afterFour = transport.paths(.get, prefix: Self.aliceReads).count
        transport.answer(.get, pathPrefix: Self.presenceReads, status: 200, body: #"{"presence":"unavailable"}"#)
        await clock.advance(by: .seconds(60))
        await open.scene.settle { window.header.content?.kindPresence == .away }
        let afterFive = (transport.paths(.get, prefix: Self.aliceReads).count, window.header.content?.kindPresence)
        await clock.advance(by: .seconds(60))
        transport.answer(.get, Self.syncPath, status: 200, body: Self.presence("p1", #"{"presence":"online"}"#))
        await open.scene.settle { window.header.content?.kindPresence == .online }
        await clock.advance(by: .seconds(240))
        let beforeEleven = transport.paths(.get, prefix: Self.aliceReads).count
        await clock.advance(by: .seconds(60))
        await open.scene.settle { transport.paths(.get, prefix: Self.aliceReads).count == 3 }
        let atEleven = transport.paths(.get, prefix: Self.aliceReads).count
        await open.close()

        // Assert
        #expect(shown == 1)
        #expect(afterFour == 1)
        #expect(afterFive.0 == 2)
        #expect(afterFive.1 == .away)
        #expect(beforeEleven == 2)
        #expect(atEleven == 3)
    }

    /// The path every on-demand presence read starts with.
    static let presenceReads = "/_matrix/client/v3/presence/"
    /// The path every on-demand read of Alice's presence starts with: the header's reads, not the account's read of its
    /// own presence (`PresenceSetting`'s check of whether the server keeps presence).
    static let aliceReads = presenceReads + AppScene.alice.rawValue

    /// The path of every `/sync` request.
    static let syncPath = "/_matrix/client/v3/sync"

    /// A `/sync` answer leading to `next` that carries Alice's presence `content`.
    static func presence(_ next: String, _ content: String) -> String {
        #"{"next_batch":"\#(next)","presence":{"events":[{"type":"m.presence","sender":"@alice:fabric.test","content":\#(content)}]}}"#
    }

    /// The header's parts from the stored facts of people: a one-to-one conversation's kind is the person's picture once
    /// decoded, else their named monogram, with their presence dot, which a guest is not shown, and no topic, neither
    /// the room's nor a status message; a room's facepile shows each face's picture or named monogram and counts the
    /// requests to join; a room's topic is its own.
    @Test func headerContentShowsThePeoplesNamesPicturesAndPresence() throws {
        // Arrange
        let room = try RoomId("!room:fabric.test")
        let alice = AppScene.alice
        let picture = try MxcUri("mxc://fabric.test/alice")
        let image = try Self.image()
        let others = try ["@a:fabric.test", "@b:fabric.test", "@c:fabric.test"].map { try UserId($0) }
        let pair = StoredHeaderFacts(
            topic: "Room topic", access: .restricted, joinedMembers: [AppScene.me, alice], encryption: .encrypted,
            profiles: [StoredHeaderMember(user: AppScene.me, name: "Me", avatar: nil), StoredHeaderMember(user: alice, name: "Alice", avatar: picture)],
            soleOther: alice)
        let crowd = StoredHeaderFacts(
            topic: "Room topic", access: .anyone, joinedMembers: [AppScene.me] + others, joinedCount: 4, encryption: .encrypted,
            profiles: [
                StoredHeaderMember(user: AppScene.me, name: "Me", avatar: nil), StoredHeaderMember(user: others[0], name: "Ann", avatar: picture),
                StoredHeaderMember(user: others[1], name: "Ben", avatar: nil), StoredHeaderMember(user: others[2], name: nil, avatar: nil),
            ],
            asked: 2)
        let joined = MenuConversation.joined(JoinedConversationFacts(tags: StoredRoomTags(names: []), placing: .refused(.notTwoMembers), alerts: .read(.alerting)))
        let guest = AccountCapabilities(access: .guest, versions: .unknown(.notYetLoaded))
        let status = PeerPresence(state: .online)
        func content(
            _ header: StoredHeaderFacts, _ directness: Directness, _ capabilities: AccountCapabilities = .member, images: [MxcUri: CGImage] = [:]
        ) -> ConversationHeaderContent {
            MainWindowController.headerContent(
                name: "Alice", room: room, me: AppScene.me,
                facts: ShownConversationFacts(room: room, menu: joined, header: header, name: nil, directness: directness),
                capabilities: capabilities, call: .hidden, peer: status, images: images)
        }

        // Act
        let named = content(pair, .direct)
        let pictured = content(pair, .direct, images: [picture: image])
        let guestView = content(pair, .direct, guest)
        let room2 = content(crowd, .notDirect, images: [picture: image])

        // Assert
        #expect(named.kind == .person(.defaultAvatar(userID: alice)))
        #expect(named.kindPresence == .online)
        #expect(named.topic == nil)
        #expect(named.members == nil)
        #expect(pictured.kind == .person(.photo(image)))
        #expect(guestView.kindPresence == nil)
        #expect(guestView.topic == nil)
        #expect(room2.kind == .publicRoom)
        #expect(room2.topic == "Room topic")
        #expect(room2.kindPresence == nil)
        #expect(
            room2.members
                == HeaderMembers(
                    faces: [.photo(image), .defaultAvatar(userID: others[1]), .defaultAvatar(userID: others[2])],
                    count: 4, asked: 2))
    }

    /// The header names a direct chat's person by the sync's sole-other rule, not by the members the store happens to
    /// hold: a chat whose partial member list holds the user and Carol while the server counts three joined is a group
    /// (the facepile, no person), and one whose list holds only the user while the server counts two and `m.heroes`
    /// names Dave (his member event not stored) is Dave's one-to-one conversation, with his default avatar.
    @Test func headerPersonFollowsTheSoleOtherRule() throws {
        // Arrange
        let room = try RoomId("!trio:fabric.test")
        let carol = try UserId("@carol:fabric.test")
        let dave = try UserId("@dave:fabric.test")
        let trio = StoredHeaderFacts(
            topic: nil, access: .restricted, joinedMembers: [AppScene.me, carol], joinedCount: 3, encryption: .encrypted,
            profiles: [StoredHeaderMember(user: AppScene.me, name: "Me", avatar: nil), StoredHeaderMember(user: carol, name: "Carol", avatar: nil)],
            soleOther: nil)
        let unstored = StoredHeaderFacts(
            topic: nil, access: .restricted, joinedMembers: [AppScene.me], joinedCount: 2, encryption: .encrypted,
            profiles: [StoredHeaderMember(user: AppScene.me, name: "Me", avatar: nil)], soleOther: dave)
        let joined = MenuConversation.joined(JoinedConversationFacts(tags: StoredRoomTags(names: []), placing: .refused(.notTwoMembers), alerts: .read(.alerting)))
        func content(_ header: StoredHeaderFacts) -> ConversationHeaderContent {
            MainWindowController.headerContent(
                name: "Chat", room: room, me: AppScene.me, facts: ShownConversationFacts(room: room, menu: joined, header: header, name: nil, directness: .direct),
                capabilities: .member, call: .hidden, peer: nil, images: [:])
        }

        // Act
        let group = content(trio)
        let person = content(unstored)

        // Assert
        #expect(group.kind == .privateRoom)
        #expect(group.members?.count == 3)
        #expect(person.kind == .person(.defaultAvatar(userID: dave)))
        #expect(person.members == nil)
    }

    /// A one-pixel image.
    static func image() throws -> CGImage {
        let png = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="))
        let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
        return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    /// Find in Conversation writes a conversation filter. An unscoped query then searches the account after the conversation closes.
    @Test func findScopeEndsWithItsConversation() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        let window = open.window
        try await open.showHeader(of: try #require(open.rooms.first))
        let search = try #require(window.search)
        let field = window.searchField.field
        let accountPlaceholder = field.placeholderString
        window.header.find.performClick(nil)
        let scoped = field.stringValue

        // Act
        open.session.showNoRoom()
        let afterNone = field.placeholderString
        field.stringValue = "message"
        window.searchField.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        await open.scene.settled { window.searchField.driver.confirm() }
        await open.scene.settle { if case .shown = search.page.model.state { true } else { false } }
        let searched = search.page.model.text
        await open.close()

        // Assert
        #expect(scoped.hasPrefix("in:") && scoped.contains("Room 0"))
        #expect(afterNone == accountPlaceholder)
        #expect(accountPlaceholder == "Search \u{2068}fabric.test\u{2069}")
        #expect(searched.text == "message" && !searched.hasFilters)
    }

    /// The profile menu's presence line and Show When I'm Online follow the choice as read: shown is "Online" and
    /// checked, hidden "Offline" and unchecked, and a choice not read yet or unreadable claims neither, its item unchecked
    /// and disabled; an unreadable one says so in the presence line, in Settings' words (C-287: the disabled item stood
    /// with nothing saying why).
    @Test func profileMenuClaimsNoPresenceItHasNotRead() {
        // Arrange
        let visibilities: [OnlineVisibility] = [.shown, .hidden, .notRead, .unreadable]

        // Act
        let shown = visibilities.map { MainWindowController.profilePresence($0) }

        // Assert
        #expect(shown[0] == ProfileMenuPresence(line: "Online", checked: true, isKnown: true))
        #expect(shown[1] == ProfileMenuPresence(line: "Offline", checked: false, isKnown: true))
        #expect(shown[2] == ProfileMenuPresence(line: nil, checked: false, isKnown: false))
        #expect(shown[3] == ProfileMenuPresence(line: AccountFormCopy.presenceUnreadable, checked: false, isKnown: false))
    }

    /// The rail's own avatar shows the account's presence as Slack's does (3.3.4): online while the account shows its
    /// presence and the server said nothing else, a ring while it said unavailable, nothing while it said offline,
    /// while the account hides its presence, or while the choice is not read.
    @Test func ownAvatarShowsTheAccountsPresence() {
        // Arrange
        let cases: [(OnlineVisibility, PresenceState?)] = [(.shown, nil), (.shown, .unavailable), (.shown, .offline), (.hidden, nil), (.notRead, .online)]

        // Act
        let marks = cases.map { MainWindowController.ownPresence(showOnline: $0.0, said: $0.1) }

        // Assert
        #expect(marks == [.online, .away, nil, nil, nil])
    }

    /// The production window's rail shows the own avatar's dot once the choice reads shown, and drops it when the
    /// account hides its presence.
    @Test func railFollowsShowWhenOnline() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()
        let presence = open.session.settings.presence
        let rail = open.window.shell.rail
        await open.scene.settle { presence.showOnline == .shown && rail.profileTile.presence == .online }
        let shown = rail.profileTile.presence

        // Act
        _ = await presence.setShowOnline(false)
        await open.scene.settle { presence.showOnline == .hidden && rail.profileTile.presence == nil }

        // Assert
        #expect(shown == .online)
        #expect(rail.profileTile.presence == nil)
    }

    /// Show When I'm Online sends what the Settings checkbox sends: the opposite of the checkmark the menu showed, even
    /// when the stored choice changed after the menu opened. A menu opened while shown, clicked after the choice became
    /// hidden, keeps it hidden, as unchecking the checkbox does; a menu opened while hidden turns it on.
    @Test func showWhenOnlineSendsWhatTheCheckboxSends() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()
        let presence = open.session.settings.presence
        await open.scene.settle { presence.showOnline == .shown }
        let openedWhileShown = try Self.showItem(of: open.window.profileMenu())
        let checkedWhileShown = openedWhileShown.state
        _ = await open.scene.settled { await presence.setShowOnline(false) }

        // Act
        _ = NSApplication.shared.sendAction(try #require(openedWhileShown.action), to: openedWhileShown.target, from: openedWhileShown)
        await open.commandsSettled()
        let afterStaleClick = presence.showOnline
        let openedWhileHidden = try Self.showItem(of: open.window.profileMenu())
        let header = open.window.profileMenu().items.first?.subtitle
        _ = NSApplication.shared.sendAction(try #require(openedWhileHidden.action), to: openedWhileHidden.target, from: openedWhileHidden)
        await open.commandsSettled()
        let afterClick = presence.showOnline
        await open.close()

        // Assert
        #expect(checkedWhileShown == .on)
        #expect(afterStaleClick == .hidden)
        #expect(openedWhileHidden.state == .off)
        #expect(header == "Offline")
        #expect(afterClick == .shown)
    }

    /// The profile menu's Show When I'm Online item.
    static func showItem(of menu: NSMenu) throws -> NSMenuItem {
        try #require(menu.items.first { $0.title == "Show When I'm Online" })
    }
}
