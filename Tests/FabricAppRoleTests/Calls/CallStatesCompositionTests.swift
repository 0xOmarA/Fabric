import AppKit
import FabricAccount
import FabricAppRole
import FabricCore
import FabricRuntime
import FabricTestScratchTesting
import FabricUI
import FabricVoIP
import Testing

/// 3.25.1's call states through the production window (DESIGN.md 3.25.1, 3.25.2, 3.29): each row of the table read
/// back as the header's call button, the toolbar's in-call item and the Conversation menu's placing items, online and
/// offline, with the header and the menu never disagreeing; and the one action behind the header's Join, the in-call
/// item's Join and the ring mirror's Accept.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct CallStatesCompositionTests {
    /// What the window shows for the account's calls.
    struct Reading: Equatable, CustomStringConvertible {
        /// The header's call button.
        let header: CallToolbarItem?
        /// The in-call item's label, nil while it is absent.
        let item: InCallLabel?
        /// Whether the in-call item can be pressed, nil while it is absent.
        let itemEnabled: Bool?
        /// Start Voice Call, Start Video Call and Share My Screen… in the Conversation menu.
        let placing: [Bool]

        /// The reading in a line.
        var description: String {
            "header \(String(describing: header)), item \(String(describing: item)) \(String(describing: itemEnabled)), placing \(placing)"
        }
    }

    /// The window's reading now; the header and the Conversation menu's rules must agree.
    static func reading(_ window: MainWindowController, sourceLocation: SourceLocation = #_sourceLocation) -> Reading {
        let item = window.toolbar.item(MainToolbar.inCall)
        #expect(window.menuRules.callItem == window.header.content?.call, "the header and the menu disagree", sourceLocation: sourceLocation)
        return Reading(
            header: window.header.content?.call, item: item == nil ? nil : window.toolbar.inCallContent?.label, itemEnabled: item?.isEnabled,
            placing: [MenuCommand.startVoiceCall, .startVideoCall, .shareMyScreen].map(window.canPerform))
    }

    /// Each row of 3.25.1's table, with the call in the shown conversation and in another, online and then offline: no
    /// call, a call ringing for the user, a call ringing in the other conversation, a live call; offline, the live call,
    /// no call, and a ring. Join answers nothing offline, so it is disabled in the header and the toolbar; the in-call
    /// state sends nothing and stays enabled; the placing items are disabled while any call rings or runs and offline.
    @Test func callStatesMatchTheTable() async throws {
        // Arrange
        let events = ScriptedSystemEvents()
        let open = try await OpenWindow.launch(rooms: 2, systemEvents: events)
        let window = open.window
        let calls = open.session.calls
        let shown = open.rooms[0]
        let other = open.rooms[1]
        open.session.open(shown, origin: .keyboard)
        await open.scene.settle { window.header.content?.call == .menu(.enabled) }
        let ring = { (call: String, room: RoomId) in
            await calls.registry.receive(
                try CallShellCompositionTests.aliceInvite(call: call), in: room, age: .unknown(.notReportedByServer), sinceReceipt: .zero, joinRule: .notPublic)
        }

        // Act
        let none = Self.reading(window)
        try await ring("ringing", shown)
        await open.scene.settle { window.header.content?.call == .join(JoinItem(purpose: .answer, enablement: .enabled)) && window.toolbar.inCallContent?.label == .join }
        let ringing = Self.reading(window)
        await calls.registry.hangUp(in: shown)
        await open.scene.settle { window.header.content?.call == .menu(.enabled) && window.toolbar.inCallContent == nil }
        try await ring("elsewhere", other)
        await open.scene.settle { window.header.content?.call == .menu(.disabled) && window.toolbar.inCallContent != nil }
        let elsewhere = Self.reading(window)
        await calls.registry.hangUp(in: other)
        await open.scene.settle { window.header.content?.call == .menu(.enabled) && window.toolbar.inCallContent == nil }
        try await ring("live", shown)
        try await CallShellCompositionTests.answerAndConnect(in: open)
        await open.scene.settle { window.toolbar.inCallContent?.label == .duration(.zero) }
        let live = Self.reading(window)
        events.goOffline()
        await open.scene.settle { open.session.health.isOffline && window.menuFacts.connection == .offline }
        let liveOffline = Self.reading(window)
        await calls.registry.hangUp(in: shown)
        await open.scene.settle { window.header.content?.call == .menu(.disabled) && window.toolbar.inCallContent == nil }
        let noneOffline = Self.reading(window)
        try await ring("offline", shown)
        await open.scene.settle { window.toolbar.inCallContent?.label == .join }
        let ringingOffline = Self.reading(window)
        await calls.registry.hangUp(in: shown)
        await open.close()

        // Assert
        #expect(none == Reading(header: .menu(.enabled), item: nil, itemEnabled: nil, placing: [true, true, true]))
        #expect(ringing == Reading(header: .join(JoinItem(purpose: .answer, enablement: .enabled)), item: .join, itemEnabled: true, placing: [false, false, false]))
        #expect(elsewhere == Reading(header: .menu(.disabled), item: .join, itemEnabled: true, placing: [false, false, false]))
        #expect(live == Reading(header: .join(JoinItem(purpose: .showCall, enablement: .enabled)), item: .duration(.zero), itemEnabled: true, placing: [false, false, false]))
        #expect(liveOffline == Reading(header: .join(JoinItem(purpose: .showCall, enablement: .enabled)), item: .duration(.zero), itemEnabled: true, placing: [false, false, false]))
        #expect(noneOffline == Reading(header: .menu(.disabled), item: nil, itemEnabled: nil, placing: [false, false, false]))
        #expect(ringingOffline == Reading(header: .join(JoinItem(purpose: .answer, enablement: .disabled)), item: .join, itemEnabled: false, placing: [false, false, false]))
    }

    /// The header's Join, the toolbar's Join and the ring mirror's Accept are one action (3.25.1): each answers its ring
    /// with exactly one answer through the production registry. While the call is under way the header's in-call button
    /// and the in-call item both bring the hidden call window back.
    @Test func headerJoinAndInCallItemShareOneAction() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let window = open.window
        let calls = open.session.calls
        let room = open.rooms[0]
        let engine = open.scene.callMedia.engine
        open.session.open(room, origin: .keyboard)
        await open.scene.settle { window.header.content?.call == .menu(.enabled) }
        let ring = { (call: String) in
            await calls.registry.receive(
                try CallShellCompositionTests.aliceInvite(call: call), in: room, age: .unknown(.notReportedByServer), sinceReceipt: .zero, joinRule: .notPublic)
            await open.scene.settle { window.header.content?.call == .join(JoinItem(purpose: .answer, enablement: .enabled)) && calls.coordinator.ringPanel(for: room) != nil }
        }
        let hangUp = {
            await calls.registry.hangUp(in: room)
            await open.scene.settle { window.header.content?.call == .menu(.enabled) && window.toolbar.inCallContent == nil }
        }

        // Act
        try await ring("header")
        var before = engine.prepared.count
        window.header.callButton.performClick(nil)
        await open.scene.settle { engine.prepared.count > before }
        let fromHeader = engine.prepared.count - before
        await hangUp()
        try await ring("toolbar")
        before = engine.prepared.count
        CallShellCompositionTests.press(try #require(window.toolbar.item(MainToolbar.inCall)))
        await open.scene.settle { engine.prepared.count > before }
        let fromToolbar = engine.prepared.count - before
        await hangUp()
        try await ring("mirror")
        before = engine.prepared.count
        calls.coordinator.ringPanel(for: room)?.row.button(for: .answer)?.performClick(nil)
        await open.scene.settle { engine.prepared.count > before }
        let fromMirror = engine.prepared.count - before
        let session = try #require(engine.prepared.last)
        await calls.registry.deliver(.gatheringComplete, from: session)
        await calls.registry.deliver(.connection(.connected), from: session)
        await open.scene.settle { window.header.content?.call == .join(JoinItem(purpose: .showCall, enablement: .enabled)) }
        calls.coordinator.window(for: room)?.close()
        await open.scene.settle { window.shell.dockBar is CallCapsuleView }
        window.header.callButton.performClick(nil)
        await open.scene.settle { window.shell.dockBar == nil }
        let byHeader = calls.coordinator.window(for: room) != nil
        calls.coordinator.window(for: room)?.close()
        await open.scene.settle { window.shell.dockBar is CallCapsuleView }
        CallShellCompositionTests.press(try #require(window.toolbar.item(MainToolbar.inCall)))
        await open.scene.settle { window.shell.dockBar == nil }
        let byItem = calls.coordinator.window(for: room) != nil
        await calls.registry.hangUp(in: room)
        await open.close()

        // Assert
        #expect(fromHeader == 1 && fromToolbar == 1 && fromMirror == 1)
        #expect(byHeader && byItem)
    }
}
