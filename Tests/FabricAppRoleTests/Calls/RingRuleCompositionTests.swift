import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricStrings
import FabricTestScratchTesting
import FabricUI
import FabricVoIP
import Testing

/// Window › Answer Call ⌃⌘A and Decline Call ⌃⌘X follow the rule of the ringing conversation's own buttons (DESIGN.md
/// 3.25.3, 3.29.6), in the production window: in each state a call rings in the shown one-to-one conversation, and the
/// ring mirror's Join and Not Now, the header's Join pill and the two menu items are read together. The menu items are
/// enabled exactly where the buttons would act for that call, and an account that cannot send (locked, suspended, asked
/// to sign in again) is offered neither, with no mirror at all. No sound plays: the mirror is silent and the scene's
/// devices are the silent test devices.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RingRuleCompositionTests {
    /// A state of the ringing call's account and room.
    enum State: String, CaseIterable, CustomTestStringConvertible {
        /// The account can send, is online, and the room lets the user answer.
        case answerable
        /// The account is offline.
        case offline
        /// The room's power levels refuse the user `m.call.answer`.
        case roomRefusesTheAnswer
        /// The server locked the account.
        case locked
        /// The server suspended the account.
        case suspended
        /// The server ended the sign-in (`soft_logout`): the account must sign in again.
        case signedOut

        var testDescription: String { rawValue }

        /// Join's and Not Now's enabled states the rule gives, nil for a button not drawn: what the menu items must read.
        var expected: (answer: Bool?, decline: Bool?) {
            switch self {
            case .answerable: (true, true)
            case .offline: (false, true)
            case .roomRefusesTheAnswer: (nil, true)
            case .locked, .suspended, .signedOut: (nil, nil)
            }
        }
    }

    /// What every surface of the ring offers at once.
    struct Reading: Equatable, CustomStringConvertible {
        /// Whether the ring mirror shows.
        let mirror: Bool
        /// The mirror's Join: nil where it is not drawn, else whether it is enabled.
        let join: Bool?
        /// The mirror's Not Now, likewise.
        let notNow: Bool?
        /// The header's call button.
        let header: CallToolbarItem?
        /// Window › Answer Call and Decline Call, as the menu validates them.
        let menu: (answer: Bool, decline: Bool)

        static func == (lhs: Reading, rhs: Reading) -> Bool {
            lhs.mirror == rhs.mirror && lhs.join == rhs.join && lhs.notNow == rhs.notNow && lhs.header == rhs.header && lhs.menu == rhs.menu
        }

        var description: String {
            "mirror \(mirror), join \(String(describing: join)), not now \(String(describing: notNow)), header \(String(describing: header)), "
                + "menu answer \(menu.answer) decline \(menu.decline)"
        }

        /// Whether the header's Join pill would answer.
        var headerAnswers: Bool {
            header == .join(JoinItem(purpose: .answer, enablement: .enabled))
        }
    }

    /// In each state: the menu's Answer Call is enabled exactly where the mirror's Join and the header's Join pill are,
    /// and Decline Call exactly where Not Now is; each reads what the state's rule gives.
    @Test(arguments: State.allCases)
    func answerAndDeclineCallFollowTheRingsButtons(_ state: State) async throws {
        // Arrange
        let events = ScriptedSystemEvents()
        let open = try await Self.launch(state, systemEvents: events)
        let window = open.window
        let calls = open.session.calls
        let room = open.rooms[0]
        try await Self.enter(state, open: open, events: events)

        // Act
        await calls.registry.receive(
            try CallShellCompositionTests.aliceInvite(call: "rule-\(state.rawValue)"), in: room, age: .unknown(.notReportedByServer),
            sinceReceipt: .zero, joinRule: .notPublic)
        await open.scene.settle {
            calls.coordinator.ringingRooms == [room] && calls.coordinator.roomFacts(of: room) != nil
                && (state.expected.decline == nil || calls.coordinator.ringPanel(for: room) != nil)
        }
        _ = await open.scene.rest()
        let reading = Self.reading(window, room: room)
        await calls.registry.hangUp(in: room)
        await open.close()

        // Assert
        #expect(reading.join == state.expected.answer && reading.notNow == state.expected.decline, "\(reading)")
        #expect(reading.mirror == (state.expected.decline != nil), "\(reading)")
        #expect(reading.headerAnswers == (reading.join == true), "the header's Join and the mirror's disagree: \(reading)")
        #expect(reading.menu.answer == (reading.join == true), "Answer Call and the mirror's Join disagree: \(reading)")
        #expect(reading.menu.decline == (reading.notNow == true), "Decline Call and the mirror's Not Now disagree: \(reading)")
    }

    /// Launches over the account's two rooms with Alice, the first one-to-one with her and shown; where the room refuses
    /// the answer, its power levels raise `m.call.answer` above the user's level.
    static func launch(_ state: State, systemEvents: any SystemEvents) async throws -> OpenWindow {
        let directs =
            #"{"next_batch":"s1","account_data":{"events":[{"type":"m.direct","content":{"\#(AppScene.alice.rawValue)":["!room0:fabric.test"]}}]}}"#
        let refusing = SceneState(type: "m.room.power_levels", content: #"{"users":{"@alice:fabric.test":100},"events":{"m.call.answer":50}}"#)
        let open = try await OpenWindow.launch(rooms: 2, state: state == .roomRefusesTheAnswer ? [0: [refusing]] : [:], systemEvents: systemEvents) {
            scene, _ in
            scene.transport.answer(.get, RoomLinksCompositionTests.syncPath, status: 200, body: directs)
        }
        let shown = open.rooms[0]
        await open.scene.settle { open.session.listModel.content.items.contains { $0.id == shown && $0.directness == .direct } }
        open.session.open(shown, origin: .keyboard)
        await open.scene.settle { open.window.header.content?.call != nil && open.window.header.content?.call != .hidden }
        return open
    }

    /// Puts the account in `state` before the call rings, and waits until its health reads it.
    static func enter(_ state: State, open: OpenWindow, events: ScriptedSystemEvents) async throws {
        let health = open.session.health
        let key = open.account.key
        switch state {
        case .answerable, .roomRefusesTheAnswer:
            return
        case .offline:
            events.goOffline()
            await open.scene.settle { health.ringStanding == RingStanding(sending: .maySend, connection: .offline) }
        case .locked:
            try #require(open.composition.process).restrictions.apply(.restricted(key, .locked, reason: nil))
            await open.scene.settle { health.sending == .cannotSend && open.window.lockedSlots.state == .locked }
        case .suspended:
            try #require(open.composition.process).restrictions.apply(.restricted(key, .suspended, reason: nil))
            await open.scene.settle { health.sending == .cannotSend }
        case .signedOut:
            let registry = try #require(open.composition.process?.registry)
            guard case .found(let row) = try await registry.account(key) else {
                throw RingRuleSceneError.noRegistryRow
            }
            _ = try await registry.transition(key, from: row.sequence, to: .softLoggedOut(.serverRequested))
            await open.scene.settle { health.sending == .cannotSend }
        }
        // The coordinator hears the standing when the account's health reads it again, which follows the change.
        let coordinator = open.session.calls.coordinator
        await open.scene.settle { coordinator.standing == health.ringStanding }
        #expect(coordinator.standing == health.ringStanding)
    }

    /// The mirror's buttons, the header's call button and the menu items' validation, read at once.
    static func reading(_ window: MainWindowController, room: RoomId) -> Reading {
        let mirror = window.session?.calls.coordinator.ringPanel(for: room)?.row
        let windowMenu = window.menuBar.menu.items.compactMap(\.submenu).first { $0.title == L10n.menuWindow() }
        let item = { (action: FabricMenuAction) in windowMenu?.items.first { $0.action == action.selector } }
        let validated = { (action: FabricMenuAction) in item(action).map(window.router.validateMenuItem) ?? false }
        return Reading(
            mirror: mirror != nil, join: mirror?.button(for: .answer)?.isEnabled, notNow: mirror?.button(for: .decline)?.isEnabled,
            header: window.header.content?.call, menu: (validated(.answerCall), validated(.declineCall)))
    }
}

/// Why the scene could not be set up.
enum RingRuleSceneError: Error {
    /// The registry holds no row for the signed-in account.
    case noRegistryRow
}
