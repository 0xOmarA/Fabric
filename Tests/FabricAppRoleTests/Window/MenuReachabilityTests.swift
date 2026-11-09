import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricStore
import FabricStrings
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Every item of the menu bar reachable from wherever focus is in the production window, and enabled or hidden as its
/// rules say (DESIGN.md 3.29, owner decision 15): W14.15's `everyMenuItemIsReachableAndEnabled` and, with a guest
/// account, `guestAccountOffersNoActionThatNeedsAFullAccount`'s menu-bar pass; every key of a menu item reaching that
/// item, never a view.
///
/// Each item's target is found as AppKit finds it (`MenuSweep`): the responder chain from the focused view, then the
/// window's delegate, the application and its delegate. A Fabric item of the window must reach the window's menu
/// router whatever has focus (3.29.10); a view that answers the same selector would take the item while it has focus.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct MenuReachabilityTests {
    /// Items shown and disabled in the richest state the scene builds, each for its reason: a temporary state, or a
    /// responder another package owes (3.29.10). Every other shown Fabric item is enabled.
    static let disabledInTheRichState: [String: String] = [
        "Forward": "nothing ahead in the history",
        "Call Window": "no call",
    ].merging(owedResponders) { first, _ in first }

    /// The items no responder answers yet, so they reach nothing and are disabled (3.29.10's stubs), each with the
    /// package that owes its responder.
    static let owedResponders: [String: String] = [
        "Mentions": "W14.4's Mentions view",
        "Show Times": "C40's continuation times",
        "Contact Server Support…": "W14.13's responder",
    ]

    /// Items hidden in the rich state, each by its fact.
    static let hiddenInTheRichState: [String: String] = [
        "Jump to Date…": "the scene's server does not advertise v1.6",
        "Forget Conversation…": "a joined conversation",
        "Remove from List…": "a joined conversation",
        "Space 2": "one space", "Space 3": "one space", "Space 4": "one space", "Space 5": "one space",
    ]

    /// With a one-to-one conversation shown beside nine favourites, a space, a Low Priority conversation, an own message
    /// and a step back in the history, from the composer, the transcript, the list and the rail: every Fabric item of the
    /// window reaches the menu router, every formatting item reaches the composer while it has focus and nothing
    /// otherwise, every shown item is enabled but the listed ones, and the hidden ones are exactly the listed ones.
    /// View's space item is titled with the space's name and Verify… with the person's.
    @Test func everyMenuItemIsReachableAndEnabled() async throws {
        // Arrange
        let open = try await RichWindow.launch()
        let window = try #require(open.window.window)
        let sweep = MenuSweep(window: open.window)
        let owners = try RichWindow.focusOwners(of: open)

        // Act
        var readings: [String: [MenuSweep.Entry]] = [:]
        for (name, view) in owners {
            window.makeFirstResponder(view)
            readings[name] = sweep.entries(from: window.firstResponder)
        }
        await open.close()

        // Assert
        let composer = try #require(readings["composer"])
        let fabric = composer.filter { $0.action != nil }
        let shownTitles = Set(fabric.filter { !$0.hidden }.map(\.item.title))
        #expect(Set(fabric.filter(\.hidden).map(\.item.title)) == Set(Self.hiddenInTheRichState.keys))
        #expect(Set(fabric.filter { !$0.hidden && !$0.enabled }.map(\.item.title)) == Set(Self.disabledInTheRichState.keys))
        let verify = L10n.menuVerifyPerson(name: UserText("Alice"))
        #expect(shownTitles.isSuperset(of: ["Team", verify, "Mark as Unread", "Pin", "Share My Screen…", "Edit Last Message"]), "\(shownTitles.sorted())")
        let fromComposer = Set(fabric.filter { $0.action?.routing == .registered && !$0.hidden && $0.enabled }.map(\.path))
        for (name, entries) in readings {
            for entry in entries where !entry.hidden {
                switch entry.action?.routing {
                case .registered? where Self.owedResponders[entry.item.title] != nil:
                    #expect(entry.target == nil, "from the \(name): \(entry)")
                case .registered?:
                    #expect(entry.target is FabricMenuRouter, "from the \(name): \(entry)")
                case .focusedText?:
                    let reachesComposer = entry.target is ComposerTextView && entry.enabled
                    #expect(reachesComposer == (name == "composer"), "from the \(name): \(entry)")
                case nil:
                    continue
                }
            }
            let enabled = Set(entries.filter { $0.action?.routing == .registered && !$0.hidden && $0.enabled }.map(\.path))
            #expect(enabled == fromComposer, "from the \(name)")
        }
    }

    /// Every key of a shown, enabled item of the window reaches its item from the composer, the transcript, the list and
    /// the rail: no view and no shell handler takes it first (`performKeyEquivalent(with:)` of the window answers
    /// nothing), so AppKit hands it to the menu, whose item reaches its target. No two shown items share a key.
    @Test func everyMenuKeyReachesItsItem() async throws {
        // Arrange
        let open = try await RichWindow.launch()
        let window = try #require(open.window.window)
        let sweep = MenuSweep(window: open.window)
        let owners = try RichWindow.focusOwners(of: open)

        // Act
        var taken: [String] = []
        var keyed: [MenuSweep.Entry] = []
        for (name, view) in owners {
            window.makeFirstResponder(view)
            let entries = sweep.entries(from: window.firstResponder).filter { !$0.hidden && $0.enabled && $0.action != nil }
            for entry in entries {
                guard let key = MenuKeyEquivalent(of: entry.item), let event = Self.keyDown(key, in: window) else {
                    continue
                }
                if name == "composer" {
                    keyed.append(entry)
                }
                if window.performKeyEquivalent(with: event) {
                    taken.append("\(name): \(entry.path) \(key)")
                }
            }
        }
        await open.close()

        // Assert
        #expect(taken == [])
        let keys = keyed.compactMap { MenuKeyEquivalent(of: $0.item) }
        #expect(keys.count == Set(keys).count)
        #expect(keys.count > 30)
    }

    /// A guest's menu bar offers no action that needs a full account (ES 1.4.7): every shown, enabled item is offered to
    /// the guest by its `AccountCapabilities`, or is a fixed control (New Message, New Group or Room…, Create Space…)
    /// that explains that the action needs a full account and sends nothing; the tag, alert, Jump to Date and Forget
    /// items are hidden.
    @Test func guestAccountOffersNoActionThatNeedsAFullAccount() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 1, access: .guest)
        try await open.showRoomWithRows(open.rooms[0])
        let window = try #require(open.window.window)
        let composer = try #require(open.window.pane.composer?.textView)
        window.makeFirstResponder(composer)
        let capabilities = open.session.capabilities.current
        let swept = MenuSweep(window: open.window).entries(from: window.firstResponder)
        let entries = swept.filter { $0.action != nil }
        let before = try await open.scene.intentKinds(of: open.account.key)

        // Act
        var notOffered: [String] = []
        var explained: [String] = []
        for entry in entries where !entry.hidden && entry.enabled {
            guard let action = entry.action, let needed = Self.accountAction(of: action), capabilities.availability(of: needed) != .offered else {
                continue
            }
            let explanations = open.window.statistics.fullAccountExplanations
            open.window.router.perform(action, sender: entry.item)
            if open.window.statistics.fullAccountExplanations == explanations + 1 {
                explained.append(entry.item.title)
            } else {
                notOffered.append(entry.path)
            }
        }
        let after = try await open.scene.intentKinds(of: open.account.key)
        await open.close()

        // Assert
        let hidden = Set(swept.filter(\.hidden).map(\.item.title))
        #expect(notOffered == [])
        #expect(Set(explained) == ["New Message", "New Group or Room…", "Create Space…"])
        #expect(after == before)
        #expect(hidden.isSuperset(of: ["Pin", "Hide Alerts", "Move to Low Priority", "Tags", "Jump to Date…", "Forget Conversation…"]), "\(hidden.sorted())")
    }

    /// Over a conversation the account was removed from, Forget Conversation… is shown, reaches the router and is
    /// enabled on a full account, and asks before forgetting, naming the conversation: cancelled, nothing is sent;
    /// confirmed, `POST /rooms/{roomId}/forget` is sent once for it and the window stops showing it. Copy Link to
    /// Conversation stays enabled and Leave Conversation… is hidden (3.29.3).
    @Test func heldConversationOffersForgetAndCopyLinkThroughTheMenuBar() async throws {
        // Arrange
        let path = "/_matrix/client/v3/rooms/!room1:fabric.test/forget"
        let open = try await OpenWindow.launch(rooms: 2) { scene, account in
            try await scene.leave(try RoomId("!room1:fabric.test"), sender: AppScene.alice, reason: nil, in: account.key)
        }
        open.scene.transport.answer(.post, path, status: 200, body: "{}")
        try await open.show(open.rooms[1], expecting: .held)
        let window = try #require(open.window.window)
        open.scene.prompts.confirmation = .cancelled
        let entries = MenuSweep(window: open.window).entries(from: window.firstResponder)
        let forget = try #require(entries.first { $0.action == .forgetConversation })
        let copy = try #require(entries.first { $0.action == .copyConversationLink })
        let leave = try #require(entries.first { $0.action == .leaveConversation })

        // Act
        open.window.router.perform(.forgetConversation, sender: forget.item)
        let rest = await open.scene.rest()
        let sentWhenCancelled = open.scene.transport.count(.post, path)
        open.scene.prompts.confirmation = .confirmed
        open.window.router.perform(.forgetConversation, sender: forget.item)
        await open.scene.settle { open.scene.transport.count(.post, path) == 1 && open.session.shownRoom == nil }
        let asked = open.scene.prompts.confirmations.map(\.message)
        let sent = open.scene.transport.count(.post, path)
        let shown = open.session.shownRoom
        await open.close()

        // Assert
        #expect(forget.hidden == false)
        #expect(forget.target is FabricMenuRouter)
        #expect(forget.enabled)
        #expect(copy.hidden == false)
        #expect(copy.enabled)
        #expect(leave.hidden)
        #expect(rest == .resting)
        #expect(sentWhenCancelled == 0)
        #expect(asked == [L10n.detailsForgetQuestion(name: "Room 1"), L10n.detailsForgetQuestion(name: "Room 1")])
        #expect(sent == 1)
        #expect(shown == nil)
    }

    /// Window › Fabric ⌘0, Settings… and the Help items keep working once the main window is closed (3.29.2): with no
    /// window in the responder chain they reach the app's delegate, which hands them to the main window's router, so
    /// ⌘0 brings the window back; a window item (Reply) reaches nothing then.
    @Test func appItemsReachTheWindowAfterCloseWindow() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let delegate = AppDelegate(composition: open.composition, events: AppEvents())
        let sweep = MenuSweep(window: open.window)
        let items = ExportLogsMenuTests.items(of: open.window.menuBar.menu)
        let show = try #require(items.first { $0.action == FabricMenuAction.showMainWindow.selector })
        let settings = try #require(items.first { $0.action == FabricMenuAction.openSettings.selector })
        let reply = try #require(items.first { $0.action == FabricMenuAction.reply.selector })
        guard case .offscreen(let surfaces) = open.scene.parts.presentation else {
            Issue.record("the scene presents on screen")
            return
        }
        open.window.window?.close()
        let shownBefore = surfaces.events.filter { $0 == .shown(.mainWindow) }.count

        // Act
        let targets = AppDelegate.appWideActions.map { action in
            items.first { $0.action == action.selector }.flatMap { sweep.target(of: $0, chain: [NSApplication.shared, delegate]) }
        }
        let enabled = delegate.validateMenuItem(show)
        let settingsEnabled = delegate.validateMenuItem(settings)
        delegate.showMainWindow(show)
        let shownAfter = surfaces.events.filter { $0 == .shown(.mainWindow) }.count
        let replyTarget = sweep.target(of: reply, chain: [NSApplication.shared, delegate])
        await open.close()

        // Assert
        #expect(targets.count == 7)
        #expect(targets.allSatisfy { $0 === delegate })
        #expect(enabled)
        #expect(settingsEnabled)
        #expect(shownAfter == shownBefore + 1)
        #expect(replyTarget == nil)
    }

    /// The account action a Fabric item performs, where it performs one.
    static func accountAction(of action: FabricMenuAction) -> AccountAction? {
        switch action {
        case .newMessage: .startDirectChat
        case .newGroupOrRoom, .createSpace: .createRoom
        case .browsePublicRooms: .browseDirectory
        case .searchConversations, .findInConversation: .localSearch
        case .reply: .reply
        case .replyInThread: .replyInThread
        case .tapback: .react
        case .editLastMessage: .edit
        case .toggleRead: .markRead
        case .toggleAlerts: .setRoomNotificationLevel
        case .togglePin, .toggleLowPriority, .toggleUserTag, .newTag: .tagRoom
        case .startVideoCall, .startVoiceCall, .shareMyScreen: .placeCall
        case .jumpToDate: .jumpToDate
        case .verifyPerson: .verifyOtherDevice
        case .leaveConversation: .leave
        case .forgetConversation: .forget
        default: nil
        }
    }

    /// A key-down of `key` addressed to `window`.
    static func keyDown(_ key: MenuKeyEquivalent, in window: NSWindow) -> NSEvent? {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: key.modifiers.mask, timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: key.key, charactersIgnoringModifiers: key.key, isARepeat: false, keyCode: 0)
    }
}

/// The richest window state the menu checks read: the text one step bigger, then a one-to-one conversation with Alice
/// shown (an own message last in it, its rows, call facts and alerts read), nine favourites, a Low Priority
/// conversation, a space of one of them, and the history one step back.
@MainActor
enum RichWindow {
    /// Launches the window and brings it to that state.
    static func launch() async throws -> OpenWindow {
        let directs =
            #"{"next_batch":"s1","account_data":{"events":[{"type":"m.direct","content":{"\#(AppScene.alice.rawValue)":["!room0:fabric.test"]}}]}}"#
        let own = SceneMessage.ownText("$own:fabric.test", in: try RoomId("!room0:fabric.test"), body: "mine", at: 1_700_000_200_000)
        let open = try await OpenWindow.launch(rooms: 11, messages: 1, space: "Team", spaceChildren: [1], extra: [own]) { scene, account in
            for index in 1...9 {
                try await scene.tag(try RoomId("!room\(index):fabric.test"), ["m.favourite"], in: account.key)
            }
            try await scene.tag(try RoomId("!room10:fabric.test"), ["m.lowpriority"], in: account.key)
            try await scene.name(AppScene.alice, "Alice", in: try RoomId("!room0:fabric.test"), of: account.key)
            scene.transport.answer(.get, RoomLinksCompositionTests.syncPath, status: 200, body: directs)
        }
        await open.waitUntilOwned()
        open.window.perform(.bigger)
        let shown = open.rooms[0]
        await open.scene.settle { open.session.listModel.content.items.contains { $0.id == shown && $0.directness == .direct } }
        try await open.show(open.rooms[1])
        try await open.showWithCallFacts(shown)
        try await open.showRoomWithRows(shown)
        let window = open.window
        await open.scene.settle { window.menuRules.isEnabled(.toggleAlerts) && window.verifiablePerson != nil && window.favouriteRows.count == 9 }
        return open
    }

    /// The views focus is put on: the composer, the transcript, the list and the rail's account tile.
    static func focusOwners(of open: OpenWindow) throws -> [(String, NSView)] {
        [
            ("composer", try #require(open.window.pane.composer?.textView)), ("transcript", open.window.timeline.table),
            ("list", open.session.list.table), ("rail", open.window.shell.rail.accountTile),
        ]
    }
}
