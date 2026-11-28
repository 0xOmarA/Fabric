import AppKit
import FabricAPI
import FabricAppRole
import FabricComponents
import FabricCore
import FabricE2EE
import FabricNet
import FabricPresentation
import FabricProtocol
import FabricRichText
import FabricRuntime
import FabricStore
import FabricStrings
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricTextLayout
import FabricUI
import Foundation
import Testing

/// What the details show and do in the production window (DESIGN.md 3.13): a conversation is named and given its form
/// from its own facts whatever the list shows, the switches hold what the user turned and act, every control acts, the
/// header's title and Conversation Details open the same details, a space's sheet opens from its tile and counts its
/// members from the server, and closing the sheet lets go of its members' photos.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct DetailsActionsCompositionTests {
    /// Carol, the other person of the one-to-one conversation.
    nonisolated static let carol = try! UserId("@carol:fabric.test")
    /// The one-to-one conversation with Carol.
    nonisolated static let direct = try! RoomId("!carol-direct:fabric.test")
    /// The space of the scenes that have one.
    nonisolated static let space = try! RoomId("!space:fabric.test")

    /// A sync delivering the one-to-one conversation with Carol ("Carol Chen"), named "Weekend Plans" by its own
    /// `m.room.name`, listed in `m.direct`.
    nonisolated static func namedDirectChat() -> String {
        let me = AppScene.me.rawValue
        let carol = carol.rawValue
        let room = direct.rawValue
        let create =
            #"{"event_id":"$dn-create:fabric.test","type":"m.room.create","state_key":"","sender":"\#(me)","origin_server_ts":1700000500000,"content":{"creator":"\#(me)","room_version":"10"}}"#
        let mine = #"{"event_id":"$dn-me:fabric.test","type":"m.room.member","state_key":"\#(me)","sender":"\#(me)","origin_server_ts":1700000500001,"content":{"membership":"join"}}"#
        let other =
            #"{"event_id":"$dn-carol:fabric.test","type":"m.room.member","state_key":"\#(carol)","sender":"\#(carol)","origin_server_ts":1700000500002,"content":{"membership":"join","displayname":"Carol Chen"}}"#
        let name = #"{"event_id":"$dn-name:fabric.test","type":"m.room.name","state_key":"","sender":"\#(me)","origin_server_ts":1700000500003,"content":{"name":"Weekend Plans"}}"#
        let directs = #"{"type":"m.direct","content":{"\#(carol)":["\#(room)"]}}"#
        return
            #"{"next_batch":"s1","account_data":{"events":[\#(directs)]},"rooms":{"join":{"\#(room)":{"state":{"events":[\#(create),\#(mine),\#(other),\#(name)]},"timeline":{"events":[],"limited":false}}}}}"#
    }

    /// Launches over two rooms, the space "Work" of the first, and the one-to-one conversation with Carol.
    static func launchWithDirectChat() async throws -> OpenWindow {
        let open = try await OpenWindow.launch(rooms: 2, space: "Work", spaceChildren: [0]) { scene, _ in
            scene.transport.answer(.get, RoomLinksCompositionTests.syncPath, status: 200, body: Self.namedDirectChat())
        }
        await open.scene.settle { open.session.listModel.content.items.contains { $0.id == Self.direct && $0.directness == .direct } }
        return open
    }

    /// The value of the label row `label` of `cards`.
    static func label(_ label: String, in cards: [DetailsCard]) -> String? {
        for row in cards.flatMap(\.rows) {
            if case .label(let found) = row, found.label == label {
                return found.value
            }
        }
        return nil
    }

    /// The values of the switch rows of `cards`, in order.
    static func switches(in cards: [DetailsCard]) -> [Bool] {
        cards.flatMap(\.rows).compactMap { row in
            guard case .toggle(_, let isOn, _) = row else {
                return nil
            }
            return isOn
        }
    }

    /// The rooms of the conversation rows of `cards`, in order.
    static func conversations(in cards: [DetailsCard]) -> [DetailsCommand] {
        cards.flatMap(\.rows).compactMap { row in
            guard case .conversation(let conversation) = row else {
                return nil
            }
            return conversation.command
        }
    }

    /// With the list scoped to the space "Work", Room 1 (outside it) opened from elsewhere still names its sheet "Room 1";
    /// the one-to-one conversation with Carol (outside it too) opens the profile panel, which names Carol by her own name
    /// The profile's ⋮ opens its menu as the window's menu card, as Slack's does and as the message, header and rail menus
    /// do, also from an Accessibility press in a window that is not the active app's: the pop-up menu it opened showed
    /// nothing there, so row B12 never reached Report… (2026-11-27).
    @Test func theProfilesMoreOpensItsMenuAsACard() async throws {
        // Arrange
        let open = try await Self.launchWithDirectChat()
        let window = open.window
        try await open.show(Self.direct)
        window.perform(.toggleInspector)
        await open.commandsSettled()
        let panel = try #require(window.details.panel)
        let more = try #require(panel.body.buttons.first { $0.accessibilityLabel() == L10n.detailsMoreActions() })

        // Act
        let pressed = more.accessibilityPerformPress()
        let card = MenuCard.showing(in: window.window)
        let shown = card?.isShown
        card?.close(.cancelled)
        await open.close()

        // Assert
        #expect(pressed)
        #expect(shown == true, "no menu card in the window after the press")
    }

    /// ("Carol Chen", "Verify Carol Chen…") and the conversation by its `m.room.name` in the context row.
    @Test func detailsNameAndFormFollowTheConversationWhateverTheListShows() async throws {
        // Arrange
        let open = try await Self.launchWithDirectChat()
        let window = open.window
        window.perform(.space(.one))
        await open.scene.settle { open.session.list.displayed.map(\.id) == [open.rooms[0]] }

        // Act
        try await open.show(open.rooms[1])
        window.perform(.toggleInspector)
        await open.commandsSettled()
        let listed = open.session.list.displayed.map(\.id)
        let title = window.details.sheet?.content.title
        let nameRow = Self.label(L10n.detailsName(), in: window.details.sheet?.content.about ?? [])
        window.perform(.toggleInspector)
        try await open.show(Self.direct)
        window.perform(.toggleInspector)
        await open.commandsSettled()
        let form = window.details.form
        let panel = window.details.panel?.content
        let context = window.details.panel?.header.conversationLink
        let hasContext = context?.isHidden == false && context?.title == "Weekend Plans"
        let verify = panel?.cards.flatMap(\.rows).compactMap { row -> String? in
            guard case .action(let title, _, _, .verify) = row else {
                return nil
            }
            return title
        }
        await open.close()

        // Assert
        #expect(listed == [open.rooms[0]])
        #expect(title == "Room 1")
        #expect(nameRow == "Room 1")
        #expect(form == .panel)
        #expect(panel?.name == "Carol Chen")
        #expect(panel?.context == .person("Weekend Plans"))
        #expect(hasContext)
        #expect(verify == [L10n.detailsVerifyPerson(name: UserText("Carol Chen"))])
    }

    /// Send Read Receipts reads on, and turning it off keeps it off, also after the sheet opens again: the room then sends
    /// no typing notification. The Show Joins and Leaves command (as View › Show Joins and Leaves gives it) sets the
    /// conversation's own choice, so Carol's join hides once the server took it and sync brought its copy, and shows
    /// again once it is turned back on; the sheet shows the Activity row, not a switch (DESIGN 3.8.8.5). The scene's sync
    /// never echoes account data by itself, so the test answers a `/sync` with the server's copy of each write.
    @Test func switchesKeepWhatTheUserTurnedAndAct() async throws {
        // Arrange
        let join = SceneMessage(
            room: try RoomId("!room0:fabric.test"), id: "$carol-join:fabric.test", type: "m.room.member", content: #"{"membership":"join"}"#,
            timestamp: 1_700_000_200_000, sender: Self.carol, stateKey: Self.carol.rawValue)
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, extra: [join]) { scene, _ in
            scene.parts.conversationActivityOffered = true
            scene.transport.keepAccountData(.read, pathPrefix: Self.accountData)
            scene.transport.keepAccountData(.write, pathPrefix: Self.accountData)
        }
        await open.waitUntilOwned()
        let room = open.rooms[0]
        let window = open.window
        try await open.showRoomWithRows(room)
        try await open.show(room)
        let showsJoin = { window.timeline.displayed.contains { if case .stateChange = $0.content { true } else { false } } }
        await open.scene.settle { showsJoin() }
        let joinBefore = showsJoin()
        open.scene.transport.hold(.get, Self.syncPath)
        window.perform(.toggleInspector)
        await open.commandsSettled()
        let sheet = try #require(window.details.sheet)
        let before = Self.switches(in: sheet.content.about)

        // Act
        sheet.handle(.toggle(.readReceipts, false))
        sheet.handle(.toggle(.showJoinsAndLeaves, false))
        let after = Self.switches(in: sheet.content.about)
        let typing = open.session.composing.sendsTyping(room)
        await open.scene.settle { open.scene.transport.paths(.put, prefix: Self.roomDocument).count == 1 }
        open.scene.transport.answerOnce(.get, Self.syncPath, status: 200, body: Self.echo(room, joins: "always_hide", next: "s9"))
        await open.scene.settle { !showsJoin() }
        let joinHidden = !showsJoin()
        let intents = await open.scene.intentReport(of: open.account.key)
        window.perform(.toggleInspector)
        window.perform(.toggleInspector)
        await open.commandsSettled()
        let reopened = Self.switches(in: window.details.sheet?.content.about ?? [])
        window.details.sheet?.handle(.toggle(.showJoinsAndLeaves, true))
        await open.scene.settle { open.scene.transport.paths(.put, prefix: Self.roomDocument).count == 2 }
        open.scene.transport.answerOnce(.get, Self.syncPath, status: 200, body: Self.echo(room, joins: "always_show", next: "s10"))
        await open.scene.settle { showsJoin() }
        let joinAgain = showsJoin()
        await open.close()

        // Assert
        #expect(joinBefore)
        #expect(before == [true])
        #expect(after == [false])
        #expect(typing == false)
        #expect(joinHidden, "intents: \(intents)")
        #expect(reopened == [false])
        #expect(joinAgain)
    }

    /// Every account-data path of the account.
    nonisolated static let accountData = "/_matrix/client/v3/user/@me:fabric.test/"
    /// The first conversation's activity line document.
    nonisolated static let roomDocument = accountData + "rooms/!room0:fabric.test/account_data/app.fabric.activity_lines"
    /// The path of every `/sync` request.
    nonisolated static let syncPath = "/_matrix/client/v3/sync"

    /// A `/sync` answer moving to `next` whose account data for `room` is the server's copy of its activity line
    /// document choosing `joins` for people joining and leaving.
    nonisolated static func echo(_ room: RoomId, joins: String, next: String) -> String {
        let document = #"{"type":"app.fabric.activity_lines","content":{"v":1,"kinds":{"joins_and_leaves":"\#(joins)"}}}"#
        return #"{"next_batch":"\#(next)","rooms":{"join":{""# + room.rawValue + #"":{"account_data":{"events":["# + document + "]}}}}}"
    }

    /// The switches of an account leave this Mac with the account: when the registry changes, an account it no longer
    /// lists (removed after its sign-out) loses its conversations' switches, while the shown account keeps its own.
    @Test func switchesLeaveWithTheirAccount() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let process = try #require(open.composition.process)
        let switches = open.window.parts.conversations
        let room = open.rooms[0]
        let removed = try AccountKey("cccccccccccccccccccccccccccccccc")
        for account in [open.account.key, removed] {
            switches.set(.readReceipts, of: room, account: account, to: false)
            switches.set(.joinsAndLeaves, of: room, account: account, to: false)
        }

        // Act
        process.signals.post(.accountsChanged)
        await open.scene.settle { switches.value(.readReceipts, of: room, account: removed) == nil }
        let own = [ConversationSwitch.readReceipts, .joinsAndLeaves].map { switches.value($0, of: room, account: open.account.key) }
        let gone = [ConversationSwitch.readReceipts, .joinsAndLeaves].map { switches.value($0, of: room, account: removed) }
        await open.close()

        // Assert
        #expect(own == [false, false])
        #expect(gone == [nil, nil])
    }

    /// In an encrypted room with a canonical alias: Copy Link puts the alias's link on the pasteboard; the Encryption row
    /// pushes the Encryption page, whose "Send message keys to:" reads Use Default and, once Only People I've Verified is
    /// chosen, reads that choice when the store has it. The row's chosen item is compared by what it does, never by its
    /// place in the list.
    @Test func roomControlsCopyTheLinkAndOpenTheEncryptionPage() async throws {
        // Arrange
        let state = [
            SceneState(type: "m.room.canonical_alias", content: ##"{"alias":"#design:fabric.test"}"##),
            SceneState(type: "m.room.encryption", content: #"{"algorithm":"m.megolm.v1.aes-sha2"}"#),
        ]
        let open = try await OpenWindow.launch(rooms: 1, state: [0: state])
        let window = open.window
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("details-\(UUID().uuidString)"))
        window.pane.pasteboard = pasteboard
        try await open.show(open.rooms[0])
        window.perform(.toggleInspector)
        await open.commandsSettled()
        let sheet = try #require(window.details.sheet)
        let chosen = { () -> DetailsCommand? in
            for row in sheet.pages.last?.cards?.cards.flatMap(\.rows) ?? [] {
                if case .choice(let choice) = row, choice.items.indices.contains(choice.chosen) {
                    return choice.items[choice.chosen].command
                }
            }
            return nil
        }

        // Act
        sheet.handle(.copyLink)
        let link = pasteboard.string(forType: .string)
        sheet.handle(.encryption)
        let pageTitle = sheet.pages.last?.title
        let first = chosen()
        sheet.handle(.keySharing(.verifiedPeople))
        await open.scene.settle { chosen() == .keySharing(.verifiedPeople) }
        let afterChoice = chosen()
        pasteboard.releaseGlobally()
        await open.close()

        // Assert
        #expect(link == "https://matrix.to/#/%23design:fabric.test")
        #expect(pageTitle == L10n.detailsEncryptionPage())
        #expect(first == .keySharing(nil))
        #expect(afterChoice == .keySharing(.verifiedPeople))
    }

    /// Each item of the Encryption page's "Send message keys to:", found by the words the person reads, writes the policy
    /// those words name, whatever its place in the list: Everyone… every device, Devices their owners verified the
    /// default's cross-signed devices, Also people who don't verify the identityless too, Only people I've verified the
    /// verified people; Use Default removes the conversation's own choice. Each choice is read back from the store and
    /// shown as the row's chosen item.
    @Test func eachKeySharingItemWritesThePolicyItsWordsName() async throws {
        // Arrange
        let encryption = SceneState(type: "m.room.encryption", content: #"{"algorithm":"m.megolm.v1.aes-sha2"}"#)
        let open = try await OpenWindow.launch(rooms: 1, state: [0: [encryption]])
        let room = open.rooms[0]
        try await open.show(room)
        open.window.perform(.toggleInspector)
        await open.commandsSettled()
        let sheet = try #require(open.window.details.sheet)
        sheet.handle(.encryption)
        let row = { () -> DetailsChoiceRow? in
            for row in sheet.pages.last?.cards?.cards.flatMap(\.rows) ?? [] {
                if case .choice(let choice) = row {
                    return choice
                }
            }
            return nil
        }
        let meanings: [(words: String, policy: RoomSharingPolicy)] = [
            (L10n.detailsKeysEveryone(), .overrides(.allDevices)), (L10n.detailsKeysVerifiedDevices(), .overrides(.crossSignedOnly)),
            (L10n.detailsKeysUnverifiedPeople(), .overrides(.crossSignedOrIdentityless)),
            (L10n.detailsKeysVerifiedPeople(), .overrides(.verifiedUsersOnly)),
            (L10n.detailsKeysUseDefault(policy: L10n.detailsKeysEveryone()), .inheritsAccount),
        ]
        let key = open.account.key

        // Act
        var stored: [RoomSharingPolicy] = []
        var shown: [String] = []
        for meaning in meanings {
            guard let item = row()?.items.first(where: { $0.title == meaning.words }) else {
                Issue.record("no item reads \(meaning.words): \(String(describing: row()?.items.map(\.title)))")
                continue
            }
            sheet.handle(item.command)
            await open.scene.settle(untilAsync: {
                (try? await open.scene.read(key) { snapshot throws(StoreFailure) in try SharingPolicyStore.settings(of: room, in: snapshot).room })
                    == meaning.policy
            })
            stored.append(try await open.scene.read(key) { snapshot throws(StoreFailure) in try SharingPolicyStore.settings(of: room, in: snapshot).room })
            await open.scene.settle { row().map { $0.items[$0.chosen].title } == meaning.words }
            shown.append(row().map { $0.items[$0.chosen].title } ?? "")
        }
        await open.close()

        // Assert
        #expect(stored == meanings.map(\.policy))
        #expect(shown == meanings.map(\.words))
    }

    /// The space tile's menu opens the space's sheet; Add Conversations… lists Room 1 (not yet in the space) and not
    /// Room 0, and choosing Room 1 queues the space's edit and takes its row away; Browse Conversations closes the sheet
    /// and opens the space browser in the conversation card, no sheet (A101).
    @Test func spaceTileMenuOpensTheSheetWhoseControlsAct() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2) { scene, account in
            let power = SceneState(type: "m.room.power_levels", content: #"{"users":{"@alice:fabric.test":100,"@me:fabric.test":100}}"#)
            try await scene.join([SceneRoom(room: Self.space, name: "Work", children: [try RoomId("!room0:fabric.test")], state: [power])], in: account.key)
        }
        let window = open.window
        await open.scene.settle { open.session.rail.tiles.count == 1 }
        let menu = try #require(open.session.rail.tiles.first?.menu)
        let rows = { Self.conversations(in: window.details.sheet?.pages.last?.cards?.cards ?? []) }

        // Act
        let titles = menu.items.map(\.title)
        menu.performActionForItem(at: 0)
        await open.commandsSettled()
        let opened = window.details.room
        let sheet = try #require(window.details.sheet)
        sheet.handle(.addConversations)
        await open.scene.settle { !rows().isEmpty }
        let offered = rows()
        sheet.handle(.addConversation(open.rooms[1]))
        await open.scene.settle { rows().isEmpty }
        let afterAdding = rows()
        let kinds = try await open.intentKinds(holding: "sync.sharedDocumentEdit", orOnceEnded: {})
        sheet.pop()
        let formsBefore = window.statistics.formsPresented
        sheet.handle(.browseConversations)
        let form = window.details.form
        let formsAfter = window.statistics.formsPresented
        let browser = window.spaceBrowserPage != nil
        await open.close()

        // Assert
        #expect(titles.first == L10n.menuSpaceDetails())
        #expect(opened == Self.space)
        #expect(offered == [.addConversation(open.rooms[1])])
        #expect(afterAdding.isEmpty)
        #expect(kinds.contains("sync.sharedDocumentEdit"))
        #expect(form == DetailsForm.none)
        #expect(browser, "Browse Conversations did not open the space browser")
        #expect(formsAfter == formsBefore)
    }

    /// A space whose members are lazily loaded, for which the server counts 2,000 joined members, shows "2,000" in its
    /// Members row rather than the handful of members the store holds.
    @Test func spaceMembersRowCountsTheServersCount() async throws {
        // Arrange
        let big = try RoomId("!big-space:fabric.test")
        let state = [
            #"{"event_id":"$big-create:fabric.test","type":"m.room.create","state_key":"","sender":"@alice:fabric.test","origin_server_ts":1700000500000,"content":{"room_version":"11","type":"m.space"}}"#,
            #"{"event_id":"$big-name:fabric.test","type":"m.room.name","state_key":"","sender":"@alice:fabric.test","origin_server_ts":1700000500001,"content":{"name":"Big Space"}}"#,
            #"{"event_id":"$big-alice:fabric.test","type":"m.room.member","state_key":"@alice:fabric.test","sender":"@alice:fabric.test","origin_server_ts":1700000500002,"content":{"membership":"join"}}"#,
            #"{"event_id":"$big-me:fabric.test","type":"m.room.member","state_key":"@me:fabric.test","sender":"@me:fabric.test","origin_server_ts":1700000500003,"content":{"membership":"join"}}"#,
        ].joined(separator: ",")
        let sync =
            #"{"next_batch":"s1","rooms":{"join":{"\#(big.rawValue)":{"summary":{"m.joined_member_count":2000,"m.heroes":["@alice:fabric.test"]},"state":{"events":[\#(state)]},"timeline":{"events":[],"limited":false}}}}}"#
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in
            scene.transport.answer(.get, RoomLinksCompositionTests.syncPath, status: 200, body: sync)
        }
        await open.scene.settle { open.session.rail.displayed.contains { $0.id == big } }
        let window = open.window
        let members = { () -> String? in
            for row in window.details.sheet?.content.about.flatMap(\.rows) ?? [] {
                if case .staticValue(_, let title, let value) = row, title == L10n.detailsMembersRow() {
                    return value
                }
            }
            return nil
        }

        // Act
        window.showSpaceDetails(big)
        await open.commandsSettled()
        await open.scene.settle { members() == 2_000.formatted() }
        let shown = members()
        await open.close()

        // Assert
        #expect(shown == 2_000.formatted())
    }

    /// The profile panel of the one-to-one conversation: its ⋯ menu copies Carol's user ID and blocks her after asking
    /// (an `m.ignored_user_list` edit); Shared Conversations pushes its page over the profile, listing the conversation
    /// with Carol, and back returns to the profile.
    @Test func profilePanelMenuAndSharedConversationsAct() async throws {
        // Arrange
        let open = try await Self.launchWithDirectChat()
        let window = open.window
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("details-\(UUID().uuidString)"))
        window.pane.pasteboard = pasteboard
        try await open.show(Self.direct)
        window.perform(.toggleInspector)
        await open.commandsSettled()
        let panel = try #require(window.details.panel)
        let rows = { Self.conversations(in: panel.pages.last?.cards?.cards ?? []) }
        await open.scene.settle {
            panel.body.cardViews.flatMap(\.rowViews).contains { $0.rowCommand == .sharedConversations && $0.detail?.stringValue == "1" }
        }
        let sharing = try #require(panel.body.cardViews.flatMap(\.rowViews).first { $0.rowCommand == .sharedConversations })
        sharing.layoutSubtreeIfNeeded()
        let mark = sharing.subviews.compactMap { $0 as? DetailsDisclosureMark }.first
        let count = sharing.detail

        // Act
        let menu = try #require(panel.body.overflowMenu?())
        let titles = menu.items.filter { !$0.isSeparatorItem }.map(\.title)
        menu.performActionForItem(at: 0)
        let copied = pasteboard.string(forType: .string)
        let block = try #require(menu.items.firstIndex { $0.title == L10n.detailsBlockPerson(name: UserText("Carol Chen")) })
        menu.performActionForItem(at: block)
        let kinds = try await open.intentKinds(holding: "sync.sharedDocumentEdit", orOnceEnded: {})
        let asked = open.scene.prompts.confirmations.map(\.message)
        _ = panel.body.cardViews.flatMap(\.rowViews).first { $0.rowCommand == .sharedConversations }?.accessibilityPerformPress()
        await open.scene.settle { !rows().isEmpty }
        let pageTitle = panel.header.titleLabel.stringValue
        let shared = rows()
        panel.header.back.performClick(nil)
        let afterBack = (pages: panel.pages.count, title: panel.header.titleLabel.stringValue)
        pasteboard.releaseGlobally()
        await open.close()

        // Assert
        #expect(titles.first == L10n.detailsCopyUserID())
        #expect(copied == Self.carol.rawValue)
        #expect(asked == [L10n.detailsBlockQuestion(name: UserText("Carol Chen"))])
        #expect(kinds.contains("sync.sharedDocumentEdit"))
        #expect(mark?.image != nil && mark?.frame.size == CGSize(width: 15, height: 15))
        #expect(count?.isHidden == false && count?.stringValue == "1")
        #expect(pageTitle == L10n.detailsSharedConversations())
        #expect(shared == [.openConversation(Self.direct)])
        #expect(afterBack.pages == 0)
        #expect(afterBack.title == L10n.detailsProfile())
    }

    /// A conversation the user was removed from offers Forget Conversation… in its sheet; choosing it asks once, naming
    /// the conversation by its own name though the list, scoped to a space, does not show it, and sends
    /// `POST /rooms/{roomId}/forget`, closing the sheet; once the user confirmed, its switches leave this Mac while
    /// another conversation's stay.
    @Test func forgetConversationForgetsAHeldConversation() async throws {
        // Arrange
        let forget = "/_matrix/client/v3/rooms/!room0:fabric.test/forget"
        let open = try await OpenWindow.launch(rooms: 2, space: "Work", spaceChildren: [1]) { scene, account in
            try await scene.leave(try RoomId("!room0:fabric.test"), sender: AppScene.alice, reason: nil, in: account.key)
        }
        open.scene.transport.answer(.post, forget, status: 200, body: "{}")
        let window = open.window
        window.perform(.space(.one))
        await open.scene.settle { open.session.list.displayed.map(\.id) == [open.rooms[1]] }
        try await open.show(open.rooms[0], expecting: .held)
        let listed = open.session.list.displayed.map(\.id)
        window.perform(.toggleInspector)
        await open.commandsSettled()
        let sheet = try #require(window.details.sheet)
        let offersForget = sheet.content.about.flatMap(\.rows).contains { row in
            if case .action(_, _, true, .forget) = row { true } else { false }
        }
        let switches = window.parts.conversations
        switches.set(.readReceipts, of: open.rooms[0], account: open.account.key, to: false)
        switches.set(.readReceipts, of: open.rooms[1], account: open.account.key, to: false)

        // Act
        sheet.handle(.forget)
        await open.scene.settle { open.scene.transport.count(.post, forget) == 1 }
        let asked = open.scene.prompts.confirmations.map(\.message)
        let sent = open.scene.transport.count(.post, forget)
        let form = window.details.form
        let kept = [open.rooms[0], open.rooms[1]].map { switches.value(.readReceipts, of: $0, account: open.account.key) }
        await open.close()

        // Assert
        #expect(listed == [open.rooms[1]])
        #expect(offersForget)
        #expect(asked == [L10n.detailsForgetQuestion(name: "Room 0")])
        #expect(sent == 1)
        #expect(form == DetailsForm.none)
        #expect(kept == [nil, false])
    }

    /// With no conversation shown View › Show Details and Conversation Details are disabled; with a room shown the
    /// header's title opens its sheet and Conversation Details leaves it open; in the one-to-one conversation
    /// Conversation Details opens the profile panel. Neither opens the old room info.
    @Test func headerTitleAndConversationDetailsOpenTheDetails() async throws {
        // Arrange
        let open = try await Self.launchWithDirectChat()
        let window = open.window
        await open.commandsSettled()
        open.session.showNoRoom()
        let offeredWithNone = [window.canPerform(.toggleInspector), window.canPerform(.roomInfo)]

        // Act
        try await open.show(open.rooms[0])
        let offeredWithRoom = [window.canPerform(.toggleInspector), window.canPerform(.roomInfo)]
        window.header.onDetails()
        await open.commandsSettled()
        let fromTitle = window.details.form
        window.perform(.roomInfo)
        await open.commandsSettled()
        let afterMenu = window.details.form
        let inspectorWithSheet = window.inspector.content
        window.perform(.toggleInspector)
        try await open.show(Self.direct)
        window.perform(.roomInfo)
        await open.commandsSettled()
        let direct = (form: window.details.form, inspector: window.inspector.content)
        await open.close()

        // Assert
        #expect(offeredWithNone == [false, false])
        #expect(offeredWithRoom == [true, true])
        #expect(fromTitle == .sheet)
        #expect(afterMenu == .sheet)
        #expect(inspectorWithSheet != .roomInfo(open.rooms[0]))
        #expect(direct.form == .panel)
        #expect(direct.inspector == .profile(Self.carol))
    }

    /// Carol's photo on her Members row subscribes to her avatar; closing the sheet releases that subscription, though
    /// the table never reports its rows removed.
    @Test func closingTheSheetReleasesTheMembersPhotos() async throws {
        // Arrange
        let photo = "mxc://fabric.test/carol"
        let member =
            #"{"event_id":"$carol-photo:fabric.test","type":"m.room.member","state_key":"@carol:fabric.test","sender":"@carol:fabric.test","origin_server_ts":1700000400000,"content":{"membership":"join","displayname":"Carol","avatar_url":"\#(photo)"}}"#
        let sync = #"{"next_batch":"s1","rooms":{"join":{"!room0:fabric.test":{"state":{"events":[\#(member)]},"timeline":{"events":[],"limited":false}}}}}"#
        let open = try await OpenWindow.launch(rooms: 1, crowdedIn: [0]) { scene, _ in
            scene.transport.answer(.get, RoomLinksCompositionTests.syncPath, status: 200, body: sync)
        }
        let window = open.window
        try await open.show(open.rooms[0])
        window.perform(.toggleInspector)
        await open.commandsSettled()
        await open.scene.settle { window.details.feed?.shown?.groups.flatMap(\.members).contains { $0.photo != nil } == true }
        let sheet = try #require(window.details.sheet)
        sheet.select(.members)
        window.details.sheetWindow?.layoutIfNeeded()
        sheet.members.table.layoutSubtreeIfNeeded()
        let held = sheet.members.photoSubscriptions

        // Act
        window.perform(.toggleInspector)
        let afterClose = sheet.members.photoSubscriptions
        await open.close()

        // Assert
        #expect(held == 1)
        #expect(afterClose == 0)
    }

    /// The Members tab follows the presence the runtime receives: Alice's row has none before any report, Slack's dot
    /// once she is online, its ring once she is away, and the row drawn on screen carries the dot after her name.
    @Test func membersTabFollowsReceivedPresence() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1) { scene, account in
            try await scene.name(AppScene.alice, "Alice Liddell", in: try RoomId("!room0:fabric.test"), of: account.key)
        }
        await open.waitUntilOwned()
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        let alice = { window.details.feed?.shown?.groups.flatMap(\.members).first { $0.id == AppScene.alice } }
        window.openConversationDetails(tab: .members)
        await open.scene.settle { alice() != nil }
        let before = alice()?.presence

        // Act
        open.scene.transport.answer(.get, WindowHeaderPeopleTests.syncPath, status: 200, body: WindowHeaderPeopleTests.presence("p1", #"{"presence":"online"}"#))
        await open.scene.settle { alice()?.presence == .online }
        let online = alice()?.presence
        let sheet = try #require(window.details.sheet)
        window.details.sheetWindow?.layoutIfNeeded()
        sheet.members.table.layoutSubtreeIfNeeded()
        let row = try #require(sheet.members.rows.firstIndex { if case .member(let member) = $0 { member.id == AppScene.alice } else { false } })
        let cell = try #require(sheet.members.table.view(atColumn: 0, row: row, makeIfNecessary: true))
        cell.layoutSubtreeIfNeeded()
        let drawnDot = cell.subviews.flatMap(\.subviews).compactMap { $0 as? NSTextField }.contains { field in
            let text = field.attributedStringValue
            return text.string.hasPrefix("Alice Liddell") && text.containsAttachments(in: NSRange(location: 0, length: text.length))
        }
        open.scene.transport.answer(.get, WindowHeaderPeopleTests.syncPath, status: 200, body: WindowHeaderPeopleTests.presence("p2", #"{"presence":"unavailable"}"#))
        await open.scene.settle { alice()?.presence == .away }
        let away = alice()?.presence
        await open.close()

        // Assert
        #expect(before == nil)
        #expect(online == .online)
        #expect(drawnDot)
        #expect(away == .away)
    }
}

/// Slack's profile card over the production window (DESIGN.md 3.13.3, `people/023`): a click on a person opens it.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ProfileCardCompositionTests {
    /// The card names Alice by her stored member event and asks the server nothing; it offers Message and View Profile,
    /// and View Profile opens her person page in the profile panel, closing the card; the user's own card has no
    /// Message.
    @Test func profileCardAsksNothingAndOpensTheProfile() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1) { scene, account in
            try await scene.name(AppScene.alice, "Alice Liddell", in: try RoomId("!room0:fabric.test"), of: account.key)
        }
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        let profile = "/_matrix/client/v3/profile/@alice:fabric.test"
        let asked = open.scene.transport.count(.get, profile)
        let room = try #require(open.rooms.first)

        // Act
        window.showProfileCard(of: AppScene.alice, in: open.session, at: CGPoint(x: 200, y: 300))
        await open.commandsSettled()
        let card = window.details.card
        let askedByCard = open.scene.transport.count(.get, profile)
        card?.press(.viewProfile)
        await open.commandsSettled()
        let afterView = (card: window.details.card, form: window.details.form, person: window.details.panel?.content.userID)
        let header = window.details.panel?.header
        let context = header?.conversationLink
        let hasContext = context?.isHidden == false && context?.title == window.header.content?.name && header?.height == 78
        window.focus.focus(.timeline(room))
        let focusBeforeLink = window.focus.current
        context?.performClick(nil)
        let focusedRoom = window.focus.current
        window.showProfileCard(of: AppScene.me, in: open.session, at: CGPoint(x: 200, y: 300))
        await open.commandsSettled()
        let own = window.details.card?.content
        await open.close()

        // Assert
        #expect(card?.content.name == "Alice Liddell")
        #expect(card?.content.isYou == false)
        #expect(card?.content.offersMessage == true)
        #expect(card?.buttons.map(\.command) == [.message, .viewProfile])
        #expect(askedByCard == asked)
        #expect(window.statistics.profileCards == [AppScene.alice, AppScene.me])
        #expect(afterView.card == nil)
        #expect(afterView.form == .panel)
        #expect(afterView.person == AppScene.alice.rawValue)
        #expect(hasContext)
        #expect(focusBeforeLink == .timeline(room))
        #expect(focusedRoom == .mainComposer(room))
        #expect(own?.offersMessage == false)
        #expect(own?.isYou == true)
    }

    /// A click on a person opens the profile card where it landed; the same person reached with no click (a link, View
    /// Profile in a menu) opens the person page in the profile panel instead, and no card.
    @Test func aClickOpensTheCardAndNoClickThePanel() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1) { scene, account in
            try await scene.name(AppScene.alice, "Alice Liddell", in: try RoomId("!room0:fabric.test"), of: account.key)
        }
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window

        // Act
        window.showProfile(AppScene.alice, of: open.account.key, click: CGPoint(x: 240, y: 320))
        await open.scene.settle { window.details.card != nil }
        let clicked = (card: window.details.card?.content.userID, form: window.details.form)
        window.closeProfileCard()
        window.showProfile(AppScene.alice, of: open.account.key, click: nil)
        await open.scene.settle { window.details.panel != nil }
        let linked = (card: window.details.card, form: window.details.form, person: window.details.panel?.content.userID)
        let hasContext = window.details.panel?.header.conversationLink.isHidden == false
        await open.close()

        // Assert
        #expect(clicked.card == AppScene.alice.rawValue)
        #expect(clicked.form == DetailsForm.none)
        #expect(linked.card == nil)
        #expect(linked.form == .panel)
        #expect(linked.person == AppScene.alice.rawValue)
        #expect(!hasContext)
    }

    /// Two names clicked quickly (Alice's, then the user's own): the store read of Alice's card is held, as a slow store
    /// would hold it, the second card shows, then Alice's read lands. The second card stays, and it is the only one open; without
    /// the order kept, the first person's card replaced it, pointing at the second name.
    @Test func aCardWhoseReadLandsAfterALaterClickShowsNothing() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1) { scene, account in
            try await scene.name(AppScene.alice, "Alice Liddell", in: try RoomId("!room0:fabric.test"), of: account.key)
        }
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        let held = HeldFirstPass()
        window.profileCardRead = { _ in await held.pass() }
        open.scene.waitEndedOnlyByTheTest(HeldGate.wait)
        window.showProfileCard(of: AppScene.alice, in: open.session, at: CGPoint(x: 200, y: 300))
        await open.scene.settle { held.gate.waiting == 1 }
        window.showProfileCard(of: AppScene.me, in: open.session, at: CGPoint(x: 200, y: 340))
        await open.scene.settle { window.details.card != nil }
        let popover = window.profileCardPopover

        // Act
        held.gate.release()
        await open.scene.settle { held.firstLanded }
        _ = await open.scene.rest()
        let shown = window.details.card?.content.userID
        let samePopover = window.profileCardPopover === popover
        let cards = window.statistics.profileCards
        await open.close()

        // Assert
        #expect(shown == AppScene.me.rawValue, "the card open is \(String(describing: shown))")
        #expect(samePopover)
        #expect(cards == [AppScene.me])
    }

    /// Either leaving the click's conversation or dismissing its pending card invalidates the opening.
    @Test(arguments: [false, true])
    func leavingOrDismissingAPendingProfileCardKeepsItClosed(changesRoom: Bool) async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 1)
        let first = try #require(open.rooms.first)
        let next = try #require(open.rooms.last)
        try await open.showRoomWithRows(first)
        let window = open.window
        let held = HeldFirstPass()
        window.profileCardRead = { _ in await held.pass() }
        open.scene.waitEndedOnlyByTheTest(HeldGate.wait)
        window.showProfileCard(of: AppScene.alice, in: open.session, at: CGPoint(x: 200, y: 300))
        await open.scene.settle { held.gate.waiting == 1 }

        // Act
        if changesRoom {
            try await open.showRoomWithRows(next)
        } else {
            window.closeProfileCard()
        }
        held.gate.release()
        await open.scene.settle { held.firstLanded }
        _ = await open.scene.rest()
        let card = window.details.card
        let shown = window.statistics.profileCards
        await open.close()

        // Assert
        #expect(card == nil)
        #expect(shown.isEmpty)
    }

    /// The card shows the presence and status message the runtime received for Alice: online is Slack's dot, unavailable
    /// its ring; Message starts the direct chat with her (nobody shares one with her yet) and closes the card.
    @Test func cardShowsReceivedPresenceAndMessageStartsTheChat() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1) { scene, account in
            try await scene.name(AppScene.alice, "Alice Liddell", in: try RoomId("!room0:fabric.test"), of: account.key)
        }
        await open.waitUntilOwned()
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        let presence = { open.session.surface.ephemeral.snapshot().presence[AppScene.alice]?.state }

        // Act
        open.scene.transport.answer(
            .get, WindowHeaderPeopleTests.syncPath, status: 200,
            body: WindowHeaderPeopleTests.presence("p1", #"{"presence":"online","status_msg":"In a meeting"}"#))
        await open.scene.settle { presence() == "online" }
        window.showProfileCard(of: AppScene.alice, in: open.session, at: CGPoint(x: 200, y: 300))
        await open.scene.settle { window.details.card != nil }
        let online = window.details.card?.content
        open.scene.transport.answer(.get, WindowHeaderPeopleTests.syncPath, status: 200, body: WindowHeaderPeopleTests.presence("p2", #"{"presence":"unavailable"}"#))
        await open.scene.settle { presence() == "unavailable" }
        window.showProfileCard(of: AppScene.alice, in: open.session, at: CGPoint(x: 200, y: 300))
        await open.scene.settle { window.details.card != nil && window.details.card?.content.presence != .online }
        let away = window.details.card
        away?.press(.message)
        await open.scene.settle { window.newMessage?.pane.people == [AppScene.alice] && window.pane.newConversationComposer != nil }
        let intents = try await open.scene.intentKinds(of: open.account.key)
        let afterMessage = window.details.card
        await open.close()

        // Assert
        #expect(online?.presence == .online)
        #expect(online?.status == "In a meeting")
        #expect(away?.content.presence == .away)
        #expect(away?.content.status == nil)
        #expect(afterMessage == nil)
        #expect(!intents.contains("sync.openDM"))
    }

    /// A card opened for someone whose presence sync never reported and whose profile panel was never opened asks for both
    /// as it opens: it shows the presence, the status message and the local time the server holds for them (C-431, C-337).
    /// Mistake: the card drawn from what the window happens to hold, with no presence, status or Local Time.
    @Test func cardAsksForPresenceAndLocalTimeItDoesNotHold() async throws {
        // Arrange
        let facts = try AccountPolicyCompositionTests.facts(versions: ["v1.16"])
        let open = try await OpenWindow.launch(rooms: 1, messages: 1) { scene, account in
            try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
                try ServerFactsRecord.record(facts, in: &txn)
            }
            try await scene.name(AppScene.alice, "Alice Liddell", in: try RoomId("!room0:fabric.test"), of: account.key)
        }
        await open.waitUntilOwned()
        open.scene.transport.answer(.get, "/_matrix/client/v3/profile/@alice:fabric.test", status: 200, body: #"{"displayname":"Alice Liddell","m.tz":"Asia/Tokyo"}"#)
        open.scene.transport.answer(
            .get, "/_matrix/client/v3/presence/@alice:fabric.test/status", status: 200, body: #"{"presence":"online","status_msg":"At the lake"}"#)
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        let tokyo = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let heldBefore = open.session.surface.ephemeral.snapshot().presence[AppScene.alice]

        // Act
        window.showProfileCard(of: AppScene.alice, in: open.session, at: CGPoint(x: 200, y: 300))
        await open.scene.settle { window.details.card != nil }
        let card = window.details.card?.content
        let expected = MainWindowController.localTime(in: .shared(tokyo), at: TimeFormatter.date(of: window.parts.echoClock.now()), locale: window.parts.locale)
        await open.close()

        // Assert
        #expect(heldBefore == nil)
        #expect(card?.presence == .online)
        #expect(card?.status == "At the lake")
        #expect(card?.localTime != nil && card?.localTime == expected?.time)
    }

    /// A guest receives no presence (owner decision 13): Alice's online report shows no dot and no status on the
    /// guest's card, which offers no Message either.
    @Test func guestCardShowsNoPresence() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, access: .guest) { scene, account in
            try await scene.name(AppScene.alice, "Alice Liddell", in: try RoomId("!room0:fabric.test"), of: account.key)
        }
        await open.waitUntilOwned()
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window

        // Act
        open.scene.transport.answer(
            .get, WindowHeaderPeopleTests.syncPath, status: 200,
            body: WindowHeaderPeopleTests.presence("p1", #"{"presence":"online","status_msg":"In a meeting"}"#))
        await open.scene.settle { open.session.surface.ephemeral.snapshot().presence[AppScene.alice]?.state == "online" }
        window.showProfileCard(of: AppScene.alice, in: open.session, at: CGPoint(x: 200, y: 300))
        await open.scene.settle { window.details.card != nil }
        let card = window.details.card?.content
        await open.close()

        // Assert
        #expect(card?.presence == nil)
        #expect(card?.status == nil)
        #expect(card?.offersMessage == false)
    }

    /// The Members menu, pushed page and card offer the same existing chat to a guest, with no draft creation.
    @Test func guestMessageOnlyOpensAnExistingChat() async throws {
        // Arrange
        let room = try RoomId("!room1:fabric.test")
        let open = try await OpenWindow.launch(rooms: 2, messages: 1, crowdedIn: [0], access: .guest) { scene, account in
            try await scene.syncGlobalAccountData(type: "m.direct", content: #"{"@alice:fabric.test":["\#(room.rawValue)"]}"#, in: account.key)
        }
        let sheet = try await MemberMenuCompositionTests.openMembers(of: open)
        let message = L10n.detailsMessage()
        let offers = { (user: UserId) in
            sheet.members.memberMenu?(user)?.items.contains { $0.title == message } == true
        }
        await open.scene.settle { offers(AppScene.alice) }
        let offeredToAlice = offers(AppScene.alice)
        let offeredToCarol = offers(MemberMenuCompositionTests.carol)

        // Act
        sheet.handle(.member(AppScene.alice))
        await open.scene.settle { sheet.pages.last?.profile?.content.buttons.contains(.message) == true }
        let offeredOnPage = sheet.pages.last?.profile?.content.buttons.contains(.message)
        let window = open.window
        window.perform(.toggleInspector)
        window.showProfileCard(of: AppScene.alice, in: open.session, at: CGPoint(x: 200, y: 300))
        await open.scene.settle { window.details.card != nil }
        let card = window.details.card
        card?.press(.message)
        await open.scene.settle { open.session.shownRoom == room }
        let landed = open.session.shownRoom
        let draft = window.newMessage
        await open.close()

        // Assert
        #expect(offeredToAlice && !offeredToCarol)
        #expect(offeredOnPage == true && card?.content.offersMessage == true)
        #expect(landed == room && draft == nil)
    }

    /// The person's photo is asked of the media repository for the profile card (from a click, the photo their member
    /// event names) and for the person page in the profile panel (from a link, the photo their profile names), so each
    /// shows it in place of the default avatar; a person without one is asked for nothing.
    @Test func cardAndPersonPageAskForThePersonsPhoto() async throws {
        // Arrange
        let photo = try MxcUri("mxc://fabric.test/alice-face")
        let open = try await OpenWindow.launch(rooms: 1, messages: 1) { scene, account in
            try await scene.name(AppScene.alice, "Alice Liddell", avatar: photo.rawValue, in: try RoomId("!room0:fabric.test"), of: account.key)
        }
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        open.scene.transport.answer(
            .get, "/_matrix/client/v3/profile/@alice:fabric.test", status: 200, body: #"{"displayname":"Alice Liddell","avatar_url":"\#(photo.rawValue)"}"#)

        // Act
        window.showProfile(AppScene.alice, of: open.account.key, click: CGPoint(x: 200, y: 300))
        await open.scene.settle { window.details.card != nil }
        let byCard = window.statistics.profilePhotos
        window.closeProfileCard()
        window.showProfile(AppScene.alice, of: open.account.key, click: nil)
        await open.scene.settle { window.details.panel != nil && window.statistics.profilePhotos.count == 2 }
        let byPage = window.statistics.profilePhotos
        window.showProfile(AppScene.me, of: open.account.key, click: CGPoint(x: 200, y: 300))
        await open.scene.settle { window.details.card?.content.userID == AppScene.me.rawValue }
        let byOwnCard = window.statistics.profilePhotos
        await open.close()

        // Assert
        #expect(byCard == [photo])
        #expect(byPage == [photo, photo])
        #expect(byOwnCard == [photo, photo])
    }

    /// The card names and pictures the person from one member event, the conversation's where they were clicked: Alice
    /// is "Alice Two" with her second photo in the second room and "Alice One" with her first in the first, never one
    /// room's name with another's photo. The person page takes both from her profile's one answer.
    @Test func cardAndPageNameAndPictureThePersonFromOneSource() async throws {
        // Arrange
        let first = try MxcUri("mxc://fabric.test/alice-one")
        let second = try MxcUri("mxc://fabric.test/alice-two")
        let global = try MxcUri("mxc://fabric.test/alice-global")
        let open = try await OpenWindow.launch(rooms: 2, messages: 1) { scene, account in
            try await scene.name(AppScene.alice, "Alice One", avatar: first.rawValue, in: try RoomId("!room0:fabric.test"), of: account.key)
            try await scene.name(AppScene.alice, "Alice Two", avatar: second.rawValue, in: try RoomId("!room1:fabric.test"), of: account.key)
        }
        let window = open.window
        open.scene.transport.answer(
            .get, "/_matrix/client/v3/profile/@alice:fabric.test", status: 200, body: #"{"displayname":"Alice Global","avatar_url":"\#(global.rawValue)"}"#)

        // Act
        try await open.showRoomWithRows(open.rooms[1])
        window.showProfile(AppScene.alice, of: open.account.key, click: CGPoint(x: 200, y: 300))
        await open.scene.settle { window.details.card != nil }
        let inSecond = (name: window.details.card?.content.name, photos: window.statistics.profilePhotos)
        window.closeProfileCard()
        try await open.showRoomWithRows(open.rooms[0])
        window.showProfile(AppScene.alice, of: open.account.key, click: CGPoint(x: 200, y: 300))
        await open.scene.settle { window.details.card != nil }
        let inFirst = (name: window.details.card?.content.name, photos: window.statistics.profilePhotos)
        window.closeProfileCard()
        window.showProfile(AppScene.alice, of: open.account.key, click: nil)
        await open.scene.settle { window.details.panel?.content.name == "Alice Global" && window.statistics.profilePhotos.count == 3 }
        let page = (name: window.details.panel?.content.name, photos: window.statistics.profilePhotos)
        await open.close()

        // Assert
        #expect(inSecond.name == "Alice Two")
        #expect(inSecond.photos == [second])
        #expect(inFirst.name == "Alice One")
        #expect(inFirst.photos == [second, first])
        #expect(page.name == "Alice Global")
        #expect(page.photos == [second, first, global])
    }

    /// View Profile on the card in a conversation opens the person page with the name and picture that conversation shows
    /// for Alice (hers for that room), and the page keeps them after her profile answers with others; opened outside any
    /// conversation, the page shows her profile's (the lead's decision of 2026-11-18: inside a conversation a person looks
    /// the same everywhere).
    @Test func thePageOpenedFromAConversationKeepsTheConversationsNameAndPicture() async throws {
        // Arrange
        let (open, second, global) = try await Self.aliceInTwoRooms()
        let window = open.window
        let profile = "/_matrix/client/v3/profile/@alice:fabric.test"

        // Act
        try await open.showRoomWithRows(open.rooms[1])
        window.showProfile(AppScene.alice, of: open.account.key, click: CGPoint(x: 200, y: 300))
        await open.scene.settle { window.details.card != nil }
        window.details.card?.press(.viewProfile)
        await open.scene.settle { open.scene.transport.count(.get, profile) > 0 && window.details.panel?.content.name != AppScene.alice.rawValue }
        await open.commandsSettled()
        let fromConversation = (name: window.details.panel?.content.name, photos: window.statistics.profilePhotos)
        window.showProfile(AppScene.alice, of: open.account.key, click: nil)
        await open.scene.settle { window.details.panel?.content.name == "Alice Global" }
        let outside = (name: window.details.panel?.content.name, photos: window.statistics.profilePhotos)
        await open.close()

        // Assert
        #expect(fromConversation.name == "Alice Two")
        #expect(fromConversation.photos.last == second, "the page asked \(fromConversation.photos)")
        #expect(!fromConversation.photos.contains(global), "the page swapped her picture for her profile's")
        #expect(outside.name == "Alice Global")
        #expect(outside.photos.last == global)
    }

    /// Alice named "Alice One" with one picture in the first room and "Alice Two" with another in the second; her profile
    /// answers "Alice Global" with a third.
    static func aliceInTwoRooms() async throws -> (OpenWindow, MxcUri, MxcUri) {
        let first = try MxcUri("mxc://fabric.test/alice-one")
        let second = try MxcUri("mxc://fabric.test/alice-two")
        let global = try MxcUri("mxc://fabric.test/alice-global")
        let open = try await OpenWindow.launch(rooms: 2, messages: 1) { scene, account in
            try await scene.name(AppScene.alice, "Alice One", avatar: first.rawValue, in: try RoomId("!room0:fabric.test"), of: account.key)
            try await scene.name(AppScene.alice, "Alice Two", avatar: second.rawValue, in: try RoomId("!room1:fabric.test"), of: account.key)
        }
        open.scene.transport.answer(
            .get, "/_matrix/client/v3/profile/@alice:fabric.test", status: 200, body: #"{"displayname":"Alice Global","avatar_url":"\#(global.rawValue)"}"#)
        return (open, second, global)
    }

    /// A profile card its popover card closed (a click outside, Escape) is released at once with its popover and its
    /// photo subscription, not kept until the next card or panel opens, through the account scope's one close path: the
    /// scope forgets the card as it closes, and a second closing finds nothing to close. The card is Slack's own popover
    /// card, never a system `NSPopover`.
    @Test func aCardItsPopoverClosedIsReleased() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1) { scene, account in
            try await scene.name(AppScene.alice, "Alice Liddell", avatar: "mxc://fabric.test/alice-face", in: try RoomId("!room0:fabric.test"), of: account.key)
        }
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        window.showProfile(AppScene.alice, of: open.account.key, click: CGPoint(x: 200, y: 300))
        await open.scene.settle { window.details.card != nil && open.session.profilePhotos.openSubscriptions == 1 }
        let popover = try #require(window.profileCardPopover)
        let before = open.session.ui.presented.filter { $0 == .profileCard }.count

        // Act
        popover.close()
        let afterClose = (
            card: window.details.card, popover: window.profileCardPopover, photos: open.session.profilePhotos.openSubscriptions,
            shown: open.session.ui.presented.filter { $0 == .profileCard }.count
        )
        popover.close()
        let afterSecond = open.session.ui.presented.filter { $0 == .profileCard }.count
        await open.close()

        // Assert
        #expect(before == 1)
        #expect(afterClose.card == nil)
        #expect(afterClose.popover == nil)
        #expect(afterClose.photos == 0)
        #expect(afterClose.shown == 0)
        #expect(afterSecond == 0)
    }

    /// A click on a person in a timeline (a user pill or a sender, in a thread or a result of another conversation) reaches
    /// the window through the room pane's person route: the card opens where the click landed and names the person as the
    /// conversation of that timeline does, not as the shown one, as the generic link route would.
    @Test func aClickOnAPersonInATimelineOpensTheirCardNamedAsThatConversationDoes() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 1) { scene, account in
            try await scene.name(AppScene.alice, "Alice One", in: try RoomId("!room0:fabric.test"), of: account.key)
            try await scene.name(AppScene.alice, "Alice Two", in: try RoomId("!room1:fabric.test"), of: account.key)
        }
        let window = open.window
        try await open.showRoomWithRows(open.rooms[1])
        window.personClick = { CGPoint(x: 200, y: 300) }

        // Act
        window.pane.open(.mention(.user(AppScene.alice)), in: TimelineKey(account: open.account.key, room: open.rooms[0], thread: .main))
        await open.scene.settle { window.details.card != nil }
        let named = window.details.card?.content.name
        let panel = window.details.panel
        await open.close()

        // Assert
        #expect(named == "Alice One")
        #expect(panel == nil)
    }

    /// A person clicked in a conversation other than the shown one (a thread or a result of another room) is named on
    /// the card by the member event of the conversation they were clicked in, not the shown conversation's.
    @Test func aCardNamesThePersonAsTheClickedConversationDoes() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 1) { scene, account in
            try await scene.name(AppScene.alice, "Alice One", in: try RoomId("!room0:fabric.test"), of: account.key)
            try await scene.name(AppScene.alice, "Alice Two", in: try RoomId("!room1:fabric.test"), of: account.key)
        }
        let window = open.window
        try await open.showRoomWithRows(open.rooms[1])

        // Act
        window.showProfile(AppScene.alice, of: open.account.key, click: CGPoint(x: 200, y: 300), in: open.rooms[0])
        await open.scene.settle { window.details.card != nil }
        let clickedElsewhere = window.details.card?.content.name
        window.closeProfileCard()
        window.showProfile(AppScene.alice, of: open.account.key, click: CGPoint(x: 200, y: 300))
        await open.scene.settle { window.details.card != nil }
        let clickedHere = window.details.card?.content.name
        await open.close()

        // Assert
        #expect(clickedElsewhere == "Alice One")
        #expect(clickedHere == "Alice Two")
    }

    /// Find members (Slack's field over the Members tab, `channel-header/041`) lists only the members whose name or user
    /// ID it finds, ignoring case and diacritics, with the groups counted by their matches; clearing it lists everyone.
    @Test func findMembersListsOnlyThePeopleItFinds() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1) { scene, account in
            try await scene.name(AppScene.alice, "Álice Liddell", in: try RoomId("!room0:fabric.test"), of: account.key)
        }
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        window.perform(.toggleInspector)
        await open.scene.settle { window.details.feed?.shown?.groups.flatMap(\.members).contains { $0.id == AppScene.alice } == true }
        let sheet = try #require(window.details.sheet)
        let joined = { window.details.feed?.shown?.groups.first { $0.kind == .joined } }
        let everyone = Set(joined()?.members.map(\.id) ?? [])
        let find = { (text: String) in
            sheet.members.findField.stringValue = text
            sheet.members.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: sheet.members.findField))
        }

        // Act
        find("ALI")
        await open.scene.settle { joined()?.members.map(\.id) == [AppScene.alice] }
        let found = (joined()?.members.map(\.id), joined()?.total)
        find("nobody")
        await open.scene.settle { joined()?.members.isEmpty ?? true }
        let none = joined()?.members.count ?? 0
        find("")
        await open.scene.settle { Set(joined()?.members.map(\.id) ?? []) == everyone }
        let cleared = Set(joined()?.members.map(\.id) ?? [])
        await open.close()

        // Assert
        #expect(everyone.count > 1)
        #expect(found.0 == [AppScene.alice])
        #expect(found.1 == 1)
        #expect(none == 0)
        #expect(cleared == everyone)
    }

    /// The person page pushed from the Members tab follows the presence reports while it is pushed, as the profile panel
    /// does: Online with "In a meeting" when pushed, then Away with no status once a new report says so.
    @Test func membersTabPersonPageFollowsPresence() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1) { scene, account in
            try await scene.name(AppScene.alice, "Alice Liddell", in: try RoomId("!room0:fabric.test"), of: account.key)
        }
        await open.waitUntilOwned()
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        let presence = { open.session.surface.ephemeral.snapshot().presence[AppScene.alice]?.state }
        open.scene.transport.answer(
            .get, WindowHeaderPeopleTests.syncPath, status: 200,
            body: WindowHeaderPeopleTests.presence("p1", #"{"presence":"online","status_msg":"In a meeting"}"#))
        await open.scene.settle { presence() == "online" }
        window.perform(.toggleInspector)
        await open.scene.settle { window.details.feed?.shown?.groups.flatMap(\.members).contains { $0.id == AppScene.alice } == true }
        let sheet = try #require(window.details.sheet)

        // Act
        sheet.handle(.member(AppScene.alice))
        let page = try #require(sheet.pages.last?.profile)
        let pushed = (page.content.presence, page.content.status)
        open.scene.transport.answer(.get, WindowHeaderPeopleTests.syncPath, status: 200, body: WindowHeaderPeopleTests.presence("p2", #"{"presence":"unavailable"}"#))
        await open.scene.settle { presence() == "unavailable" && page.content.presence == .away }
        let later = (page.content.presence, page.content.status)
        await open.close()

        // Assert
        #expect(pushed.0 == .online)
        #expect(pushed.1 == "In a meeting")
        #expect(later.0 == .away)
        #expect(later.1 == nil)
    }

    /// The person page shows the person's local time from the time zone their profile shares, read with the profile the
    /// page reads, on a server advertising v1.16 (3.13.13, Slack's "8:59 PM local time"); before v1.16, or with no zone
    /// shared, there is no Local Time line.
    @Test(arguments: [("v1.16", #"{"displayname":"Alice Liddell","m.tz":"Asia/Tokyo"}"#, true), ("v1.15", #"{"displayname":"Alice Liddell","m.tz":"Asia/Tokyo"}"#, false), ("v1.16", #"{"displayname":"Alice Liddell"}"#, false)])
    func personPageShowsTheSharedLocalTime(_ version: String, _ body: String, _ shows: Bool) async throws {
        // Arrange
        let facts = try AccountPolicyCompositionTests.facts(versions: [version])
        let open = try await OpenWindow.launch(rooms: 1, messages: 1) { scene, account in
            try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
                try ServerFactsRecord.record(facts, in: &txn)
            }
            try await scene.name(AppScene.alice, "Alice Liddell", in: try RoomId("!room0:fabric.test"), of: account.key)
        }
        open.scene.transport.answer(.get, "/_matrix/client/v3/profile/@alice:fabric.test", status: 200, body: body)
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window

        // Act
        window.showProfile(AppScene.alice, of: open.account.key, click: nil)
        await open.scene.settle { window.details.panel?.content.name == "Alice Liddell" }
        await open.commandsSettled()
        let shown = window.details.panel?.content.localTime?.time
        let tokyo = try #require(TimeZone(identifier: "Asia/Tokyo"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = tokyo
        let now = TimeFormatter.date(of: window.parts.echoClock.now())
        let expected = now.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: window.parts.locale, calendar: calendar, timeZone: tokyo))
        await open.close()

        // Assert
        #expect(shown == (shows ? expected : nil), "\(version) \(body)")
    }

    /// A minute changes Local Time in place. A card opened after the minute uses the same cached time without a read.
    @Test func localTimeLineKeepsCurrentAndSaysHowFarAhead() async throws {
        // Arrange
        let facts = try AccountPolicyCompositionTests.facts(versions: ["v1.16"])
        let open = try await OpenWindow.launch(rooms: 1, messages: 1) { scene, account in
            try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
                try ServerFactsRecord.record(facts, in: &txn)
            }
            try await scene.name(AppScene.alice, "Alice Liddell", in: try RoomId("!room0:fabric.test"), of: account.key)
        }
        let profilePath = "/_matrix/client/v3/profile/@alice:fabric.test"
        open.scene.transport.answer(.get, profilePath, status: 200, body: #"{"displayname":"Alice Liddell","m.tz":"Asia/Tokyo"}"#)
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        let tokyo = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let expected = {
            MainWindowController.localTime(in: .shared(tokyo), at: TimeFormatter.date(of: window.parts.echoClock.now()), locale: window.parts.locale)
        }
        window.showProfile(AppScene.alice, of: open.account.key, click: nil)
        await open.scene.settle { window.details.panel?.content.localTime != nil }
        await open.commandsSettled()
        let panel = try #require(window.details.panel)
        let first = panel.content.localTime
        let firstExpected = expected()
        let shell = try #require(window.window as? ShellWindow)
        shell.keyboardNavigation = { true }
        let verification = try #require(panel.body.cardViews.flatMap(\.rowViews).first { $0.rowCommand == .verify })
        let focused = shell.makeFirstResponder(verification)
        let actions = panel.body.buttons.map(ObjectIdentifier.init)

        // Act
        await open.scene.time.advance(by: .seconds(60))
        await open.scene.settle { window.details.panel?.content.localTime == expected() }
        let later = window.details.panel?.content.localTime
        let laterExpected = expected()
        let instant = TimeFormatter.date(of: window.parts.echoClock.now())
        let keptFocus = shell.firstResponder === verification
        let keptActions = panel.body.buttons.map(ObjectIdentifier.init) == actions
        let reads = open.scene.transport.count(.get, profilePath)
        window.showProfileCard(of: AppScene.alice, in: open.session, at: CGPoint(x: 200, y: 300))
        await open.scene.settle { window.details.card != nil }
        let cardTime = window.details.card?.content.localTime
        let readsAfterCard = open.scene.transport.count(.get, profilePath)
        await open.close()

        // Assert
        #expect(first == firstExpected)
        #expect(later == laterExpected)
        #expect(later?.time != first?.time)
        #expect(focused && keptFocus && keptActions)
        #expect(cardTime == later?.time && readsAfterCard == reads)
        let ahead = (tokyo.secondsFromGMT(for: instant) - TimeZone.autoupdatingCurrent.secondsFromGMT(for: instant)) / 60
        #expect(later?.minutesAhead == ahead)
    }

    /// A person Matrix reports `offline` reads "Away" on their page, as Slack reads Away for anyone not active; a person
    /// with no report shows no presence line.
    @Test func offlinePersonReadsAway() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1) { scene, account in
            try await scene.name(AppScene.alice, "Alice Liddell", in: try RoomId("!room0:fabric.test"), of: account.key)
        }
        await open.waitUntilOwned()
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        window.showProfile(AppScene.alice, of: open.account.key, click: nil)
        await open.scene.settle { window.details.panel != nil }
        let unreported = window.details.panel?.content.presence

        // Act
        open.scene.transport.answer(
            .get, WindowHeaderPeopleTests.syncPath, status: 200, body: WindowHeaderPeopleTests.presence("p1", #"{"presence":"offline"}"#))
        await open.scene.settle {
            open.session.surface.ephemeral.snapshot().presence[AppScene.alice]?.state == "offline" && window.details.panel?.content.presence != nil
        }
        let offline = window.details.panel?.content.presence
        await open.close()

        // Assert
        #expect(offline == .away)
        #expect(unreported == nil)
    }

    /// The person page shows the presence and status message the runtime holds under the name, as Slack's profile shows
    /// them, and follows a new report while it is open: Online with "In a meeting", then Away with none.
    @Test func personPageShowsAndFollowsPresenceAndStatus() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1) { scene, account in
            try await scene.name(AppScene.alice, "Alice Liddell", in: try RoomId("!room0:fabric.test"), of: account.key)
        }
        await open.waitUntilOwned()
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        let presence = { open.session.surface.ephemeral.snapshot().presence[AppScene.alice]?.state }
        open.scene.transport.answer(
            .get, WindowHeaderPeopleTests.syncPath, status: 200,
            body: WindowHeaderPeopleTests.presence("p1", #"{"presence":"online","status_msg":"In a meeting"}"#))
        await open.scene.settle { presence() == "online" }

        // Act
        window.showProfile(AppScene.alice, of: open.account.key, click: nil)
        await open.scene.settle { window.details.panel != nil }
        let online = (window.details.panel?.content.presence, window.details.panel?.content.status)
        open.scene.transport.answer(.get, WindowHeaderPeopleTests.syncPath, status: 200, body: WindowHeaderPeopleTests.presence("p2", #"{"presence":"unavailable"}"#))
        await open.scene.settle { presence() == "unavailable" && window.details.panel?.content.presence == .away }
        let away = (window.details.panel?.content.presence, window.details.panel?.content.status)
        await open.close()

        // Assert
        #expect(online.0 == .online)
        #expect(online.1 == "In a meeting")
        #expect(away.0 == .away)
        #expect(away.1 == nil)
    }

    /// Each account fetches the photos of the people it shows (3.13.3, MEDIA-05): once the first account's card of Alice
    /// fetched her photo, the window switches to the second account, whose card of Bob and person page of Dana fetch
    /// their photos with the second account's credential; the first account's credential carries only Alice's. A photo is
    /// the server's thumbnail at the size drawn (R15), so the thumbnail requests carry the credentials.
    @Test func profilePhotosAreFetchedByTheAccountThatShowsThePerson() async throws {
        // Arrange
        let others = [try RoomId("!other0:fabric.test"), try RoomId("!other1:fabric.test")]
        let bob = try UserId("@bob:fabric.test")
        let dana = try UserId("@dana:fabric.test")
        let secondToken = AccessToken("second-account-token")
        let open = try await OpenWindow.launch(rooms: 1, messages: 1) { scene, account in
            try await scene.name(AppScene.alice, "Alice Liddell", avatar: "mxc://fabric.test/alice-face", in: try RoomId("!room0:fabric.test"), of: account.key)
            let second = try await scene.signInSecondAccount(token: secondToken)
            try await scene.join(others.enumerated().map { SceneRoom(room: $0.element, name: "Other \($0.offset)") }, in: second.key)
            try await scene.name(bob, "Bob Baker", avatar: "mxc://fabric.test/bob-face", in: others[0], of: second.key)
            try await scene.name(dana, "Dana Diaz", avatar: "mxc://fabric.test/dana-face", in: others[1], of: second.key)
        }
        let window = open.window
        let transport = open.scene.transport
        func credentials(of media: String) -> [RequestAuthorization] {
            transport.requests(.get, under: "/_matrix/client/v1/media/thumbnail/fabric.test/\(media)").map(\.authorization)
        }
        try await open.showRoomWithRows(open.rooms[0])
        window.showProfile(AppScene.alice, of: open.account.key, click: CGPoint(x: 200, y: 300))
        await open.scene.settle { !credentials(of: "alice-face").isEmpty }

        // Act
        window.showProfile(bob, of: AppScene.secondAccount, click: CGPoint(x: 200, y: 300))
        await open.scene.settle { window.details.card?.content.userID == bob.rawValue && !credentials(of: "bob-face").isEmpty }
        let shownByCard = window.session?.surface.key
        window.closeProfileCard()
        let danaFace = "mxc://fabric.test/dana-face"
        transport.answer(.get, "/_matrix/client/v3/profile/@dana:fabric.test", status: 200, body: #"{"displayname":"Dana Diaz","avatar_url":"\#(danaFace)"}"#)
        window.showProfile(dana, of: AppScene.secondAccount, click: nil)
        await open.scene.settle { window.details.panel != nil && !credentials(of: "dana-face").isEmpty }
        let fetched = (alice: credentials(of: "alice-face"), bob: credentials(of: "bob-face"), dana: credentials(of: "dana-face"))
        await open.close()

        // Assert
        let first = RequestAuthorization.bearer(AppScene.accessToken)
        let second = RequestAuthorization.bearer(secondToken)
        #expect(shownByCard == AppScene.secondAccount)
        #expect(fetched.alice.filter { $0 == first }.count == fetched.alice.count && !fetched.alice.isEmpty, "\(fetched.alice)")
        #expect(fetched.bob.filter { $0 == second }.count == fetched.bob.count && !fetched.bob.isEmpty, "\(fetched.bob)")
        #expect(fetched.dana.filter { $0 == second }.count == fetched.dana.count && !fetched.dana.isEmpty, "\(fetched.dana)")
        #expect(fetched.bob.filter { $0 == first }.isEmpty && fetched.dana.filter { $0 == first }.isEmpty)
    }
}
