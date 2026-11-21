import AppKit
import FabricAPI
import FabricAccount
import FabricComponents
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

@testable import FabricAppRole

/// The window of a locked account (DESIGN.md 3.20.6, ES 1.4.5) in the production composition: the locked list and page
/// stand in for the list pane's and the conversation card's views from the first frame, whatever the window shows under
/// them afterwards, and nothing opens the right card while the lock holds. Weaker oracle: the lock is a stored lock and
/// scripted `401 M_USER_LOCKED` answers, as a spec-following server sends them; tuwunel cannot lock an account.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct LockedWindowTests {
    /// The server's reason in the stored lock.
    static let reason = "Locked while you were away"

    /// A lock stored before launch, with the last selection a room: the window applies the lock, then shows "No
    /// Conversation Selected" and restores the room, and none of it (the status line, the transcript, the composer, the
    /// list) is drawn under or around the locked views; a room shown while the lock holds (as a link or Next Room shows
    /// one) stays hidden too, and no header shows.
    @Test func lockedAtLaunchDrawsNoConversationUnderTheLockedViews() async throws {
        // Arrange
        let first = try RoomId("!room0:fabric.test")
        let open = try await OpenWindow.launch(rooms: 2, messages: 2) { scene, account in
            let agent = try await AccountRegistry.open(scene.paths, writer: .agent, profile: .host, signals: NoProcessSignals())
            try await agent.storeLock(AccountLock(reason: UserText(Self.reason)), for: account.key)
            try await scene.select(first, of: account.key)
            let body = RestrictionSurfaceCompositionTests.lockedBody(reason: Self.reason)
            scene.transport.answer(.get, AccountRestrictionCompositionTests.syncPath, status: 401, body: body)
            AccountRestrictionCompositionTests.refuseTheOwnersStartAsLocked(on: scene.transport, body: body)
        }
        let window = open.window
        let session = open.session
        await open.scene.settle { window.lockedSlots.state == .locked && session.shownRoom == first && window.pane.composer != nil }
        let restored = window.pane.composer
        let atLaunch = Self.drawnUnderTheLock(in: window)
        let standInsAtLaunch = Self.standInsShown(in: window)

        // Act
        await open.openRoom(open.rooms[1])
        await open.scene.settle { session.shownRoom == open.rooms[1] && window.pane.composer != nil && window.pane.composer !== restored }
        let afterOpening = Self.drawnUnderTheLock(in: window)
        let standInsAfterOpening = Self.standInsShown(in: window)
        let header = window.conversationCard.showsHeader
        let restriction = session.health.restriction
        await open.close()

        // Assert
        #expect(atLaunch == [])
        #expect(afterOpening == [])
        #expect(standInsAtLaunch == [true, true])
        #expect(standInsAfterOpening == [true, true])
        #expect(!header)
        #expect(restriction == .restricted(.locked, reason: UserText(Self.reason)))
    }

    /// While the account is locked: Show Details is disabled with no conversation shown, and Show Details, Threads,
    /// Members and Room Info with one shown under the lock; Show Details carried out anyway leaves the right card closed,
    /// and an inspector opened after the lock (as Room Info's or a profile's read opens one when it ends) opens nothing.
    @Test func lockedWindowOpensNoRightCard() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        let window = open.window
        let session = open.session
        let process = try #require(open.composition.process)
        await open.commandsSettled()
        session.showNoRoom()
        let noRoomAtFirst = session.shownRoom == nil
        process.restrictions.apply(.restricted(open.account.key, .locked, reason: nil))
        await open.scene.settle { window.lockedSlots.state == .locked }

        // Act
        let enabledWithoutRoom = [MenuCommand.toggleInspector].filter(window.canPerform)
        window.toggleDetails()
        let shownAfterShowDetails = window.split.isRightCardShown
        await open.openRoom(open.rooms[0])
        await open.scene.settle { session.shownRoom == open.rooms[0] }
        let enabledWithRoom = [MenuCommand.toggleInspector, .threads, .members, .roomInfo].filter(window.canPerform)
        window.toggleDetails()
        window.inspect(.members(open.rooms[0]), controller: NSViewController())
        let shownAfterInspect = window.split.isRightCardShown
        await open.commandsSettled()
        let shownAfterReads = window.split.isRightCardShown
        let content = window.inspector.content
        await open.close()

        // Assert
        #expect(noRoomAtFirst)
        #expect(enabledWithoutRoom.isEmpty)
        #expect(!shownAfterShowDetails)
        #expect(enabledWithRoom.isEmpty)
        #expect(!shownAfterInspect)
        #expect(!shownAfterReads)
        #expect(content == .empty)
    }

    /// A lock that arrives with the details sheet open closes it, and a lock that arrives with a thread open in the right
    /// card lets go of the thread: its header leaves the slot and its timeline and composer let go of it (DESIGN.md
    /// 3.20.6).
    @Test func lockClosesTheDetailsAndReleasesTheThread() async throws {
        // Arrange
        let open = try await ThreadCardCompositionTests.launch()
        let window = open.window
        let process = try #require(open.composition.process)
        let key = open.account.key
        try await open.show(open.rooms[1])
        await open.scene.settle { window.headerFacts != nil }
        window.perform(.toggleInspector)
        await open.commandsSettled()
        let detailsBefore = window.details.form

        // Act
        process.restrictions.apply(.restricted(key, .locked, reason: nil))
        await open.scene.settle { window.lockedSlots.state == .locked }
        let detailsLocked = window.details.form
        let sheetAttached = window.window?.attachedSheet != nil
        process.restrictions.apply(.lifted(key))
        await open.scene.settle { window.lockedSlots.state == .active }
        try await ThreadCardCompositionTests.openFromRepliesBar(open)
        let threadBefore = ThreadCardCompositionTests.cardIsOpen(open)
        process.restrictions.apply(.restricted(key, .locked, reason: nil))
        await open.scene.settle { window.lockedSlots.state == .locked }
        let threadReleased = ThreadCardCompositionTests.cardIsGone(open)
        let content = window.inspector.content
        await open.close()

        // Assert
        #expect(detailsBefore == .sheet)
        #expect(detailsLocked == DetailsForm.none)
        #expect(!sheetAttached)
        #expect(threadBefore)
        #expect(threadReleased)
        #expect(content == .empty)
    }

    /// While the account is locked, opening a thread (as the replies bar, Reply in Thread or a thread link asks once a
    /// read ends) opens nothing: no thread card, no right card, no thread kept alive (DESIGN.md 3.20.6).
    @Test func lockedWindowOpensNoThread() async throws {
        // Arrange
        let open = try await ThreadCardCompositionTests.launch()
        let window = open.window
        let process = try #require(open.composition.process)
        try await open.showRoomWithRows(open.rooms[0])
        process.restrictions.apply(.restricted(open.account.key, .locked, reason: nil))
        await open.scene.settle { window.lockedSlots.state == .locked }

        // Act
        window.openThread(ThreadCardCompositionTests.root, in: TimelineKey(account: open.account.key, room: open.rooms[0], thread: .main))
        await open.commandsSettled()
        let gone = ThreadCardCompositionTests.cardIsGone(open)
        let content = window.inspector.content
        await open.close()

        // Assert
        #expect(gone)
        #expect(content == .empty)
    }

    /// A lock the board reports while the session shows another state over it (a soft logout, which outranks a
    /// restriction in the session's presentation, so neither the session's state nor the card changes) still shows the
    /// locked views: the window follows the restriction board itself.
    @Test func lockUnderAnotherSessionStateShowsTheLockedViews() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        let window = open.window
        let health = open.session.health
        let process = try #require(open.composition.process)
        let registry = process.registry
        let key = open.account.key
        guard case .found(let row) = try await open.scene.settled(throwing: { try await registry.account(key) }) else {
            Issue.record("the account has no registry row")
            return
        }
        _ = try await open.scene.settled(throwing: { try await registry.transition(key, from: row.sequence, to: .softLoggedOut(.serverRequested)) })
        await open.scene.settle { health.selection == .banner(.session(.softLoggedOut(.serverRequested))) }
        let rested = await open.scene.rest()
        let before = window.lockedSlots.state

        // Act
        process.restrictions.apply(.restricted(key, .locked, reason: nil))
        await open.scene.run(until: { window.lockedSlots.state == .locked }, passingAtMost: 0)
        let after = window.lockedSlots.state
        let drawn = Self.drawnUnderTheLock(in: window)
        await open.close()

        // Assert
        #expect(rested == .resting)
        #expect(before == .active)
        #expect(after == .locked)
        #expect(drawn == [])
    }

    /// While the account is locked, the timeline under the locked page takes no row command, though it keeps its rows and
    /// its selection: Reply, Reply in Thread and React are disabled with a message row selected, and the row's own Reply
    /// and React (as its menu carries them out) begin no reply, ask for no reaction and give the hidden composer no focus,
    /// so nothing typed on the locked page is queued to be sent once the lock lifts (DESIGN.md 3.20.6).
    @Test func lockedWindowTakesNoRowCommands() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 2)
        let window = open.window
        let process = try #require(open.composition.process)
        try await open.showRoomWithRows(open.rooms[0])
        open.selectFirstMessage()
        let row = window.timeline.table.selectedRow
        let item = try #require(window.timeline.displayed.indices.contains(row) ? window.timeline.displayed[row] : nil)
        let timeline = try #require(window.timeline.model?.key)
        let commands: [MenuCommand] = [.reply, .replyInThread, .react]
        let enabledBefore = commands.filter(window.canPerform)
        process.restrictions.apply(.restricted(open.account.key, .locked, reason: nil))
        await open.scene.settle { window.lockedSlots.state == .locked }

        // Act
        let selectedUnderTheLock = window.timeline.table.selectedRow
        let enabledLocked = commands.filter(window.canPerform)
        window.pane.perform(.reply, on: item, in: timeline)
        window.pane.perform(.replyInThread, on: item, in: timeline)
        window.pane.perform(.react, on: item, in: timeline)
        let reply = window.pane.composer?.replyState
        let composerFocused = window.window?.firstResponder === window.pane.composer?.textView
        let reactionPrompts = open.scene.prompts.reactionChoices
        await open.close()

        // Assert
        #expect(enabledBefore.contains(.reply) && enabledBefore.contains(.react))
        #expect(selectedUnderTheLock == row)
        #expect(enabledLocked == [])
        #expect(reply == ReplyState.none)
        #expect(!composerFocused)
        #expect(reactionPrompts == [])
    }

    /// A lock another process stores while the window shows (the agent, which owns the account until the app's handover
    /// finishes, learned it) shows the locked views though this process's board reported nothing: the window reads the
    /// registry's stored lock as the session does, so the list and a live composer never stay up under it (3.20.6).
    ///
    /// The lock is stored once this process owns the account. A lease taken after the lock was stored starts its watch
    /// from that lock, and the scene's server, which answers every request, then proves it lifted, as a real server that
    /// unlocked the account would: the board reports the account unrestricted and the window rightly shows it active.
    @Test func lockStoredByAnotherProcessShowsTheLockedViews() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        await open.waitUntilOwned()
        let window = open.window
        let process = try #require(open.composition.process)
        let key = open.account.key
        let before = window.lockedSlots.state
        let paths = open.scene.paths
        let agent = try await open.scene.settled(throwing: {
            try await AccountRegistry.open(paths, writer: .agent, profile: .host, signals: NoProcessSignals())
        })

        // Act
        _ = try await open.scene.settled(throwing: { try await agent.storeLock(AccountLock(reason: UserText(Self.reason)), for: key) })
        process.signals.post(.accountsChanged)
        await open.scene.settle { window.lockedSlots.state == .locked }
        let after = window.lockedSlots.state
        let board = process.restrictions.report(of: key)
        let drawn = Self.drawnUnderTheLock(in: window)
        await open.close()

        // Assert
        #expect(before == .active)
        #expect(board == nil)
        #expect(after == .locked)
        #expect(drawn == [])
    }

    /// The locked window draws the shell's disabled parts disabled (3.3.4, 3.20.6): no rail tab and no space is chosen,
    /// the tabs, + and the space tiles are drawn at the system's disabled opacity and take no click, the band's search
    /// field is disabled and drawn at that opacity, and the account tile is not; when the lock lifts, Home and
    /// the chosen space are chosen again and everything is drawn at full strength.
    @Test func lockedShellIsDrawnDisabled() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 1, space: "Design", spaceChildren: [0])
        let window = open.window
        let rail = window.shell.rail
        let search = window.toolbar.searchField
        let spaces = open.session.rail
        let process = try #require(open.composition.process)
        await open.scene.settle { !spaces.displayed.isEmpty }
        let space = try #require(spaces.displayed.first?.id)
        spaces.click(space)
        await open.scene.settle { spaces.chosen == space }
        let tile = { spaces.tiles.first { $0.kind == .space(space) } }

        // Act
        process.restrictions.apply(.restricted(open.account.key, .locked, reason: nil))
        await open.scene.settle { window.lockedSlots.state == .locked }
        let locked = (
            tab: rail.chosenTab, tabs: rail.tabTiles.map(\.alphaValue), create: rail.createTile.alphaValue, field: search.alphaValue,
            item: search.isEnabled, account: rail.accountTile.alphaValue, space: tile().map { ($0.isChosen, $0.alphaValue, $0.isEnabled) }
        )
        process.restrictions.apply(.lifted(open.account.key))
        await open.scene.settle { window.lockedSlots.state == .active }
        let lifted = (
            tabs: rail.tabTiles.map(\.alphaValue), field: search.alphaValue, item: search.isEnabled,
            space: tile().map { ($0.isChosen, $0.alphaValue, $0.isEnabled) }
        )
        await open.close()

        // Assert
        #expect(locked.tab == nil)
        #expect(locked.tabs == [RailView.lockedAlpha, RailView.lockedAlpha, RailView.lockedAlpha])
        #expect(locked.create == RailView.lockedAlpha && locked.field == RailView.lockedAlpha && !locked.item)
        #expect(locked.account == 1)
        #expect(locked.space.map { !$0.0 && $0.1 == RailView.lockedAlpha && !$0.2 } == true)
        #expect(lifted.tabs == [1, 1, 1] && lifted.field == 1 && lifted.item)
        #expect(lifted.space.map { $0.0 && $0.1 == 1 && $0.2 } == true)
    }

    /// While the account is locked no Room or Go command acts on the conversation or the list the locked views hide
    /// (DESIGN.md 3.20.6): Mark as Read, Leave, Jump to First Unread, Jump to Latest, the tag and alert toggles, Back,
    /// Forward, Previous and Next Room or Unread, and Go › Space are disabled, so nothing is queued to be sent once the
    /// lock lifts; each comes back when it lifts.
    @Test func lockedWindowTakesNoRoomOrGoCommand() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 3, messages: 1, unreadIn: [2], space: "Design", spaceChildren: [0])
        let window = open.window
        let process = try #require(open.composition.process)
        try await open.showRoomWithRows(open.rooms[0])
        try await open.showRoomWithRows(open.rooms[1])
        await open.scene.settle { !open.session.rail.displayed.isEmpty && window.canPerform(.togglePin) && window.canPerform(.toggleAlerts) }
        let commands: [MenuCommand] = [
            .markAsRead, .leaveRoom, .jumpToFirstUnread, .jumpToLatest, .togglePin, .toggleLowPriority, .toggleAlerts, .back, .forward,
            .previousRoom, .nextRoom, .previousUnread, .nextUnread, .space(.one), .startVoiceCall, .startVideoCall, .shareMyScreen,
        ]
        let enabledBefore = commands.filter(window.canPerform)
        process.restrictions.apply(.restricted(open.account.key, .locked, reason: nil))
        await open.scene.settle { window.lockedSlots.state == .locked }

        // Act
        let enabledLocked = commands.filter(window.canPerform)
        window.perform(.leaveRoom)
        window.perform(.back)
        let shownLocked = open.session.shownRoom
        process.restrictions.apply(.lifted(open.account.key))
        await open.scene.settle { window.lockedSlots.state == .active }
        let enabledAfter = commands.filter(window.canPerform)
        let confirmations = open.scene.prompts.confirmations
        await open.close()

        // Assert
        #expect(Set([MenuCommand.markAsRead, .leaveRoom, .togglePin, .toggleAlerts, .back, .nextRoom, .space(.one)]).isSubset(of: Set(enabledBefore)))
        #expect(enabledLocked == [])
        #expect(shownLocked == open.rooms[1])
        #expect(confirmations.isEmpty)
        #expect(enabledAfter == enabledBefore)
    }

    /// A lock is announced to VoiceOver once, with the locked page's title, as the list and the conversation give way to
    /// the locked views (DESIGN.md 3.20.7): the server's reason arriving for the same lock says nothing more, and a lock
    /// that lifts and comes back is announced again.
    @Test func lockIsAnnouncedOnceWithThePageTitle() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        let window = open.window
        let process = try #require(open.composition.process)
        let key = open.account.key
        let spoken = open.scene.announcements
        _ = await open.scene.rest()
        let before = spoken.spoken.count

        // Act
        process.restrictions.apply(.restricted(key, .locked, reason: nil))
        await open.scene.settle { window.lockedSlots.state == .locked }
        let afterLock = Array(spoken.spoken.dropFirst(before))
        process.restrictions.apply(.restricted(key, .locked, reason: UserText(Self.reason)))
        await open.scene.settle { (window.lockedSlots.views?.pane as? FullPageStateView)?.sentenceLabels.count == 2 }
        let afterReason = Array(spoken.spoken.dropFirst(before))
        process.restrictions.apply(.lifted(key))
        await open.scene.settle { window.lockedSlots.state == .active }
        process.restrictions.apply(.restricted(key, .locked, reason: nil))
        await open.scene.settle { window.lockedSlots.state == .locked }
        let locks = spoken.spoken.dropFirst(before).filter { $0 == Self.lockedTitle }
        await open.close()

        // Assert
        #expect(afterLock == [Self.lockedTitle])
        #expect(afterReason == [Self.lockedTitle])
        #expect(locks.count == 2)
    }

    /// The locked page's title (DESIGN.md 3.20.6).
    static let lockedTitle = "Your Account Is Locked"

    /// The type names of the views under the list pane and the conversation pane that are drawn (neither hidden nor under
    /// a hidden view), the locked stand-ins left out.
    static func drawnUnderTheLock(in window: MainWindowController) -> [String] {
        let standIns = [window.lockedSlots.views?.sidebar, window.lockedSlots.views?.pane].compactMap { $0 }
        var drawn: [String] = []
        func walk(_ view: NSView) {
            guard !standIns.contains(where: { $0 === view }) else {
                return
            }
            if !view.isHiddenOrHasHiddenAncestor {
                drawn.append(String(describing: type(of: view)))
            }
            view.subviews.forEach(walk)
        }
        (window.sidebar.view.subviews + window.pane.view.subviews).forEach(walk)
        return drawn
    }

    /// Whether the locked list and the locked page are in their panes and drawn.
    static func standInsShown(in window: MainWindowController) -> [Bool] {
        guard let views = window.lockedSlots.views else {
            return []
        }
        return [
            window.sidebar.view.subviews.contains { $0 === views.sidebar } && !views.sidebar.isHiddenOrHasHiddenAncestor,
            window.pane.view.subviews.contains { $0 === views.pane } && !views.pane.isHiddenOrHasHiddenAncestor,
        ]
    }
}

/// Signals that go nowhere: the agent's registry in a test that has no agent process.
private struct NoProcessSignals: ProcessSignals {
    /// Drops `signal`.
    func post(_ signal: ProcessSignal) {}

    /// No other process.
    func incoming() -> TrackedStream<ProcessSignal> {
        .ended()
    }
}
