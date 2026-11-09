import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import FabricVoIP
import Testing

/// 3.25.1's call states through the production window (DESIGN.md 3.25.1, 3.25.2, 3.29): each row of the table read
/// back as the header's call button, the toolbar's in-call item, the Conversation menu's placing items (the header's call
/// menu holds the same items under the same rules) and the profile panel's call split button, online and offline, with
/// the header and the menu never disagreeing; a third member joining during a live call; and the one action behind the
/// header's Join, the in-call item's Join and the ring mirror's Accept.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct CallStatesCompositionTests {
    /// The prefix of a `PUT /send` of an `m.call.answer` in the scene's first room.
    static let answerPath = "/_matrix/client/v3/rooms/!room0:fabric.test/send/m.call.answer/"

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
        /// The profile panel's call split button, `.hidden` where the panel draws none; nil without a panel.
        let profile: CallToolbarItem?
        /// The profile panel's placing items, its call segment and its chevron, as drawn enabled while its split places
        /// calls; empty while it draws Join or the call under way, or no split.
        let profilePlacing: [Bool]

        /// The reading in a line.
        var description: String {
            "header \(String(describing: header)), item \(String(describing: item)) \(String(describing: itemEnabled)), placing \(placing), "
                + "profile \(String(describing: profile)) \(profilePlacing)"
        }
    }

    /// The window's reading now; the header and the Conversation menu's rules must agree.
    static func reading(_ window: MainWindowController, sourceLocation: SourceLocation = #_sourceLocation) -> Reading {
        let item = window.toolbar.item(MainToolbar.inCall)
        #expect(window.menuRules.callItem == window.header.content?.call, "the header and the menu disagree", sourceLocation: sourceLocation)
        let panel = window.details.panel
        let split = panel?.body.callSplit
        var profilePlacing: [Bool] = []
        if let split, case .menu = split.item {
            profilePlacing = [split.call.isEnabled, !split.chevron.isHidden && split.chevron.isEnabled]
        }
        return Reading(
            header: window.header.content?.call, item: item == nil ? nil : window.toolbar.inCallContent?.label, itemEnabled: item?.isEnabled,
            placing: [MenuCommand.startVoiceCall, .startVideoCall, .shareMyScreen].map(window.canPerform),
            profile: panel.map { split == nil ? .hidden : $0.content.call }, profilePlacing: profilePlacing)
    }

    /// Launches over two rooms of the account's user and Alice, the first one-to-one with her by `m.direct`, so its
    /// profile panel is Alice's, and shows it with the panel open.
    static func launchWithAlicesPanel(systemEvents: any SystemEvents) async throws -> OpenWindow {
        let directs =
            #"{"next_batch":"s1","account_data":{"events":[{"type":"m.direct","content":{"\#(AppScene.alice.rawValue)":["!room0:fabric.test"]}}]}}"#
        let open = try await OpenWindow.launch(rooms: 2, systemEvents: systemEvents) { scene, _ in
            scene.transport.answer(.get, RoomLinksCompositionTests.syncPath, status: 200, body: directs)
        }
        let shown = open.rooms[0]
        await open.scene.settle { open.session.listModel.content.items.contains { $0.id == shown && $0.directness == .direct } }
        open.session.open(shown, origin: .keyboard)
        await open.scene.settle { open.window.header.content?.call == .menu(.enabled) }
        open.window.perform(.toggleInspector)
        await open.commandsSettled()
        return open
    }

    /// Each row of 3.25.1's table, with the call in the shown conversation and in another, online and then offline: no
    /// call, a call ringing for the user, a call ringing in the other conversation, a live call; offline, the live call,
    /// no call, and a ring. Join answers nothing offline, so it is disabled in the header and the toolbar; the in-call
    /// state sends nothing and stays enabled; the placing items, the header menu's, the Conversation menu's and the
    /// profile panel's, are disabled while any call rings or runs and offline. Then, online, a third member joins during
    /// a live call: the in-call button and the in-call item stay and the placing items stay hidden; once the call ends
    /// the button is not drawn, in the header or the panel.
    @Test func callStatesMatchTheTable() async throws {
        // Arrange
        let events = ScriptedSystemEvents()
        let open = try await Self.launchWithAlicesPanel(systemEvents: events)
        let window = open.window
        let calls = open.session.calls
        let shown = open.rooms[0]
        let other = open.rooms[1]
        let carol = try UserId("@carol:fabric.test")
        let carolJoins =
            #"{"event_id":"$carol-join:fabric.test","type":"m.room.member","state_key":"\#(carol.rawValue)","sender":"\#(carol.rawValue)","origin_server_ts":1700000600000,"content":{"membership":"join","displayname":"Carol"}}"#
        let crowd = #"{"next_batch":"s2","rooms":{"join":{"\#(shown.rawValue)":{"timeline":{"events":[\#(carolJoins)],"limited":false}}}}}"#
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
        await open.scene.settle { window.header.content?.call == .join(JoinItem(purpose: .answer, enablement: .disabled)) && window.toolbar.inCallContent?.label == .join }
        let ringingOffline = Self.reading(window)
        await calls.registry.hangUp(in: shown)
        events.goOnline()
        await open.scene.settle { !open.session.health.isOffline && window.header.content?.call == .menu(.enabled) && window.toolbar.inCallContent == nil }
        try await ring("crowded", shown)
        try await CallShellCompositionTests.answerAndConnect(in: open)
        await open.scene.settle { window.header.content?.call == .join(JoinItem(purpose: .showCall, enablement: .enabled)) }
        open.scene.transport.answer(.get, RoomLinksCompositionTests.syncPath, status: 200, body: crowd)
        await open.scene.settle {
            guard case .joined(let joined) = window.menuFacts.conversation else {
                return false
            }
            return joined.placing == .refused(.notTwoMembers)
        }
        let crowded = Self.reading(window)
        await calls.registry.hangUp(in: shown)
        await open.scene.settle { window.toolbar.inCallContent == nil && window.header.content?.call == .hidden }
        await open.scene.settle { window.details.panel?.content.call == .hidden }
        let crowdedEnded = Self.reading(window)
        await open.close()

        // Assert
        #expect(none == Reading(header: .menu(.enabled), item: nil, itemEnabled: nil, placing: [true, true, true], profile: .menu(.enabled), profilePlacing: [true, true]))
        #expect(
            ringing == Reading(
                header: .join(JoinItem(purpose: .answer, enablement: .enabled)), item: .join, itemEnabled: true, placing: [false, false, false],
                profile: .join(JoinItem(purpose: .answer, enablement: .enabled)), profilePlacing: []))
        #expect(
            elsewhere == Reading(
                header: .menu(.disabled), item: .join, itemEnabled: true, placing: [false, false, false], profile: .menu(.disabled), profilePlacing: [false, false]))
        #expect(
            live == Reading(
                header: .join(JoinItem(purpose: .showCall, enablement: .enabled)), item: .duration(.zero), itemEnabled: true, placing: [false, false, false],
                profile: .join(JoinItem(purpose: .showCall, enablement: .enabled)), profilePlacing: []))
        #expect(
            liveOffline == Reading(
                header: .join(JoinItem(purpose: .showCall, enablement: .enabled)), item: .duration(.zero), itemEnabled: true, placing: [false, false, false],
                profile: .join(JoinItem(purpose: .showCall, enablement: .enabled)), profilePlacing: []))
        #expect(
            noneOffline == Reading(
                header: .menu(.disabled), item: nil, itemEnabled: nil, placing: [false, false, false], profile: .menu(.disabled), profilePlacing: [false, false]))
        #expect(
            ringingOffline == Reading(
                header: .join(JoinItem(purpose: .answer, enablement: .disabled)), item: .join, itemEnabled: false, placing: [false, false, false],
                profile: .join(JoinItem(purpose: .answer, enablement: .disabled)), profilePlacing: []))
        #expect(crowded.header == .join(JoinItem(purpose: .showCall, enablement: .enabled)) && crowded.profile == crowded.header, "\(crowded)")
        #expect(crowded.itemEnabled == true && crowded.item.map { if case .duration = $0 { true } else { false } } == true, "\(crowded)")
        #expect(crowded.placing == [false, false, false] && crowded.profilePlacing == [], "\(crowded)")
        #expect(crowdedEnded == Reading(header: .hidden, item: nil, itemEnabled: nil, placing: [false, false, false], profile: .hidden, profilePlacing: []))
    }

    /// The header's Join, the toolbar's Join and the ring mirror's Accept are one action (3.25.1): each answers its ring
    /// with exactly one `m.call.answer` sent through the production registry: each Join is pressed, its gathering
    /// completes so the answer goes out, and the answers are counted once the scene is at rest, so a second answer would
    /// be counted too. While the call is under way the header's in-call button and the in-call item
    /// both bring the hidden call window back.
    @Test func headerJoinAndInCallItemShareOneAction() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let window = open.window
        let calls = open.session.calls
        let room = open.rooms[0]
        let engine = open.scene.callMedia.engine
        open.session.open(room, origin: .keyboard)
        await open.scene.settle { window.header.content?.call == .menu(.enabled) }
        let answers = { open.scene.transport.requests(.put, under: Self.answerPath).count }
        let ring = { (call: String) in
            await calls.registry.receive(
                try CallShellCompositionTests.aliceInvite(call: call), in: room, age: .unknown(.notReportedByServer), sinceReceipt: .zero, joinRule: .notPublic)
            await open.scene.settle { window.header.content?.call == .join(JoinItem(purpose: .answer, enablement: .enabled)) && calls.coordinator.ringPanel(for: room) != nil }
        }
        @MainActor func answer(_ press: @MainActor () -> Void) async throws -> Int {
            let before = answers()
            let prepared = engine.prepared.count
            press()
            await open.scene.settle { engine.prepared.count > prepared }
            let session = try #require(engine.prepared.last)
            await calls.registry.deliver(.gatheringComplete, from: session)
            await open.scene.settle { answers() > before }
            _ = await open.scene.rest()
            return answers() - before
        }
        let hangUp = {
            await calls.registry.hangUp(in: room)
            await open.scene.settle { window.header.content?.call == .menu(.enabled) && window.toolbar.inCallContent == nil }
        }

        // Act
        try await ring("header")
        let fromHeader = try await answer { window.header.callButton.performClick(nil) }
        await hangUp()
        try await ring("toolbar")
        let toolbarItem = try #require(window.toolbar.item(MainToolbar.inCall))
        let fromToolbar = try await answer { CallShellCompositionTests.press(toolbarItem) }
        await hangUp()
        try await ring("mirror")
        let fromMirror = try await answer { calls.coordinator.ringPanel(for: room)?.row.button(for: .answer)?.performClick(nil) }
        let session = try #require(engine.prepared.last)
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
        #expect(fromHeader == 1 && fromToolbar == 1 && fromMirror == 1, "answers \([fromHeader, fromToolbar, fromMirror])")
        #expect(byHeader && byItem)
    }
}
