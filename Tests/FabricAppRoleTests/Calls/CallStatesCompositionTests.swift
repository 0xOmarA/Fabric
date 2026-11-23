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
/// back as the header's call button, the toolbar (which holds only its band, as Slack's title bar carries nothing for a
/// huddle), the Conversation menu's placing items (the header's call menu holds the same items under the same rules) and
/// the profile panel's call split button, online and offline, with the header and the menu never disagreeing; a third
/// member joining during a live call; and the one action behind the header's Join and the ring mirror's Accept.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct CallStatesCompositionTests {
    /// The prefix of a `PUT /send` of an `m.call.answer` in the scene's first room.
    static let answerPath = "/_matrix/client/v3/rooms/!room0:fabric.test/send/m.call.answer/"

    /// What the window shows for the account's calls.
    struct Reading: Equatable, CustomStringConvertible {
        /// The header's call button.
        let header: CallToolbarItem?
        /// The toolbar's items: the band alone in every state.
        let toolbar: [NSToolbarItem.Identifier]
        /// Start Voice Call, Start Video Call and Share My Screen… in the Conversation menu.
        let placing: [Bool]
        /// The profile panel's call split button, `.hidden` where the panel draws none; nil without a panel.
        let profile: CallToolbarItem?
        /// The profile panel's placing items, its call segment and its chevron, as drawn enabled while its split places
        /// calls; empty while it draws Join or the call under way, or no split.
        let profilePlacing: [Bool]

        /// The reading in a line.
        var description: String {
            "header \(String(describing: header)), toolbar \(toolbar), placing \(placing), "
                + "profile \(String(describing: profile)) \(profilePlacing)"
        }
    }

    /// The window's reading now; the header and the Conversation menu's rules must agree.
    static func reading(_ window: MainWindowController, sourceLocation: SourceLocation = #_sourceLocation) -> Reading {
        #expect(window.drawnCallItem == window.header.content?.call, "the header and the menu disagree", sourceLocation: sourceLocation)
        let panel = window.details.panel
        let split = panel?.body.callSplit
        var profilePlacing: [Bool] = []
        if let split, case .menu = split.item {
            profilePlacing = [split.call.isEnabled, !split.chevron.isHidden && split.chevron.isEnabled]
        }
        return Reading(
            header: window.header.content?.call, toolbar: window.toolbar.currentIdentifiers,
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

    /// The header's call button follows the account's capabilities by itself: when the account stops being offered
    /// calls (its server facts or registry row read again) the button is drawn hidden, with nothing else changing, so
    /// the drawn button never offers a press the call rule then refuses.
    @Test func headerFollowsTheAccountsCallCapability() async throws {
        // Arrange
        let open = try await Self.launchWithAlicesPanel(systemEvents: ScriptedSystemEvents())
        let capabilities = open.session.capabilities
        let guest = AccountCapabilities(access: .guest, versions: capabilities.current.versions)
        let drawn = open.window.header.content?.call

        // Act
        capabilities.update(guest)
        await open.scene.settle { open.window.header.content?.call != drawn }
        let after = open.window.header.content?.call
        let rule = open.window.menuRules.callItem
        await open.close()

        // Assert
        #expect(guest.availability(of: .placeCall) != .offered, "a guest here is not offered calls")
        #expect(drawn == .menu(.enabled))
        #expect(after == .hidden, "\(String(describing: after))")
        #expect(after == rule)
    }

    /// The order a busy Mac or a slow connection produces: the one-to-one conversation is shown while the account's
    /// capabilities do not yet say it is offered calls, so the header draws no call button; when the capability arrives
    /// the button appears by itself, with nothing else changing.
    @Test func callButtonAppearsWhenTheCapabilityArrivesAfterTheRoomIsShown() async throws {
        // Arrange
        let open = try await Self.launchWithAlicesPanel(systemEvents: ScriptedSystemEvents())
        let capabilities = open.session.capabilities
        let member = capabilities.current
        capabilities.update(AccountCapabilities(access: .guest, versions: member.versions))
        await open.scene.settle { open.window.header.content?.call == .hidden }
        let before = open.window.header.content?.call

        // Act
        capabilities.update(member)
        await open.scene.settle { open.window.header.content?.call == .menu(.enabled) }
        let after = open.window.header.content?.call
        await open.close()

        // Assert
        #expect(before == .hidden, "\(String(describing: before))")
        #expect(after == .menu(.enabled), "\(String(describing: after))")
    }

    /// A click right after a one-to-one conversation opens, before the window has read who the call would go to (a
    /// store read of its own after the room opens), meets a button drawn disabled, never an enabled one that drops the
    /// press: the button reads what the press reads, and turns enabled when that read lands. The Conversation menu's
    /// call items, validated each time the menu opens, are disabled for that moment too and enabled once it landed.
    @Test func callButtonWaitsVisiblyForWhoTheCallWouldGoTo() async throws {
        // Arrange
        let directs =
            #"{"next_batch":"s1","account_data":{"events":[{"type":"m.direct","content":{"\#(AppScene.alice.rawValue)":["!room0:fabric.test"]}}]}}"#
        let open = try await OpenWindow.launch(rooms: 2, systemEvents: ScriptedSystemEvents()) { scene, _ in
            scene.transport.answer(.get, RoomLinksCompositionTests.syncPath, status: 200, body: directs)
        }
        let shown = open.rooms[0]
        let gate = HeldGate()
        open.session.calls.callPeerRead = { _ in
            await gate.pass()
        }
        open.scene.waitEndedOnlyByTheTest(HeldGate.wait)
        await open.scene.settle { open.session.listModel.content.items.contains { $0.id == shown && $0.directness == .direct } }
        open.session.open(shown, origin: .keyboard)
        await open.scene.settle { open.window.shownFacts?.room == shown && open.window.conversation != .none }
        let waiting = open.window.header.content?.call
        let menuWhileWaiting = open.window.canPerform(.startVoiceCall)
        open.window.header.onCall()
        let invitesWhileWaiting = open.scene.transport.requests(.put, under: "/_matrix/client/v3/rooms/!room0:fabric.test/send/m.call.invite/")

        // Act
        gate.release()
        await open.scene.settle { open.window.header.content?.call == .menu(.enabled) }
        let read = open.window.header.content?.call
        let menuOnceRead = open.window.canPerform(.startVoiceCall)
        await open.close()

        // Assert
        #expect(waiting == .menu(.disabled), "\(String(describing: waiting))")
        #expect(!menuWhileWaiting, "Conversation › Start Voice Call was offered before who the call would go to was read")
        #expect(menuOnceRead, "Conversation › Start Voice Call stayed disabled once who the call would go to was read")
        #expect(invitesWhileWaiting.isEmpty)
        #expect(read == .menu(.enabled), "\(String(describing: read))")
    }

    /// Conversation › Start Voice Call and Start Video Call, refused after the press (here the account stops being
    /// offered calls between the menu's check and the call's start), say why in the window's words, as the header's
    /// button does, and place nothing.
    @Test(arguments: [MenuCommand.startVoiceCall, .startVideoCall])
    func aCallRefusedAfterTheMenusPressSaysWhy(_ command: MenuCommand) async throws {
        // Arrange
        let open = try await Self.launchWithAlicesPanel(systemEvents: ScriptedSystemEvents())
        let prompts = open.scene.prompts
        let capabilities = open.session.capabilities
        let offered = open.window.canPerform(command)

        // Act
        open.window.perform(command)
        capabilities.update(AccountCapabilities(access: .guest, versions: capabilities.current.versions))
        await open.scene.settle { !prompts.informations.isEmpty }
        let told = prompts.informations
        let invites = open.scene.transport.requests(.put, under: "/_matrix/client/v3/rooms/!room0:fabric.test/send/m.call.invite/")
        await open.close()

        // Assert
        #expect(offered, "the menu offered the command when it was chosen")
        #expect(told == [GuestCopy.needsFullAccount(.placeCall)], "\(told)")
        #expect(invites.isEmpty)
    }

    /// The order G5 met on Synapse: the conversation opens while the other member is not in it yet, so who the call
    /// would go to is read as "not one to one" and no call is offered; then her join arrives. The call button turns
    /// enabled with nothing else done, and a press places the call.
    @Test func callButtonWakesWhenTheOtherMemberArrivesAfterTheRoomOpens() async throws {
        // Arrange
        let room = try RoomId("!room0:fabric.test")
        func member(_ membership: String, at time: Int) -> String {
            #"{"event_id":"$alice-\#(membership):fabric.test","type":"m.room.member","state_key":"\#(AppScene.alice.rawValue)","sender":"\#(AppScene.alice.rawValue)","origin_server_ts":\#(time),"content":{"membership":"\#(membership)","displayname":"Alice"}}"#
        }
        func sync(_ batch: String, _ event: String) -> String {
            #"{"next_batch":"\#(batch)","rooms":{"join":{"\#(room.rawValue)":{"timeline":{"events":[\#(event)],"limited":false}}}}}"#
        }
        let open = try await OpenWindow.launch(rooms: 2, systemEvents: ScriptedSystemEvents()) { scene, _ in
            scene.transport.answer(.get, RoomLinksCompositionTests.syncPath, status: 200, body: sync("s1", member("leave", at: 1_700_000_500_000)))
        }
        let account = open.account.key
        await open.scene.settle(untilAsync: {
            let alice = try? await open.scene.read(account) { snapshot throws(StoreFailure) in
                try RoomFacts(account: AppScene.me).members(of: room, in: snapshot).members.first { $0.user == AppScene.alice }?.membership
            }
            return alice != nil && alice != .join
        })
        await open.commandsSettled()
        open.session.showNoRoom()
        open.session.open(room, origin: .keyboard)
        await open.scene.settle { open.window.conversation != .none && open.session.callPeer != .unknown }
        let alone = (peer: open.session.callPeer, button: open.window.header.content?.call)

        // Act
        open.scene.transport.answer(.get, RoomLinksCompositionTests.syncPath, status: 200, body: sync("s2", member("join", at: 1_700_000_600_000)))
        await open.scene.settle { open.window.header.content?.call == .menu(.enabled) }
        let joined = (peer: open.session.callPeer, button: open.window.header.content?.call)
        let registry = open.session.calls.registry
        open.window.header.onCall()
        await open.commandsSettled()
        let placed = await registry.sessions().contains { $0.call.room == room }
        await registry.hangUp(in: room)
        await open.close()

        // Assert
        #expect(alone.peer == .known(room, .notOneToOne), "\(alone.peer)")
        #expect(alone.button != .menu(.enabled), "\(String(describing: alone.button))")
        #expect(joined.peer == .known(room, .user(AppScene.alice)), "\(joined.peer)")
        #expect(joined.button == .menu(.enabled), "\(String(describing: joined.button))")
        #expect(placed, "the press placed no call")
    }

    /// Who a call would go to is read when the conversation opens and again at each change of its facts, and the reads
    /// can land in any order on a busy Mac. Forced here: the read of the opening, made while the other member had not
    /// joined yet ("not one to one"), lands only after the read made once her join arrived. The later read's answer
    /// stands, so the call items and the call button stay offered; without the order kept they turned off for as long as
    /// the room stayed unchanged, though the room is one to one.
    @Test func anOlderReadOfWhoTheCallGoesToLandingLastIsDropped() async throws {
        // Arrange
        let room = try RoomId("!room0:fabric.test")
        func member(_ membership: String, at time: Int) -> String {
            #"{"event_id":"$alice-\#(membership):fabric.test","type":"m.room.member","state_key":"\#(AppScene.alice.rawValue)","sender":"\#(AppScene.alice.rawValue)","origin_server_ts":\#(time),"content":{"membership":"\#(membership)","displayname":"Alice"}}"#
        }
        func sync(_ batch: String, _ event: String) -> String {
            #"{"next_batch":"\#(batch)","rooms":{"join":{"\#(room.rawValue)":{"timeline":{"events":[\#(event)],"limited":false}}}}}"#
        }
        let open = try await OpenWindow.launch(rooms: 2, systemEvents: ScriptedSystemEvents()) { scene, _ in
            scene.transport.answer(.get, RoomLinksCompositionTests.syncPath, status: 200, body: sync("s1", member("leave", at: 1_700_000_500_000)))
        }
        let account = open.account.key
        await open.scene.settle(untilAsync: {
            let alice = try? await open.scene.read(account) { snapshot throws(StoreFailure) in
                try RoomFacts(account: AppScene.me).members(of: room, in: snapshot).members.first { $0.user == AppScene.alice }?.membership
            }
            return alice != nil && alice != .join
        })
        await open.commandsSettled()
        open.session.showNoRoom()
        let gate = HeldGate()
        let reads = ReadCount()
        open.session.calls.callPeerRead = { _ in
            reads.count += 1
            if reads.count == 1 {
                await gate.pass()
                reads.firstLanded = true
            }
        }
        open.scene.waitEndedOnlyByTheTest(HeldGate.wait)
        open.session.open(room, origin: .keyboard)
        await open.scene.settle { open.window.conversation != .none && gate.waiting == 1 }
        open.scene.transport.answer(.get, RoomLinksCompositionTests.syncPath, status: 200, body: sync("s2", member("join", at: 1_700_000_600_000)))
        await open.scene.settle { open.session.callPeer == .known(room, .user(AppScene.alice)) }

        // Act
        gate.release()
        await open.scene.settle { reads.firstLanded }
        let peer = open.session.callPeer
        let button = open.window.header.content?.call
        let offered = open.window.canPerform(.startVoiceCall)
        await open.close()

        // Assert
        #expect(peer == .known(room, .user(AppScene.alice)), "\(peer)")
        #expect(button == .menu(.enabled), "\(String(describing: button))")
        #expect(offered, "Start Voice Call is not offered in a one-to-one room")
    }

    /// A press of the call button that the call rule refuses, because the rule changed after the button was drawn,
    /// never ends silently: the header is redrawn as the rule reads now, and the person is told why in the window's
    /// words for the reason (here, that a guest can't make calls).
    @Test func aRefusedCallPressRedrawsTheButtonAndSaysWhy() async throws {
        // Arrange
        let open = try await Self.launchWithAlicesPanel(systemEvents: ScriptedSystemEvents())
        let prompts = open.scene.prompts
        let capabilities = open.session.capabilities

        // Act
        capabilities.update(AccountCapabilities(access: .guest, versions: capabilities.current.versions))
        let drawn = open.window.header.content?.call
        open.window.header.onCall()
        let redrawn = open.window.header.content?.call
        await open.scene.settle { !prompts.informations.isEmpty }
        let told = prompts.informations
        let invites = open.scene.transport.requests(.put, under: "/_matrix/client/v3/rooms/!room0:fabric.test/send/m.call.invite/")
        await open.close()

        // Assert
        #expect(drawn == .menu(.enabled), "the press meets a button drawn before the rule changed")
        #expect(redrawn == .hidden, "\(String(describing: redrawn))")
        #expect(told == [GuestCopy.needsFullAccount(.placeCall)], "\(told)")
        #expect(invites.isEmpty)
    }

    /// Each row of 3.25.1's table, with the call in the shown conversation and in another, online and then offline: no
    /// call, a call ringing for the user, a call ringing in the other conversation, a live call; offline, the live call,
    /// no call, and a ring. Join answers nothing offline, so it is disabled in the header; the in-call state sends
    /// nothing and stays enabled; the placing items, the header menu's, the Conversation menu's and the profile panel's,
    /// are disabled while any call rings or runs and offline, and the header's call chevron, the Join pill's included, is
    /// enabled exactly when the menu it opens has an enabled item; the toolbar holds its band alone throughout. Then, online,
    /// a third member joins during a live call: the in-call button stays and the placing items stay hidden; once the
    /// call ends the button is not drawn, in the header or the panel.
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

        var chevrons: [(row: String, enabled: Bool, placing: [Bool])] = []
        let chevron = { (row: String, reading: Reading) in chevrons.append((row, window.header.callChevron.isEnabled, reading.placing)) }

        // Act
        let none = Self.reading(window)
        chevron("none", none)
        try await ring("ringing", shown)
        await open.scene.settle { window.header.content?.call == .join(JoinItem(purpose: .answer, enablement: .enabled)) && calls.coordinator.inCallItem?.label == .join }
        let ringing = Self.reading(window)
        chevron("ringing", ringing)
        await calls.registry.hangUp(in: shown)
        await open.scene.settle { window.header.content?.call == .menu(.enabled) && calls.coordinator.inCallItem == nil }
        try await ring("elsewhere", other)
        await open.scene.settle { window.header.content?.call == .menu(.disabled) && calls.coordinator.inCallItem != nil }
        let elsewhere = Self.reading(window)
        chevron("elsewhere", elsewhere)
        await calls.registry.hangUp(in: other)
        await open.scene.settle { window.header.content?.call == .menu(.enabled) && calls.coordinator.inCallItem == nil }
        try await ring("live", shown)
        try await CallShellCompositionTests.answerAndConnect(in: open)
        await open.scene.settle { calls.coordinator.inCallItem?.label == .duration(.zero) }
        let live = Self.reading(window)
        events.goOffline()
        await open.scene.settle { open.session.health.isOffline && window.menuFacts.connection == .offline }
        let liveOffline = Self.reading(window)
        await calls.registry.hangUp(in: shown)
        await open.scene.settle { window.header.content?.call == .menu(.disabled) && calls.coordinator.inCallItem == nil }
        let noneOffline = Self.reading(window)
        chevron("none offline", noneOffline)
        try await ring("offline", shown)
        await open.scene.settle { window.header.content?.call == .join(JoinItem(purpose: .answer, enablement: .disabled)) && calls.coordinator.inCallItem?.label == .join }
        let ringingOffline = Self.reading(window)
        chevron("ringing offline", ringingOffline)
        await calls.registry.hangUp(in: shown)
        events.goOnline()
        await open.scene.settle { !open.session.health.isOffline && window.header.content?.call == .menu(.enabled) && calls.coordinator.inCallItem == nil }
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
        await open.scene.settle { calls.coordinator.inCallItem == nil && window.header.content?.call == .hidden }
        await open.scene.settle { window.details.panel?.content.call == .hidden }
        let crowdedEnded = Self.reading(window)
        await open.close()

        // Assert
        #expect(none == Reading(header: .menu(.enabled), toolbar: [MainToolbar.bandItem], placing: [true, true, true], profile: .menu(.enabled), profilePlacing: [true, true]))
        #expect(
            ringing == Reading(
                header: .join(JoinItem(purpose: .answer, enablement: .enabled)), toolbar: [MainToolbar.bandItem], placing: [false, false, false],
                profile: .join(JoinItem(purpose: .answer, enablement: .enabled)), profilePlacing: []))
        #expect(
            elsewhere == Reading(
                header: .menu(.disabled), toolbar: [MainToolbar.bandItem], placing: [false, false, false], profile: .menu(.disabled), profilePlacing: [false, false]))
        #expect(
            live == Reading(
                header: .join(JoinItem(purpose: .showCall, enablement: .enabled)), toolbar: [MainToolbar.bandItem], placing: [false, false, false],
                profile: .join(JoinItem(purpose: .showCall, enablement: .enabled)), profilePlacing: []))
        #expect(
            liveOffline == Reading(
                header: .join(JoinItem(purpose: .showCall, enablement: .enabled)), toolbar: [MainToolbar.bandItem], placing: [false, false, false],
                profile: .join(JoinItem(purpose: .showCall, enablement: .enabled)), profilePlacing: []))
        #expect(
            noneOffline == Reading(
                header: .menu(.disabled), toolbar: [MainToolbar.bandItem], placing: [false, false, false], profile: .menu(.disabled), profilePlacing: [false, false]))
        #expect(
            ringingOffline == Reading(
                header: .join(JoinItem(purpose: .answer, enablement: .disabled)), toolbar: [MainToolbar.bandItem], placing: [false, false, false],
                profile: .join(JoinItem(purpose: .answer, enablement: .disabled)), profilePlacing: []))
        #expect(crowded.header == .join(JoinItem(purpose: .showCall, enablement: .enabled)) && crowded.profile == crowded.header, "\(crowded)")
        #expect(crowded.toolbar == [MainToolbar.bandItem], "\(crowded)")
        #expect(crowded.placing == [false, false, false] && crowded.profilePlacing == [], "\(crowded)")
        for row in chevrons {
            #expect(row.enabled == row.placing.contains(true), "the header's call chevron in \(row.row) is enabled \(row.enabled), its menu \(row.placing)")
        }
        #expect(crowdedEnded == Reading(header: .hidden, toolbar: [MainToolbar.bandItem], placing: [false, false, false], profile: .hidden, profilePlacing: []))
    }

    /// The header's Join and the ring mirror's Accept are one action (3.25.1): each answers its ring with exactly one
    /// `m.call.answer` sent through the production registry: each is pressed, its gathering completes so the answer goes
    /// out, and the answers are counted once the scene is at rest, so a second answer would be counted too. While the
    /// call is under way the header's in-call button and the docked bar's Show Call Window both bring the hidden call
    /// window back.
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
            await open.scene.settle { window.header.content?.call == .menu(.enabled) && calls.coordinator.inCallItem == nil }
        }

        // Act
        try await ring("header")
        let fromHeader = try await answer { window.header.callButton.performClick(nil) }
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
        (window.shell.dockBar as? CallCapsuleView)?.showWindowButton.performClick(nil)
        await open.scene.settle { window.shell.dockBar == nil }
        let byItem = calls.coordinator.window(for: room) != nil
        await calls.registry.hangUp(in: room)
        await open.close()

        // Assert
        #expect(fromHeader == 1 && fromMirror == 1, "answers \([fromHeader, fromMirror])")
        #expect(byHeader && byItem)
    }
}

/// How many times the window read who a call would go to, and whether the first read landed.
@MainActor
private final class ReadCount {
    /// The reads made.
    var count = 0
    /// Whether the first read's answer was handed back.
    var firstLanded = false
}
