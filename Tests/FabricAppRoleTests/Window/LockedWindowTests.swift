import AppKit
import FabricAPI
import FabricAccount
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
        await open.scene.settle { health.selection == .banner(.session(.softLoggedOut)) }
        let before = window.lockedSlots.state

        // Act
        process.restrictions.apply(.restricted(key, .locked, reason: nil))
        await open.scene.settle { window.lockedSlots.state == .locked }
        let after = window.lockedSlots.state
        let drawn = Self.drawnUnderTheLock(in: window)
        await open.close()

        // Assert
        #expect(before == .active)
        #expect(after == .locked)
        #expect(drawn == [])
    }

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
