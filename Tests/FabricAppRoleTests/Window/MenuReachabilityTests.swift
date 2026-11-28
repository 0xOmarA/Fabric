import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricStore
import FabricStrings
import FabricTestScratchTesting
import FabricSync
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
    /// Items shown and disabled in the richest state the scene builds, each for a temporary state of the scene. Every
    /// other shown Fabric item is enabled: an item disabled for want of a responder is a control that does nothing, which
    /// Fabric never shows (owner's rule), so there is no list of owed responders.
    static let disabledInTheRichState: [String: String] = [
        "Forward": "nothing ahead in the history",
        "Call Window": "no call",
        "Answer Call": "no call ringing",
        "Decline Call": "no call ringing",
    ].merging(openUntilTheirBranchesLand.filter { $0.key == contactServerSupport }) { first, _ in first }

    /// The only shown controls that do nothing yet, each with the branch that makes it act or hides it; when that
    /// branch lands its entry goes, and no entry may be added: a new control with no responder fails these tests by
    /// name. Help › Contact Server Support… is shown with no responder; Conversation › Tags › opens an empty submenu.
    static let openUntilTheirBranchesLand: [String: String] = [
        contactServerSupport: "the suspension notice's branch (the server's support page or email)",
        tagsSubmenu: "the sidebar row's context menu branch (DESIGN.md's Tags)",
    ]
    /// Help › Contact Server Support…'s title.
    static let contactServerSupport = "Contact Server Support…"
    /// Conversation › Tags ›'s title.
    static let tagsSubmenu = "Tags"

    /// Items hidden in the rich state, each by its fact.
    static let hiddenInTheRichState: [String: String] = [
        "Jump to Date…": "the scene's server does not advertise v1.6",
        "Forget Conversation…": "a joined conversation",
        "Remove from List…": "a joined conversation",
    ].merging(Dictionary(uniqueKeysWithValues: SpaceSlot.allCases.dropFirst().map { ("Space \($0.rawValue)", "one space") })) { first, _ in first }

    /// With a one-to-one conversation shown beside nine favourites, a space, a Low Priority conversation, an own message
    /// and a step back in the history, from the composer, the transcript, the list and the rail: every Fabric item of the
    /// window reaches the menu router, every formatting item reaches the composer while it has focus and nothing
    /// otherwise, every shown item is enabled but the listed ones, and the hidden ones are exactly the listed ones,
    /// besides the hidden items that carry a command's further keys (A147; `MainMenuTests` holds that each command shows
    /// once).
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
        #expect(Set(fabric.filter { $0.hidden && !$0.item.allowsKeyEquivalentWhenHidden }.map(\.item.title)) == Set(Self.hiddenInTheRichState.keys))
        #expect(Set(fabric.filter { !$0.hidden && !$0.enabled }.map(\.item.title)) == Set(Self.disabledInTheRichState.keys))
        let services = open.window.menuBar.servicesMenu
        let emptySubmenus = composer.filter { $0.action == nil && $0.item.submenu != nil && $0.item.submenu !== services && !$0.hidden && !$0.enabled }
            .map(\.item.title)
        #expect(Set(emptySubmenus).isSubset(of: Set(Self.openUntilTheirBranchesLand.keys)), "shown submenus with nothing in them: \(emptySubmenus)")
        let verify = L10n.menuVerifyPerson(name: UserText("Alice"))
        #expect(shownTitles.isSuperset(of: ["Team", verify, "Mark as Unread", "Pin", "Share My Screen…", "Edit Last Message"]), "\(shownTitles.sorted())")
        let fromComposer = Set(fabric.filter { $0.action?.routing == .registered && !$0.hidden && $0.enabled }.map(\.path))
        for (name, entries) in readings {
            for entry in entries where !entry.hidden {
                switch entry.action?.routing {
                case .registered? where Self.openUntilTheirBranchesLand[entry.item.title] != nil:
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

    /// The sweep from the focus owners the rich state does not reach (3.29.10): in the right card (the thread card's
    /// transcript and composer, the members list, the profile panel), in the toolbar search field's field editor and in
    /// the inline editor of a message edited in place. From each, every shown Fabric item reaches the window's menu
    /// router, and every item but the message items (whose row is the focused card's, 3.29.4) is enabled exactly as from
    /// the conversation's composer.
    @Test func everyMenuItemReachesTheRouterFromTheRightCardAndTheEditors() async throws {
        // Arrange
        let thread = try await ThreadCardEntryCompositionTests.launch(reply: ThreadCardEntryCompositionTests.textReply)
        try await ThreadCardCompositionTests.openFromRepliesBar(thread)
        await thread.scene.settle { ThreadCardCompositionTests.cardIsOpen(thread) }
        let threadWindow = try #require(thread.window.window)
        let threadOwners: [(String, NSView?)] = [
            ("composer", thread.window.pane.composer?.textView), ("thread transcript", thread.window.threadCard.timeline.table),
            ("thread composer", thread.window.threadCard.composer?.textView),
        ]
        var readings: [String: [MenuSweep.Entry]] = [:]

        // Act
        for (name, view) in threadOwners {
            let view = try #require(view, "no \(name)")
            threadWindow.makeFirstResponder(view)
            readings[name] = MenuSweep(window: thread.window).entries(from: threadWindow.firstResponder)
        }
        await thread.close()
        let rich = try await RichWindow.launch()
        let window = try #require(rich.window.window)
        let composer = try #require(rich.window.pane.composer?.textView)
        window.makeFirstResponder(composer)
        let richComposer = MenuSweep(window: rich.window).entries(from: window.firstResponder)
        rich.window.perform(.members)
        await rich.scene.settle { rich.window.split.isRightCardShown }
        let members = rich.window.inspector.shown?.view
        let fromMembers = MenuSweep(window: rich.window).entries(from: members)
        rich.window.split.showRightCard(false)
        rich.window.perform(.toggleInspector)
        await rich.scene.settle { rich.window.split.isRightCardShown && rich.window.details.form == .panel }
        let profile = rich.window.details.panel?.view
        let fromProfile = MenuSweep(window: rich.window).entries(from: profile)
        rich.window.perform(.toggleInspector)
        window.makeFirstResponder(composer)
        let composerAfterCard = MenuSweep(window: rich.window).entries(from: window.firstResponder)
        rich.window.focus.focus(.searchField)
        let fieldEditor = window.firstResponder
        let fromFieldEditor = MenuSweep(window: rich.window).entries(from: fieldEditor)
        rich.window.perform(.editLastMessage)
        let editor = rich.window.pane.inlineEditor?.composer.textView
        let fromEditor = MenuSweep(window: rich.window).entries(from: editor ?? window.firstResponder)
        await rich.close()

        // Assert
        let threadComposer = try #require(readings["composer"])
        for (name, entries) in readings {
            #expect(Self.strayTargets(entries).isEmpty, "from the \(name): \(Self.strayTargets(entries))")
            #expect(Self.enabledWindowItems(entries) == Self.enabledWindowItems(threadComposer), "from the \(name)")
        }
        #expect(fieldEditor is NSTextView)
        #expect(editor != nil)
        #expect(members != nil && profile != nil)
        for (name, entries) in [("field editor", fromFieldEditor), ("inline editor", fromEditor), ("members", fromMembers), ("profile", fromProfile)] {
            #expect(Self.strayTargets(entries).isEmpty, "from the \(name): \(Self.strayTargets(entries))")
        }
        #expect(Self.enabledWindowItems(composerAfterCard) == Self.enabledWindowItems(richComposer))
        #expect(Self.enabledWindowItems(fromFieldEditor) == Self.enabledWindowItems(richComposer))
        #expect(Self.enabledWindowItems(fromEditor) == Self.enabledWindowItems(richComposer))
    }

    /// The sweep where the window shows no joined conversation's rows (3.29.2, 3.29.3): over an invite every row item
    /// (Mark as Read, Add to Favourites, Hide Alerts, Move to Low Priority, Copy Link) is shown disabled, and every
    /// Fabric item reaches the router; under a locked account's page nothing that acts on the list or the conversation is
    /// enabled; on the sign-in page only the app's items and the window's own view items are, and Conversation › Back,
    /// whose selector the page's container answers while it is in the responder chain, is disabled with nothing to go
    /// back to instead of enabled and doing nothing.
    @Test func everyMenuItemFollowsTheInviteTheLockAndTheSignInPage() async throws {
        // Arrange
        let invite = try RoomId("!invite:fabric.test")
        let open = try await OpenWindow.launch(rooms: 1, messages: 1) { scene, account in
            try await scene.invite(to: invite, name: "Invite", in: account.key)
        }
        let window = try #require(open.window.window)

        // Act
        try await open.show(invite, expecting: .invited)
        open.window.focus.focus(.roomList)
        let overInvite = MenuSweep(window: open.window).entries(from: window.firstResponder)
        open.scene.transport.answer(.get, AccountRestrictionCompositionTests.syncPath, status: 401, body: AccountRestrictionCompositionTests.lockedBody)
        AccountRestrictionCompositionTests.refuseTheOwnersStartAsLocked(on: open.scene.transport)
        await open.scene.settle { open.window.lockedSlots.state == LockedAccountState.locked }
        window.makeFirstResponder(open.window.shell.rail.accountTile)
        let underLock = MenuSweep(window: open.window).entries(from: window.firstResponder)
        await open.close()
        let scene = try AppScene()
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        await scene.milestones.waitFor("runtimeStarted")
        let signedOut = try #require(composition.window)
        let page = try #require(signedOut.signInPage)
        let signInWindow = try #require(signedOut.window)
        signInWindow.makeFirstResponder(page.view)
        let onSignIn = MenuSweep(window: signedOut).entries(from: page)
        _ = await scene.quit(composition, run: run)

        // Assert
        let rowItems: Set<FabricMenuAction> = [.toggleRead, .togglePin, .toggleAlerts, .toggleLowPriority, .copyConversationLink]
        let inviteRows = overInvite.filter { $0.action.map(rowItems.contains) == true && !$0.hidden }
        #expect(inviteRows.count == rowItems.count, "\(inviteRows)")
        #expect(inviteRows.allSatisfy { !$0.enabled }, "\(inviteRows.filter(\.enabled))")
        #expect(Self.strayTargets(overInvite).isEmpty, "\(Self.strayTargets(overInvite))")
        let locked = Self.enabledWindowItems(underLock).subtracting(Self.viewItems)
        #expect(locked.isEmpty, "\(locked.sorted())")
        let signIn = Self.enabledWindowItems(onSignIn).subtracting(Self.viewItems)
        #expect(signIn.isEmpty, "\(signIn.sorted())")
        let back = try #require(onSignIn.first { $0.action == .goBack })
        #expect(back.target is SignInContainer, "\(back)")
        #expect(back.enabled == false)
        let others = onSignIn.filter { $0.action != .goBack }
        #expect(Self.strayTargets(others).isEmpty, "\(Self.strayTargets(others))")
    }

    /// The details sheet answers Conversation › Back ⌘[ while it is key: disabled on a tab, enabled with a page pushed.
    @Test func detailsSheetBackIsEnabledOnlyWithAPagePushed() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, crowdedIn: [0])
        try await open.show(open.rooms[0])
        open.window.perform(.toggleInspector)
        await open.commandsSettled()
        let sheet = try #require(open.window.details.sheet)
        let back = NSMenuItem(title: "Back", action: FabricMenuAction.goBack.selector, keyEquivalent: "[")

        // Act
        let onTab = sheet.validateMenuItem(back)
        sheet.handle(.member(AppScene.alice))
        await open.commandsSettled()
        let pages = sheet.pages.count
        let onPage = sheet.validateMenuItem(back)
        sheet.goBack(nil)
        let afterBack = sheet.validateMenuItem(back)
        await open.close()

        // Assert
        #expect(onTab == false)
        #expect(pages == 1)
        #expect(onPage)
        #expect(afterBack == false)
    }

    /// The items that act on the window's own view or on the app rather than on an account's list or conversation:
    /// Settings…, the sidebar, the text size and row density, the main and call windows and the Help menu's.
    static let viewItems: Set<String> = [
        "Fabric › Settings…", "View › Show Sidebar", "View › Hide Sidebar", "View › Use Compact Rows", "View › Bigger", "View › Smaller",
        "View › Actual Size", "Window › Fabric", "Window › Call Window", "Help › Fabric Help", "Help › Export Logs…", "Help › Report a Problem…",
        "Help › Contact Server Support…", "Help › Keyboard Shortcuts",
    ]

    /// The shown Fabric items of `entries` that reach something other than the window's router (an item still open
    /// until its branch lands reaches nothing).
    static func strayTargets(_ entries: [MenuSweep.Entry]) -> [String] {
        entries.filter { entry in
            guard !entry.hidden, entry.action?.routing == .registered else {
                return false
            }
            if openUntilTheirBranchesLand[entry.item.title] != nil {
                return entry.target != nil
            }
            return !(entry.target is FabricMenuRouter)
        }.map(\.description)
    }

    /// The enabled Fabric items of `entries` but the message items, whose row is the focused card's, by path.
    static func enabledWindowItems(_ entries: [MenuSweep.Entry]) -> Set<String> {
        let messageItems: Set<FabricMenuAction> = [.reply, .replyInThread, .tapback]
        return Set(
            entries.filter { !$0.hidden && $0.enabled && $0.action?.routing == .registered && $0.action.map(messageItems.contains) == false }.map(\.path))
    }

    /// The composer takes its formatting keys first. This sweep checks the remaining menu equivalents from the
    /// composer, transcript, list and rail. Scoped actions have their own tests, since they can change the focus here.
    @Test func everyMenuKeyReachesItsItem() async throws {
        // Arrange
        let open = try await RichWindow.launch()
        let window = try #require(open.window.window)
        let sweep = MenuSweep(window: open.window)
        let owners = try RichWindow.focusOwners(of: open)

        // Act
        var unexpected: [String] = []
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
                let registered = (entry.item.representedObject as? String).map { (window as? ShellWindow)?.shortcuts.canPerform($0) == true } ?? false
                if registered || (name == "composer" && entry.action == .insertComposerLink) { continue }
                if window.performKeyEquivalent(with: event) {
                    let shared = key == ReservedShortcuts.sharedWithTheMessageBox
                    let composerOwnsKey = name == "composer" && (entry.action?.routing == .focusedText || shared)
                    if !composerOwnsKey {
                        unexpected.append("\(name): \(entry.path) \(key)")
                    }
                }
            }
        }
        let composerView = try #require(owners.first { $0.0 == "composer" }?.1)
        let addLink = try #require(keyed.first { $0.action == .insertComposerLink })
        let linkKey = try #require(MenuKeyEquivalent(of: addLink.item))
        let linkEvent = try #require(Self.keyDown(linkKey, in: window))
        try #require(window.makeFirstResponder(composerView))
        let tookAddLink = window.performKeyEquivalent(with: linkEvent)
        await open.close()

        // Assert
        #expect(unexpected.isEmpty, "\(unexpected)")
        #expect(tookAddLink)
        let keys = keyed.compactMap { MenuKeyEquivalent(of: $0.item) }.filter { $0 != ReservedShortcuts.sharedWithTheMessageBox }
        #expect(keys.count == Set(keys).count)
        #expect(keys.count > 30)
    }

    /// A guest's menu bar offers no action that needs a full account (ES 1.4.7): every shown, enabled item is offered to
    /// the guest by its `AccountCapabilities`, or is a fixed control (New Message, New Group or Room…, Create Space…)
    /// that explains that the action needs a full account and sends nothing; the tag, alert, Jump to Date and Forget
    /// items are hidden. The menu adds no intent; one the launch left pending (the first key upload) may finish while it
    /// runs (2026-11-28: the first read held e2ee.uploadKeys, the second nothing), so no kind may be held more often after.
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
        #expect(after.allSatisfy { kind in after.count { $0 == kind } <= before.count { $0 == kind } }, "\(after) after \(before)")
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

    /// Window › Fabric ⌘0, Call Window, Answer Call, Decline Call, Settings… and the Help items keep working once the main
    /// window is closed (3.29.2): with no window in the responder chain they reach the app's delegate, which hands them to
    /// the main window's router, so ⌘0 brings the window back; a window item (Reply) reaches nothing then.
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
        #expect(targets.count == 10, "every app-wide action, Help › Keyboard Shortcuts included")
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
